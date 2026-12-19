"""② 不报听校准（独立脚本）：读取已训练 KDN3，在留出集「可报听」样本上扫报听组 logit 偏置 δ，
按平衡准确率（0.5*(riichi 召回 + 不报听 召回)，避免 88% 全是报听样本时退化为恒报听）选最优 δ，
可选 --write 直接把 δ 的 f32 位模式写回 KDN3 头保留字段（字节偏移 36）。

用法：
  .venv\\Scripts\\python.exe calibrate_dama.py --model data/v4_run1.bin --data data/koudian_v4_self_0.bin,... --write
"""
import argparse, struct, sys
import numpy as np
import torch
import train_v3 as T


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--model", required=True)
    ap.add_argument("--data", required=True)
    ap.add_argument("--holdout-frac", type=float, default=0.1)
    ap.add_argument("--criterion", default="equal", choices=["equal", "bal"], help="equal=两类召回均衡（默认）；bal=平衡准确率最高")
    ap.add_argument("--force-delta", type=float, default=None)
    ap.add_argument("--write", action="store_true")
    ap.add_argument("--out", default="", help="写出到新文件（默认原地改写 --model）")
    args = ap.parse_args()

    paths = [p for p in args.data.split(",") if p.strip()]
    ho_parts = []
    for p in paths:
        r = np.fromfile(p, dtype=T.SELF_DTYPE)
        _, ho = T.split_holdout(r, args.holdout_frac)
        ho_parts.append(ho)
    ho = np.concatenate(ho_parts) if len(ho_parts) > 1 else ho_parts[0]
    x_ho, mask_ho, y_ho, v_ho, gap_ho = T.to_tensors(ho)
    hdr, tens = T.read_kdn3_numpy(args.model)
    xs = np.ascontiguousarray(ho["feat"]).astype(np.float32)
    logits, _, _ = T.kdn3_forward_numpy(tens, xs, np.zeros((2, T.CLAIM_IN), dtype=np.float32))
    logits = torch.from_numpy(logits.astype(np.float32))

    legal = mask_ho > 0
    has_r = legal[:, 34:68].any(1)
    n = int(has_r.sum())
    tslot = torch.where(legal, gap_ho, torch.full_like(gap_ho, -1e9)).argmax(1)
    t_ri = (tslot >= 34) & (tslot < 68)
    lg = logits[has_r]
    lg_legal = legal[has_r]
    t_ri = t_ri[has_r]
    n_ri = int(t_ri.sum())
    n_dama = n - n_ri
    print(f"model={args.model} holdout tenpai-option rows: n={n} teacher_riichi={n_ri} ({100.0 * n_ri / n:.1f}%) teacher_dama={n_dama}")
    print("  delta   agree%  rec_riichi%  rec_dama%  bal_acc%  macroF1")
    rows = []
    for d in np.round(np.arange(-2.0, 2.001, 0.1), 2):
        l2 = lg.clone()
        l2[:, 34:68] += float(d)
        ms = torch.where(lg_legal, l2, torch.full_like(l2, -1e9)).argmax(1)
        mr = (ms >= 34) & (ms < 68)
        agree = float((mr == t_ri).float().mean())
        rec_r = float((mr & t_ri).sum()) / max(1, n_ri)
        rec_d = float(((~mr) & (~t_ri)).sum()) / max(1, n_dama)
        bal = 0.5 * (rec_r + rec_d)
        f1_r = 2 * rec_r * (float((mr & t_ri).sum()) / max(1, int(mr.sum()))) / max(1e-9, rec_r + float((mr & t_ri).sum()) / max(1, int(mr.sum())))
        f1_d = 2 * rec_d * (float(((~mr) & (~t_ri)).sum()) / max(1, int((~mr).sum()))) / max(1e-9, rec_d + float(((~mr) & (~t_ri)).sum()) / max(1, int((~mr).sum())))
        macro = 0.5 * (f1_r + f1_d)
        rows.append((float(d), agree, rec_r, rec_d, bal, macro))
        print(f"  {float(d):+5.1f}  {100.0 * agree:6.1f}  {100.0 * rec_r:10.1f}  {100.0 * rec_d:8.1f}  {100.0 * bal:8.1f}  {100.0 * macro:6.1f}")
    base = [r for r in rows if abs(r[0]) < 1e-9][0]
    # 默认口径 = 两类召回均衡（min |rec_riichi - rec_dama|），并列取平衡准确率高者；--criterion bal 则直接取平衡准确率最高
    if args.criterion == "bal":
        best = max(rows, key=lambda r: (r[4], -abs(r[0])))
    else:
        best = min(rows, key=lambda r: (round(abs(r[2] - r[3]), 4), -round(r[4], 4), abs(r[0])))
    if args.force_delta is not None:
        best = [r for r in rows if abs(r[0] - args.force_delta) < 1e-6][0]
    print(f"delta=0.0: agree={100.0 * base[1]:.1f}% rec_riichi={100.0 * base[2]:.1f}% rec_dama={100.0 * base[3]:.1f}% bal_acc={100.0 * base[4]:.1f}%")
    print(f"BEST ({args.criterion}): delta={best[0]:+.1f} agree={100.0 * best[1]:.1f}% rec_riichi={100.0 * best[2]:.1f}% rec_dama={100.0 * best[3]:.1f}% bal_acc={100.0 * best[4]:.1f}% macroF1={100.0 * best[5]:.1f}%")
    print(f"current stored dama_bias={hdr['dama_bias']:+.3f}")
    if args.write:
        out = args.out or args.model
        buf = bytearray(open(args.model, "rb").read())
        bits = struct.unpack("<I", struct.pack("<f", float(best[0])))[0]
        buf[36:40] = struct.pack("<I", bits)
        open(out, "wb").write(bytes(buf))
        h2, _ = T.read_kdn3_numpy(out)
        print(f"wrote dama_bias={h2['dama_bias']:+.3f} -> {out} (size={len(buf)})")


if __name__ == "__main__":
    main()