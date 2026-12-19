"""交叉评估：v4/v5 KDN3 在 v4/v5 留出集上的 top1/regret/gt3 与两模型互相一致率（诊断用）。"""
import numpy as np
import torch
import train_v3 as T
from train_v2 import eval_self_metrics

torch.set_num_threads(8)


def build(path):
    hdr, tens = T.read_kdn3_numpy(path)
    m = T.SelfNet(hdr["h1"], hdr["h2"])
    sd = {
        "fc1.weight": tens["W1"], "fc1.bias": tens["b1"],
        "fc2.weight": tens["W2"], "fc2.bias": tens["b2"],
        "self_head.weight": tens["W_self"], "self_head.bias": tens["b_self"],
        "value.weight": tens["value_w"].reshape(1, -1), "value.bias": tens["value_b"].reshape(1),
    }
    m.load_state_dict({k: torch.from_numpy(np.ascontiguousarray(v)) for k, v in sd.items()})
    m.eval()
    return hdr, m


def pred(m, x, mask, bias):
    with torch.no_grad():
        lg = m(x)[0].clone()
    lg[:, 34:68] += bias
    lg = torch.where(mask > 0, lg, torch.full_like(lg, -1e9))
    return lg.argmax(1)


models = {"v4": build("data/v4_deployed_backup.bin"), "v5": build("data/v5_run1.bin")}
sets = {"v4": "data/koudian_v4_self_7.bin", "v5": "data/koudian_v5_self_7.bin"}
cache = {}
for tag, path in sets.items():
    raw = np.fromfile(path, dtype=T.SELF_DTYPE)
    _, ho = T.split_holdout(raw, 0.1)
    x = torch.from_numpy(np.ascontiguousarray(ho["feat"]).astype(np.float32))
    mask = torch.from_numpy(np.ascontiguousarray(ho["mask"]))
    gap = torch.from_numpy(np.ascontiguousarray(ho["gap"]).astype(np.float32))
    cache[tag] = (x, mask, gap)
    for mt, (hdr, m) in models.items():
        res = eval_self_metrics(m, x, mask, gap, torch.device("cpu"))
        d = res["discard"]
        print(f"model={mt} data={tag} n={d['n']} top1={100.0 * d['hit'] / d['n']:.1f}% top3={100.0 * d['top3'] / d['n']:.1f}% regret={d['regret'] / d['n']:.2f} gt3={100.0 * d['gt3'] / d['n']:.1f}% | bias={hdr['dama_bias']:+.2f}")
    p4 = pred(models["v4"][1], x, mask, models["v4"][0]["dama_bias"])
    p5 = pred(models["v5"][1], x, mask, models["v5"][0]["dama_bias"])
    print(f"  agree(v4-model, v5-model) argmax on {tag} holdout = {100.0 * float((p4 == p5).float().mean()):.1f}%")
    # 用 v4 模型（null 教师口径）当「无风格先验」参照：在 v5 标签上的一致率 = 教师混合的模态上限近似
    gt = ho["action"].astype(np.int64)
    print(f"  v4-model top1 vs raw teacher label on {tag} = {100.0 * float((p4.numpy() == gt).mean()):.1f}%; v5-model = {100.0 * float((p5.numpy() == gt).mean()):.1f}%")