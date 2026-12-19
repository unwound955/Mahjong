"""把 8 路并行采样的 v2 文件校验并按 1026/778 字节边界拼接为两个正式数据集，并打印数据概况。

用法：.venv\\Scripts\\python.exe merge_v2.py
产物：data/koudian_v2_self.bin（1026B/条）、data/koudian_v2_claim.bin（778B/条）
"""
import os
import numpy as np

import train_v2 as T

N_PROC = 8
SELF_OUT = "data/koudian_v2_self.bin"
CLAIM_OUT = "data/koudian_v2_claim.bin"


def merge(kind, dtype, out):
    total = 0
    parts = []
    for k in range(N_PROC):
        p = f"data/v2_{kind}_p{k}.bin"
        sz = os.path.getsize(p)
        rec = sz // dtype.itemsize
        rem = sz - rec * dtype.itemsize
        if rem:
            print(f"  WARN {p}: {rem} trailing bytes truncated")
        arr = np.fromfile(p, dtype=dtype, count=rec)
        parts.append(arr)
        total += rec
    raw = np.concatenate(parts)
    assert raw.shape[0] == total
    raw.tofile(out)
    assert os.path.getsize(out) == total * dtype.itemsize
    print(f"{out}: {total} records, {os.path.getsize(out)} bytes ({dtype.itemsize} B/rec)")
    return raw


def main():
    r = merge("self", T.SELF_DTYPE, SELF_OUT)
    mask, gap, val = r["mask"], r["gap"].astype(np.float32), r["value"]
    print("  self action-slot legal ratio: %.2f%%" % (100.0 * float(np.mean([mask[i][int(r['action'][i])] > 0 for i in range(len(r))]))))
    for gname, a, b in T.SELF_GROUPS:
        cnt = int((mask[:, a:b].sum(1) > 0).sum())
        print(f"  self group {gname:10s}: samples with >=1 legal slot = {cnt}")
    print("  value target: mean=%.3f std=%.3f min=%.2f max=%.2f" % (val.mean(), val.std(), val.min(), val.max()))
    riichi_pairs = 0
    riichi_ok = 0
    for i in range(len(r)):
        if mask[i, 34:68].any():
            for t in np.where((mask[i, 34:68] > 0) & (mask[i, :34] > 0))[0]:
                riichi_pairs += 1
                riichi_ok += int(gap[i, 34 + t] > gap[i, t])
    print(f"  riichi:t > discard:t pairs: {riichi_ok}/{riichi_pairs} = {100.0 * riichi_ok / max(1, riichi_pairs):.2f}%")

    c = merge("claim", T.CLAIM_DTYPE, CLAIM_OUT)
    cmask, cgap = c["mask"], c["gap"].astype(np.float32)
    opt = np.zeros(3, dtype=np.int64)
    first = np.zeros(3, dtype=np.int64)
    for i in range(len(c)):
        legal = cmask[i] > 0
        best = float(cgap[i][legal].max())
        o = [k for k in range(3) if bool(legal[k]) and float(cgap[i][k]) >= best - 1e-6]
        for k in o:
            opt[k] += 1
        first[o[0]] += 1
    print("  claim teacher-optimal-set includes [skip,pon,daiminkan] =", opt.tolist(), " first-argmax =", first.tolist())
    print("  claim can_pon =", int((cmask[:, 1] > 0).sum()), " can_daiminkan =", int((cmask[:, 2] > 0).sum()))


if __name__ == "__main__":
    main()