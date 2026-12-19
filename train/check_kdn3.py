"""检查 KDN3 权重文件（头字段 + 张量形状 + 纯 numpy 前向 sanity）。
用法：.venv\\Scripts\\python.exe check_kdn3.py [path]
"""
import sys, os
import numpy as np
import train_v3 as T


def main():
    path = sys.argv[1] if len(sys.argv) > 1 else os.path.join("..", "assets", "ai", "mahjong_nn_koudian_v3.bin")
    hdr, tens = T.read_kdn3_numpy(path)
    print(f"file: {path} ({os.path.getsize(path)} bytes)")
    print("header:", hdr)
    assert np.isfinite(hdr["dama_bias"]) and abs(hdr["dama_bias"]) <= 10.0, f"bad dama_bias {hdr['dama_bias']}"
    print(f"dama_logit_bias={hdr['dama_bias']:+.3f} (KDN3 header reserved field @36)")
    for k, v in tens.items():
        print(f"  {k:8s} shape={v.shape} f32 absmax={float(np.abs(v).max()):.4f} mean={float(v.mean()):.5f}")
    rng = np.random.default_rng(0)
    xs = rng.standard_normal((2, T.FEAT_DIM)).astype(np.float32)
    xc = rng.standard_normal((2, T.CLAIM_IN)).astype(np.float32)
    l, v, c = T.kdn3_forward_numpy(tens, xs, xc)
    print("forward ok: self_logits", l.shape, "finite=", bool(np.isfinite(l).all()),
          "| value", v.shape, "| claim_logits", c.shape, "finite=", bool(np.isfinite(c).all()))


if __name__ == "__main__":
    main()