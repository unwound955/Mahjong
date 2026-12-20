"""TENP 模型统一留出评估：在固定留出集上比较任意 TENP / 旧 v4 权重。

用法：
  python eval_tenp.py --model ../assets/ai/mahjong_tenpai.bin [--model other.bin] --data data/koudian_v6_tenpai_11.bin --holdout-frac 0.1
留出 = 指定文件（按 --data 顺序拼接）的最后 --holdout-frac 部分；与 train_tenpai.py 的切法一致。
"""
import argparse, glob, sys
import numpy as np
from train_tenpai import TENPAI_DTYPE, read_tenp_numpy, tenp_forward_numpy, FEAT_DIM, OUT_DIM


def sigmoid(x):
    return 1.0 / (1.0 + np.exp(-x))


def eval_model(t, raw):
    x = raw["feat"].astype(np.float32)
    logits = tenp_forward_numpy(t, x)
    ph = sigmoid(logits)
    th = raw["tenpai"].astype(np.float32)
    wh = raw["waits"].astype(np.float32)
    tp_pred = (ph[:, 34] >= 0.5).astype(np.float32)
    tp_acc = float((tp_pred == th).mean())
    tp_prec = float(((tp_pred == 1) & (th == 1)).sum()) / max(1.0, float((tp_pred == 1).sum()))
    tp_rec = float(((tp_pred == 1) & (th == 1)).sum()) / max(1.0, float((th == 1).sum()))
    ten = th > 0.5
    pw = ph[ten][:, :34]
    w = wh[ten][:, :34]
    top1 = float(w[np.arange(w.shape[0]), pw.argmax(1)].mean())
    top3_idx = np.argsort(-pw, axis=1)[:, :3]
    top3 = float(w[np.arange(w.shape[0])[:, None], top3_idx].max(axis=1).mean())
    pos_p = float((pw * w).sum() / max(1.0, w.sum()))
    neg_p = float((pw * (1 - w)).sum() / max(1.0, (1 - w).sum()))
    # 只统计“已听牌”样本的 tenpai 头召回（与旧口径一致：P/R 在全体上）
    return dict(n=int(raw.shape[0]), n_tenpai=int(ten.sum()), top1=100 * top1, top3=100 * top3,
                pos_p=pos_p, neg_p=neg_p, tp_acc=100 * tp_acc, tp_prec=100 * tp_prec, tp_rec=100 * tp_rec)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--model", action="append", default=[])
    ap.add_argument("--data", required=True)
    ap.add_argument("--holdout-frac", type=float, default=0.1)
    args = ap.parse_args()
    paths = []
    for tok in args.data.split(","):
        tok = tok.strip()
        if tok:
            paths.extend(sorted(glob.glob(tok)) or [tok])
    parts = [np.fromfile(p, dtype=TENPAI_DTYPE) for p in paths]
    raw = np.concatenate(parts)
    n = raw.shape[0]
    hcut = int(n * args.holdout_frac)
    ho = raw[n - hcut:]
    print(f"holdout files={len(paths)} n={ho.shape[0]} tenpai_pos={int(ho['tenpai'].sum())}")
    for mp in args.model:
        t = read_tenp_numpy(mp)
        r = eval_model(t, ho)
        print(f"{mp} [h={t['h']}]  tenpai acc={r['tp_acc']:.1f}% P={r['tp_prec']:.1f}% R={r['tp_rec']:.1f}% | "
              f"waits top1={r['top1']:.1f}% top3={r['top3']:.1f}% pos_p={r['pos_p']:.3f} neg_p={r['neg_p']:.3f}")


if __name__ == "__main__":
    main()