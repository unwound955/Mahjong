"""v5 自博弈实验统一离线评估：任意 KDN3 权重在同一留出集上的 discard/claim/dama 指标（含头部 δ 偏置生效口径）。
用法：
  .venv\\Scripts\\python.exe eval_v5sp.py --model data/v5sp_A.bin --data data/koudian_v5sp_self_0.bin,... \
      --claim-data data/koudian_v5sp_claim_0.bin,... --tag v5sp_A
"""
import argparse
import numpy as np
import train_v3 as T


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--model", required=True)
    ap.add_argument("--data", required=True)
    ap.add_argument("--claim-data", default="")
    ap.add_argument("--holdout-frac", type=float, default=0.1)
    ap.add_argument("--tag", default="")
    args = ap.parse_args()

    paths = [p for p in args.data.split(",") if p.strip()]
    ho_parts = []
    for p in paths:
        r = np.fromfile(p, dtype=T.SELF_DTYPE)
        _, ho = T.split_holdout(r, args.holdout_frac)
        ho_parts.append(ho)
    ho = np.concatenate(ho_parts) if len(ho_parts) > 1 else ho_parts[0]
    x = np.ascontiguousarray(ho["feat"]).astype(np.float32)
    mask = ho["mask"].astype(np.float32)
    gap = ho["gap"].astype(np.float32)
    hdr, tens = T.read_kdn3_numpy(args.model)
    N = x.shape[0]
    lg = np.zeros((N, T.SELF_OUT), dtype=np.float32)
    for i in range(0, N, 8192):
        l, _, _ = T.kdn3_forward_numpy(tens, x[i:i + 8192], np.zeros((2, T.CLAIM_IN), dtype=np.float32))
        lg[i:i + 8192] = l
    d = float(hdr["dama_bias"])
    leg = mask > 0.5
    res = {"tag": args.tag or args.model, "holdout_n": int(N), "dama_bias": d, "groups": {}}
    rg = np.arange(N)
    for gname, a, b in T.SELF_GROUPS:
        mg = leg[:, a:b]
        has = mg.any(1)
        if not bool(has.any()):
            res["groups"][gname] = {"n": 0}
            continue
        g = gap[:, a:b]
        l = lg[:, a:b]
        pred = np.where(mg, l, -1e9).argmax(1)
        chosen = g[rg, pred]
        best = np.where(mg, g, -1e9).max(1)
        hit = chosen >= best - 1e-6
        k = min(3, b - a)
        topk = np.argsort(-np.where(mg, l, -1e9), axis=1)[:, :k]
        t3 = (np.take_along_axis(g, topk, axis=1) >= best[:, None] - 1e-6).any(1)
        reg = best - chosen
        res["groups"][gname] = {
            "n": int(has.sum()),
            "top1": float(hit[has].mean()),
            "top3": float(t3[has].mean()),
            "regret": float(reg[has].mean()),
            "gt3": float((reg[has] > 3.0).mean()),
        }
    # 报听二态（应用头部 δ 偏置）
    hasr = leg[:, 34:68].any(1)
    if bool(hasr.any()):
        lg_d = lg.copy()
        lg_d[:, 34:68] += d
        pred_all = np.where(leg, lg_d, -1e9).argmax(1)
        tbest_all = np.where(leg, gap, -1e9).max(1)
        is_r = ((leg[:, 34:68]) & (gap[:, 34:68] >= tbest_all[:, None] - 1e-6)).any(1)
        m_r = (pred_all >= 34) & (pred_all < 68)
        hr = hasr
        agree = float((m_r[hr] == is_r[hr]).mean())
        rec_r = float((m_r & is_r)[hr].sum()) / max(1, int(is_r[hr].sum()))
        rec_d = float(((~m_r) & (~is_r))[hr].sum()) / max(1, int((~is_r)[hr].sum()))
        res["riichi_dir"] = {"n": int(hr.sum()), "agree": agree, "teacher_riichi": int(is_r[hr].sum()),
                             "model_riichi": int(m_r[hr].sum()), "rec_riichi": rec_r, "rec_dama": rec_d}
    if args.claim_data.strip():
        cp = [p for p in args.claim_data.split(",") if p.strip()]
        cho_parts = []
        for p in cp:
            r = np.fromfile(p, dtype=T.CLAIM_DTYPE)
            _, hoc = T.split_holdout(r, args.holdout_frac)
            cho_parts.append(hoc)
        cho = np.concatenate(cho_parts) if len(cho_parts) > 1 else cho_parts[0]
        cx = np.ascontiguousarray(cho["feat"]).astype(np.float32)
        cn = cx.shape[0]
        clog = np.zeros((cn, T.CLAIM_OUT), dtype=np.float32)
        for i in range(0, cn, 8192):
            _, _, c = T.kdn3_forward_numpy(tens, np.zeros((2, T.FEAT_DIM), dtype=np.float32), cx[i:i + 8192])
            clog[i:i + 8192] = c
        cmask = cho["mask"].astype(np.float32) > 0.5
        cgap = cho["gap"].astype(np.float32)
        pred = np.where(cmask, clog, -1e9).argmax(1)
        tbest = np.where(cmask, cgap, -1e9).max(1)
        chosen = cgap[np.arange(cn), pred]
        hasc = cmask.any(1)
        top1 = (chosen >= tbest - 1e-6) & hasc
        opt_counts = np.zeros(3, dtype=np.int64)
        opt_pred = np.zeros(3, dtype=np.int64)
        pred_counts = np.zeros(3, dtype=np.int64)
        for k in range(3):
            optk = cmask[:, k] & (cgap[:, k] >= tbest - 1e-6)
            opt_counts[k] = int(optk.sum())
            opt_pred[k] = int((optk & (pred == k)).sum())
            pred_counts[k] = int((hasc & (pred == k)).sum())
        res["claim"] = {
            "n": int(hasc.sum()),
            "top1": float(top1[hasc].mean()),
            "regret": float((tbest - chosen)[hasc].mean()),
            "recall_skip": float(opt_pred[0]) / max(1, int(opt_counts[0])),
            "recall_pon": float(opt_pred[1]) / max(1, int(opt_counts[1])),
            "recall_daiminkan": float(opt_pred[2]) / max(1, int(opt_counts[2])),
            "opt_counts": opt_counts.tolist(),
            "pred_counts": pred_counts.tolist(),
        }

    r = res
    g = r["groups"]
    dg = g["discard"]
    line = f"[{r['tag']}] holdout_n={r['holdout_n']} dama_bias={r['dama_bias']:+.2f} | discard n={dg['n']} top1={100.0*dg['top1']:.1f}% top3={100.0*dg['top3']:.1f}% regret={dg['regret']:.2f} gt3={100.0*dg['gt3']:.1f}%"
    if "riichi_dir" in r:
        rd = r["riichi_dir"]
        line += f" | riichi n={rd['n']} agree={100.0*rd['agree']:.1f}% rec_riichi={100.0*rd['rec_riichi']:.1f}% rec_dama={100.0*rd['rec_dama']:.1f}% (teacher_riichi={rd['teacher_riichi']} model_riichi={rd['model_riichi']})"
    print(line)
    for gn in ("riichi", "ankan", "shouminkan"):
        gg = g[gn]
        if gg.get("n", 0) > 0:
            print(f"  {gn}: n={gg['n']} top1={100.0*gg['top1']:.1f}% top3={100.0*gg['top3']:.1f}% regret={gg['regret']:.2f} gt3={100.0*gg['gt3']:.1f}%")
    if "claim" in r:
        cc = r["claim"]
        print(f"  claim: n={cc['n']} top1={100.0*cc['top1']:.1f}% regret={cc['regret']:.2f} recall(skip/pon/daiminkan)={100.0*cc['recall_skip']:.1f}%/{100.0*cc['recall_pon']:.1f}%/{100.0*cc['recall_daiminkan']:.1f}% opt_counts={cc['opt_counts']} pred_counts={cc['pred_counts']}")


if __name__ == "__main__":
    main()