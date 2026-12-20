"""P5-B 动作级 AWAC 权重：用动作级优势头 QADV 给每条 (s, a) 样本算 A(s, a_chosen)，
w = exp(clamp(A / tau, -clip, clip))，再归一化为均值 1；输出与 self shard 同行数同序的 float32 .npy。
与 rl_weights.py（状态级 u(rank)-V(s)）对照：这里是动作级 A(s,a_chosen)。
用法：python adv_weights.py --data "data/koudian_v5sp_self_*.bin" --qadv data/v8_qadv.bin --out-prefix data/v8_advw --tau 0.10 --clip 1.2
"""
import argparse, glob, os, re, struct
import numpy as np
import train_v3 as T


def load_qadv(path):
    b = open(path, "rb").read()
    assert b[:4] == b"QADV", "not QADV"
    in_dim, h, out_dim, _ = struct.unpack("<4I", b[4:20])
    off = 20
    def rd(cnt):
        nonlocal off
        a = np.frombuffer(b, dtype=np.float16, count=cnt, offset=off).astype(np.float32)
        off += cnt * 2
        return a
    w1 = rd(h * in_dim).reshape(h, in_dim); b1 = rd(h); w2 = rd(out_dim * h).reshape(out_dim, h); b2 = rd(out_dim)
    return w1, b1, w2, b2


def adv_forward(model, x):
    w1, b1, w2, b2 = model
    hh = np.maximum(0.0, x @ w1.T + b1)
    return hh @ w2.T + b2


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--data", required=True)
    ap.add_argument("--qadv", default="data/v8_qadv.bin")
    ap.add_argument("--out-prefix", default="data/v8_advw")
    ap.add_argument("--tau", type=float, default=0.10)
    ap.add_argument("--clip", type=float, default=1.2)
    ap.add_argument("--mean-one", type=int, default=1)
    args = ap.parse_args()
    dp = sorted(glob.glob(args.data))
    model = load_qadv(args.qadv)
    stats = []
    for d in dp:
        mm = re.search(r"_(\d+)\.bin$", os.path.basename(d))
        i = int(mm.group(1)) if mm else len(stats)
        s = np.fromfile(d, dtype=T.SELF_DTYPE)
        x = np.ascontiguousarray(s["feat"]).astype(np.float32)
        act = s["action"].astype(np.int64)
        # 分块前向，控制内存
        adv = np.empty(len(s), dtype=np.float32)
        for st in range(0, len(s), 32768):
            en = min(len(s), st + 32768)
            out = adv_forward(model, x[st:en])
            adv[st:en] = out[np.arange(en - st), act[st:en]]
        w = np.exp(np.clip(adv / args.tau, -args.clip, args.clip)).astype(np.float32)
        if args.mean_one:
            w = w / max(1e-9, float(w.mean()))
        out = f"{args.out_prefix}_{i}.npy"
        np.save(out, w)
        stats.append((w.mean(), w.min(), w.max(), float(adv.std()), float(adv.mean())))
    a = np.array(stats)
    print(f"shards={len(dp)} mean_w={a[:,0].mean():.3f} min={a[:,1].min():.3f} max={a[:,2].max():.3f} adv_std={a[:,3].mean():.4f} adv_mean={a[:,4].mean():+.4f}")


if __name__ == "__main__":
    main()