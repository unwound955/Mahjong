"""山西扣点神经网络训练（DirectML / CPU 通用）
用法：
  .venv\\Scripts\\python.exe train_policy.py --data data/koudian_hard.bin --epochs 8 --out ../assets/ai/mahjong_nn_koudian.bin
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
    args = ap.parse_args()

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

    perm = torch.randperm(n, generator=torch.Generator().manual_seed(args.seed))
    val_n = max(1, n // 20)
    val_idx, tr_idx = perm[:val_n], perm[val_n:]
    model = PolicyNet(args.h1, args.h2).to(device)
    opt = torch.optim.Adam(model.parameters(), lr=args.lr)

    def to_dev(a):
        return a.to(device)

    t0 = time.time()
    for ep in range(1, args.epochs + 1):
        model.train()
        order = tr_idx[torch.randperm(len(tr_idx))]
        tot_loss = 0.0
        steps = 0
        for i in range(0, len(order), args.batch):
            b = order[i:i + args.batch]
            xb, mb, yb, vb, gb = to_dev(x[b]), to_dev(mask[b]), to_dev(y[b]), to_dev(v[b]), to_dev(gap[b])
            logits, val = model(xb)
            # 只回归"手里有的牌型"的教师评分差，非法牌型用 mask 排除
            legal = mb > 0.5
            target = torch.clamp(gb, min=-args.gap_clip) / args.gap_scale
            diff = torch.where(legal, logits - target, torch.zeros_like(logits))
            reg = F.smooth_l1_loss(diff, torch.zeros_like(diff), reduction="none")
            reg_loss = (reg * legal).sum() / legal.sum().clamp_min(1.0)
            val_loss = F.mse_loss(val, vb)
            loss = reg_loss + args.value_weight * val_loss
            opt.zero_grad()
            loss.backward()
            opt.step()
            tot_loss += float(loss.detach().cpu())
            steps += 1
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
                # 教师最优牌型 = 评分差最大者
                tgt_best = torch.where(leg, gb, torch.full_like(gb, -1e4)).argmax(dim=1)
                pred = torch.where(leg, logits, torch.full_like(logits, -1e9))
                pred_best = pred.argmax(dim=1)
                correct += int((pred_best.cpu() == tgt_best.cpu()).sum())
                # top-3 命中：教师最优牌型是否落在网络前三
                k = min(3, pred.shape[1])
                idx3 = pred.topk(k, dim=1).indices
                top3 += int((idx3 == tgt_best.unsqueeze(1)).any(dim=1).sum())
                reg_err += float((torch.abs(pred - torch.clamp(gb, min=-args.gap_clip) / args.gap_scale) * leg).sum().cpu())
                tot += b.numel()
            denom = max(1.0, float(torch.clamp(mask[val_idx], 0, 1).sum()))
            print(f"epoch {ep}/{args.epochs} loss={tot_loss/max(1,steps):.4f} top1={correct/max(1,tot):.4f} top3={top3/max(1,tot):.4f} mae={reg_err/denom:.3f} elapsed={time.time()-t0:.1f}s", flush=True)
    export_bin(model, args.out)


if __name__ == "__main__":
    main()