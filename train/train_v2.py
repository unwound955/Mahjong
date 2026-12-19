"""山西扣点神经网络训练 v2（自回合 136 槽 + 鸣牌 3 槽，CPU / DirectML 通用）

产出：
  --out-v1    assets/ai/mahjong_nn_koudian.bin       标准 KDNN v1（从同一主干切 self head 前 34 行，对局 master 用）
  --out-full  assets/ai/mahjong_nn_koudian_full.bin  KDN2 完整分析模型（136 槽 + 鸣牌 head）

用法（CPU，本机实测比 DirectML 快 ~2.4x，默认）：
  .venv\\Scripts\\python.exe train_v2.py --data data/koudian_v2_self.bin --claim-data data/koudian_v2_claim.bin \
      --epochs 40 --batch 512 --lr 0.0008 --h1 192 --h2 192 --hc 64 --device cpu \
      --out-v1 ../assets/ai/mahjong_nn_koudian.bin --out-full ../assets/ai/mahjong_nn_koudian_full.bin
GPU（DirectML，RX6750GRE）：
  ... --device dml:1     # 损失函数用逐元素手写 smooth-L1（避免 DML 上 F.smooth_l1_loss(where(...)) 反向的 internal assert）

要点：
  * 目标：target = clamp(gap, -12, 0) / 4.0（gap 为硬档评分差，f16 存于数据里；logit 1 单位 = 4 分，概率口径 logit=gap/4、softmax T=1.0 不变）
  * 自回合损失：按动作组（discard 0..33 / riichi 34..67 / ankan 68..101 / shouminkan 102..135）分别对合法槽求 masked SmoothL1 均值，再按组权重汇总
    （--w-discard/--w-riichi/--w-ankan/--w-shouminkan，默认 1/1/1/1 等权）
  * value 头 0.1×MSE 辅助损失保留（回放不用，v1 里也带着）
  * 花色对称增广（--suit-aug）：万/筒/索三种花色置换 ×6（特征 0..33/34..67/68..101/117..150 与 136 槽同步置换）
  * 留出：--holdout-frac 0.1 取每个数据文件末尾 10% 作诚实留出集（不参与训练、不用于选型）
"""
import argparse, copy, os, struct, time
from pathlib import Path
import numpy as np
import torch
import torch.nn as nn

FEAT_DIM = 153
SELF_OUT = 136
CLAIM_IN = 191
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
assert SELF_DTYPE.itemsize == 1026, SELF_DTYPE.itemsize
assert CLAIM_DTYPE.itemsize == 778, CLAIM_DTYPE.itemsize

SELF_GROUPS = [("discard", 0, 34), ("riichi", 34, 68), ("ankan", 68, 102), ("shouminkan", 102, 136)]

# 花色置换：34 槽映射 new->old；特征块（手牌/可见/副露/过胡）+ 鸣牌特征的被鸣牌牌型 one-hot
_FEAT_BASES = {"self": [0, 34, 68, 117], "claim": [0, 34, 68, 117, 153]}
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


def load_files(paths, dtype):
    raws = []
    for p in paths:
        r = np.fromfile(p, dtype=dtype)
        print(f"  loaded {p}: {r.shape[0]} samples ({os.path.getsize(p)} bytes)")
        raws.append(r)
    raw = np.concatenate(raws, axis=0) if len(raws) > 1 else raws[0]
    return raw


def split_holdout(raw, frac):
    """每个文件末尾 frac 比例作诚实留出（调用前已按文件切好并再拼接，这里对拼接后的整块取尾）"""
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
    def __init__(self, hc=64):
        super().__init__()
        self.fc1 = nn.Linear(CLAIM_IN, hc)
        self.fc2 = nn.Linear(hc, CLAIM_OUT)

    def forward(self, x):
        h = torch.relu(self.fc1(x))
        return self.fc2(h)


def manual_smooth_l1(diff):
    """逐元素 smooth-L1（beta=1）；DirectML 上 F.smooth_l1_loss 的反向会 internal assert，这里手写保证 CPU/DML 一致"""
    ad = diff.abs()
    return torch.where(ad < 1.0, 0.5 * diff * diff, ad - 0.5)


def export_kdn1(model: SelfNet, path):
    h1 = model.fc1.out_features
    h2 = model.fc2.out_features
    ws = model.self_head.weight.detach().cpu().numpy()
    bs = model.self_head.bias.detach().cpu().numpy()
    tensors = [
        model.fc1.weight.detach().cpu().numpy(),
        model.fc1.bias.detach().cpu().numpy(),
        model.fc2.weight.detach().cpu().numpy(),
        model.fc2.bias.detach().cpu().numpy(),
        ws[:34, :],
        bs[:34],
        model.value.weight.detach().cpu().numpy(),
        model.value.bias.detach().cpu().numpy(),
    ]
    Path(path).parent.mkdir(parents=True, exist_ok=True)
    with open(path, "wb") as f:
        f.write(b"KDNN")
        f.write(struct.pack("<5I", 1, FEAT_DIM, h1, h2, 34))
        for t in tensors:
            f.write(np.ascontiguousarray(t, dtype="<f2").tobytes())
    print(f"exported {path} ({os.path.getsize(path)} bytes) [KDNN v1, h1={h1}, h2={h2}, out=34]")
    return os.path.getsize(path)


def export_kdn2(self_model: SelfNet, claim_model: ClaimNet, path):
    h1 = self_model.fc1.out_features
    h2 = self_model.fc2.out_features
    hc = claim_model.fc1.out_features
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
        f.write(b"KDN2")
        f.write(struct.pack("<9I", 2, FEAT_DIM, h1, h2, SELF_OUT, CLAIM_IN, hc, CLAIM_OUT, 0))
        for name, t in tensors:
            arr = np.ascontiguousarray(t, dtype="<f2")
            print(f"  KDN2 {name:8s} shape={tuple(arr.shape)} bytes={arr.size * 2}")
            f.write(arr.tobytes())
    size = os.path.getsize(path)
    print(f"exported {path} ({size} bytes) [KDN2, h1={h1}, h2={h2}, hc={hc}]")
    return size


def read_kdn2_numpy(path):
    """纯 numpy 解析 KDN2（不依赖 torch），返回 (header_dict, tensors_dict)。"""
    buf = np.fromfile(path, dtype=np.uint8)
    assert buf.size >= 40, "KDN2 file too small"
    assert bytes(buf[:4].tobytes()) == b"KDN2", "bad magic"
    hdr = struct.unpack("<9I", buf[4:40].tobytes())
    version, in_dim, h1, h2, self_out, claim_in, hc, claim_out, reserved = hdr
    assert version == 2 and in_dim == FEAT_DIM and self_out == SELF_OUT and claim_in == CLAIM_IN and claim_out == CLAIM_OUT
    specs = [
        ("W1", (h1, in_dim)), ("b1", (h1,)), ("W2", (h2, h1)), ("b2", (h2,)),
        ("W_self", (self_out, h2)), ("b_self", (self_out,)), ("value_w", (h2,)), ("value_b", (1,)),
        ("Wc1", (hc, claim_in)), ("bc1", (hc,)), ("Wc2", (claim_out, hc)), ("bc2", (claim_out,)),
    ]
    total = 40 + sum(int(np.prod(s)) * 2 for _, s in specs)
    assert buf.size == total, f"KDN2 size mismatch: file={buf.size} expected={total}"
    f16 = np.frombuffer(buf[40:].tobytes(), dtype="<f2")
    pos = 0
    tensors = {}
    for name, shape in specs:
        n = int(np.prod(shape))
        tensors[name] = f16[pos: pos + n].reshape(shape).astype(np.float32)
        pos += n
    header = {"version": version, "in_dim": in_dim, "h1": h1, "h2": h2, "self_out": self_out,
              "claim_in": claim_in, "hc": hc, "claim_out": claim_out, "reserved": reserved, "total_bytes": int(buf.size)}
    return header, tensors


def kdn2_forward_numpy(tensors, x_self, x_claim):
    """纯 numpy 前向自检：x_self [N,153] -> logits [N,136]；x_claim [N,191] -> [N,3]"""
    h = np.maximum(x_self @ tensors["W1"].T + tensors["b1"], 0.0)
    h = np.maximum(h @ tensors["W2"].T + tensors["b2"], 0.0)
    logits = h @ tensors["W_self"].T + tensors["b_self"]
    val = h @ tensors["value_w"] + tensors["value_b"][0]
    hc = np.maximum(x_claim @ tensors["Wc1"].T + tensors["bc1"], 0.0)
    clog = hc @ tensors["Wc2"].T + tensors["bc2"]
    return logits, val, clog


@torch.no_grad()
def eval_self_metrics(model, x, mask, gap, device, batch=4096):
    """与 eval_regret.py 同口径（对 34 个 discard 槽）+ 136 槽分组指标。gap 为原始分（f16 解码后的点数）。"""
    model.eval()
    n = x.shape[0]
    res = {}
    for gname, a, b in SELF_GROUPS:
        res[gname] = {"n": 0, "hit": 0, "top3": 0, "regret": 0.0, "gt3": 0}
    res["riichi_dir"] = {"n": 0, "agree": 0, "teacher_riichi": 0, "model_riichi": 0}
    res["discard34"] = {"n": 0, "hit": 0, "top3": 0, "regret": 0.0, "gt3": 0}
    for i in range(0, n, batch):
        xb = x[i:i + batch].to(device)
        logits, _ = model(xb)
        logits = logits.cpu()
        mb = mask[i:i + batch].float()
        gb = gap[i:i + batch]
        leg = mb > 0.5
        # ---- 全局 136 槽（报听二态方向）----
        pred_all = torch.where(leg, logits, torch.full_like(logits, -1e9)).argmax(1)
        for r in range(logits.shape[0]):
            row = leg[r]
            if not bool(row[34:68].any()):
                continue
            tbest = float(gb[r][row].max())
            is_r = bool((row[34:68] & (gb[r][34:68] >= tbest - 1e-6)).any())
            m_is_r = 34 <= int(pred_all[r]) < 68
            d = res["riichi_dir"]
            d["n"] += 1
            d["agree"] += int(is_r == m_is_r)
            d["teacher_riichi"] += int(is_r)
            d["model_riichi"] += int(m_is_r)
        # ---- 分组 Top1/Top3/Regret ----
        for gname, a, b in SELF_GROUPS:
            lg = logits[:, a:b]
            mg = leg[:, a:b]
            gg = gb[:, a:b]
            has = mg.any(1)
            if not bool(has.any()):
                continue
            pred = torch.where(mg, lg, torch.full_like(lg, -1e9))
            pick = pred.argmax(1)
            chosen = gg.gather(1, pick[:, None]).squeeze(1)
            best = torch.where(mg, gg, torch.full_like(gg, -1e9)).max(1).values
            hit = (chosen >= best - 1e-6) & has
            k = min(3, lg.shape[1])
            idx3 = pred.topk(k, dim=1).indices
            t3 = (gg.gather(1, idx3) >= best[:, None] - 1e-6).any(dim=1) & has
            reg = (best - chosen)[has]
            acc = res[gname]
            acc["n"] += int(has.sum())
            acc["hit"] += int(hit.sum())
            acc["top3"] += int(t3.sum())
            acc["regret"] += float(reg.sum())
            acc["gt3"] += int((reg > 3.0).sum())
        # ---- v1 口径：前 34 槽 ----
        lg34 = logits[:, :34]
        mg34 = leg[:, :34]
        gg34 = gb[:, :34]
        pred = torch.where(mg34, lg34, torch.full_like(lg34, -1e9))
        pick = pred.argmax(1)
        chosen = gg34.gather(1, pick[:, None]).squeeze(1)
        best = torch.where(mg34, gg34, torch.full_like(gg34, -1e9)).max(1).values
        hit = chosen >= best - 1e-6
        idx3 = pred.topk(3, dim=1).indices
        t3 = (gg34.gather(1, idx3) >= best[:, None] - 1e-6).any(dim=1)
        reg = best - chosen
        a34 = res["discard34"]
        a34["n"] += int(mg34.any(1).sum())
        a34["hit"] += int((hit & mg34.any(1)).sum())
        a34["top3"] += int((t3 & mg34.any(1)).sum())
        a34["regret"] += float(reg[mg34.any(1)].sum())
        a34["gt3"] += int(((reg > 3.0) & mg34.any(1)).sum())
    return res


@torch.no_grad()
def eval_claim_metrics(model, x, mask, gap, device, batch=4096):
    model.eval()
    n = x.shape[0]
    conf = np.zeros((3, 3), dtype=np.int64)
    hit = 0
    top_any = 0
    reg_sum = 0.0
    legal_any = 0
    pred_counts = np.zeros(3, dtype=np.int64)
    opt_counts = np.zeros(3, dtype=np.int64)      # 教师最优集合里包含该动作的样本数
    opt_pred = np.zeros(3, dtype=np.int64)        # 其中模型也选该动作的样本数
    for i in range(0, n, batch):
        xb = x[i:i + batch].to(device)
        logits = model(xb).cpu()
        mb = mask[i:i + batch].float()
        gb = gap[i:i + batch]
        leg = mb > 0.5
        pred = torch.where(leg, logits, torch.full_like(logits, -1e9)).argmax(1)
        tbest = torch.where(leg, gb, torch.full_like(gb, -1e9)).max(1).values
        for r in range(logits.shape[0]):
            if not bool(leg[r].any()):
                continue
            legal_any += 1
            p = int(pred[r])
            pred_counts[p] += 1
            chosen = float(gb[r][p])
            hit += int(chosen >= float(tbest[r]) - 1e-6)
            reg_sum += float(tbest[r]) - chosen
            opt = [k for k in range(3) if bool(leg[r][k]) and float(gb[r][k]) >= float(tbest[r]) - 1e-6]
            t0 = opt[0] if opt else 0
            conf[t0][p] += 1
            for k in opt:
                opt_counts[k] += 1
                opt_pred[k] += int(p == k)
    out = {"n": legal_any, "top1": hit / max(1, legal_any), "regret": reg_sum / max(1, legal_any),
           "pred_counts": pred_counts.tolist(), "conf": conf.tolist(),
           "opt_counts": opt_counts.tolist(), "opt_pred": opt_pred.tolist()}
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--data", required=True, help="自回合 v2 文件，逗号分隔多个")
    ap.add_argument("--claim-data", default="", help="鸣牌 v2 文件，逗号分隔多个")
    ap.add_argument("--epochs", type=int, default=40)
    ap.add_argument("--claim-epochs", type=int, default=60)
    ap.add_argument("--batch", type=int, default=512)
    ap.add_argument("--claim-batch", type=int, default=256)
    ap.add_argument("--lr", type=float, default=0.0008)
    ap.add_argument("--h1", type=int, default=192)
    ap.add_argument("--h2", type=int, default=192)
    ap.add_argument("--hc", type=int, default=64)
    ap.add_argument("--value-weight", type=float, default=0.1)
    ap.add_argument("--device", default="cpu")
    ap.add_argument("--suit-aug", action="store_true")
    ap.add_argument("--scheduler", choices=["none", "cosine"], default="cosine")
    ap.add_argument("--weight-decay", type=float, default=0.0)
    ap.add_argument("--w-discard", type=float, default=1.0)
    ap.add_argument("--w-riichi", type=float, default=1.0)
    ap.add_argument("--w-ankan", type=float, default=1.0)
    ap.add_argument("--w-shouminkan", type=float, default=1.0)
    ap.add_argument("--listwise-weight", type=float, default=0.0, help="discard 34 槽的辅助 listwise 交叉熵权重（0=关闭，仅用 masked SmoothL1）")
    ap.add_argument("--listwise-temp", type=float, default=2.0, help="listwise 教师软分布温度：softmax(clamp(gap,-12,0)/temp)")
    ap.add_argument("--riichi-sample-boost", type=float, default=1.0, help="可报听局面的 discard 槽损失加权倍数（1.0=关闭）")
    ap.add_argument("--holdout-frac", type=float, default=0.1)
    ap.add_argument("--eval-every", type=int, default=10)
    ap.add_argument("--seed", type=int, default=42)
    ap.add_argument("--threads", type=int, default=0)
    ap.add_argument("--out-v1", default="../assets/ai/mahjong_nn_koudian.bin")
    ap.add_argument("--out-full", default="../assets/ai/mahjong_nn_koudian_full.bin")
    ap.add_argument("--export-only-from", default="", help="跳过训练：从已有 KDN2 重新导出 v1（自检用）")
    args = ap.parse_args()

    if args.threads > 0:
        torch.set_num_threads(args.threads)
    torch.manual_seed(args.seed)
    np.random.seed(args.seed)

    dev_name = args.device
    if dev_name.startswith("dml"):
        import torch_directml
        idx = int(dev_name.split(":")[1]) if ":" in dev_name else 0
        device = torch_directml.device(idx)
        print("device:", torch_directml.device_name(idx).strip("\x00"))
    else:
        device = torch.device(dev_name)
        print("device:", device)

    weights = [args.w_discard, args.w_riichi, args.w_ankan, args.w_shouminkan]
    print("group weights [discard, riichi, ankan, shouminkan] =", weights)

    # ================= 自回合模型 =================
    self_paths = [p for p in args.data.split(",") if p.strip()]
    raw_all = load_files(self_paths, SELF_DTYPE)
    # 每个文件末尾 holdout_frac 单独切出再拼（保证样本来自不同 seed 段），其余打乱
    tr_parts, ho_parts = [], []
    for p in self_paths:
        r = np.fromfile(p, dtype=SELF_DTYPE)
        tr, ho = split_holdout(r, args.holdout_frac)
        tr_parts.append(tr)
        ho_parts.append(ho)
    tr = np.concatenate(tr_parts) if len(tr_parts) > 1 else tr_parts[0]
    ho = np.concatenate(ho_parts) if len(ho_parts) > 1 else ho_parts[0]
    print(f"self samples: total={raw_all.shape[0]} train={tr.shape[0]} holdout={ho.shape[0]}")
    x_tr, mask_tr, y_tr, v_tr, gap_tr = to_tensors(tr)
    x_ho, mask_ho, y_ho, v_ho, gap_ho = to_tensors(ho)
    group_stats = {}
    for gname, a, b in SELF_GROUPS:
        m = mask_tr[:, a:b]
        cnt = int((m.sum(0) > 0).sum())
        group_stats[gname] = (int(m.sum()), int(m.any(1).sum()))
    print("train group legal-slot totals (slot_count, sample_count):", group_stats)

    self_model = SelfNet(args.h1, args.h2).to(device)
    opt = torch.optim.AdamW(self_model.parameters(), lr=args.lr, weight_decay=args.weight_decay) if args.weight_decay > 0 else torch.optim.Adam(self_model.parameters(), lr=args.lr)
    sched = torch.optim.lr_scheduler.CosineAnnealingLR(opt, T_max=args.epochs, eta_min=args.lr * 0.02) if args.scheduler == "cosine" else None
    perm_x = [torch.tensor(p[0], dtype=torch.long) for p in PERMS["self"]]
    perm_o = [torch.tensor(p[1], dtype=torch.long) for p in PERMS["self"]]

    def self_loss(xb, mb, vb, gb):
        logits, val = self_model(xb)
        target = torch.clamp(gb, min=-GAP_CLIP) / GAP_SCALE
        q = manual_smooth_l1(logits - target)
        loss = torch.zeros((), device=device)
        has_riichi_row = (mb[:, 34:68].sum(dim=1) > 0).float()  # 本样本是否可报听（有 riichi 合法槽）
        for gi, (gname, a, b) in enumerate(SELF_GROUPS):
            mg = mb[:, a:b]
            lgm = q[:, a:b]
            if gi == 0 and args.riichi_sample_boost > 1.0:
                # 可报听局面的 discard 槽加权：这些样本的 discard 目标恒为 -3（远差于报听），加权让模型学会在听牌态压低 discard logits，
                # 直接服务于「报听二态方向一致率」指标（默认 1.0 = 关闭）
                wrow = 1.0 + (args.riichi_sample_boost - 1.0) * has_riichi_row
                wm = mg * wrow.unsqueeze(1)
                denom = wm.sum()
                if float(denom.cpu()) > 0.0:
                    loss = loss + weights[gi] * (lgm * wm).sum() / denom
                continue
            denom = mg.sum()
            if float(denom.cpu()) > 0.0:
                loss = loss + weights[gi] * (lgm * mg).sum() / denom
        if args.listwise_weight > 0.0:
            # 辅助 listwise（仅 discard 34 槽，同 eval 的 argmax/top3 口径）：教师软分布 softmax(clamp(gap,-12,0)/temp)
            mgd = mb[:, 0:34]
            lgd = logits[:, 0:34]
            ggd = torch.clamp(gb[:, 0:34], min=-GAP_CLIP)
            legd = mgd > 0.5
            t = torch.where(legd, ggd / args.listwise_temp, torch.full_like(ggd, -1e9))
            p = torch.softmax(t, dim=1)
            lp = torch.log_softmax(torch.where(legd, lgd, torch.full_like(lgd, -1e9)), dim=1)
            lp = torch.where(legd, lp, torch.zeros_like(lp))
            lw_row = -(p * lp).sum(dim=1)
            hasd = legd.any(dim=1).float()
            lw = (lw_row * hasd).sum() / hasd.sum().clamp_min(1.0)
            loss = loss + args.listwise_weight * lw
        vd = val - vb
        vloss = (vd * vd).mean()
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
                    l, _, _ = self_loss(xa, ma, vba, ga)
                    loss_acc = l if loss_acc is None else loss_acc + l
                loss = loss_acc / float(len(perm_x))
            else:
                xa = xb.to(device)
                ma = mb8.to(device, dtype=torch.float32)
                ga = gb.to(device)
                vba = vb.to(device)
                loss, _, _ = self_loss(xa, ma, vba, ga)
            loss.backward()
            opt.step()
            tot += float(loss.detach().cpu())
            steps += 1
        if sched is not None:
            sched.step()
        msg = f"epoch {ep}/{args.epochs} loss={tot / max(1, steps):.4f} elapsed={time.time() - t0:.1f}s"
        if args.eval_every and (ep % args.eval_every == 0 or ep == args.epochs):
            # 评估用 CPU 上的 float32 模型副本（DirectML 上 .cpu() 不可靠）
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
            msg += f" | discard34_top1={100.0 * d34['hit'] / max(1, d34['n']):.1f}% regret={d34['regret'] / max(1, d34['n']):.2f}"
            msg += f" | riichi_dir agree={100.0 * rd['agree'] / max(1, rd['n']):.1f}% (n={rd['n']}, teacher={rd['teacher_riichi']}, model={rd['model_riichi']})"
        print(msg, flush=True)
    self_cpu = SelfNet(args.h1, args.h2)
    self_cpu.load_state_dict({k: v.detach().cpu() for k, v in self_model.state_dict().items()})

    # ================= 鸣牌模型 =================
    claim_cpu = ClaimNet(args.hc)
    if args.claim_data.strip():
        claim_paths = [p for p in args.claim_data.split(",") if p.strip()]
        ctr_parts, cho_parts = [], []
        for p in claim_paths:
            r = np.fromfile(p, dtype=CLAIM_DTYPE)
            trc, hoc = split_holdout(r, args.holdout_frac)
            ctr_parts.append(trc)
            cho_parts.append(hoc)
        ctr = np.concatenate(ctr_parts) if len(ctr_parts) > 1 else ctr_parts[0]
        cho = np.concatenate(cho_parts) if len(cho_parts) > 1 else cho_parts[0]
        print(f"claim samples: train={ctr.shape[0]} holdout={cho.shape[0]}")
        cx_tr, cm_tr, cy_tr, cv_tr, cg_tr = to_tensors(ctr)
        cx_ho, cm_ho, cy_ho, cv_ho, cg_ho = to_tensors(cho)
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
                vb = cv_tr[b]
                copt.zero_grad()
                if args.suit_aug:
                    loss_acc = None
                    for px, po in zip(cperm_x, cperm_o):
                        logits = claim_cpu(xb[:, px])
                        mb = mb8[:, po].float()
                        target = torch.clamp(gb[:, po], min=-GAP_CLIP) / GAP_SCALE
                        q = manual_smooth_l1(logits - target)
                        l = (q * mb).sum() / mb.sum().clamp_min(1.0)
                        loss_acc = l if loss_acc is None else loss_acc + l
                    loss = loss_acc / float(len(cperm_x))
                else:
                    logits = claim_cpu(xb)
                    mb = mb8.float()
                    target = torch.clamp(gb, min=-GAP_CLIP) / GAP_SCALE
                    q = manual_smooth_l1(logits - target)
                    loss = (q * mb).sum() / mb.sum().clamp_min(1.0)
                loss.backward()
                copt.step()
                tot += float(loss.detach().cpu())
                steps += 1
            if csched is not None:
                csched.step()
            msg = f"claim epoch {ep}/{args.claim_epochs} loss={tot / max(1, steps):.4f} elapsed={time.time() - t1:.1f}s"
            if args.eval_every and (ep % args.eval_every == 0 or ep == args.claim_epochs):
                mc = eval_claim_metrics(claim_cpu, cx_ho, cm_ho, cg_ho, torch.device("cpu"))
                msg += f" | holdout n={mc['n']} top1={100.0 * mc['top1']:.1f}% regret={mc['regret']:.2f} pred={mc['pred_counts']} conf={mc['conf']} opt={mc['opt_counts']} opt_pred={mc['opt_pred']}"
            print(msg, flush=True)

    # ================= 导出 =================
    export_kdn1(self_cpu, args.out_v1)
    size2 = export_kdn2(self_cpu, claim_cpu, args.out_full)
    # 自检：纯 numpy 解析 + 与 torch 前向逐元素比对
    hdr, tens = read_kdn2_numpy(args.out_full)
    print("numpy readback KDN2 header:", hdr)
    xt = x_ho[:16].numpy()
    xc = np.zeros((4, CLAIM_IN), dtype=np.float32)
    if args.claim_data.strip():
        xc = cx_ho[:4].numpy()
    nl, nv, nc = kdn2_forward_numpy(tens, xt, xc)
    with torch.no_grad():
        tl, tv = self_cpu(torch.from_numpy(xt))
        tc = claim_cpu(torch.from_numpy(xc))
    print("numpy vs torch f16-quantized max_abs_diff: self_logits=%.6f value=%.6f claim_logits=%.6f" % (
        float(np.abs(nl - tl.numpy()).max()), float(np.abs(nv - tv.numpy()).max()), float(np.abs(nc - tc.numpy()).max())))
    # 单独复测最终留出指标（CPU）
    mh = eval_self_metrics(self_cpu, x_ho, mask_ho, gap_ho, torch.device("cpu"))
    print("FINAL holdout self:", {k: (v if not isinstance(v, dict) or "n" not in v else v) for k, v in mh.items()})
    if args.claim_data.strip():
        mc = eval_claim_metrics(claim_cpu, cx_ho, cm_ho, cg_ho, torch.device("cpu"))
        print("FINAL holdout claim:", mc)
    print("done. total_s=%d bytes_kdn2=%d" % (int(time.time() - t0), size2))


if __name__ == "__main__":
    main()