"""v5 放铳危险模型（DANG）训练：公开特征 64 维 → 1 个 logit（P(打 t 会被对手 q 荣和)）。

数据来自 tools/collect_training.gd --ver=3 --out-danger=<file>：
  每条 257 字节 = 64×f32 特征 + u8 标签（1 = 对手 q 正听该牌型且点炮分够/未过水）
  特征 = 46 维对手公开特征 + 18 维 (对手, 候选牌) 特征（现物/筋/壁/可见/过水/副露花色…），定义见
  src/core/wait_inference.gd danger_features_for()

模型：64 → h(ReLU) → 1（BCEWithLogits，pos_weight 处理 ~2% 正样本稀疏）
导出 DANG 二进制：b"DANG" + <4I(64, h, 1, 0) + f16 W1[h][64], b1[h], W2[1][h], b2[1]
推理端：src/core/wait_inference.gd（纯 GDScript，缺失模型时回退 v4 的 TENP 软威胁）。

用法：
  .venv\\Scripts\\python.exe train_danger.py --data "data/koudian_v5_danger_*.bin" --epochs 10 \
      --batch 4096 --lr 0.002 --h 64 --pos-weight 6 --out ../assets/ai/mahjong_danger.bin
"""
import argparse, glob, os, struct, time
from pathlib import Path
import numpy as np
import torch
import torch.nn as nn

FEAT_DIM = 64
OUT_DIM = 1

DANGER_DTYPE = np.dtype([("feat", "<f4", (FEAT_DIM,)), ("label", "u1")])
assert DANGER_DTYPE.itemsize == 257, DANGER_DTYPE.itemsize


class DangerNet(nn.Module):
    def __init__(self, h=64):
        super().__init__()
        self.fc1 = nn.Linear(FEAT_DIM, h)
        self.fc2 = nn.Linear(h, OUT_DIM)

    def forward(self, x):
        return self.fc2(torch.relu(self.fc1(x)))


def export_dang(model, path):
    h = model.fc1.out_features
    Path(path).parent.mkdir(parents=True, exist_ok=True)
    with open(path, "wb") as f:
        f.write(b"DANG")
        f.write(struct.pack("<4I", FEAT_DIM, h, OUT_DIM, 0))
        for arr in (model.fc1.weight.detach().cpu().numpy(), model.fc1.bias.detach().cpu().numpy(),
                    model.fc2.weight.detach().cpu().numpy(), model.fc2.bias.detach().cpu().numpy()):
            f.write(np.ascontiguousarray(arr, dtype="<f2").tobytes())
    print(f"exported {path} ({os.path.getsize(path)} bytes) [DANG, h={h}]")


def read_dang_numpy(path):
    buf = np.fromfile(path, dtype=np.uint8)
    assert bytes(buf[:4].tobytes()) == b"DANG"
    in_dim, h, out_dim, _ = struct.unpack("<4I", buf[4:20].tobytes())
    assert in_dim == FEAT_DIM and out_dim == OUT_DIM
    f16 = np.frombuffer(buf[20:].tobytes(), dtype="<f2").astype(np.float32)
    n1 = h * in_dim
    w1 = f16[:n1].reshape(h, in_dim)
    b1 = f16[n1:n1 + h]
    n2 = out_dim * h
    w2 = f16[n1 + h:n1 + h + n2].reshape(out_dim, h)
    b2 = f16[n1 + h + n2:n1 + h + n2 + out_dim]
    assert f16.size == n1 + h + n2 + out_dim
    return {"W1": w1, "b1": b1, "W2": w2, "b2": b2, "h": h}


def dang_forward_numpy(t, x):
    h = np.maximum(x @ t["W1"].T + t["b1"], 0.0)
    return h @ t["W2"].T + t["b2"]


def suit_perm_feats(perm):
    """返回 64 维特征置换下标；perm[new_suit] = old_suit。"""
    m34 = list(range(34))
    for new_s, old_s in enumerate(perm):
        for r in range(9):
            m34[new_s * 9 + r] = old_s * 9 + r
    mx = list(range(FEAT_DIM))
    for t in range(34):
        mx[9 + t] = 9 + m34[t]
    for s in range(3):
        mx[43 + s] = 43 + [perm[0], perm[1], perm[2]][s]
    # 47..49 = 万/筒/索 one-hot；46 = t/34
    old_suit = [perm[0], perm[1], perm[2]]  # new_s 对应的旧花色
    mx[46] = 46  # t 在 batch 内单独重映射
    mx[47] = 47 + old_suit[0]
    mx[48] = 47 + old_suit[1]
    mx[49] = 47 + old_suit[2]
    return mx, np.array(m34 + [33], dtype=np.int64)  # t 重映射（字牌 33 不变）


def auc_score(y, s):
    order = torch.argsort(s)
    ys = y[order]
    n_pos = float(ys.sum())
    n_neg = float(ys.numel() - n_pos)
    if n_pos <= 0 or n_neg <= 0:
        return 0.5
    ranks = torch.arange(1, ys.numel() + 1, dtype=torch.float64)
    return float((ranks[ys > 0.5].sum() - n_pos * (n_pos + 1.0) / 2.0) / (n_pos * n_neg))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--data", required=True, help="danger 样本文件（支持通配符/逗号分隔）")
    ap.add_argument("--epochs", type=int, default=10)
    ap.add_argument("--batch", type=int, default=4096)
    ap.add_argument("--lr", type=float, default=0.002)
    ap.add_argument("--h", type=int, default=64)
    ap.add_argument("--holdout-frac", type=float, default=0.1)
    ap.add_argument("--pos-weight", type=float, default=6.0, help="正样本 BCE 权重（约 2%% 阳性）")
    ap.add_argument("--weight-decay", type=float, default=1e-4)
    ap.add_argument("--suit-aug", action="store_true", help="花色置换增广（批内随机抽 1 个置换 + 恒等，损失取均值）")
    ap.add_argument("--seed", type=int, default=42)
    ap.add_argument("--device", default="cpu")
    ap.add_argument("--out", default="../assets/ai/mahjong_danger.bin")
    args = ap.parse_args()

    torch.manual_seed(args.seed)
    np.random.seed(args.seed)

    paths = []
    for tok in args.data.split(","):
        tok = tok.strip()
        if tok:
            paths.extend(sorted(glob.glob(tok)) or [tok])
    print(f"loading {len(paths)} danger files")
    parts = []
    for p in paths:
        r = np.fromfile(p, dtype=DANGER_DTYPE)
        print(f"  {p}: {r.shape[0]} records, pos={int(r['label'].sum())} ({100.0 * float(r['label'].mean()):.2f}%)")
        parts.append(r)
    raw = np.concatenate(parts)
    n = raw.shape[0]
    hcut = int(n * args.holdout_frac)
    tr, ho = raw[: n - hcut], raw[n - hcut:]
    print(f"danger samples: total={n} train={tr.shape[0]} holdout={ho.shape[0]} "
          f"pos(train)={int(tr['label'].sum())} ({100.0 * float(tr['label'].mean()):.2f}%) "
          f"pos(holdout)={int(ho['label'].sum())} ({100.0 * float(ho['label'].mean()):.2f}%)")

    xt = torch.from_numpy(np.ascontiguousarray(tr["feat"]).astype(np.float32))
    yt = torch.from_numpy(np.ascontiguousarray(tr["label"]).astype(np.float32))
    xh = torch.from_numpy(np.ascontiguousarray(ho["feat"]).astype(np.float32))
    yh = torch.from_numpy(np.ascontiguousarray(ho["label"]).astype(np.float32))

    perms = []
    for perm in ((0, 1, 2), (0, 2, 1), (1, 0, 2), (1, 2, 0), (2, 0, 1), (2, 1, 0)):
        mx, m34t = suit_perm_feats(perm)
        perms.append((torch.tensor(mx, dtype=torch.long), torch.tensor(m34t[:34], dtype=torch.long)))
    tidx = torch.arange(34)

    def perm_x(xb, mx, m34t):
        # 先按 mx 重排 46 维各列，再把 46 列的 t/34 映射为新牌型
        out = xb[:, mx].clone()
        t_new = m34t[(xb[:, 46] * 34.0).round().long().clamp(0, 33)] if m34t.numel() == 34 else (xb[:, 46] * 34.0).round().long()
        out[:, 46] = t_new.float() / 34.0
        return out

    model = DangerNet(args.h).to(args.device)
    opt = torch.optim.Adam(model.parameters(), lr=args.lr, weight_decay=args.weight_decay)
    sched = torch.optim.lr_scheduler.CosineAnnealingLR(opt, T_max=args.epochs, eta_min=args.lr * 0.05)
    pw = torch.tensor([args.pos_weight], device=args.device)

    def bce(logits, yb):
        return nn.functional.binary_cross_entropy_with_logits(logits, yb, pos_weight=pw)

    t0 = time.time()
    for ep in range(1, args.epochs + 1):
        model.train()
        order = torch.randperm(xt.shape[0])
        tot = 0.0
        steps = 0
        for i in range(0, len(order), args.batch):
            b = order[i:i + args.batch]
            xb = xt[b].to(args.device)
            yb = yt[b].to(args.device).unsqueeze(1)
            opt.zero_grad()
            if args.suit_aug:
                loss = bce(model(xb), yb)
                px, pt = perms[int(torch.randint(0, len(perms), (1,)).item())]
                loss = 0.5 * (loss + bce(model(perm_x(xb, px.to(args.device), pt.to(args.device))), yb))
            else:
                loss = bce(model(xb), yb)
            loss.backward()
            opt.step()
            tot += float(loss.detach().cpu())
            steps += 1
        sched.step()
        with torch.no_grad():
            model.eval()
            lh = model(xh.to(args.device)).cpu().squeeze(1)
            ph = torch.sigmoid(lh)
            auc = auc_score(yh, ph)
            pos = yh > 0.5
            neg = ~pos
            pos_p = float(ph[pos].mean()) if bool(pos.any()) else 0.0
            neg_p = float(ph[neg].mean()) if bool(neg.any()) else 0.0
            # top-decile / 阈值 0.5 的精确率召回
            pred = (ph >= 0.5).float()
            tp = float(((pred == 1) & pos).sum())
            prec = tp / max(1.0, float((pred == 1).sum()))
            rec = tp / max(1.0, float(pos.sum()))
            # 危险张排序实用指标：每条决策里正样本概率是否进 top3（按特征前 46 维分组近似难；这里只报 P(neg>pos) 对比）
            print(f"epoch {ep}/{args.epochs} loss={tot / max(1, steps):.4f} elapsed={time.time() - t0:.1f}s | holdout AUC={auc:.4f} pos_p={pos_p:.4f} neg_p={neg_p:.4f} | @0.5 P={100.0 * prec:.1f}% R={100.0 * rec:.1f}%", flush=True)

    export_dang(model, args.out)
    t = read_dang_numpy(args.out)
    xs = xh[:8].numpy()
    nl = dang_forward_numpy(t, xs)
    with torch.no_grad():
        tl = model(torch.from_numpy(xs)).numpy()
    print("numpy vs torch f16 max_abs_diff=%.6f" % float(np.abs(nl - tl).max()))
    print("done.")


if __name__ == "__main__":
    main()