"""鸣牌 head 单独训练 / 调参 / 打包脚本（v2）

两种用法：
  1) 单独训练并评估（调参用）：
     .venv\\Scripts\\python.exe train_claim.py --claim-data data/koudian_v2_claim_all.bin --hc 128 --epochs 150 --lr 0.0016 --batch 128 --suit-aug
  2) 训练后直接打包进完整分析权重（自回合主干来自某个 KDN2）：
     ... --pack-self-full data/v2_run4_full.bin --out-full ../assets/ai/mahjong_nn_koudian_full.bin --out-v1 ../assets/ai/mahjong_nn_koudian.bin
     （--out-v1 会从同一主干按 KDNN v1 格式重写 self head 前 34 行，可选）
"""
import argparse, os, struct, time
from pathlib import Path
import numpy as np
import torch

import train_v2 as T


def export_claim_npz(model, path):
    Path(path).parent.mkdir(parents=True, exist_ok=True)
    np.savez(path,
             Wc1=model.fc1.weight.detach().cpu().numpy().astype(np.float32), bc1=model.fc1.bias.detach().cpu().numpy().astype(np.float32),
             Wc2=model.fc2.weight.detach().cpu().numpy().astype(np.float32), bc2=model.fc2.bias.detach().cpu().numpy().astype(np.float32))


def pack_with_self(self_full_path, claim_model, out_full, out_v1=""):
    """读入自回合 KDN2（train_v2.py 导出），替换其中鸣牌张量为刚训练好的 ClaimNet，写出新 KDN2；可选重写 KDNN v1。"""
    hdr, tens = T.read_kdn2_numpy(self_full_path)
    hc = int(claim_model.fc1.out_features)
    Wc1 = claim_model.fc1.weight.detach().cpu().numpy(); bc1 = claim_model.fc1.bias.detach().cpu().numpy()
    Wc2 = claim_model.fc2.weight.detach().cpu().numpy(); bc2 = claim_model.fc2.bias.detach().cpu().numpy()
    order = [("W1", tens["W1"]), ("b1", tens["b1"]), ("W2", tens["W2"]), ("b2", tens["b2"]),
             ("W_self", tens["W_self"]), ("b_self", tens["b_self"]), ("value_w", tens["value_w"]), ("value_b", tens["value_b"]),
             ("Wc1", Wc1), ("bc1", bc1), ("Wc2", Wc2), ("bc2", bc2)]
    Path(out_full).parent.mkdir(parents=True, exist_ok=True)
    with open(out_full, "wb") as f:
        f.write(b"KDN2")
        f.write(struct.pack("<9I", 2, T.FEAT_DIM, hdr["h1"], hdr["h2"], T.SELF_OUT, T.CLAIM_IN, hc, T.CLAIM_OUT, 0))
        for name, t in order:
            arr = np.ascontiguousarray(t, dtype="<f2")
            print(f"  KDN2 {name:8s} shape={tuple(arr.shape)} bytes={arr.size * 2}")
            f.write(arr.tobytes())
    print(f"packed {out_full} ({os.path.getsize(out_full)} bytes) h1={hdr['h1']} h2={hdr['h2']} hc={hc}")
    # 自检回读
    h2, tt = T.read_kdn2_numpy(out_full)
    print("readback ok:", h2)
    if out_v1:
        ws = tens["W_self"][:34, :]; bs = tens["b_self"][:34]
        v1 = [tens["W1"], tens["b1"], tens["W2"], tens["b2"], ws, bs, tens["value_w"], tens["value_b"]]
        Path(out_v1).parent.mkdir(parents=True, exist_ok=True)
        with open(out_v1, "wb") as f:
            f.write(b"KDNN")
            f.write(struct.pack("<5I", 1, T.FEAT_DIM, hdr["h1"], hdr["h2"], 34))
            for t in v1:
                f.write(np.ascontiguousarray(t, dtype="<f2").tobytes())
        print(f"wrote {out_v1} ({os.path.getsize(out_v1)} bytes) [KDNN v1]")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--claim-data", required=True, help="鸣牌 v2 文件，逗号分隔多个")
    ap.add_argument("--epochs", type=int, default=150)
    ap.add_argument("--hc", type=int, default=128)
    ap.add_argument("--lr", type=float, default=0.0016)
    ap.add_argument("--batch", type=int, default=128)
    ap.add_argument("--holdout-frac", type=float, default=0.1)
    ap.add_argument("--suit-aug", action="store_true")
    ap.add_argument("--scheduler", choices=["none", "cosine"], default="cosine")
    ap.add_argument("--eval-every", type=int, default=25)
    ap.add_argument("--seed", type=int, default=42)
    ap.add_argument("--threads", type=int, default=0)
    ap.add_argument("--skip-boost", type=float, default=1.0, help="对教师最优=skip 的训练样本加权倍数（默认 1.0 不加权）")
    ap.add_argument("--out-npz", default="")
    ap.add_argument("--pack-self-full", default="")
    ap.add_argument("--out-full", default="../assets/ai/mahjong_nn_koudian_full.bin")
    ap.add_argument("--out-v1", default="")
    args = ap.parse_args()
    if args.threads > 0:
        torch.set_num_threads(args.threads)
    torch.manual_seed(args.seed); np.random.seed(args.seed)

    parts_tr, parts_ho = [], []
    for p in [q for q in args.claim_data.split(",") if q.strip()]:
        r = np.fromfile(p, dtype=T.CLAIM_DTYPE)
        a, b = T.split_holdout(r, args.holdout_frac)
        parts_tr.append(a); parts_ho.append(b)
    tr = np.concatenate(parts_tr) if len(parts_tr) > 1 else parts_tr[0]
    ho = np.concatenate(parts_ho) if len(parts_ho) > 1 else parts_ho[0]
    print(f"claim samples: train={tr.shape[0]} holdout={ho.shape[0]} hc={args.hc} lr={args.lr} batch={args.batch} aug={args.suit_aug}")
    x_tr, m_tr, y_tr, v_tr, g_tr = T.to_tensors(tr)
    x_ho, m_ho, y_ho, v_ho, g_ho = T.to_tensors(ho)

    def sample_weights(g, m):
        """按教师最优动作给样本加权（默认全 1）：--skip-boost>1 时对「教师最优=skip」的样本加权"""
        w = torch.ones(g.shape[0], dtype=torch.float32)
        if args.skip_boost > 1.0:
            leg = m > 0
            gmask = torch.where(leg, g, torch.full_like(g, -1e9))
            tbest = gmask.max(1).values
            skip_best = (g[:, 0] >= tbest - 1e-6) & leg[:, 0]
            w = w + (args.skip_boost - 1.0) * skip_best.float()
        return w

    w_tr = sample_weights(g_tr, m_tr)
    model = T.ClaimNet(args.hc)
    opt = torch.optim.Adam(model.parameters(), lr=args.lr)
    sched = torch.optim.lr_scheduler.CosineAnnealingLR(opt, T_max=args.epochs, eta_min=args.lr * 0.02) if args.scheduler == "cosine" else None
    cperm_x = [torch.tensor(p[0], dtype=torch.long) for p in T.PERMS["claim"]]
    cperm_o = [torch.tensor(p[1], dtype=torch.long) for p in T.PERMS["claim"]]
    t0 = time.time()
    for ep in range(1, args.epochs + 1):
        model.train()
        order = torch.randperm(x_tr.shape[0])
        tot = 0.0; steps = 0
        for i in range(0, len(order), args.batch):
            b = order[i:i + args.batch]
            xb, mb8, gb, wb = x_tr[b], m_tr[b], g_tr[b], w_tr[b]
            opt.zero_grad()
            if args.suit_aug:
                loss_acc = None
                for px, po in zip(cperm_x, cperm_o):
                    logits = model(xb[:, px])
                    mb = mb8[:, po].float()
                    target = torch.clamp(gb[:, po], min=-T.GAP_CLIP) / T.GAP_SCALE
                    q = T.manual_smooth_l1(logits - target)
                    sw = (mb * wb.unsqueeze(1))
                    l = (q * sw).sum() / sw.sum().clamp_min(1.0)
                    loss_acc = l if loss_acc is None else loss_acc + l
                loss = loss_acc / float(len(cperm_x))
            else:
                logits = model(xb)
                mb = mb8.float()
                target = torch.clamp(gb, min=-T.GAP_CLIP) / T.GAP_SCALE
                q = T.manual_smooth_l1(logits - target)
                sw = (mb * wb.unsqueeze(1))
                loss = (q * sw).sum() / sw.sum().clamp_min(1.0)
            loss.backward(); opt.step()
            tot += float(loss.detach()); steps += 1
        if sched is not None:
            sched.step()
        if args.eval_every and (ep % args.eval_every == 0 or ep == args.epochs):
            mc = T.eval_claim_metrics(model, x_ho, m_ho, g_ho, torch.device("cpu"))
            print(f"claim epoch {ep}/{args.epochs} loss={tot / steps:.4f} elapsed={time.time() - t0:.1f}s | holdout n={mc['n']} top1={100.0 * mc['top1']:.1f}% regret={mc['regret']:.2f} pred={mc['pred_counts']} conf={mc['conf']} opt={mc['opt_counts']} opt_pred={mc['opt_pred']}", flush=True)
    mc = T.eval_claim_metrics(model, x_ho, m_ho, g_ho, torch.device("cpu"))
    print("FINAL holdout claim:", mc)
    if args.out_npz:
        export_claim_npz(model, args.out_npz)
        print("saved claim npz:", args.out_npz)
    if args.pack_self_full:
        pack_with_self(args.pack_self_full, model, args.out_full, args.out_v1)


if __name__ == "__main__":
    main()