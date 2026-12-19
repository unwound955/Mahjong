"""KDN2 权重文件纯 numpy 自检（不依赖 torch）：打印头、各张量 shape/dtype/字节数、总字节数，并做一次 numpy 前向。

用法：.venv\\Scripts\\python.exe check_kdn2.py ../assets/ai/mahjong_nn_koudian_full.bin
"""
import sys
import numpy as np

sys.path.insert(0, __file__.replace("check_kdn2.py", ""))
from train_v2 import read_kdn2_numpy, kdn2_forward_numpy  # noqa: E402


def main():
    path = sys.argv[1] if len(sys.argv) > 1 else "../assets/ai/mahjong_nn_koudian_full.bin"
    hdr, tens = read_kdn2_numpy(path)
    print(f"file: {path}  bytes={hdr['total_bytes']}")
    print("header [version,in_dim,h1,h2,self_out,claim_in,hc,claim_out,reserved] =",
          [hdr[k] for k in ["version", "in_dim", "h1", "h2", "self_out", "claim_in", "hc", "claim_out", "reserved"]])
    body = 0
    for name in ["W1", "b1", "W2", "b2", "W_self", "b_self", "value_w", "value_b", "Wc1", "bc1", "Wc2", "bc2"]:
        a = tens[name]
        body += a.size * 2
        print(f"  {name:8s} shape={str(a.shape):14s} elems={a.size:6d} bytes={a.size * 2:6d} finite={bool(np.isfinite(a).all())} mean={a.mean():+.4f} std={a.std():.4f}")
    print(f"header 40 + body {body} = {40 + body} (file={hdr['total_bytes']}) -> {'OK' if 40 + body == hdr['total_bytes'] else 'MISMATCH'}")
    rng = np.random.default_rng(0)
    xs = rng.standard_normal((3, hdr["in_dim"])).astype(np.float32)
    xc = np.zeros((3, hdr["claim_in"]), dtype=np.float32)
    xc[:, 10] = 1.0
    xc[:, 153 + 5] = 1.0
    xc[:, 153 + 34 + 2] = 1.0
    ls, v, lc = kdn2_forward_numpy(tens, xs, xc)
    print("numpy forward: self_logits", ls.shape, "value", v.shape, "claim_logits", lc.shape, "(all finite:", bool(np.isfinite(ls).all() and np.isfinite(lc).all()), ")")


if __name__ == "__main__":
    main()