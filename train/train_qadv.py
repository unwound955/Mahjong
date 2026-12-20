"""P5-A 动作级优势头 A(s, a)（QADV 格式）训练：
输入 325 维 v3 状态特征，输出 136 个自回合槽位的优势估计 A(s,slot)；Q(s,a) = V_VALU(s) + A(s,a)。
标签来自 tools/gen_q_labels.gd 的快照前瞻：每组 (s, 候选槽 j, q_j = 前瞻期望效用)。
目标 t_j = q_j − V(s)（V 用 VALU 价值头，绝对优势口径）+ 候选间 softmax(q/σ) 交叉熵。
导出：'QADV' + <4I(325, h, 136, 0) + f16 W1[h][325], b1[h], W2[136][h], b2[136]
用法：python train_qadv.py --data "data/qadv_*.bin" --value data/v7_value.bin --out data/v8_qadv.bin
"""
import argparse, glob, os, struct
import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F
import rl_weights as R

FEAT = 325
SLOTS = 136
CAND_DTYPE = np.dtype([("slot", "<u2"), ("val", "<f4")])
assert CAND_DTYPE.itemsize == 6


def load_groups(paths):
    feat_l, slot_l, val_l = [], [], []
    for p in paths:
        b = open(p, "rb").read()
        off = 0
        while off + 1301 <= len(b):
            n = b[off + FEAT * 4]
            if n < 2 or off + 1301 + n * 6 > len(b):
                break
            f = np.frombuffer(b, dtype="<f4", count=FEAT, offset=off).copy()
            rec = np.frombuffer(b, dtype=CAND_DTYPE, count=n, offset=off + 1301)
            s = rec["slot"].astype(np.int64).copy()
            v = rec["val"].astype(np.float32).copy()
            off += 1301 + n * 6
            feat_l.append(f); slot_l.append(s); val_l.append(v)
    return np.stack(feat_l), slot_l, val_l


class AdvNet(nn.Module):
    def __init__(self, h=128):
        super().__init__()
        self.w1 = nn.Linear(FEAT, h)
        self.w2 = nn.Linear(h, SLOTS)

    def forward(self, x):
        return self.w2(F.relu(self.w1(x)))


def export_qadv(net, path):
    w1 = net.w1.weight.detach().numpy().astype(np.float16)  # [h, 325]
    b1 = net.w1.bias.detach().numpy().astype(np.float16)    # [h]
    w2 = net.w2.weight.detach().numpy().astype(np.float16)  # [136, h]
    b2 = net.w2.bias.detach().numpy().astype(np.float16)    # [136]
    h = w1.shape[0]
    with open(path, "wb") as f:
        f.write(b"QADV")
        f.write(struct.pack("<4I", FEAT, h, SLOTS, 0))
        for a in (w1, b1, w2, b2):
            f.write(a.tobytes())
    return os.path.getsize(path)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--data", required=True, help="qadv_*.bin glob 或逗号列表")
    ap.add_argument("--value", default="data/v7_value.bin")
    ap.add_argument("--out", default="data/v8_qadv.bin")
    ap.add_argument("--h", type=int, default=128)
    ap.add_argument("--epochs", type=int, default=40)
    ap.add_argument("--batch", type=int, default=256)
    ap.add_argument("--lr", type=float, default=1e-3)
    ap.add_argument("--sigma", type=float, default=0.10, help="候选间 softmax 温度（效用单位）")
    ap.add_argument("--ce-w", type=float, default=0.5)
    ap.add_argument("--holdout-frac", type=float, default=0.1)
    ap.add_argument("--seed", type=int, default=42)
    args = ap.parse_args()
    torch.manual_seed(args.seed); np.random.seed(args.seed)

    if any(c in args.data for c in "*?["):
        paths = sorted(glob.glob(args.data))
    else:
        paths = [p.strip() for p in args.data.split(",") if p.strip()]
    # 每片尾部 10% 作留出（与 train_v3 同风格）
    tr_g, ho_g = [], []
    for p in paths:
        b = open(p, "rb").read()
        n_grp = 0; off = 0
        while off + 1301 <= len(b):
            n = b[off + FEAT * 4]
            if n < 2 or off + 1301 + n * 6 > len(b):
                break
            off += 1301 + n * 6
            n_grp += 1
        feat, sl, vl = load_groups([p])
        nh = int(n_grp * args.holdout_frac)
        tr_g.append((feat[:n_grp - nh], sl[:n_grp - nh], vl[:n_grp - nh]))
        ho_g.append((feat[n_grp - nh:], sl[n_grp - nh:], vl[n_grp - nh:]))

    def cat(gs):
        f = np.concatenate([g[0] for g in gs]); s = [x for g in gs for x in g[1]]; v = [x for g in gs for x in g[2]]
        return f, s, v

    f_tr, s_tr, v_tr = cat(tr_g); f_ho, s_ho, v_ho = cat(ho_g)
    model_v = R.load_value(args.value)
    v0_tr = R.forward(model_v, np.ascontiguousarray(f_tr))[0]
    v0_ho = R.forward(model_v, np.ascontiguousarray(f_ho))[0]
    print(f"groups train={len(s_tr)} holdout={len(s_ho)} cands={sum(len(x) for x in s_tr)} V0_std={float(v0_tr.std()):.4f}")
    q_all = np.concatenate([v - v0_tr[i] for i, v in enumerate(v_tr)])
    print(f"target t=q-V(s): mean={q_all.mean():+.4f} std={q_all.std():.4f} p5={np.percentile(q_all,5):+.4f} p95={np.percentile(q_all,95):+.4f}")

    K = max(max(len(x) for x in s_tr), max(len(x) for x in s_ho))
    def pad(f, s, v, v0):
        G = len(s)
        sl = np.full((G, K), -1, dtype=np.int64)
        q = np.zeros((G, K), dtype=np.float32)
        t = np.zeros((G, K), dtype=np.float32)
        for i in range(G):
            n = len(s[i])
            sl[i, :n] = s[i]
            q[i, :n] = v[i]
            t[i, :n] = v[i] - v0[i]
        return torch.from_numpy(np.ascontiguousarray(f)), torch.from_numpy(sl), torch.from_numpy(q), torch.from_numpy(t)

    Xtr, SLtr, Qtr, Ttr = pad(f_tr, s_tr, v_tr, v0_tr)
    Xho, SLho, Qho, Tho = pad(f_ho, s_ho, v_ho, v0_ho)
    net = AdvNet(args.h)
    opt = torch.optim.Adam(net.parameters(), lr=args.lr, weight_decay=1e-4)
    sched = torch.optim.lr_scheduler.CosineAnnealingLR(opt, T_max=args.epochs)
    N = Xtr.shape[0]
    sigma = args.sigma

    def batch_loss(idx):
        x = Xtr[idx]; sl = SLtr[idx]; q = Qtr[idx]; t = Ttr[idx]
        out = net(x)
        valid = sl >= 0
        sl_c = sl.clamp(min=0)
        a = out.gather(1, sl_c) * valid.float()
        mse = (((a - t) ** 2) * valid.float()).sum() / valid.float().sum().clamp(min=1.0)
        # 候选间 softmax 交叉熵（以 a 为 logits/σ，以 q 为教师）
        lg = torch.where(valid, a / sigma, torch.full_like(a, -1e9))
        lq = torch.where(valid, q / sigma, torch.full_like(q, -1e9))
        k = max(2, K)
        tp = torch.softmax(lq, dim=1)
        lp = torch.log_softmax(lg, dim=1)
        ce = -(tp * lp).sum(dim=1).mean()
        return mse + args.ce_w * ce, mse.item(), ce.item()

    for ep in range(1, args.epochs + 1):
        perm = torch.randperm(N)
        tots = [0.0, 0.0, 0.0]; nb = 0
        net.train()
        for i in range(0, N, args.batch):
            idx = perm[i:i + args.batch]
            loss, mse, ce = batch_loss(idx)
            opt.zero_grad(); loss.backward(); opt.step()
            tots[0] += loss.item(); tots[1] += mse; tots[2] += ce; nb += 1
        sched.step()
        if ep % 5 == 0 or ep == 1:
            net.eval()
            with torch.no_grad():
                loss, mse, ce = batch_loss(torch.arange(N))
                hout = net(Xho); valid = SLho >= 0
                ha = hout.gather(1, SLho.clamp(min=0))
                # top1 一致率（候选内 argmax）
                ha_m = torch.where(valid, ha, torch.full_like(ha, -1e9))
                hq_m = torch.where(valid, Qho, torch.full_like(Qho, -1e9))
                agree = float((ha_m.argmax(1) == hq_m.argmax(1)).float().mean())
                p_ag = float((ha_m.argmax(1) == hq_m.argmax(1)).float().mean())
                # 回归：预测 a 与目标 t 的相关系数
                va = ha[valid].numpy(); vt = Tho[valid].numpy()
                corr = float(np.corrcoef(va, vt)[0, 1]) if va.std() > 1e-9 else 0.0
                print(f"epoch {ep}/{args.epochs} loss={tots[0]/nb:.4f} (mse={tots[1]/nb:.4f} ce={tots[2]/nb:.4f}) | ho loss={loss:.4f} mse={mse:.4f} ce={ce:.4f} top1={100*agree:.1f}% corr={corr:.3f}")
    net.eval()
    sz = export_qadv(net, args.out)
    print(f"exported {args.out} bytes={sz}")
    # 保存预测器用于后续生成 AWAC 权重：导出 numpy 权重件同格式由 nn_q.gd / adv_weights.py 读取 QADV


if __name__ == "__main__":
    main()