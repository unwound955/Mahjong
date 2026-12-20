"""山西扣点神经网络训练 v3（KDN3：325 维态势感知特征 + 136 自回合槽 + 363 维鸣牌 + 3 槽，CPU / DirectML 通用）

相对 v2 的变化：
  * 输入特征 153→325（对手牌河/报听/副露块 + 自己可报听 mask + 向听 + 顺位/分差/杠数），鸣牌 191→363（+ 被鸣牌牌型/座位）
  * 目标仍为 target = clamp(gap, -12, 0) / 4.0；不报听局面有了真实评分（discard:t 不再恒为 −1000 代理），
    因此去掉 v2 的 --riichi-sample-boost 假设
  * listwise 辅助损失改为 136 槽全局（合法槽上的教师软分布 softmax(clamp(gap,-12,0)/temp)）
  * 花色对称增广块：手牌/可见/自己副露/过水 + 三家牌河 + 可报听 mask（+ 鸣牌特征里的被鸣牌牌型 one-hot）×6 置换，与 136 槽同步
  * 产出 KDN3：magic "KDN3" + <9I(3, 325, h1, h2, 136, 363, hc, 3, 0) + 12 个 f16 张量

用法（CPU）：
  .venv\\Scripts\\python.exe train_v3.py --data data/koudian_v3_self_0.bin,... --claim-data data/koudian_v3_claim_0.bin,... \\
      --epochs 40 --claim-epochs 60 --batch 512 --lr 0.0008 --h1 192 --h2 192 --hc 256 --device cpu \\
      --suit-aug --scheduler cosine --listwise-weight 1.0 --listwise-temp 2.0 --eval-every 5 --out ../assets/ai/mahjong_nn_koudian_v3.bin
"""
import argparse, os, struct, time
from pathlib import Path
import numpy as np
import torch
import torch.nn as nn

from train_v2 import manual_smooth_l1, eval_self_metrics, eval_claim_metrics

FEAT_DIM = 325
SELF_OUT = 136
CLAIM_IN = 363
CLAIM_OUT = 3
GAP_CLIP = 12.0
GAP_SCALE = 4.0

SELF_DTYPE = np.dtype([
    ("feat", "<f4", (FEAT_DIM,)),
    ("mask", "u1", (SELF_OUT,)),
    ("action", "<u2"),
    ("value", "<f4"),
    ("gap", "<f2", (SELF_OUT,)),
])
CLAIM_DTYPE = np.dtype([
    ("feat", "<f4", (CLAIM_IN,)),
    ("mask", "u1", (CLAIM_OUT,)),
    ("action", "u1"),
    ("value", "<f4"),
    ("gap", "<f2", (CLAIM_OUT,)),
])
assert SELF_DTYPE.itemsize == 1714, SELF_DTYPE.itemsize
assert CLAIM_DTYPE.itemsize == 1466, CLAIM_DTYPE.itemsize

# v5 自博弈结果 sidecar（12B/条，与样本同序）：
#   <u4 hand_id, u1 seat, u1 rank0(0=1st..3=4th), u1 winner, u1 dealin, <f4 pts
OUTCOME_DTYPE = np.dtype([
    ("hand", "<u4"),
    ("seat", "u1"),
    ("rank", "u1"),
    ("winner", "u1"),
    ("dealin", "u1"),
    ("pts", "<f4"),
])
assert OUTCOME_DTYPE.itemsize == 12, OUTCOME_DTYPE.itemsize

SELF_GROUPS = [("discard", 0, 34), ("riichi", 34, 68), ("ankan", 68, 102), ("shouminkan", 102, 136)]

# 花色置换 34 槽映射 new->old；特征块：
#   0 手牌 / 34 可见 / 68 自己副露 / 117 过水 / 157,200,243 三家牌河 / 282 可报听 mask
#   鸣牌再加 325 被鸣牌牌型 one-hot（359..362 打牌者座位 one-hot 不置换）
_FEAT_BASES = {
    "self": [0, 34, 68, 117, 157, 200, 243, 282],
    "claim": [0, 34, 68, 117, 157, 200, 243, 282, 325],
}
_OUT_BASES_136 = [0, 34, 68, 102]


def _suit_perms(kind):
    out = []
    for perm in ((0, 1, 2), (0, 2, 1), (1, 0, 2), (1, 2, 0), (2, 0, 1), (2, 1, 0)):
        m34 = list(range(34))
        for new_s, old_s in enumerate(perm):
            for r in range(9):
                m34[new_s * 9 + r] = old_s * 9 + r
        dim = FEAT_DIM if kind == "self" else CLAIM_IN
        mx = list(range(dim))
        for b in _FEAT_BASES[kind]:
            for t in range(34):
                mx[b + t] = b + m34[t]
        if kind == "self":
            mo = list(range(SELF_OUT))
            for b in _OUT_BASES_136:
                for t in range(34):
                    mo[b + t] = b + m34[t]
        else:
            mo = list(range(CLAIM_OUT))
        out.append((mx, mo))
    return out


PERMS = {"self": _suit_perms("self"), "claim": _suit_perms("claim")}


def split_holdout(raw, frac):
    n = raw.shape[0]
    h = int(n * frac) if frac > 0 else 0
    return raw[: n - h], raw[n - h:]


def to_tensors(raw):
    x = torch.from_numpy(np.ascontiguousarray(raw["feat"]).astype(np.float32))
    mask = torch.from_numpy(np.ascontiguousarray(raw["mask"]).astype(np.uint8))
    y = torch.from_numpy(np.ascontiguousarray(raw["action"]).astype(np.int64))
    v = torch.from_numpy(np.ascontiguousarray(raw["value"]).astype(np.float32))
    gap = torch.from_numpy(np.ascontiguousarray(raw["gap"]).astype(np.float32))
    return x, mask, y, v, gap


class SelfNet(nn.Module):
    def __init__(self, h1=192, h2=192):
        super().__init__()
        self.fc1 = nn.Linear(FEAT_DIM, h1)
        self.fc2 = nn.Linear(h1, h2)
        self.self_head = nn.Linear(h2, SELF_OUT)
        self.value = nn.Linear(h2, 1)

    def forward(self, x):
        h = torch.relu(self.fc1(x))
        h = torch.relu(self.fc2(h))
        return self.self_head(h), self.value(h).squeeze(-1)


class ClaimNet(nn.Module):
    def __init__(self, hc=256):
        super().__init__()
        self.fc1 = nn.Linear(CLAIM_IN, hc)
        self.fc2 = nn.Linear(hc, CLAIM_OUT)

    def forward(self, x):
        h = torch.relu(self.fc1(x))
        return self.fc2(h)


def export_kdn3(self_model: SelfNet, claim_model: ClaimNet, path, dama_bias=0.0):
    h1 = self_model.fc1.out_features
    h2 = self_model.fc2.out_features
    hc = claim_model.fc1.out_features
    # 第 9 个 u32（保留字段）= 报听组 logit 偏置 f32 的位模式（0.0 → 0；规则/旧文件为 0）
    bias_bits = struct.unpack("<I", struct.pack("<f", float(dama_bias)))[0]
    tensors = [
        ("W1", self_model.fc1.weight.detach().cpu().numpy()),
        ("b1", self_model.fc1.bias.detach().cpu().numpy()),
        ("W2", self_model.fc2.weight.detach().cpu().numpy()),
        ("b2", self_model.fc2.bias.detach().cpu().numpy()),
        ("W_self", self_model.self_head.weight.detach().cpu().numpy()),
        ("b_self", self_model.self_head.bias.detach().cpu().numpy()),
        ("value_w", self_model.value.weight.detach().cpu().numpy().reshape(-1)),
        ("value_b", self_model.value.bias.detach().cpu().numpy().reshape(-1)),
        ("Wc1", claim_model.fc1.weight.detach().cpu().numpy()),
        ("bc1", claim_model.fc1.bias.detach().cpu().numpy()),
        ("Wc2", claim_model.fc2.weight.detach().cpu().numpy()),
        ("bc2", claim_model.fc2.bias.detach().cpu().numpy()),
    ]
    Path(path).parent.mkdir(parents=True, exist_ok=True)
    with open(path, "wb") as f:
        f.write(b"KDN3")
        f.write(struct.pack("<9I", 3, FEAT_DIM, h1, h2, SELF_OUT, CLAIM_IN, hc, CLAIM_OUT, bias_bits))
        for name, t in tensors:
            arr = np.ascontiguousarray(t, dtype="<f2")
            print(f"  KDN3 {name:8s} shape={tuple(arr.shape)} bytes={arr.size * 2}")
            f.write(arr.tobytes())
    size = os.path.getsize(path)
    print(f"exported {path} ({size} bytes) [KDN3, h1={h1}, h2={h2}, hc={hc}]")
    return size


def read_kdn3_numpy(path):
    """纯 numpy 解析 KDN3，返回 (header_dict, tensors_dict)。"""
    buf = np.fromfile(path, dtype=np.uint8)
    assert buf.size >= 40, "KDN3 file too small"
    assert bytes(buf[:4].tobytes()) == b"KDN3", "bad magic"
    hdr = struct.unpack("<9I", buf[4:40].tobytes())
    version, in_dim, h1, h2, self_out, claim_in, hc, claim_out, reserved = hdr
    assert version == 3 and in_dim == FEAT_DIM and self_out == SELF_OUT and claim_in == CLAIM_IN and claim_out == CLAIM_OUT
    specs = [
        ("W1", (h1, in_dim)), ("b1", (h1,)), ("W2", (h2, h1)), ("b2", (h2,)),
        ("W_self", (self_out, h2)), ("b_self", (self_out,)), ("value_w", (h2,)), ("value_b", (1,)),
        ("Wc1", (hc, claim_in)), ("bc1", (hc,)), ("Wc2", (claim_out, hc)), ("bc2", (claim_out,)),
    ]
    total = 40 + sum(int(np.prod(s)) * 2 for _, s in specs)
    assert buf.size == total, f"KDN3 size mismatch: file={buf.size} expected={total}"
    f16 = np.frombuffer(buf[40:].tobytes(), dtype="<f2")
    pos = 0
    tensors = {}
    for name, shape in specs:
        n = int(np.prod(shape))
        tensors[name] = f16[pos: pos + n].reshape(shape).astype(np.float32)
        pos += n
    dama_bias = struct.unpack("<f", struct.pack("<I", reserved))[0]
    header = {"version": version, "in_dim": in_dim, "h1": h1, "h2": h2, "self_out": self_out,
              "claim_in": claim_in, "hc": hc, "claim_out": claim_out, "reserved": reserved,
              "dama_bias": dama_bias, "total_bytes": int(buf.size)}
    return header, tensors


def kdn3_forward_numpy(tensors, x_self, x_claim):
    """纯 numpy 前向自检：x_self [N,325] -> logits [N,136]；x_claim [N,363] -> [N,3]"""
    h = np.maximum(x_self @ tensors["W1"].T + tensors["b1"], 0.0)
    h = np.maximum(h @ tensors["W2"].T + tensors["b2"], 0.0)
    logits = h @ tensors["W_self"].T + tensors["b_self"]
    val = h @ tensors["value_w"] + tensors["value_b"][0]
    hc = np.maximum(x_claim @ tensors["Wc1"].T + tensors["bc1"], 0.0)
    clog = hc @ tensors["Wc2"].T + tensors["bc2"]
    return logits, val, clog


def calibrate_dama_bias(self_model, x_ho, mask_ho, gap_ho):
    """② 不报听校准：在留出集「可报听」样本上扫报听组 logit 偏置 δ（argmax 时加到 34..67 槽），
    取与教师（gap argmax）二态判定一致率最高的 δ。返回 (best_delta, stats)。"""
    with torch.no_grad():
        logits = self_model(x_ho)[0]
    legal = mask_ho > 0
    has_r = legal[:, 34:68].any(1)
    n = int(has_r.sum())
    if n == 0:
        return 0.0, {"n": 0}
    tslot = torch.where(legal, gap_ho, torch.full_like(gap_ho, -1e9)).argmax(1)
    t_ri = (tslot >= 34) & (tslot < 68)
    lg = logits[has_r]
    lg_legal = legal[has_r]
    t_ri = t_ri[has_r]
    best = None
    table = {}
    # 选优口径：两类召回均衡（min |rec_riichi - rec_dama|），并列时取平衡准确率高、|delta| 小者。
    # 原因：留出集约 88% 是报听，纯一致率会退化成「恒报听」（0.884）；旧模型 δ=0 时 报听召回 93% / 不报听召回 23% 即偏保守。
    for d in np.round(np.arange(-2.0, 2.001, 0.1), 2):
        l2 = lg.clone()
        l2[:, 34:68] += float(d)
        ms = torch.where(lg_legal, l2, torch.full_like(l2, -1e9)).argmax(1)
        mr = (ms >= 34) & (ms < 68)
        agree = float((mr == t_ri).float().mean())
        rec_r = float((mr & t_ri).sum()) / max(1, int(t_ri.sum()))
        dama_recall = float(((~mr) & (~t_ri)).sum()) / max(1, int((~t_ri).sum()))
        bal = 0.5 * (rec_r + dama_recall)
        gap = abs(rec_r - dama_recall)
        table[round(float(d), 2)] = (agree, dama_recall, bal, rec_r)
        key = (round(gap, 4), -round(bal, 4), abs(float(d)))
        if best is None or key < best[0]:
            best = (key, float(d), bal, dama_recall)
    base = table[0.0]
    bd = round(best[1], 2)
    print(f"dama calibration (holdout tenpai-option rows): n={n} teacher_riichi={int(t_ri.sum())} teacher_dama={int((~t_ri).sum())}")
    print(f"  delta=0.0: agree={100.0 * base[0]:.1f}% rec_riichi={100.0 * base[3]:.1f}% dama_recall={100.0 * base[1]:.1f}% bal_acc={100.0 * base[2]:.1f}%")
    print(f"  delta={bd:+.1f}: agree={100.0 * table[bd][0]:.1f}% rec_riichi={100.0 * table[bd][3]:.1f}% dama_recall={100.0 * best[2]:.1f}% bal_acc={100.0 * best[1]:.1f}% (best by equalized recall)")
    return bd, {"n": n, "agree0": base[0], "dama0": base[1], "agree": table[bd][0], "dama": best[2], "bal": best[1], "rec_r0": base[3], "rec_r": table[bd][3]}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--data", required=True, help="自回合 v3 文件，逗号分隔多个")
    ap.add_argument("--claim-data", default="", help="鸣牌 v3 文件，逗号分隔多个")
    ap.add_argument("--epochs", type=int, default=40)
    ap.add_argument("--claim-epochs", type=int, default=60)
    ap.add_argument("--batch", type=int, default=512)
    ap.add_argument("--claim-batch", type=int, default=256)
    ap.add_argument("--lr", type=float, default=0.0008)
    ap.add_argument("--h1", type=int, default=192)
    ap.add_argument("--h2", type=int, default=192)
    ap.add_argument("--hc", type=int, default=256)
    ap.add_argument("--value-weight", type=float, default=0.1)
    ap.add_argument("--device", default="cpu")
    ap.add_argument("--suit-aug", action="store_true")
    ap.add_argument("--scheduler", choices=["none", "cosine"], default="cosine")
    ap.add_argument("--weight-decay", type=float, default=0.0)
    ap.add_argument("--w-discard", type=float, default=1.0)
    ap.add_argument("--w-riichi", type=float, default=1.0)
    ap.add_argument("--w-ankan", type=float, default=1.0)
    ap.add_argument("--w-shouminkan", type=float, default=1.0)
    ap.add_argument("--listwise-weight", type=float, default=1.0, help="136 槽全局 listwise 交叉熵权重（0=关闭）")
    ap.add_argument("--listwise-temp", type=float, default=2.0)
    ap.add_argument("--holdout-frac", type=float, default=0.1)
    ap.add_argument("--self-labels", default="", help="v4 放铳标签 sidecar（u8/条，与 --data 一一对应同序，逗号分隔）")
    ap.add_argument("--dealin-boost", type=float, default=2.0, help="放铳样本损失加权倍数（1=不加权）")
    ap.add_argument("--keypoint-boost", type=float, default=1.25, help="关键点样本（对手听牌/多副露/晚巡）损失加权倍数（1=不加权）")
    ap.add_argument("--dama-boost", type=float, default=2.5, help="教师最优=不报听样本的损失加权倍数（1=不加权）")
    ap.add_argument("--claim-w-skip", type=float, default=1.6, help="鸣牌头 skip 类样本权重")
    ap.add_argument("--claim-w-pon", type=float, default=1.0, help="鸣牌头 pon 类样本权重")
    ap.add_argument("--claim-w-daiminkan", type=float, default=2.0, help="鸣牌头 daiminkan 类样本权重")
    ap.add_argument("--eval-every", type=int, default=5)
    ap.add_argument("--seed", type=int, default=42)
    ap.add_argument("--threads", type=int, default=0)
    # ---- v5 自博弈：整局结果筛选/加权 + 与旧 v4 数据按比例混合（默认关闭，不影响 v4 复现）----
    ap.add_argument("--outcome-mode", choices=["none", "weight", "filter", "both"], default="none",
                    help="整局结果用法：weight=按名次加权；filter=只保留 rank<=filter-max-rank 的局；both=先筛再加权")
    ap.add_argument("--outcome-files", default="", help="自回合结果 sidecar（12B/条，与 --data 一一对应同序，逗号分隔）")
    ap.add_argument("--rl-weights-files", default="", help="P3 离线 RL 行权重 .npy（与 --data 一一对应同序），乘到新数据行权重上")
    ap.add_argument("--claim-outcome-files", default="", help="鸣牌结果 sidecar（12B/条，与 --claim-data 一一对应同序）")
    ap.add_argument("--rank-weights", default="1.5,1.0,0.6,0.3", help="rank 1..4 的样本权重（outcome-mode=weight/both）")
    ap.add_argument("--filter-max-rank", type=int, default=2, help="filter/both 保留的名次上限（1..4，按 1 起始名次）")
    ap.add_argument("--mix-old-ratio", type=float, default=0.0, help="旧数据占总训练权重的比例（如 0.3=30%）；0=不混")
    ap.add_argument("--old-data", default="", help="旧自回合数据文件（混旧用，逗号分隔）")
    ap.add_argument("--old-self-labels", default="", help="旧自回合标签 sidecar（与 --old-data 一一对应）")
    ap.add_argument("--old-claim-data", default="", help="旧鸣牌数据文件（混旧用）")
    ap.add_argument("--out", default="../assets/ai/mahjong_nn_koudian_v3.bin")
    args = ap.parse_args()

    if args.threads > 0:
        torch.set_num_threads(args.threads)
    torch.manual_seed(args.seed)
    np.random.seed(args.seed)

    if args.device.startswith("dml"):
        import torch_directml
        idx = int(args.device.split(":")[1]) if ":" in args.device else 0
        device = torch_directml.device(idx)
        print("device:", torch_directml.device_name(idx).strip("\x00"))
    else:
        device = torch.device(args.device)
        print("device:", device)

    weights = [args.w_discard, args.w_riichi, args.w_ankan, args.w_shouminkan]
    print("group weights [discard, riichi, ankan, shouminkan] =", weights)

    # ================= 自回合模型 =================
    self_paths = [p for p in args.data.split(",") if p.strip()]
    label_paths = [p for p in args.self_labels.split(",") if p.strip()]
    if label_paths and len(label_paths) != len(self_paths):
        raise SystemExit(f"--self-labels 数量 ({len(label_paths)}) 与 --data ({len(self_paths)}) 不一致")
    outcome_paths = [p for p in args.outcome_files.split(",") if p.strip()]
    if outcome_paths and len(outcome_paths) != len(self_paths):
        raise SystemExit(f"--outcome-files 数量 ({len(outcome_paths)}) 与 --data ({len(self_paths)}) 不一致")
    if args.outcome_mode != "none" and not outcome_paths and not args.claim_outcome_files.strip():
        raise SystemExit("--outcome-mode != none 需要 --outcome-files 或 --claim-outcome-files")
    rank_weights = [float(x) for x in args.rank_weights.split(",")]
    if len(rank_weights) != 4:
        raise SystemExit("--rank-weights 需要 4 个数（rank 1..4）")
    rank_w_t = torch.tensor(rank_weights, dtype=torch.float32)
    mode = args.outcome_mode
    tr_parts, ho_parts, lbl_parts = [], [], []
    out_tr_parts = []
    rlw_parts = []
    rlw_paths = [p for p in args.rl_weights_files.split(",") if p.strip()]
    if rlw_paths and len(rlw_paths) != len(self_paths):
        raise SystemExit(f"--rl-weights-files 数量 ({len(rlw_paths)}) 与 --data ({len(self_paths)}) 不一致")
    tot_n = 0
    for pi, p in enumerate(self_paths):
        r = np.fromfile(p, dtype=SELF_DTYPE)
        print(f"  loaded {p}: {r.shape[0]} samples ({os.path.getsize(p)} bytes)")
        tot_n += r.shape[0]
        tr, ho = split_holdout(r, args.holdout_frac)
        tr_parts.append(tr)
        ho_parts.append(ho)
        if rlw_paths:
            rw = np.load(rlw_paths[pi]).astype(np.float32)
            n_tr = tr.shape[0]
            if rw.shape[0] == r.shape[0]:
                rw_tr = rw[:n_tr]
            elif rw.shape[0] == n_tr:
                rw_tr = rw
            else:
                raise SystemExit(f"rl weight size mismatch {rlw_paths[pi]}: {rw.shape[0]} not in ({r.shape[0]},{n_tr})")
            rlw_parts.append(rw_tr)
        if label_paths:
            lb = np.fromfile(label_paths[pi], dtype=np.uint8)
            assert lb.shape[0] == r.shape[0], f"label size mismatch {label_paths[pi]}: {lb.shape[0]} != {r.shape[0]}"
            ltr, lho = split_holdout(lb, args.holdout_frac)
            lbl_parts.append((ltr, lho))
        if outcome_paths:
            od = np.fromfile(outcome_paths[pi], dtype=OUTCOME_DTYPE)
            assert od.shape[0] == r.shape[0], f"outcome size mismatch {outcome_paths[pi]}: {od.shape[0]} != {r.shape[0]}"
            otr, _ = split_holdout(od, args.holdout_frac)
            out_tr_parts.append(otr)
    tr = np.concatenate(tr_parts) if len(tr_parts) > 1 else tr_parts[0]
    ho = np.concatenate(ho_parts) if len(ho_parts) > 1 else ho_parts[0]
    lbl_tr = np.concatenate([a for a, _ in lbl_parts]) if len(lbl_parts) > 1 else (lbl_parts[0][0] if lbl_parts else None)
    out_tr = None
    if out_tr_parts:
        out_tr = np.concatenate(out_tr_parts) if len(out_tr_parts) > 1 else out_tr_parts[0]
        assert out_tr.shape[0] == tr.shape[0]
    print(f"self samples: total={tot_n} train={tr.shape[0]} holdout={ho.shape[0]}")
    x_tr, mask_tr, y_tr, v_tr, gap_tr = to_tensors(tr)
    x_ho, mask_ho, y_ho, v_ho, gap_ho = to_tensors(ho)

    def build_self_weights(gp, lm, lbl, tag="train"):
        """行权重：放铳 boost × 关键点 boost × 教师最优=不报听 boost（与 v4 口径一致）"""
        legal = lm > 0
        best_slot = torch.where(legal, gp, torch.full_like(gp, -1e9)).argmax(1)
        has_r = (lm[:, 34:68] > 0).any(1)
        is_dama = has_r & (best_slot < 34)
        w = torch.ones(gp.shape[0], dtype=torch.float32)
        if lbl is not None:
            lb = lbl.astype(np.int32)
            dealin_t = torch.from_numpy(np.ascontiguousarray((lb & 1) != 0))
            keypt_t = torch.from_numpy(np.ascontiguousarray((lb & 2) != 0))
            assert dealin_t.shape[0] == gp.shape[0]
            print(f"[{tag}] dealin labels: positives={int(dealin_t.sum())}/{lb.shape[0]} ({100.0 * float(dealin_t.float().mean()):.2f}%) boost={args.dealin_boost}; keypoint={int(keypt_t.sum())} boost={args.keypoint_boost}")
            if args.dealin_boost != 1.0:
                w = torch.where(dealin_t, w * args.dealin_boost, w)
            if args.keypoint_boost != 1.0:
                w = torch.where(keypt_t, w * args.keypoint_boost, w)
        print(f"[{tag}] teacher-dama rows={int(is_dama.sum())} boost={args.dama_boost}")
        if args.dama_boost != 1.0:
            w = torch.where(is_dama, w * args.dama_boost, w)
        return w

    # ---- v4 样本权重（新数据）----
    w_tr = build_self_weights(gap_tr, mask_tr, lbl_tr, "new")
    # ---- P3 离线 RL 权重（AWAC 优势加权）----
    if rlw_parts:
        rw_all = np.concatenate(rlw_parts) if len(rlw_parts) > 1 else rlw_parts[0]
        assert rw_all.shape[0] == w_tr.shape[0]
        rw_t = torch.from_numpy(np.ascontiguousarray(rw_all))
        w_tr = w_tr * rw_t
        print(f"rl-weights: shards={len(rlw_parts)} mean={float(rw_t.mean()):.3f} min={float(rw_t.min()):.3f} max={float(rw_t.max()):.3f}")
    # ---- v5 整局结果：filter / weight（留出集不筛不加权，保持评估口径可比）----
    if out_tr is not None and mode in ("filter", "both"):
        rk = out_tr["rank"].astype(np.int64)
        keep_np = rk <= (args.filter_max_rank - 1)
        keep = torch.from_numpy(np.ascontiguousarray(keep_np))
        kept = int(keep.sum())
        print(f"outcome filter: keep rank<={args.filter_max_rank} -> {kept}/{int(keep.shape[0])} train rows ({100.0 * kept / max(1, int(keep.shape[0])):.1f}%)")
        x_tr, mask_tr, y_tr, v_tr, gap_tr, w_tr = x_tr[keep], mask_tr[keep], y_tr[keep], v_tr[keep], gap_tr[keep], w_tr[keep]
        out_tr = out_tr[keep_np]
    if out_tr is not None and mode in ("weight", "both"):
        rk_t = torch.from_numpy(np.ascontiguousarray(out_tr["rank"].astype(np.int64)))
        assert rk_t.shape[0] == x_tr.shape[0]
        ow = rank_w_t[rk_t]
        print(f"outcome weight: rank_weights={rank_weights} counts={[int((rk_t == k).sum()) for k in range(4)]} mean_w={float(ow.mean()):.3f}")
        w_tr = w_tr * ow
    # ---- v5 与旧 v4 数据按权重比例混合（旧数据 = 总训练行权重的 mix_old_ratio）----
    old_paths = [p for p in args.old_data.split(",") if p.strip()]
    old_lbl_paths = [p for p in args.old_self_labels.split(",") if p.strip()]
    new_w_sum = float(w_tr.sum())
    n_new_rows = int(x_tr.shape[0])
    if args.mix_old_ratio > 0.0:
        if not old_paths:
            raise SystemExit("--mix-old-ratio > 0 需要 --old-data")
        if not (0.0 < args.mix_old_ratio < 1.0):
            raise SystemExit("--mix-old-ratio 需在 (0,1) 之间")
        if old_lbl_paths and len(old_lbl_paths) != len(old_paths):
            raise SystemExit("--old-self-labels 与 --old-data 数量不一致")
        otr_parts, olbl_parts = [], []
        for oi, op in enumerate(old_paths):
            ro = np.fromfile(op, dtype=SELF_DTYPE)
            print(f"  loaded old {op}: {ro.shape[0]} samples")
            otr_parts.append(ro)
            if old_lbl_paths:
                lo = np.fromfile(old_lbl_paths[oi], dtype=np.uint8)
                assert lo.shape[0] == ro.shape[0], f"old label size mismatch {old_lbl_paths[oi]}"
                olbl_parts.append(lo)
        otr = np.concatenate(otr_parts) if len(otr_parts) > 1 else otr_parts[0]
        olbl = (np.concatenate(olbl_parts) if len(olbl_parts) > 1 else olbl_parts[0]) if olbl_parts else None
        ox, omask, oy, ov, ogap = to_tensors(otr)
        ow_base = build_self_weights(ogap, omask, olbl, "old")
        scale = (args.mix_old_ratio / (1.0 - args.mix_old_ratio)) * new_w_sum / max(1e-9, float(ow_base.sum()))
        ow = ow_base * scale
        x_tr = torch.cat([x_tr, ox], dim=0)
        mask_tr = torch.cat([mask_tr, omask], dim=0)
        y_tr = torch.cat([y_tr, oy], dim=0)
        v_tr = torch.cat([v_tr, ov], dim=0)
        gap_tr = torch.cat([gap_tr, ogap], dim=0)
        w_tr = torch.cat([w_tr, ow], dim=0)
        print(f"mix-old: ratio={args.mix_old_ratio:.2f} new_rows={n_new_rows} (w_sum={new_w_sum:.1f}) old_rows={int(ox.shape[0])} (w_sum={float(ow.sum()):.1f}, per-row scale={scale:.4f}) total_rows={int(x_tr.shape[0])}")
    else:
        print(f"mix-old: off (new_rows={n_new_rows}, w_sum={new_w_sum:.1f})")
    print(f"final self train weights: n={int(w_tr.shape[0])} sum={float(w_tr.sum()):.1f} mean={float(w_tr.mean()):.3f} min={float(w_tr.min()):.3f} max={float(w_tr.max()):.3f}")
    group_stats = {}
    for gname, a, b in SELF_GROUPS:
        m = mask_tr[:, a:b]
        group_stats[gname] = (int(m.sum()), int(m.any(1).sum()))
    print("train group legal-slot totals (slot_count, sample_count):", group_stats)
    # 数据 sanity：可报听局面里「教师最优是不报听（discard:t 分 >= riichi:t）」的样本比例
    with torch.no_grad():
        leg_r = mask_ho[:, 34:68] > 0
        has_r = leg_r.any(1)
        if bool(has_r.any()):
            gb = gap_ho[:, :].clone()
            legm = mask_ho > 0
            tbest = torch.where(legm, gb, torch.full_like(gb, -1e9)).max(1).values
            riichi_best = (torch.where(leg_r, gb[:, 34:68], torch.full_like(gb[:, 34:68], -1e9)).max(1).values >= tbest - 1e-6)
            dm = has_r & (~riichi_best)
            print(f"holdout tenpai-option samples={int(has_r.sum())} teacher-dama(best not riichi)={int(dm.sum())} ({100.0 * float(dm.sum()) / max(1, int(has_r.sum())):.1f}%)")

    self_model = SelfNet(args.h1, args.h2).to(device)
    opt = torch.optim.AdamW(self_model.parameters(), lr=args.lr, weight_decay=args.weight_decay) if args.weight_decay > 0 else torch.optim.Adam(self_model.parameters(), lr=args.lr)
    sched = torch.optim.lr_scheduler.CosineAnnealingLR(opt, T_max=args.epochs, eta_min=args.lr * 0.02) if args.scheduler == "cosine" else None
    perm_x = [torch.tensor(p[0], dtype=torch.long) for p in PERMS["self"]]
    perm_o = [torch.tensor(p[1], dtype=torch.long) for p in PERMS["self"]]

    def self_loss(xb, mb, vb, gb, wb=None):
        logits, val = self_model(xb)
        target = torch.clamp(gb, min=-GAP_CLIP) / GAP_SCALE
        q = manual_smooth_l1(logits - target)
        loss = torch.zeros((), device=device)
        if wb is None:
            wb = torch.ones_like(val)
        for gi, (gname, a, b) in enumerate(SELF_GROUPS):
            mg = mb[:, a:b]
            nrow = mg.sum(dim=1)
            per_row = (q[:, a:b] * mg).sum(dim=1) / nrow.clamp_min(1.0)
            wmask = (nrow > 0.5).float() * wb
            if float(mg.sum().cpu()) > 0.0:
                loss = loss + weights[gi] * (per_row * wmask).sum() / wmask.sum().clamp_min(1e-6)
        if args.listwise_weight > 0.0:
            # 136 槽全局 listwise：教师软分布 softmax(clamp(gap,-12,0)/temp) 只在合法槽上归一
            leg = mb > 0.5
            gg = torch.clamp(gb, min=-GAP_CLIP)
            t = torch.where(leg, gg / args.listwise_temp, torch.full_like(gg, -1e9))
            p = torch.softmax(t, dim=1)
            lp = torch.log_softmax(torch.where(leg, logits, torch.full_like(logits, -1e9)), dim=1)
            lp = torch.where(leg, lp, torch.zeros_like(lp))
            lw_row = -(p * lp).sum(dim=1)
            has = leg.any(dim=1).float()
            lw = (lw_row * has * wb).sum() / (has * wb).sum().clamp_min(1.0)
            loss = loss + args.listwise_weight * lw
        vd = val - vb
        vloss = ((vd * vd) * wb).sum() / wb.sum().clamp_min(1e-6)
        return loss + args.value_weight * vloss, loss, vloss

    print("=== train self model ===")
    t0 = time.time()
    for ep in range(1, args.epochs + 1):
        self_model.train()
        order = torch.randperm(x_tr.shape[0])
        tot = 0.0
        steps = 0
        for i in range(0, len(order), args.batch):
            b = order[i:i + args.batch]
            xb = x_tr[b]
            mb8 = mask_tr[b]
            gb = gap_tr[b]
            vb = v_tr[b]
            opt.zero_grad()
            if args.suit_aug:
                loss_acc = None
                for px, po in zip(perm_x, perm_o):
                    xa = xb[:, px].to(device)
                    ma = mb8[:, po].to(device, dtype=torch.float32)
                    ga = gb[:, po].to(device)
                    vba = vb.to(device)
                    wba = w_tr[b].to(device)
                    l, _, _ = self_loss(xa, ma, vba, ga, wba)
                    loss_acc = l if loss_acc is None else loss_acc + l
                loss = loss_acc / float(len(perm_x))
            else:
                l, _, _ = self_loss(xb.to(device), mb8.to(device, dtype=torch.float32), vb.to(device), gb.to(device), w_tr[b].to(device))
                loss = l
            loss.backward()
            opt.step()
            tot += float(loss.detach().cpu())
            steps += 1
        if sched is not None:
            sched.step()
        msg = f"epoch {ep}/{args.epochs} loss={tot / max(1, steps):.4f} elapsed={time.time() - t0:.1f}s"
        if args.eval_every and (ep % args.eval_every == 0 or ep == args.epochs):
            cpu_model = SelfNet(args.h1, args.h2)
            cpu_model.load_state_dict({k: v.detach().cpu() for k, v in self_model.state_dict().items()})
            mh = eval_self_metrics(cpu_model, x_ho, mask_ho, gap_ho, torch.device("cpu"))
            parts = []
            for gname, _, _ in SELF_GROUPS:
                g = mh[gname]
                if g["n"] > 0:
                    parts.append(f"{gname}[n={g['n']} top1={100.0 * g['hit'] / g['n']:.1f}% top3={100.0 * g['top3'] / g['n']:.1f}% regret={g['regret'] / g['n']:.2f} gt3={100.0 * g['gt3'] / g['n']:.1f}%]")
                else:
                    parts.append(f"{gname}[n=0]")
            d34 = mh["discard34"]
            rd = mh["riichi_dir"]
            msg += " | holdout " + " ".join(parts)
            msg += f" | disc34_top1={100.0 * d34['hit'] / max(1, d34['n']):.1f}% | riichi_dir agree={100.0 * rd['agree'] / max(1, rd['n']):.1f}% (n={rd['n']}, teacher={rd['teacher_riichi']}, model={rd['model_riichi']})"
        print(msg, flush=True)
    self_cpu = SelfNet(args.h1, args.h2)
    self_cpu.load_state_dict({k: v.detach().cpu() for k, v in self_model.state_dict().items()})

    # ================= 鸣牌模型 =================
    claim_cpu = ClaimNet(args.hc)
    cx_ho_keep = None
    if args.claim_data.strip():
        claim_paths = [p for p in args.claim_data.split(",") if p.strip()]
        cout_paths = [p for p in args.claim_outcome_files.split(",") if p.strip()]
        if cout_paths and len(cout_paths) != len(claim_paths):
            raise SystemExit(f"--claim-outcome-files 数量 ({len(cout_paths)}) 与 --claim-data ({len(claim_paths)}) 不一致")
        ctr_parts, cho_parts, cout_tr_parts = [], [], []
        for pi, p in enumerate(claim_paths):
            r = np.fromfile(p, dtype=CLAIM_DTYPE)
            print(f"  loaded {p}: {r.shape[0]} claim samples")
            trc, hoc = split_holdout(r, args.holdout_frac)
            ctr_parts.append(trc)
            cho_parts.append(hoc)
            if cout_paths:
                odc = np.fromfile(cout_paths[pi], dtype=OUTCOME_DTYPE)
                assert odc.shape[0] == r.shape[0], f"claim outcome size mismatch {cout_paths[pi]}: {odc.shape[0]} != {r.shape[0]}"
                otc, _ = split_holdout(odc, args.holdout_frac)
                cout_tr_parts.append(otc)
        ctr = np.concatenate(ctr_parts) if len(ctr_parts) > 1 else ctr_parts[0]
        cho = np.concatenate(cho_parts) if len(cho_parts) > 1 else cho_parts[0]
        cout_tr = (np.concatenate(cout_tr_parts) if len(cout_tr_parts) > 1 else cout_tr_parts[0]) if cout_tr_parts else None
        if cout_tr is not None and mode in ("filter", "both"):
            keepc = cout_tr["rank"].astype(np.int64) <= (args.filter_max_rank - 1)
            print(f"outcome filter (claim): keep rank<={args.filter_max_rank} -> {int(keepc.sum())}/{int(keepc.shape[0])}")
            ctr = ctr[keepc]
            cout_tr = cout_tr[keepc]
        print(f"claim samples: train={ctr.shape[0]} holdout={cho.shape[0]}")
        cx_tr, cm_tr, cy_tr, cv_tr, cg_tr = to_tensors(ctr)
        cx_ho, cm_ho, cy_ho, cv_ho, cg_ho = to_tensors(cho)
        cx_ho_keep = cx_ho
        claim_w_vec = torch.tensor([args.claim_w_skip, args.claim_w_pon, args.claim_w_daiminkan], dtype=torch.float32)
        cw_all = claim_w_vec[cy_tr]
        if cout_tr is not None and mode in ("weight", "both"):
            rkc = torch.from_numpy(np.ascontiguousarray(cout_tr["rank"].astype(np.int64)))
            cw_all = cw_all * rank_w_t[rkc]
            print(f"outcome weight (claim): rank_counts={[int((rkc == k).sum()) for k in range(4)]} mean_outcome_w={float(rank_w_t[rkc].mean()):.3f}")
        old_claim_paths = [p for p in args.old_claim_data.split(",") if p.strip()]
        if args.mix_old_ratio > 0.0:
            if not old_claim_paths:
                print("mix-old (claim): --old-claim-data 为空，鸣牌头只用新数据")
            else:
                octr_parts = []
                for ocp in old_claim_paths:
                    ro = np.fromfile(ocp, dtype=CLAIM_DTYPE)
                    print(f"  loaded old {ocp}: {ro.shape[0]} claim samples")
                    octr_parts.append(ro)
                octr = np.concatenate(octr_parts) if len(octr_parts) > 1 else octr_parts[0]
                ocx, ocm, ocy, ocv, ocg = to_tensors(octr)
                ocw = claim_w_vec[ocy]
                new_c_rows = int(cx_tr.shape[0])
                new_c_sum = float(cw_all.sum())
                scale_c = (args.mix_old_ratio / (1.0 - args.mix_old_ratio)) * new_c_sum / max(1e-9, float(ocw.sum()))
                cx_tr = torch.cat([cx_tr, ocx], dim=0)
                cm_tr = torch.cat([cm_tr, ocm], dim=0)
                cy_tr = torch.cat([cy_tr, ocy], dim=0)
                cv_tr = torch.cat([cv_tr, ocv], dim=0)
                cg_tr = torch.cat([cg_tr, ocg], dim=0)
                cw_all = torch.cat([cw_all, ocw * scale_c], dim=0)
                print(f"mix-old (claim): new_rows={new_c_rows} old_rows={int(ocx.shape[0])} per-row scale={scale_c:.4f} total_rows={int(cx_tr.shape[0])}")
        cls_counts = [int((cy_tr == k).sum()) for k in range(3)]
        print(f"claim class weights [skip,pon,daiminkan]={claim_w_vec.tolist()} train class counts={cls_counts} row_weight_sum={float(cw_all.sum()):.1f}")
        copt = torch.optim.Adam(claim_cpu.parameters(), lr=args.lr * 2.0)
        csched = torch.optim.lr_scheduler.CosineAnnealingLR(copt, T_max=args.claim_epochs, eta_min=args.lr * 2.0 * 0.02) if args.scheduler == "cosine" else None
        cperm_x = [torch.tensor(p[0], dtype=torch.long) for p in PERMS["claim"]]
        cperm_o = [torch.tensor(p[1], dtype=torch.long) for p in PERMS["claim"]]
        print("=== train claim model ===")
        t1 = time.time()
        for ep in range(1, args.claim_epochs + 1):
            claim_cpu.train()
            order = torch.randperm(cx_tr.shape[0])
            tot = 0.0
            steps = 0
            for i in range(0, len(order), args.claim_batch):
                b = order[i:i + args.claim_batch]
                xb = cx_tr[b]
                mb8 = cm_tr[b]
                gb = cg_tr[b]
                copt.zero_grad()
                cwb = cw_all[b].to(device)
                if args.suit_aug:
                    loss_acc = None
                    for px, po in zip(cperm_x, cperm_o):
                        logits = claim_cpu(xb[:, px])
                        mb = mb8[:, po].float()
                        target = torch.clamp(gb[:, po], min=-GAP_CLIP) / GAP_SCALE
                        q = manual_smooth_l1(logits - target)
                        per_row = (q * mb).sum(dim=1) / mb.sum(dim=1).clamp_min(1.0)
                        wmask = (mb.sum(dim=1) > 0.5).float() * cwb
                        l = (per_row * wmask).sum() / wmask.sum().clamp_min(1e-6)
                        loss_acc = l if loss_acc is None else loss_acc + l
                    loss = loss_acc / float(len(cperm_x))
                else:
                    logits = claim_cpu(xb)
                    mb = mb8.float()
                    target = torch.clamp(gb, min=-GAP_CLIP) / GAP_SCALE
                    q = manual_smooth_l1(logits - target)
                    per_row = (q * mb).sum(dim=1) / mb.sum(dim=1).clamp_min(1.0)
                    wmask = (mb.sum(dim=1) > 0.5).float() * cwb
                    loss = (per_row * wmask).sum() / wmask.sum().clamp_min(1e-6)
                loss.backward()
                copt.step()
                tot += float(loss.detach().cpu())
                steps += 1
            if csched is not None:
                csched.step()
            msg = f"claim epoch {ep}/{args.claim_epochs} loss={tot / max(1, steps):.4f} elapsed={time.time() - t1:.1f}s"
            if args.eval_every and (ep % args.eval_every == 0 or ep == args.claim_epochs):
                mc = eval_claim_metrics(claim_cpu, cx_ho, cm_ho, cg_ho, torch.device("cpu"))
                msg += f" | holdout n={mc['n']} top1={100.0 * mc['top1']:.1f}% regret={mc['regret']:.2f} pred={mc['pred_counts']} conf={mc['conf']}"
            print(msg, flush=True)

    # ================= 导出 =================
    dama_bias = 0.0
    if args.holdout_frac > 0:
        dama_bias, _ = calibrate_dama_bias(self_cpu, x_ho, mask_ho, gap_ho)
        print(f"  -> store dama logit bias {dama_bias:+.2f} in KDN3 header reserved field")
    size3 = export_kdn3(self_cpu, claim_cpu, args.out, dama_bias)
    hdr, tens = read_kdn3_numpy(args.out)
    print("numpy readback KDN3 header:", hdr)
    xt = x_ho[:16].numpy()
    xc = np.zeros((4, CLAIM_IN), dtype=np.float32)
    if cx_ho_keep is not None:
        xc = cx_ho_keep[:4].numpy()
    nl, nv, nc = kdn3_forward_numpy(tens, xt, xc)
    with torch.no_grad():
        tl, tv = self_cpu(torch.from_numpy(xt))
        tc = claim_cpu(torch.from_numpy(xc))
    print("numpy vs torch f16-quantized max_abs_diff: self_logits=%.6f value=%.6f claim_logits=%.6f" % (
        float(np.abs(nl - tl.numpy()).max()), float(np.abs(nv - tv.numpy()).max()), float(np.abs(nc - tc.numpy()).max())))
    mh = eval_self_metrics(self_cpu, x_ho, mask_ho, gap_ho, torch.device("cpu"))
    print("FINAL holdout self:", mh)
    if cx_ho_keep is not None:
        mc = eval_claim_metrics(claim_cpu, cx_ho, cm_ho, cg_ho, torch.device("cpu"))
        print("FINAL holdout claim:", mc)
    print("done. total_s=%d bytes_kdn3=%d" % (int(time.time() - t0), size3))


if __name__ == "__main__":
    main()