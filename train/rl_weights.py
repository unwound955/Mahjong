"""P3 离线 RL 权重（AWAC 风格优势加权）：用终局价值头 V(s) 作基线，给每条自回合样本算优势权重。

A_i = u(rank_i) − E_V[u | s_i]，u = [1.0, 0.25, -0.25, -1.0]（1st..4th）
w_i = exp(clamp(A_i / tau, -clip, clip))，再归一化为均值 1。
输出：每片一个 float32 .npy（与 self shard 行数一一对应，同序），供 train_v3.py --rl-weights-files 使用。
用法：python rl_weights.py --data "data/koudian_v5sp_self_*.bin" --outcome "data/koudian_v5sp_self_*.out" --model data/v7_value.bin --out-prefix data/v7_rlw --tau 0.5 --clip 1.2
"""
import argparse, glob, os, re, struct
import numpy as np
import train_v3 as T

U = np.array([1.0, 0.25, -0.25, -1.0], dtype=np.float32)


def load_value(path):
    with open(path, "rb") as f:
        b = f.read()
    assert b[:4] == b"VALU"
    in_dim, h, out_dim, _ = struct.unpack("<4I", b[4:20])
    off = 20
    def rd(cnt):
        nonlocal off
        a = np.frombuffer(b, dtype=np.float16, count=cnt, offset=off).astype(np.float32)
        off += cnt * 2
        return a
    w1 = rd(h * in_dim).reshape(h, in_dim); b1 = rd(h); w2 = rd(out_dim * h).reshape(out_dim, h); b2 = rd(out_dim)
    return w1, b1, w2, b2


def forward(model, x):
    w1, b1, w2, b2 = model
    hh = np.maximum(0.0, x @ w1.T + b1)
    o = hh @ w2.T + b2
    m = o[:, :4].max(1, keepdims=True)
    p = np.exp(o[:, :4] - m)
    p /= p.sum(1, keepdims=True)
    return p @ U, o[:, 4]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--data", required=True)
    ap.add_argument("--outcome", required=True)
    ap.add_argument("--model", default="data/v7_value.bin")
    ap.add_argument("--out-prefix", default="data/v7_rlw")
    ap.add_argument("--tau", type=float, default=0.5)
    ap.add_argument("--clip", type=float, default=1.2)
    ap.add_argument("--mean-one", type=int, default=1)
    args = ap.parse_args()
    dp = sorted(glob.glob(args.data)); op = sorted(glob.glob(args.outcome))
    assert len(dp) == len(op)
    model = load_value(args.model)
    stats = []
    for d, o in zip(dp, op):
        # 输出编号按文件名里的 shard 编号（避免字典序 "10" < "2" 与训练脚本的数字编号错位）
        mm = re.search(r"_(\d+)\.bin$", os.path.basename(d))
        i = int(mm.group(1)) if mm else len(stats)
        s = np.fromfile(d, dtype=T.SELF_DTYPE)
        od = np.fromfile(o, dtype=T.OUTCOME_DTYPE)
        assert s.shape[0] == od.shape[0]
        x = np.ascontiguousarray(s["feat"]).astype(np.float32)
        ev, _ = forward(model, x)
        u = U[od["rank"].astype(np.int64)]
        adv = u - ev
        w = np.exp(np.clip(adv / args.tau, -args.clip, args.clip)).astype(np.float32)
        if args.mean_one:
            w = w / max(1e-9, float(w.mean()))
        out = f"{args.out_prefix}_{i}.npy"
        np.save(out, w)
        stats.append((w.mean(), w.min(), w.max(), float(adv.std()), float(np.corrcoef(ev, u)[0, 1])))
    a = np.array(stats)
    print(f"shards={len(dp)} mean_w={a[:,0].mean():.3f} min={a[:,1].min():.3f} max={a[:,2].max():.3f} adv_std={a[:,3].mean():.3f} corr(EV,u)={a[:,4].mean():.3f}")


if __name__ == "__main__":
    main()