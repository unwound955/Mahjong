"""山西扣点 v2 模型离线评估（读 KDN2 完整分析权重，按动作组分开报告）

用法：
  .venv\\Scripts\\python.exe eval_v2.py --full ../assets/ai/mahjong_nn_koudian_full.bin \
      --data data/koudian_v2_self.bin --claim-data data/koudian_v2_claim.bin --holdout-frac 0.1
  （--data / --claim-data 支持逗号分隔多个文件；--holdout-frac 只取每个文件末尾该比例，与训练留出一致；
    --all 则评估全量）
指标口径：
  * top1  = 模型在合法槽里的 argmax 落在教师的并列最优集合里（gap == 0）
  * top3  = 模型 logits 前 3（非法槽已屏蔽）里至少有一个是教师并列最优
  * regret= 教师最优分(0) − 模型所选的教师评分差，单位=硬档评分点（1 logit = gap_scale 4 分）
  * 报听二态方向一致率 = 有报听可选项的局面里「教师全局最优槽是否属于 riichi 组」与「模型全局 argmax 是否属于 riichi 组」一致的比例
  * 鸣牌：整体 top1、混淆矩阵（行=教师最优动作按 skip/pon/daiminkan 顺序，并列取第一个；列=模型预测）、
    pon / daiminkan 正类召回 = 教师最优集合包含该动作的样本中模型也选了该动作的比例
"""
import argparse
import numpy as np
import torch

import train_v2 as T


def build_models_from_kdn2(path):
    hdr, tens = T.read_kdn2_numpy(path)
    self_model = T.SelfNet(hdr["h1"], hdr["h2"])
    with torch.no_grad():
        self_model.fc1.weight.copy_(torch.from_numpy(tens["W1"]))
        self_model.fc1.bias.copy_(torch.from_numpy(tens["b1"]))
        self_model.fc2.weight.copy_(torch.from_numpy(tens["W2"]))
        self_model.fc2.bias.copy_(torch.from_numpy(tens["b2"]))
        self_model.self_head.weight.copy_(torch.from_numpy(tens["W_self"]))
        self_model.self_head.bias.copy_(torch.from_numpy(tens["b_self"]))
        self_model.value.weight.copy_(torch.from_numpy(tens["value_w"]).reshape(1, -1))
        self_model.value.bias.copy_(torch.from_numpy(tens["value_b"]).reshape(1))
    claim_model = T.ClaimNet(hdr["hc"])
    with torch.no_grad():
        claim_model.fc1.weight.copy_(torch.from_numpy(tens["Wc1"]))
        claim_model.fc1.bias.copy_(torch.from_numpy(tens["bc1"]))
        claim_model.fc2.weight.copy_(torch.from_numpy(tens["Wc2"]))
        claim_model.fc2.bias.copy_(torch.from_numpy(tens["bc2"]))
    return hdr, self_model, claim_model


def load_eval_part(paths, dtype, holdout_frac, all_data):
    parts = []
    for p in paths:
        r = np.fromfile(p, dtype=dtype)
        if all_data or holdout_frac <= 0:
            parts.append(r)
        else:
            _, ho = T.split_holdout(r, holdout_frac)
            parts.append(ho)
    return np.concatenate(parts) if len(parts) > 1 else parts[0]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--full", default="../assets/ai/mahjong_nn_koudian_full.bin")
    ap.add_argument("--data", default="", help="自回合 v2 文件（逗号分隔）；留空则跳过自回合评估")
    ap.add_argument("--claim-data", default="", help="鸣牌 v2 文件（逗号分隔）；留空则跳过鸣牌评估")
    ap.add_argument("--holdout-frac", type=float, default=0.1)
    ap.add_argument("--all", action="store_true", help="评估全量（不切留出尾段）")
    ap.add_argument("--limit", type=int, default=0)
    args = ap.parse_args()

    hdr, self_model, claim_model = build_models_from_kdn2(args.full)
    print("KDN2 header:", hdr)
    cpu = torch.device("cpu")

    if args.data.strip():
        raw = load_eval_part([p for p in args.data.split(",") if p.strip()], T.SELF_DTYPE, args.holdout_frac, args.all)
        if args.limit and raw.shape[0] > args.limit:
            raw = raw[: args.limit]
        x, mask, y, v, gap = T.to_tensors(raw)
        # 数据完整性自检
        act = y
        n = x.shape[0]
        act_legal = 0
        gap_chosen_best = 0
        riichi_pairs_ok = 0
        riichi_pairs = 0
        for gname, a, b in T.SELF_GROUPS:
            m = mask[:, a:b]
            pass
        for i in range(n):
            m = mask[i].numpy()
            g = gap[i].numpy()
            legal = m > 0
            best = g[legal].max()
            ai = int(act[i])
            if legal[ai] and g[ai] >= best - 1e-6:
                gap_chosen_best += 1
            for t in range(34):
                if m[34 + t] > 0 and m[t] > 0:
                    riichi_pairs += 1
                    riichi_pairs_ok += int(g[34 + t] > g[t])
        print(f"[data check] self n={n} | 硬档动作槽 gap==0 比例 = {100.0 * gap_chosen_best / n:.1f}% (action 与导师最优一致的占比，其余为并列/极端平手)")
        print(f"[data check] riichi:t 槽分 > discard:t 槽分 的比例 = {100.0 * riichi_pairs_ok / max(1, riichi_pairs):.2f}% ({riichi_pairs_ok}/{riichi_pairs})")
        res = T.eval_self_metrics(self_model, x, mask, gap, cpu)
        print(f"\n=== 自回合 136 槽（holdout n={n}）===")
        print(f"{'group':10s} {'n':>7s} {'top1':>7s} {'top3':>7s} {'regret':>7s} {'gt3':>7s}")
        for gname, a, b in T.SELF_GROUPS:
            g = res[gname]
            if g["n"] == 0:
                print(f"{gname:10s} {0:7d}")
                continue
            print(f"{gname:10s} {g['n']:7d} {100.0 * g['hit'] / g['n']:6.1f}% {100.0 * g['top3'] / g['n']:6.1f}% {g['regret'] / g['n']:7.2f} {100.0 * g['gt3'] / g['n']:6.1f}%")
        d34 = res["discard34"]
        print(f"{'discard34':10s} {d34['n']:7d} {100.0 * d34['hit'] / max(1, d34['n']):6.1f}% {100.0 * d34['top3'] / max(1, d34['n']):6.1f}% {d34['regret'] / max(1, d34['n']):7.2f} {100.0 * d34['gt3'] / max(1, d34['n']):6.1f}%")
        rd = res["riichi_dir"]
        print(f"riichi 二态方向一致率 = {100.0 * rd['agree'] / max(1, rd['n']):.1f}% (n={rd['n']} 可报听局面, 教师最优=报听 {rd['teacher_riichi']}, 模型最优=报听 {rd['model_riichi']})")

    if args.claim_data.strip():
        raw = load_eval_part([p for p in args.claim_data.split(",") if p.strip()], T.CLAIM_DTYPE, args.holdout_frac, args.all)
        if args.limit and raw.shape[0] > args.limit:
            raw = raw[: args.limit]
        x, mask, y, v, gap = T.to_tensors(raw)
        mc = T.eval_claim_metrics(claim_model, x, mask, gap, cpu)
        print(f"\n=== 鸣牌 3 槽（holdout n={mc['n']}）===")
        print(f"整体 top1 = {100.0 * mc['top1']:.1f}% | 平均评分损失 regret = {mc['regret']:.2f} 点")
        print(f"预测分布 [skip,pon,daiminkan] = {mc['pred_counts']} ({[round(100.0 * c / max(1, mc['n']), 1) for c in mc['pred_counts']]})")
        print("混淆矩阵（行=教师最优[skip, pon, daiminkan]（并列取第一个），列=模型预测[skip, pon, daiminkan]）：")
        for ri, row in enumerate(mc["conf"]):
            print(f"  true={['skip', 'pon', 'daiminkan'][ri]:10s} -> pred {row}")
        for k, name in enumerate(["skip", "pon", "daiminkan"]):
            oc = mc["opt_counts"][k]
            op = mc["opt_pred"][k]
            print(f"正类召回 {name:10s}: {100.0 * op / max(1, oc):6.1f}%  (教师并列最优集合包含 {name} 的样本 {oc} 条，模型选中 {op} 条)")


if __name__ == "__main__":
    main()