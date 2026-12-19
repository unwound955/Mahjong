"""山西扣点神经网络训练（CPU / DirectML 通用）

基线用法（与 v3 复现完全一致）：
  .venv\\Scripts\\python.exe train_policy.py --data data/koudian_gap.bin --epochs 20 --batch 512 --lr 0.0008 `
      --h1 192 --h2 192 --device cpu --out data/koudian_v3.bin

改进向可选参数（默认全部关闭，不传即与基线行为逐字节一致）：
  --suit-aug                 训练时按万/筒/条三种花色随机置换做对称增广（×6 等价数据量）
  --loss combo|listwise      在 SmoothL1 回归之外追加 listwise softmax 蒸馏（教师评分差为软目标）
  --listwise-weight / --listwise-temp / --reg-weight
  --scheduler cosine         余弦退火学习率
  --weight-decay              AdamW 权重衰减（默认 0 = Adam）
  --holdout-tail N           把文件末尾 N 条（按整局连续）留作诚实留出集，不参与训练与选型
  --eval-every K             每 K 个 epoch 打印官方口径（前 4 万条）与留出集口径指标
  --ema 0.999                权重 EMA（导出 EMA 权重）
"""
import argparse, os, struct, time
from pathlib import Path
import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F

FEAT_DIM = 153
OUT_DIM = 34
GAP_SENTINEL = -30.0
DTYPE = np.dtype([
    ("feat", "<f4", (FEAT_DIM,)),
    ("mask", "u1", (OUT_DIM,)),
    ("action", "u1"),
    ("value", "<f4"),
    ("gap", "<f2", (OUT_DIM,)),
])
assert DTYPE.itemsize == 719, DTYPE.itemsize

# ---- 花色置换对称增广的索引表 ----
# 特征布局：手牌 0..33 / 可见 34..67 / 副露 68..101 / 过胡 117..150（各含 3 个 9 张数牌块 + 7 张字牌）
# 输出 0..33 同构。三种数牌花色（万/筒/条）在朔州规则下完全等价（算点只看点数、番型不分花色），可任意置换。
_TILE_BLOCK_BASES = [0, 34, 68, 117]
_TILE_BASES_OUT = [0]


def _suit_perms():
    out = []
    for perm in ((0, 1, 2), (0, 2, 1), (1, 0, 2), (1, 2, 0), (2, 0, 1), (2, 1, 0)):
        m34 = list(range(34))
        m34[27:34] = list(range(27, 34))
        for new_s, old_s in enumerate(perm):
            for r in range(9):
                m34[new_s * 9 + r] = old_s * 9 + r
        m153 = list(range(FEAT_DIM))
        for b in _TILE_BLOCK_BASES:
            for t in range(34):
                m153[b + t] = b + m34[t]
        out.append((m153, m34))
    return out


SUIT_PERMS = _suit_perms()


def load_data(path):
    raw = np.fromfile(path, dtype=DTYPE)
    x = torch.from_numpy(raw["feat"].astype(np.float32))
    mask = torch.from_numpy(raw["mask"].astype(np.float32))
    y = torch.from_numpy(raw["action"].astype(np.int64))
    v = torch.from_numpy(raw["value"].astype(np.float32))
    gap = torch.from_numpy(raw["gap"].astype(np.float32))
    return x, mask, y, v, gap


class PolicyNet(nn.Module):
    def __init__(self, h1=128, h2=128):
        super().__init__()
        self.fc1 = nn.Linear(FEAT_DIM, h1)
        self.fc2 = nn.Linear(h1, h2)
        self.policy = nn.Linear(h2, OUT_DIM)
        self.value = nn.Linear(h2, 1)

    def forward(self, x):
        h = F.relu(self.fc1(x))
        h = F.relu(self.fc2(h))
        return self.policy(h), self.value(h).squeeze(-1)


def export_bin(model, path):
    h1 = model.fc1.out_features
    h2 = model.fc2.out_features
    tensors = [
        model.fc1.weight.detach().cpu().numpy(),
        model.fc1.bias.detach().cpu().numpy(),
        model.fc2.weight.detach().cpu().numpy(),
        model.fc2.bias.detach().cpu().numpy(),
        model.policy.weight.detach().cpu().numpy(),
        model.policy.bias.detach().cpu().numpy(),
        model.value.weight.detach().cpu().numpy(),
        model.value.bias.detach().cpu().numpy(),
    ]
    Path(path).parent.mkdir(parents=True, exist_ok=True)
    with open(path, "wb") as f:
        f.write(b"KDNN")
        f.write(struct.pack("<5I", 1, FEAT_DIM, h1, h2, OUT_DIM))
        for t in tensors:
            f.write(np.ascontiguousarray(t, dtype="<f2").tobytes())
    print(f"exported {path} ({os.path.getsize(path)} bytes)")


@torch.no_grad()
def eval_metrics(model, x, mask, gap, device, batch=4096):
    """与 eval_regret.py 同口径：opt_hit / top3 / regret 均值 / regret>3 占比"""
    model.eval()
    n = x.shape[0]
    hit = 0
    top3 = 0
    regret_sum = 0.0
    regret_list = []
    for i in range(0, n, batch):
        xb = x[i:i + batch].to(device)
        logits, _ = model(xb)
        logits = logits.cpu()
        mb = mask[i:i + batch]
        gb = gap[i:i + batch]
        legal = mb > 0.5
        pred = torch.where(legal, logits, torch.full_like(logits, -1e9))
        pick = pred.argmax(1)
        chosen = gb.gather(1, pick[:, None]).squeeze(1)
        best = torch.where(legal, gb, torch.full_like(gb, -1e9)).max(1).values
        hit += int(torch.isclose(chosen, best).sum())
        k = min(3, pred.shape[1])
        idx3 = pred.topk(k, dim=1).indices
        top3 += int((gb.gather(1, idx3) == best[:, None]).any(dim=1).sum())
        reg = (best - chosen)
        regret_list.append(reg.numpy())
        regret_sum += float(reg.sum())
    reg = np.concatenate(regret_list)
    return {
        "opt_hit": 100.0 * hit / n,
        "top3": 100.0 * top3 / n,
        "regret": regret_sum / n,
        "gt3": 100.0 * float((reg > 3).mean()),
    }


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--data", default="data/koudian_hard.bin")
    ap.add_argument("--epochs", type=int, default=8)
    ap.add_argument("--batch", type=int, default=256)
    ap.add_argument("--lr", type=float, default=1e-3)
    ap.add_argument("--h1", type=int, default=128)
    ap.add_argument("--h2", type=int, default=128)
    ap.add_argument("--value-weight", type=float, default=0.1)
    ap.add_argument("--gap-scale", type=float, default=4.0, help="评分差除以该系数作为回归目标，控制 logits 量级")
    ap.add_argument("--gap-clip", type=float, default=12.0, help="评分差下限（低于此值一律视作同样差，避免远端噪声主导损失）")
    ap.add_argument("--device", default="dml:1")
    ap.add_argument("--out", default="../assets/ai/mahjong_nn_koudian.bin")
    ap.add_argument("--max-samples", type=int, default=0)
    ap.add_argument("--seed", type=int, default=42)
    # ---- 改进向可选参数（默认关闭，保持基线复现）----
    ap.add_argument("--suit-aug", action="store_true")
    ap.add_argument("--loss", choices=["smooth_l1", "combo", "listwise"], default="smooth_l1")
    ap.add_argument("--reg-weight", type=float, default=1.0)
    ap.add_argument("--listwise-weight", type=float, default=1.0)
    ap.add_argument("--listwise-temp", type=float, default=2.0)
    ap.add_argument("--scheduler", choices=["none", "cosine"], default="none")
    ap.add_argument("--weight-decay", type=float, default=0.0)
    ap.add_argument("--holdout-tail", type=int, default=0)
    ap.add_argument("--eval-every", type=int, default=0)
    ap.add_argument("--ema", type=float, default=0.0)
    ap.add_argument("--threads", type=int, default=0)
    args = ap.parse_args()

    if args.threads > 0:
        torch.set_num_threads(args.threads)
    torch.manual_seed(args.seed)
    np.random.seed(args.seed)
    x, mask, y, v, gap = load_data(args.data)
    if args.max_samples and x.shape[0] > args.max_samples:
        idx = torch.randperm(x.shape[0])[: args.max_samples]
        x, mask, y, v, gap = x[idx], mask[idx], y[idx], v[idx], gap[idx]
    n = x.shape[0]
    print(f"loaded samples={n} from {args.data}")

    dev_name = args.device
    if dev_name.startswith("dml"):
        import torch_directml
        idx = int(dev_name.split(":")[1]) if ":" in dev_name else 0
        device = torch_directml.device(idx)
        print("device:", torch_directml.device_name(idx).strip("\x00"))
    else:
        device = torch.device(dev_name)

    # 官方口径评估集（前 4 万条，与 eval_regret.py 默认一致）与诚实留出集（文件末尾 holdout_tail 条，按整局连续）
    official_n = min(40000, n)
    official_slice = (x[:official_n], mask[:official_n], gap[:official_n])
    holdout_slice = None
    if args.holdout_tail > 0:
        ho = min(args.holdout_tail, n - 1)
        holdout_slice = (x[n - ho:], mask[n - ho:], gap[n - ho:])
        pool_n = n - ho
    else:
        pool_n = n

    perm = torch.randperm(pool_n, generator=torch.Generator().manual_seed(args.seed))
    val_n = max(1, pool_n // 20)
    val_idx, tr_idx = perm[:val_n], perm[val_n:]
    model = PolicyNet(args.h1, args.h2)
    ema_model = None
    if args.ema > 0.0:
        import copy
        ema_model = copy.deepcopy(model)
    model = model.to(device)
    if args.weight_decay > 0.0:
        opt = torch.optim.AdamW(model.parameters(), lr=args.lr, weight_decay=args.weight_decay)
    else:
        opt = torch.optim.Adam(model.parameters(), lr=args.lr)
    sched = None
    if args.scheduler == "cosine":
        sched = torch.optim.lr_scheduler.CosineAnnealingLR(opt, T_max=args.epochs, eta_min=args.lr * 0.02)

    perm_x = [torch.tensor(p[0], dtype=torch.long) for p in SUIT_PERMS]
    perm_out = [torch.tensor(p[1], dtype=torch.long) for p in SUIT_PERMS]

    def to_dev(a):
        return a.to(device)

    def batch_loss(xb, mb, vb, gb):
        logits, val = model(xb)
        legal = mb > 0.5
        target = torch.clamp(gb, min=-args.gap_clip) / args.gap_scale
        diff = torch.where(legal, logits - target, torch.zeros_like(logits))
        reg = F.smooth_l1_loss(diff, torch.zeros_like(diff), reduction="none")
        reg_loss = (reg * legal).sum() / legal.sum().clamp_min(1.0)
        val_loss = F.mse_loss(val, vb)
        loss = args.reg_weight * reg_loss if args.loss != "listwise" else torch.zeros((), device=logits.device)
        if args.loss in ("combo", "listwise"):
            # listwise：教师评分差 -> 合法动作上的软分布 softmax(gap/τ)，让学生 logits 的 log_softmax 去拟合
            t = torch.where(legal, torch.clamp(gb, min=-args.gap_clip) / args.listwise_temp, torch.full_like(gb, -1e9))
            p = torch.softmax(t, dim=1)
            logp = torch.log_softmax(torch.where(legal, logits, torch.full_like(logits, -1e9)), dim=1)
            logp = torch.where(legal, logp, torch.zeros_like(logp))
            lw = -(p * logp).sum(dim=1).mean()
            loss = loss + args.listwise_weight * lw
        loss = loss + args.value_weight * val_loss
        return loss, reg_loss, val_loss

    t0 = time.time()
    for ep in range(1, args.epochs + 1):
        model.train()
        order = tr_idx[torch.randperm(len(tr_idx))]
        tot_loss = 0.0
        steps = 0
        for i in range(0, len(order), args.batch):
            b = order[i:i + args.batch]
            xb, mb, yb, vb, gb = x[b], mask[b], y[b], v[b], gap[b]
            if args.suit_aug:
                # 每个样本独立随机取 6 种花色置换之一（按组批量置换，6 种全做一遍最省事）
                loss_acc = 0.0
                for px, po in zip(perm_x, perm_out):
                    xa = to_dev(xb[:, px])
                    ma = to_dev(mb[:, po])
                    ga = to_dev(gb[:, po])
                    vba = to_dev(vb)
                    l, _, _ = batch_loss(xa, ma, vba, ga)
                    loss_acc = loss_acc + l
                loss = loss_acc / float(len(perm_x))
                opt.zero_grad()
                loss.backward()
                opt.step()
                if ema_model is not None:
                    with torch.no_grad():
                        for pe, p in zip(ema_model.parameters(), model.parameters()):
                            pe.mul_(args.ema).add_(p.detach().cpu() * (1.0 - args.ema))
            else:
                xb, mb, yb, vb, gb = to_dev(xb), to_dev(mb), to_dev(yb), to_dev(vb), to_dev(gb)
                loss, _, _ = batch_loss(xb, mb, vb, gb)
                opt.zero_grad()
                loss.backward()
                opt.step()
                if ema_model is not None:
                    with torch.no_grad():
                        for pe, p in zip(ema_model.parameters(), model.parameters()):
                            pe.mul_(args.ema).add_(p.detach().cpu() * (1.0 - args.ema))
            tot_loss += float(loss.detach().cpu())
            steps += 1
        if sched is not None:
            sched.step()
        # 验证
        model.eval()
        with torch.no_grad():
            correct = 0
            tot = 0
            top3 = 0
            reg_err = 0.0
            for i in range(0, val_idx.numel(), 1024):
                b = val_idx[i:i + 1024]
                xb, mb, gb = to_dev(x[b]), to_dev(mask[b]), to_dev(gap[b])
                logits, _ = model(xb)
                leg = mb > 0.5
                tgt_best = torch.where(leg, gb, torch.full_like(gb, -1e4)).argmax(dim=1)
                pred = torch.where(leg, logits, torch.full_like(logits, -1e9))
                pred_best = pred.argmax(dim=1)
                correct += int((pred_best.cpu() == tgt_best.cpu()).sum())
                k = min(3, pred.shape[1])
                idx3 = pred.topk(k, dim=1).indices
                top3 += int((idx3 == tgt_best.unsqueeze(1)).any(dim=1).sum())
                reg_err += float((torch.abs(pred - torch.clamp(gb, min=-args.gap_clip) / args.gap_scale) * leg).sum().cpu())
                tot += b.numel()
            denom = max(1.0, float(torch.clamp(mask[val_idx], 0, 1).sum()))
            msg = f"epoch {ep}/{args.epochs} loss={tot_loss/max(1,steps):.4f} top1={correct/max(1,tot):.4f} top3={top3/max(1,tot):.4f} mae={reg_err/denom:.3f} elapsed={time.time()-t0:.1f}s"
            if args.eval_every and (ep % args.eval_every == 0 or ep == args.epochs):
                mo = eval_metrics(model, *official_slice, device)
                msg += f" | official opt_hit={mo['opt_hit']:.1f}% top3={mo['top3']:.1f}% regret={mo['regret']:.2f} gt3={mo['gt3']:.1f}%"
                if holdout_slice is not None:
                    mh = eval_metrics(model, *holdout_slice, device)
                    msg += f" | holdout opt_hit={mh['opt_hit']:.1f}% top3={mh['top3']:.1f}% regret={mh['regret']:.2f} gt3={mh['gt3']:.1f}%"
            print(msg, flush=True)
    if ema_model is not None:
        print("using EMA weights for export")
        export_bin(ema_model, args.out)
    else:
        export_bin(model, args.out)


if __name__ == "__main__":
    main()