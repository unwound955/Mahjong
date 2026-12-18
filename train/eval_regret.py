"""评估导出的 KDNN 权重（纯 numpy，无需 torch 模型对象）
用法：
  .venv\\Scripts\\python.exe eval_regret.py --data data/koudian_gap.bin --model ../assets/ai/mahjong_nn_koudian.bin
指标：
  opt_hit  网络选中的牌型落在教师最优集合里的比例（教师评分差为 0 即并列最优）
  regret   相对教师最优的平均评分损失（点，越小越好）
  top3     教师最优集合是否有交集于网络前三
"""
import argparse
import numpy as np

FEAT_DIM = 153
OUT_DIM = 34
DTYPE = np.dtype([
    ("feat", "<f4", (FEAT_DIM,)),
    ("mask", "u1", (OUT_DIM,)),
    ("action", "u1"),
    ("value", "<f4"),
    ("gap", "<f2", (OUT_DIM,)),
])


def load_bin(path):
    raw = open(path, "rb").read()
    assert raw[:4] == b"KDNN", raw[:4]
    version, in_dim, h1, h2, out_dim = np.frombuffer(raw[4:24], dtype="<u4")
    off = 24

    def take(shape):
        nonlocal off
        n = int(np.prod(shape))
        arr = np.frombuffer(raw[off:off + n * 2], dtype="<f2").astype(np.float32).reshape(shape)
        off += n * 2
        return arr

    p = {
        "w1": take((h1, in_dim)), "b1": take((h1,)),
        "w2": take((h2, h1)), "b2": take((h2,)),
        "wp": take((out_dim, h2)), "bp": take((out_dim,)),
    }
    return p


def forward(p, x):
    a1 = np.maximum(p["w1"] @ x.T + p["b1"][:, None], 0.0)
    a2 = np.maximum(p["w2"] @ a1 + p["b2"][:, None], 0.0)
    return (p["wp"] @ a2 + p["bp"][:, None]).T


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--data", default="data/koudian_gap.bin")
    ap.add_argument("--model", default="../assets/ai/mahjong_nn_koudian.bin")
    ap.add_argument("--limit", type=int, default=40000)
    args = ap.parse_args()

    raw = np.fromfile(args.data, dtype=DTYPE)
    if args.limit and len(raw) > args.limit:
        raw = raw[: args.limit]
    x = raw["feat"].astype(np.float32)
    mask = raw["mask"].astype(bool)
    gap = raw["gap"].astype(np.float32)

    p = load_bin(args.model)
    logits = forward(p, x)
    logits = np.where(mask, logits, -1e9)
    pick = logits.argmax(1)

    chosen_gap = gap[np.arange(len(x)), pick]
    best_gap = np.where(mask, gap, -1e9).max(1)
    opt_hit = np.isclose(chosen_gap, best_gap)
    regret = best_gap - chosen_gap

    # top3 里是否包含某个最优牌型
    k = 3
    idx3 = np.argsort(-logits, axis=1)[:, :k]
    top3_hit = np.array([bool(np.isclose(gap[i, idx3[i]], best_gap[i]).any()) for i in range(len(x))])

    # 教师最优并列数
    ties = (np.isclose(gap, best_gap[:, None]) & mask).sum(1)

    print(f"samples={len(x)} 并列最优均值={ties.mean():.2f}")
    print(f"opt_hit={opt_hit.mean()*100:.1f}%  top3={top3_hit.mean()*100:.1f}%  "
          f"regret均值={regret.mean():.2f}点  中位={np.median(regret):.2f}点  "
          f"regret>3点占比={(regret > 3).mean()*100:.1f}%")


if __name__ == "__main__":
    main()