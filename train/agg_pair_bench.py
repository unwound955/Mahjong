"""汇总配对基准 dump 文件（bench_ai.gd --dump）：每行一手牌对的平均（A/B 的 rank/win/deal/pts）。

用法：
  python agg_pair_bench.py "logs_v6/pair_Bv4_shard*.dump" [--boot 2000] [--label B_vs_v4]
输出：平均差（A−B）+ bootstrap 95% CI；配对后每手牌对已消掉同一牌墙/座位交换方差。
"""
import argparse, glob, sys
import numpy as np


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("pattern")
    ap.add_argument("--boot", type=int, default=2000)
    ap.add_argument("--label", default="")
    ap.add_argument("--seed", type=int, default=20261220)
    args = ap.parse_args()
    paths = sorted(glob.glob(args.pattern))
    if not paths:
        print("no dump files match:", args.pattern, file=sys.stderr)
        sys.exit(1)
    arrs = [np.loadtxt(p, ndmin=2) for p in paths]
    x = np.vstack(arrs)
    n = x.shape[0]
    d_rank = x[:, 0] - x[:, 1]
    d_win = x[:, 2] - x[:, 3]
    d_deal = x[:, 4] - x[:, 5]
    d_pts = x[:, 6] - x[:, 7]
    rng = np.random.default_rng(args.seed)

    def boot_ci(v):
        idx = rng.integers(0, n, size=(args.boot, n))
        means = v[idx].mean(axis=1)
        return np.percentile(means, [2.5, 97.5])

    ci = boot_ci(d_rank)
    ci_win = boot_ci(d_win)
    ci_deal = boot_ci(d_deal)
    ci_pts = boot_ci(d_pts)
    tag = (" [%s]" % args.label) if args.label else ""
    print("=== PAIRED RESULT%s: shards=%d paired-deals=%d (games=%d) ===" % (tag, len(paths), n, n * 2))
    print("avg_rank: A=%.4f B=%.4f | A-B=%+.4f CI[%+.4f, %+.4f] %s" % (
        x[:, 0].mean(), x[:, 1].mean(), d_rank.mean(), ci[0], ci[1],
        "(跨 0 = 噪声)" if ci[0] <= 0.0 <= ci[1] else "(不跨 0)"))
    print("win_rate: A=%.2f%% B=%.2f%% | A-B=%+.2fpp CI[%+.2f, %+.2f] pp %s" % (
        100 * x[:, 2].mean(), 100 * x[:, 3].mean(), 100 * d_win.mean(), 100 * ci_win[0], 100 * ci_win[1],
        "(跨 0)" if ci_win[0] <= 0.0 <= ci_win[1] else "(不跨 0)"))
    print("dealin: A=%.2f%% B=%.2f%% | A-B=%+.2fpp CI[%+.2f, %+.2f] pp %s" % (
        100 * x[:, 4].mean(), 100 * x[:, 5].mean(), 100 * d_deal.mean(), 100 * ci_deal[0], 100 * ci_deal[1],
        "(跨 0)" if ci_deal[0] <= 0.0 <= ci_deal[1] else "(不跨 0)"))
    print("avg_pts: A=%.1f B=%.1f | A-B=%+.1f CI[%+.1f, %+.1f]" % (
        x[:, 6].mean(), x[:, 7].mean(), d_pts.mean(), ci_pts[0], ci_pts[1]))
    hw = (ci[1] - ci[0]) / 2.0
    print("rank CI half-width = %.4f" % hw)


if __name__ == "__main__":
    main()