"""P3 终局价值头训练：325 维 v3 特征 → 整局名次分布(4 softmax) + 座位终分(f32)。

数据：koudian_v5sp_self_*.bin（SELF_DTYPE 1714B/行）+ 对应 .out（OUTCOME_DTYPE 12B/行：
<u4 hand_id, u1 seat, u1 rank0(0=1st..3=4th), u1 winner, u1 dealin, <f4 pts(座位最终分)）。
行目标：rank = out.rank，pts_norm = (pts - 10000) / 10000。
输出 VALU 格式：magic "VALU" + <4I(in_dim=325, h, out_dim=5, 0) + f16 W1[h][in], b1[h], W2[5][h], b2[5]
（前 4 维 = 名次 logits[1st..4th]，第 5 维 = 终分回归）。
用法：
  python train_value.py --data "data/koudian_v5sp_self_*.bin" --outcome "data/koudian_v5sp_self_*.out" --out data/v7_value.bin
  python train_value.py --data ... --predict-out data/v7_value_pred.npy   # 导出每行 5 维预测（float32）
"""
import argparse, glob, struct, os
import numpy as np
import torch
import torch.nn as nn
import train_v3 as T


def load_pairs(data_pat, out_pat):
    dp = sorted(glob.glob(data_pat)) if any(c in data_pat for c in "*?[") else [p.strip() for p in data_pat.split(",") if p.strip()]
    op = sorted(glob.glob(out_pat)) if any(c in out_pat for c in "*?[") else [p.strip() for p in out_pat.split(",") if p.strip()]
    assert len(dp) == len(op) and len(dp) > 0, (len(dp), len(op))
    xs, rk, pts, parts = [], [], [], []
    for d, o in zip(dp, op):
        s = np.fromfile(d, dtype=T.SELF_DTYPE)
        od = np.fromfile(o, dtype=T.OUTCOME_DTYPE)
        assert s.shape[0] == od.shape[0], (d, s.shape[0], od.shape[0])
        xs.append(np.ascontiguousarray(s["feat"]).astype(np.float32))
        rk.append(od["rank"].astype(np.int64))
        pts.append(od["pts"].astype(np.float32))
        parts.append((s, od))
    return np.concatenate(xs), np.concatenate(rk), np.concatenate(pts), parts


class ValueNet(nn.Module):
    def __init__(self, h=128):
        super().__init__()
        self.fc1 = nn.Linear(T.FEAT_DIM, h)
        self.fc2 = nn.Linear(h, 5)

    def forward(self, x):
        return self.fc2(torch.relu(self.fc1(x)))


def export_bin(net, path, h):
    sd = net.state_dict()
    w1 = sd["fc1.weight"].detach().cpu().numpy().astype(np.float16)   # [h][in]
    b1 = sd["fc1.bias"].detach().cpu().numpy().astype(np.float16)
    w2 = sd["fc2.weight"].detach().cpu().numpy().astype(np.float16)   # [5][h]
    b2 = sd["fc2.bias"].detach().cpu().numpy().astype(np.float16)
    with open(path, "wb") as f:
        f.write(b"VALU")
        f.write(struct.pack("<4I", T.FEAT_DIM, h, 5, 0))
        for a in (w1, b1, w2, b2):
            f.write(a.tobytes())
    print(f"wrote {path} ({os.path.getsize(path)} bytes, h={h})")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--data", required=True)
    ap.add_argument("--outcome", required=True)
    ap.add_argument("--out", default="data/v7_value.bin")
    ap.add_argument("--epochs", type=int, default=16)
    ap.add_argument("--batch", type=int, default=1024)
    ap.add_argument("--lr", type=float, default=1e-3)
    ap.add_argument("--h", type=int, default=128)
    ap.add_argument("--holdout-frac", type=float, default=0.1)
    ap.add_argument("--seed", type=int, default=42)
    ap.add_argument("--predict-out", default="", help="只做推理：把每行 5 维预测写为 .npy（float32）")
    ap.add_argument("--model", default="", help="推理用权重（--predict-out 时）")
    args = ap.parse_args()
    torch.manual_seed(args.seed)
    np.random.seed(args.seed)
    torch.set_num_threads(max(1, os.cpu_count() or 8))

    x_np, rk_np, pts_np, parts = load_pairs(args.data, args.outcome)
    n = x_np.shape[0]
    print(f"loaded rows={n} rank_counts={[int((rk_np == k).sum()) for k in range(4)]} pts_mean={pts_np.mean():.1f}")

    if args.predict_out:
        model_path = args.model or args.out
        with open(model_path, "rb") as f:
            b = f.read()
        assert b[:4] == b"VALU"
        in_dim, h, out_dim, _ = struct.unpack("<4I", b[4:20])
        off = 20
        def rd(cnt):
            nonlocal off
            a = np.frombuffer(b, dtype=np.float16, count=cnt, offset=off).astype(np.float32)
            off += cnt * 2
            return a
        w1 = rd(h * in_dim).reshape(h, in_dim); b1 = rd(h); w2 = rd(out_dim * h).reshape(out_dim, h); b2 = rd(out_dim)
        preds = np.zeros((n, out_dim), dtype=np.float32)
        bs = 8192
        for i in range(0, n, bs):
            x = x_np[i:i + bs]
            hh = np.maximum(0.0, x @ w1.T + b1)
            preds[i:i + bs] = hh @ w2.T + b2
        np.save(args.predict_out, preds)
        print(f"predicted {n} rows -> {args.predict_out}")
        return

    hs = int(n * args.holdout_frac)
    x_tr = torch.from_numpy(x_np[: n - hs]); rk_tr = torch.from_numpy(rk_np[: n - hs]); pts_tr = torch.from_numpy((pts_np[: n - hs] - 10000.0) / 10000.0)
    x_ho = torch.from_numpy(x_np[n - hs:]); rk_ho = rk_np[n - hs:]; pts_ho = (pts_np[n - hs:] - 10000.0) / 10000.0
    net = ValueNet(args.h)
    opt = torch.optim.AdamW(net.parameters(), lr=args.lr, weight_decay=1e-4)
    sched = torch.optim.lr_scheduler.CosineAnnealingLR(opt, T_max=args.epochs)
    ce = nn.CrossEntropyLoss()
    mse = nn.MSELoss()
    best = None
    for ep in range(1, args.epochs + 1):
        net.train()
        perm = torch.randperm(x_tr.shape[0])
        tot = 0.0; nb = 0
        for i in range(0, x_tr.shape[0], args.batch):
            idx = perm[i:i + args.batch]
            out = net(x_tr[idx])
            loss = ce(out[:, :4], rk_tr[idx]) + 0.5 * mse(out[:, 4], pts_tr[idx])
            opt.zero_grad(); loss.backward(); opt.step()
            tot += float(loss); nb += 1
        sched.step()
        if ep % 2 == 0 or ep == args.epochs:
            net.eval()
            with torch.no_grad():
                o = net(x_ho)
                ho_ce = float(ce(o[:, :4], torch.from_numpy(rk_ho)))
                ho_acc = float((o[:, :4].argmax(1).numpy() == rk_ho).mean())
                ho_pts_mae = float(np.abs(o[:, 4].numpy() - pts_ho).mean())
                e_rank = (torch.softmax(o[:, :4], 1) * torch.arange(4, dtype=torch.float32)).sum(1).numpy()
                corr = float(np.corrcoef(e_rank, rk_ho)[0, 1]) if rk_ho.std() > 0 else 0.0
            print(f"epoch {ep}/{args.epochs} loss={tot / max(1, nb):.4f} | holdout ce={ho_ce:.4f} acc={100 * ho_acc:.1f}% pts_mae={ho_pts_mae:.4f} E[rank] corr={corr:.3f}")
    export_bin(net, args.out, args.h)


if __name__ == "__main__":
    main()