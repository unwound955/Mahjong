"""v4 读牌模型（TENP）训练：公开特征 46 维 → 35 logits（0..33 待牌概率 + 34 听牌概率）。

数据来自 tools/collect_training.gd --ver=3 --out-tenpai=<file>：
  每条 219 字节 = 46×f32 特征 + 34×u8 待牌 mask（1=该牌型可荣和）+ u8 听牌标签

模型：46 → h(ReLU) → 35（BCEWithLogits，多标签，待牌标签带 pos_weight）
导出 TENP 二进制：b"TENP" + <4I(46, h, 35, 0) + f16 W1[h][46], b1[h], W2[35][h], b2[35]
推理端：src/core/wait_inference.gd（纯 GDScript，缺失模型时回退 v3 启发式）。

用法：
  .venv\\Scripts\\python.exe train_tenpai.py --data data/koudian_v3_tenpai_*.bin --epochs 12 \
      --h 64 --lr 0.002 --out ../assets/ai/mahjong_tenpai.bin
"""
import argparse, glob, os, struct, time
from pathlib import Path
import numpy as np
import torch
import torch.nn as nn

FEAT_DIM = 46
OUT_DIM = 35
TENPAI_IDX = 34

TENPAI_DTYPE = np.dtype([
    ("feat", "<f4", (FEAT_DIM,)),
    ("waits", "u1", (34,)),
    ("tenpai", "u1"),
])
assert TENPAI_DTYPE.itemsize == 219, TENPAI_DTYPE.itemsize


class TenpaiNet(nn.Module):
    def __init__(self, h=64):
        super().__init__()
        self.fc1 = nn.Linear(FEAT_DIM, h)
        self.fc2 = nn.Linear(h, OUT_DIM)

    def forward(self, x):
        return self.fc2(torch.relu(self.fc1(x)))


def export_tenp(model, path):
    h = model.fc1.out_features
    Path(path).parent.mkdir(parents=True, exist_ok=True)
    with open(path, "wb") as f:
        f.write(b"TENP")
        f.write(struct.pack("<4I", FEAT_DIM, h, OUT_DIM, 0))
        for arr in (model.fc1.weight.detach().cpu().numpy(), model.fc1.bias.detach().cpu().numpy(),
                    model.fc2.weight.detach().cpu().numpy(), model.fc2.bias.detach().cpu().numpy()):
            f.write(np.ascontiguousarray(arr, dtype="<f2").tobytes())
    print(f"exported {path} ({os.path.getsize(path)} bytes) [TENP, h={h}]")


def read_tenp_numpy(path):
    buf = np.fromfile(path, dtype=np.uint8)
    assert bytes(buf[:4].tobytes()) == b"TENP"
    in_dim, h, out_dim, _ = struct.unpack("<4I", buf[4:20].tobytes())
    assert in_dim == FEAT_DIM and out_dim == OUT_DIM
    f16 = np.frombuffer(buf[20:].tobytes(), dtype="<f2").astype(np.float32)
    n1 = h * in_dim
    w1 = f16[:n1].reshape(h, in_dim)
    b1 = f16[n1:n1 + h]
    n2 = out_dim * h
    w2 = f16[n1 + h:n1 + h + n2].reshape(out_dim, h)
    b2 = f16[n1 + h + n2:n1 + h + n2 + out_dim]
    assert f16.size == n1 + h + n2 + out_dim, (f16.size, n1 + h + n2 + out_dim)
    return {"W1": w1, "b1": b1, "W2": w2, "b2": b2, "h": h}


def tenp_forward_numpy(t, x):
    h = np.maximum(x @ t["W1"].T + t["b1"], 0.0)
    return h @ t["W2"].T + t["b2"]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--data", required=True, help="tenpai 样本文件（支持通配符/逗号分隔）")
    ap.add_argument("--epochs", type=int, default=12)
    ap.add_argument("--batch", type=int, default=1024)
    ap.add_argument("--lr", type=float, default=0.002)
    ap.add_argument("--h", type=int, default=64)
    ap.add_argument("--holdout-frac", type=float, default=0.1)
    ap.add_argument("--pos-weight-wait", type=float, default=6.0, help="待牌多标签正样本权重（标签稀疏）")
    ap.add_argument("--pos-weight-tenpai", type=float, default=1.0)
    ap.add_argument("--suit-aug", action="store_true", help="花色置换增广（特征 9..42 牌河计数 + 43..45 副露花色 + 输出 0..33 待牌）")
    ap.add_argument("--seed", type=int, default=42)
    ap.add_argument("--out", default="../assets/ai/mahjong_tenpai.bin")
    args = ap.parse_args()

    torch.manual_seed(args.seed)
    np.random.seed(args.seed)

    paths = []
    for tok in args.data.split(","):
        tok = tok.strip()
        if tok:
            paths.extend(sorted(glob.glob(tok)) or [tok])
    print(f"loading {len(paths)} tenpai files")
    parts = []
    for p in paths:
        r = np.fromfile(p, dtype=TENPAI_DTYPE)
        print(f"  {p}: {r.shape[0]} records")
        parts.append(r)
    raw = np.concatenate(parts)
    n = raw.shape[0]
    hcut = int(n * args.holdout_frac)
    tr, ho = raw[: n - hcut], raw[n - hcut:]
    print(f"tenpai samples: total={n} train={tr.shape[0]} holdout={ho.shape[0]} "
          f"tenpai_pos(train)={int(tr['tenpai'].sum())} ({100.0 * float(tr['tenpai'].mean()):.1f}%)")

    xt = torch.from_numpy(np.ascontiguousarray(tr["feat"]).astype(np.float32))
    wt = torch.from_numpy(np.ascontiguousarray(tr["waits"]).astype(np.float32))
    tt = torch.from_numpy(np.ascontiguousarray(tr["tenpai"]).astype(np.float32))
    xh = torch.from_numpy(np.ascontiguousarray(ho["feat"]).astype(np.float32))
    wh = torch.from_numpy(np.ascontiguousarray(ho["waits"]).astype(np.float32))
    th = torch.from_numpy(np.ascontiguousarray(ho["tenpai"]).astype(np.float32))

    # 花色置换：new_suit i ← old_suit perm[i]
    perms = []
    for perm in ((0, 1, 2), (0, 2, 1), (1, 0, 2), (1, 2, 0), (2, 0, 1), (2, 1, 0)):
        m34 = list(range(34))
        for new_s, old_s in enumerate(perm):
            for r in range(9):
                m34[new_s * 9 + r] = old_s * 9 + r
        mx = list(range(FEAT_DIM))
        for t in range(34):
            mx[9 + t] = 9 + m34[t]
        m_suit = list(range(3))
        for new_s, old_s in enumerate(perm):
            m_suit[new_s] = old_s
        for s in range(3):
            mx[43 + s] = 43 + m_suit[s]
        perms.append((torch.tensor(mx, dtype=torch.long), torch.tensor(m34, dtype=torch.long)))

    model = TenpaiNet(args.h)
    opt = torch.optim.Adam(model.parameters(), lr=args.lr, weight_decay=1e-4)
    sched = torch.optim.lr_scheduler.CosineAnnealingLR(opt, T_max=args.epochs, eta_min=args.lr * 0.05)
    pw = torch.ones(OUT_DIM)
    pw[:34] = args.pos_weight_wait
    pw[34] = args.pos_weight_tenpai

    def bce_loss(logits, wb, tb, w_vec):
        lw = nn.functional.binary_cross_entropy_with_logits(logits[:, :34], wb, pos_weight=w_vec[:34], reduction="none").mean(dim=1)
        lt = nn.functional.binary_cross_entropy_with_logits(logits[:, 34], tb, pos_weight=w_vec[34])
        return (lw + lt).mean()

    t0 = time.time()
    for ep in range(1, args.epochs + 1):
        model.train()
        order = torch.randperm(xt.shape[0])
        tot = 0.0
        steps = 0
        for i in range(0, len(order), args.batch):
            b = order[i:i + args.batch]
            xb = xt[b]
            wb = wt[b]
            tb = tt[b]
            opt.zero_grad()
            if args.suit_aug:
                acc = None
                for px, po in perms:
                    l = bce_loss(model(xb[:, px]), wb[:, po], tb, pw)
                    acc = l if acc is None else acc + l
                loss = acc / float(len(perms))
            else:
                loss = bce_loss(model(xb), wb, tb, pw)
            loss.backward()
            opt.step()
            tot += float(loss.detach().cpu())
            steps += 1
        sched.step()
        with torch.no_grad():
            lh = model(xh)
            ph = torch.sigmoid(lh)
            tp_pred = (ph[:, 34] >= 0.5).float()
            tp_acc = float((tp_pred == th).float().mean())
            tp_prec = float(((tp_pred == 1) & (th == 1)).sum()) / max(1.0, float((tp_pred == 1).sum()))
            tp_rec = float(((tp_pred == 1) & (th == 1)).sum()) / max(1.0, float((th == 1).sum()))
            # 待牌：只在真实已听牌样本上算 top1 命中 / 正样本平均概率
            ten = th > 0.5
            if bool(ten.any()):
                pw_h = ph[ten][:, :34]
                w_h = wh[ten][:, :34]
                pred_idx = pw_h.argmax(1, keepdim=True)
                top1 = float(w_h.gather(1, pred_idx).mean())  # 预测首选落在真实待牌集合内的比例
                top3_idx = pw_h.topk(min(3, pw_h.shape[1]), dim=1).indices
                top3 = float(w_h.gather(1, top3_idx).max(dim=1).values.mean())
                pos_p = float((pw_h * w_h).sum() / w_h.sum().clamp_min(1.0))
                neg_p = float((pw_h * (1 - w_h)).sum() / (1 - w_h).sum().clamp_min(1.0))
            else:
                top1 = top3 = pos_p = neg_p = 0.0
        print(f"epoch {ep}/{args.epochs} loss={tot / max(1, steps):.4f} elapsed={time.time() - t0:.1f}s | holdout tenpai acc={100.0 * tp_acc:.1f}% P={100.0 * tp_prec:.1f}% R={100.0 * tp_rec:.1f}% | waits top1={100.0 * top1:.1f}% top3={100.0 * top3:.1f}% pos_p={pos_p:.3f} neg_p={neg_p:.3f}", flush=True)

    export_tenp(model, args.out)
    t = read_tenp_numpy(args.out)
    xs = xh[:8].numpy()
    nl = tenp_forward_numpy(t, xs)
    with torch.no_grad():
        tl = model(torch.from_numpy(xs)).numpy()
    print("numpy vs torch f16 max_abs_diff=%.6f" % float(np.abs(nl - tl).max()))
    print("done.")


if __name__ == "__main__":
    main()