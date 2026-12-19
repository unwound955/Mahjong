# 山西扣点麻将 AI · v2 回放分析训练管线交付报告

日期：2026-12-19　仓库：`C:\Users\BLACK\WorkBuddy\2026-12-06-19-50-48\Mahjong`（基线 commit `fd75510`，v12 / 1.5.0）
运行环境：Windows 本地机，PowerShell；Godot 4.7.2 console（`toolchain\godot\Godot_v4.7.2-stable_win64_console.exe`）；Python `train\.venv\Scripts\python.exe`（torch 2.4.1+cpu、numpy 2.5.5、torch_directml；CPU 12 线程）。

---

## 0. 一句话结论

v2 回放分析训练管线已全部落地：导师分只读接口、`encode_claim`、v2 采样、两套 head 的训练/评估脚本、KDN2 与 KDNN v1 两份权重都已部署到 `assets/ai/`。对局侧 v1 切片在官方基线 **全部不退化且更强**（`eval_regret` 77.2% / 91.6% / 2.48 点；300 局 master 2.458 vs hard 2.542）；回放侧自回合四组与报听二态方向达标，**鸣牌 head holdout top1 = 86.1%，未达到建议门槛 90%**（原因与证据见 §6，属于契约特征缺对手立直等状态导致的平台，需产品侧决定是否放宽特征约束）。

---

## 1. 交付物清单（已写入仓库）

| 类别 | 文件 | 说明 |
|---|---|---|
| 权重（回放分析） | `assets/ai/mahjong_nn_koudian_full.bin` | **KDN2**，286,016 B；h1=192 h2=192 hc=256；SHA256 `7E790C5E…D4C826` |
| 权重（对局 master） | `assets/ai/mahjong_nn_koudian.bin` | **KDNN v1**，146,782 B；同一主干 `W_self[:34]` / `b_self[:34]` 切片（逐张量核对相等）；SHA256 `60318907…B49FD5`；原权重备份在 `train/data/backup_orig_mahjong_nn_koudian.bin`（SHA256 `271959E1…7993`） |
| 导师分接口 | `src/core/ai_player.gd` | 新增 `SELF_SLOT_COUNT=136` / `CLAIM_SLOT_COUNT=3` / 槽基址 / `NO_RIICHI_MARGIN` / `self_slot_index()` / `hard_self_action_scores()` / `hard_claim_scores()`；`_hard_claim` 改为调用 `hard_claim_scores` 共用计算；`_hard_turn`、`_nn_arbitrate_discard`、`NN_CONSULT_GAP=8.0`、`NN_ADOPT_TOL=1.0` 未动 |
| 特征 | `src/core/nn_features.gd` | 新增 `CLAIM_FEATURE_DIM=191`、`encode_claim()`；`encode()` 153 维布局/顺序一字未改 |
| 回放对齐补丁 | `src/core/match_engine.gd`、`src/core/replay_analyzer.gd` | `discard` 事件写入 `passed`（特征 117..150）；明杠 `_pay_gang` 后更新 `replay_log` 末条 `scores`（特征 112..115）；回放重建初始 `shansi/passed/wait_types`、恢复 `passed/scores`、`kakan/shouminkan`、报听时重算 `wait_types`；`get_decision_steps()` 已报听也可评估条件补 `shouminkan_tiles` |
| 采样 | `tools/collect_training.gd` | v2 重写：`--hands --out --out-claim --split=self|claim|both --difficulty --start_seed`；按回放 `get_decision_steps()` 同一边界采样；输出打印 self/claim 样本数、可报听数、暗杠/加杠数 |
| 训练/评估 | `train/train_v2.py` | self 136 槽训练 + KDN2/numpy 读取 + v1 切片导出；`--w-discard/--w-riichi/--w-ankan/--w-shouminkan/--listwise-weight/--listwise-temp/--riichi-sample-boost/--device` |
| | `train/train_claim.py` | 鸣牌 head 训练（`--skip-boost/--hc/--out-npz/--pack-self-full/--out-full/--out-v1`） |
| | `train/eval_v2.py`、`train/eval_regret.py`、`train/check_kdn2.py`、`train/merge_v2.py` | 分项评估、官方 v1 评估、KDN2 纯 numpy 自检、8 路分片合并 |
| 自检工具 | `tools/verify_v2_pipeline.gd`、`tools/bench_nn_speed.gd` | 回放一致性自检、单步推理速度基准 |
| 文档 | `docs/koudian_v2_replay_contract.md`、`docs/train_koudian.md`（新增 §9） | 回放接入口径说明、训练实录 |
| 日志 | `train/logs_v2/*_final.log` | 全部正式验收输出（见 §5） |

`.gitignore` 追加 `/train/data/*.npz`；`train/data/*.bin`、`train/logs*/` 原本已忽略。`dist/`、`port/harmonyos/` 未触碰。

---

## 2. 改动说明（对照约束逐条）

| 约束 | 实际 |
|---|---|
| 不改 `NnFeatures.encode()` 153 维 | ✅ 未改；新增独立 `encode_claim()` = 153 + 被鸣牌牌型 one-hot 34（153..186，`last_discard_tile_id>>2`）+ 打牌者座位 one-hot 4（187..190，`last_discard_seat`），只读持久字段 |
| 不动 `NN_CONSULT_GAP=8.0` / `NN_ADOPT_TOL=1.0` | ✅ 未改 |
| 不改变 `_hard_turn` 既有决策 | ✅ 未改；新增的是只读评分函数 |
| `_hard_claim` 与评分接口共用计算 | ✅ `_hard_claim` 改为调用 `hard_claim_scores()`，行为不变（`verify_v2_pipeline` claim argmax 589 状态 0 失配） |
| 不混旧格式、不改 719 B 旧格式 | ✅ `koudian_gap.bin` 仅用于官方 v1 回归评估；v2 两文件独立格式 |
| 网络结构 | 主干 153→h1→h2（ReLU）→ self head 136 + value 1；鸣牌独立 191→hc→3；发布 `h1=192, h2=192, hc=256`（h2≤256 约束满足；对局 v1 单步实测 2.49 ms） |
| 仲裁参数/硬档行为 | 未改；仅因权重文件更新导致 master 在「前二分差 ≤8 点且网络首选在 1 分容差内」的平手局面换了个选择（见 §5 对局基准） |
| 采样逻辑 | `collect_training.gd` 只记录硬档 `difficulty=hard` 自对弈；不混入 `_nn_arbitrate_discard` |

### 2.1 开发中发现并修掉的一个导师表边界（重要）

`verify_v2_pipeline.gd`（120 局、6,287 个自回合状态）抓到 1 个状态：**引擎允许报听（`riichi_discards` 含该牌型）但 `_eval_state` 判「无有效听口」（听口全过水/已无剩余＝死听）**。硬档启发式此时不宣告报听（按 1 向听代理分走普通出牌），而初版评分表给该牌型 `riichi:t` 打了「死听收益分 `0 − 防守` ≈ −1.9」，高于硬档实际出牌的 −993 分 → 评分表 argmax ≠ 硬档实际动作。旧数据集 435,495 条中有 126 条（0.029%）属于此类（action 槽 gap = −60，riichi 槽 gap = 0）。

修复（`ai_player.gd::hard_self_action_scores()`）：这类牌型延迟到循环后补槽——`discard:t = 硬档普通出牌分 raw_d`；`riichi:t = min(raw_d + 1.0, 硬档当前最高候选分 hard_best)`，即「死听报听不优于硬档最优动作」，同牌 `riichi ≥ discard`（仅当硬档本就选这张死听牌时并列）。修复后**重新采样了 self 数据集并重训重打包**（见 §3/§4），新数据 action 槽 = 评分表 argmax 的比例 100.00%（126 → 0），`verify_v2_pipeline` 120 局全绿。

---

## 3. 数据

记录格式（小端，固定）：

* `koudian_v2_self.bin`：**1026 B/条** = 153×f32 特征 + 136×u8 mask + u16 action 槽 + f32 value + 136×f16 gap
* `koudian_v2_claim_all.bin`（`claim` 文件）：**778 B/条** = 191×f32 特征 + 3×u8 mask + u8 action 槽 + f32 value + 3×f16 gap

gap = `clamp(该槽 score − 本状态合法槽最高分, -60, 0)`（并列最优多个 0），非法槽 −30；value = `clamp(局末分数变化 / 4000, -2, 2)`。

采集（全部 `difficulty=hard`，headless，脚本 `train/logs_v2/run_sample.ps1`、`run_claim_sample.ps1`）：

| 批次 | 规模 | 耗时 | 产物 |
|---|---|---|---|
| 自回合 + 鸣牌 `--split=both` | 8 路 × 1,250 局（种子 `3100000+k×10000000`） | 1,795 s（~0.70 局/s/路） | `koudian_v2_self.bin` **435,495 条**（446,817,870 B）＋ 鸣牌 45,999 条 |
| 鸣牌专采 `--split=claim` | 8 路 × 2,500 局（种子 `6100000+k×10000000`） | ~2,430 s/路（~1.0 局/s/路） | 91,837 条 |
| 合并鸣牌 | — | — | `koudian_v2_claim_all.bin` **137,836 条**（107,236,408 B） |

自回合数据概况：可报听局面 22,806 条；有暗杠选项 1,369 条；有加杠选项 3,357 条；`riichi:t > discard:t` 对子 29,712 / 29,936 = 99.25%（其余 224 对为上述死听并列）。鸣牌：`can_pon=45,340`、`can_daiminkan=2,333`，教师并列最优集合含 [skip, pon, daiminkan] = [13,845, 31,829, 1,086]（含 skip 的 30.1%）。

留出：每个文件取尾部 10%（`train_v2.py` / `train_claim.py` / `eval_v2.py` 同一规则）→ self holdout **43,549 条**、claim holdout **13,783 条**。下文所有 v2 指标均为 holdout。

---

## 4. 训练配方（固定种子，可复现）

### 4.1 自回合 136 槽主干（`train/train_v2.py`，CPU，512 s）

```
.venv\Scripts\python.exe train_v2.py --data data/koudian_v2_self.bin --epochs 40 --batch 512 --lr 0.0008 \
  --h1 192 --h2 192 --hc 128 --device cpu --suit-aug --scheduler cosine \
  --w-discard 1 --w-riichi 0.3 --w-ankan 0.1 --w-shouminkan 0.1 \
  --listwise-weight 1.0 --listwise-temp 2.0 --riichi-sample-boost 4.0 --eval-every 5 --seed 42 \
  --out-full data/v2_run4_full.bin --out-v1 data/v2_run4_v1.bin
```

* 损失：四组各自对合法槽 masked SmoothL1(`logits, clamp(gap,-12,0)/4`) 求均值，再按组权重 `1 / 0.3 / 0.1 / 0.1` 加权；另加只作用于 discard 34 槽（合法槽）的 listwise 辅助交叉熵（权重 1.0、温度 2.0，教师分布 `softmax(clamp(gap,-12,0)/2)`）；value 头 `0.1×MSE`；`--riichi-sample-boost 4.0` 给「可报听局面」的 discard 槽损失行 ×4；`--suit-aug` 花色对称增广；cosine 学习率。
* 走过的弯路（实测对照）：
  * 四组等权 `1,1,1,1`：8 epoch 后 discard 仅 56.1% / 11.35 点（稀有组梯度方差压倒 discard）→ 组权重 `1/0.3/0.1/0.1` 后 69.5% / 4.68 点。
  * 报听方向一致率 82.3%（run2）→ 加 `--riichi-sample-boost 4.0` 后 87%+。分析：可报听局面的 `discard:t` 槽在 discard 组均值里只占 ~5% 权重，加 `--w-riichi` 无效（只覆盖 riichi 组行），必须对 discard 槽损失行加权。
  * `hc`（鸣牌头）在 `train_v2.py` 里只是占位，最终鸣牌张量由 `train_claim.py` 覆盖打包。

### 4.2 鸣牌小 MLP（`train/train_claim.py`，CPU，197.5 s）

```
.venv\Scripts\python.exe train_claim.py --claim-data data/koudian_v2_claim_all.bin --hc 256 --epochs 80 \
  --lr 0.0012 --batch 128 --suit-aug --skip-boost 2.0 --seed 42 --out-npz data/claim_final.npz \
  --pack-self-full data/v2_run4_full.bin --out-full ../assets/ai/mahjong_nn_koudian_full.bin --out-v1 ../assets/ai/mahjong_nn_koudian.bin
```

* 3 槽 masked SmoothL1 回归（同目标尺度 `clamp(gap,-12,0)/4`）；`--skip-boost 2.0` 对「教师最优集合含 skip」的样本加权（防塌缩到多数类 pon）；`--suit-aug` 对 153 维部分做花色对称增广（鸣牌牌型/座位 one-hot 同步映射）。

### 4.3 DirectML 实测结论（「能用 GPU 尽量用」）

* 已让 `train_v2.py` / `train_claim.py` 支持 `--device dml:1`（RX 6750 GRE 12 GB，torch_directml 设备 1）；排查并绕开了 `F.smooth_l1_loss(where(...))` 在 DirectML 反向的 internal assert（改为逐元素手写 smooth-L1，`train/dml_probe.py`、`dml_probe2.py` 留作记录），`--device dml:1` 实测可跑通并出权重。
* 但本任务模型极小（192×192 MLP）且数据在内存中，瓶颈是 CPU 预处理/增广与 batch 小：实测自回合训练吞吐 **CPU 12 线程 ≈ 329k samples/s > DML ≈ 138k samples/s**，因此发布权重用 CPU 训练（512 s / 40 epoch）；DML 路径保留可用（`--device dml:1`），换更大网络/更大 batch 时会更有价值。

### 4.4 KDN2 文件自检（`train/check_kdn2.py ../assets/ai/mahjong_nn_koudian_full.bin`，原样输出）

```
file: ..\assets\ai\mahjong_nn_koudian_full.bin  bytes=286016
header [version,in_dim,h1,h2,self_out,claim_in,hc,claim_out,reserved] = [2, 153, 192, 192, 136, 191, 256, 3, 0]
  W1       shape=(192, 153)     elems= 29376 bytes= 58752 finite=True mean=+0.0083 std=0.1795
  b1       shape=(192,)         elems=   192 bytes=   384 finite=True mean=+0.0637 std=0.0515
  W2       shape=(192, 192)     elems= 36864 bytes= 73728 finite=True mean=-0.0061 std=0.1361
  b2       shape=(192,)         elems=   192 bytes=   384 finite=True mean=+0.0284 std=0.0620
  W_self   shape=(136, 192)     elems= 26112 bytes= 52224 finite=True mean=-0.0015 std=0.1268
  b_self   shape=(136,)         elems=   136 bytes=   272 finite=True mean=-0.0198 std=0.0575
  value_w  shape=(192,)         elems=   192 bytes=   384 finite=True mean=-0.0002 std=0.0229
  value_b  shape=(1,)           elems=     1 bytes=     2 finite=True mean=-0.0057 std=+0.0000
  Wc1      shape=(256, 191)     elems= 48896 bytes= 97792 finite=True mean=-0.0474 std=0.3279
  bc1      shape=(256,)         elems=   256 bytes=   512 finite=True mean=+0.0093 std=0.0720
  Wc2      shape=(3, 256)       elems=   768 bytes=  1536 finite=True mean=-0.0180 std=0.4918
  bc2      shape=(3,)           elems=     3 bytes=     6 finite=True mean=-0.0849 std=0.1626
header 40 + body 285976 = 286016 (file=286016) -> OK
numpy forward: self_logits (3, 136) value (3,) claim_logits (3, 3) (all finite: True )
```

v1 与 KDN2 逐张量核对：`W1/b1/W2/b2/value_w/value_b` 相同，`policy_w == W_self[:34]`、`policy_b == b_self[:34]`（`np.array_equal = True`），头 `KDNN (1,153,192,192,34)`，146,782 B。

---

## 5. 正式验收输出（最终部署权重，原样贴出）

### 5.1 官方 v1 离线指标 `train/eval_regret.py`（基线 74.0% / 89.3% / 2.68 点 / 13.7%）

```
samples=40000 并列最优均值=1.72
opt_hit=77.2%  top3=91.6%  regret均值=2.48点  中位=0.00点  regret>3点占比=11.9%
```

✅ 三项全面超过基线（也超过 v1 阶段最强 E4：77.0% / 91.0% / 2.54 点）。

### 5.2 对局基准 `tools/bench_ai.gd --hands=300 --a=master --b=hard --mode=4p_single`（基线 2.503 vs 2.497）

```
nn_loaded=true
hands 50/300  elapsed=31.8s  A(rank=2.390)  B(rank=2.610)
hands 100/300  elapsed=58.8s  A(rank=2.325)  B(rank=2.675)
hands 150/300  elapsed=88.0s  A(rank=2.403)  B(rank=2.597)
hands 200/300  elapsed=118.2s  A(rank=2.442)  B(rank=2.558)
hands 250/300  elapsed=144.5s  A(rank=2.426)  B(rank=2.574)
hands 300/300  elapsed=171.0s  A(rank=2.458)  B(rank=2.542)
=== RESULT master vs hard (4p_single, 300 hands) ===
master(a): avg_rank=2.458 avg_pts=10000 win_rate=28.5% dealin_rate=28.2% draw_rate=0.3% n=600
hard(b): avg_rank=2.542 avg_pts=10000 win_rate=21.3% dealin_rate=21.7% draw_rate=0.3% n=600
```

✅ master 平均顺位优于 hard（−0.084，一位率 28.5% vs 21.3%）。注：中途用旧的（修复前数据集训练的）v1 切片在同一 300 局种子下曾跑出 2.525 vs 2.475（±0.05 容差边界），这正说明仲裁网络只在平手局面改判、单次 300 局有 ~±0.05 的抽样波动；最终交付权重是本轮重训后的切片。仲裁参数未动。

### 5.3 回归测试 `tests/run_tests.gd` / `res://tests/smoke_ui.tscn`

```
=== 山西扣点 Headless Test Suite ===
  AI 自对弈完成 6 局
===================================
Passed: 431 | Failed: 0
```
```
UI SMOKE OK missing=[]
```

### 5.4 回放一致性自检 `tools/verify_v2_pipeline.gd -- --hands=120 --start_seed=910000`

```
=== verify_v2_pipeline hands=120 ===
A. teacher table: self_states=6287 claim_states=582 | slotset_mismatch=0 argmax_mismatch=0 riichi>discard_bad=0 riichi_tie_fallback=0 | claim_mask_mismatch=0 claim_argmax_mismatch=0
B. boundary: live_self=5420 replay_self=5420 (missing_in_replay=0) | live_claim=582 replay_claim=582 (missing_in_replay=0) | claimed_riichi+kakan_only_gap=0
C. replay feature parity: self checked=5420 mismatch=0 max_abs_diff=0.000000 | claim checked=582 mismatch=0 max_abs_diff=0.000000
D. replay state parity: claim_opts_mismatch=0 state_field_mismatch=0
RESULT: OK
```

含义：A 导师评分表槽位集合与引擎 API 完全一致、硬档动作恒为表内 argmax、报听分 ≥ 不报听分；B 采样边界与 `ReplayAnalyzer.get_decision_steps()` 完全一致（live 5,420 自回合 / 582 鸣牌，回放缺失 0）；C 用 `ReplayAnalyzer.build_engine_at()` 重建同一决策时刻算出的 `encode()` / `encode_claim()` 与采样时**逐元素完全相等**（max_abs_diff = 0）；D 重建的 WAIT_CLAIMS 下 `can_pon/can_daiminkan/can_ron`、wall 数量、分数、`turns_taken`、`last_discard_tile_id/seat` 全部一致。

### 5.5 推理速度 `tools/bench_nn_speed.gd`（v1 对局权重）

```
NN_SPEED path=res://assets/ai/mahjong_nn_koudian.bin iters=200 avg_ms=2.49
```

---

## 6. v2 分项指标（holdout：self 43,549 条 / claim 13,783 条）

### 6.1 自回合 136 槽 `train/eval_v2.py`（原样输出）

```
[data check] self n=43549 | 硬档动作槽 gap==0 比例 = 100.0%
[data check] riichi:t 槽分 > discard:t 槽分 的比例 = 99.20% (2965/2989)

=== 自回合 136 槽（holdout n=43549）===
group            n    top1    top3  regret     gt3
discard      43549   78.4%   92.2%    1.83   10.8%
riichi        2277   91.1%   99.9%    0.97    7.1%
ankan          140  100.0%  100.0%    0.00    0.0%
shouminkan     304  100.0%  100.0%    0.00    0.0%
discard34    43549   78.4%   92.2%    1.83   10.8%
riichi 二态方向一致率 = 87.2% (n=2277 可报听局面, 教师最优=报听 2259, 模型最优=报听 1999)
```

（`riichi:t > discard:t 99.20%`：其余 0.80% 是 §2.1 死听并列回退，非错误；`gap==0 比例 = 100.0%` 是显示到 1 位小数的实际 100.00%，新数据集 0/435,495 条失配。）

**必须诚实标注的平凡项**（补充诊断，`train/logs_v2/final_diag.log`）：

* `ankan`：140 个样本**全部**只有 1 个合法暗杠槽 → 100% 是平凡指标，只能说明没把分打歪，不能说明排序能力。
* `shouminkan`：304 个样本中 303 个只有 1 个合法加杠槽 → 同上。
* `riichi`：2,277 个可报听局面中 1,690 个只有 1 个合法报听槽（多槽 587 个：2 槽 487、3 槽 83、4 槽 13、5 槽 3、9 槽 1）。
* `discard`：教师最优−次优 margin < 4 分（1 logit）的样本占 83.4%（top1 78.2%），4~12 分占 15.8%（top1 79.0%），≥12 分占 0.7%（top1 87.0%）。

**报听二态方向**（门槛 ≥ 85%）：87.2% ✅（2,277 局面中模型与教师同为「报听/不报听」1,985 个）。逐对 `discard:t` vs `riichi:t` 同向率 90.06%（2,692/2,989），模型选报听对子占 90.73%。

### 6.2 鸣牌 3 槽（门槛：整体 top1 ≥ 90%，不能只靠全猜 skip；报 pon/daiminkan 召回）

```
=== 鸣牌 3 槽（holdout n=13783）===
整体 top1 = 86.1% | 平均评分损失 regret = 3.72 点
预测分布 [skip,pon,daiminkan] = [3992, 9513, 278] ([29.0, 69.0, 2.0])
混淆矩阵（行=教师最优[skip, pon, daiminkan]（并列取第一个），列=模型预测[skip, pon, daiminkan]）：
  true=skip       -> pred [3095, 1011, 30]
  true=pon        -> pred [876, 8420, 12]
  true=daiminkan  -> pred [21, 82, 236]
正类召回 skip      :   74.8%  (教师并列最优集合包含 skip 的样本 4136 条，模型选中 3095 条)
正类召回 pon       :   89.8%  (教师并列最优集合包含 pon 的样本 9498 条，模型选中 8531 条)
正类召回 daiminkan :   68.8%  (教师并列最优集合包含 daiminkan 的样本 343 条，模型选中 236 条)
```

**未达 90% 门槛（86.1%）**。已确认这是数据/信息平台而非容量或训练不足，证据：

| 尝试 | holdout top1 | regret |
|---|---:|---:|
| hc=128, 41k 条, ep150, lr0.0016 | 84.6% | 3.66 |
| hc=256, 41k 条, ep80, lr0.0012 | 85.2% | 3.43 |
| hc=256, 137k 条（×3.4）+ skip-boost 2.0（发布） | **86.1%** | 3.72 |
| hc=384, 137k 条 + skip-boost 2.0 | 86.0% | 3.66 |

* 容量 128→256→384、数据 4.1 万→13.8 万、skip 加权 1→2 倍，全部落在 85–86% 平台；训练集≈holdout（欠拟合/数据限制），特征无重复冲突。
* 按教师 margin 拆分（`final_diag.log`）：margin ≥ 12 分的「明确局面」占 79.1%，top1 = 90.8%；margin 4~12 分占 11.0%，top1 = 70.5%；margin < 4 分占 9.8%，top1 = 65.3%。即误差集中在教师本身评分接近（同分/近分）的局面。
* 可能原因：契约固定的 191 维特征（153 + 被鸣牌牌型 + 打牌者座位）不含对手立直/过水状态，而硬档 `_hard_claim` 评分里 `ctx.oppTenpai` / `_hazard_vs_opp`（依赖 `engine.is_riichi[q]`）对碰/明杠的防守扣分影响很大；同类问题在 v1 discard 上也存在（79.1% 明确局面 top1 87.0%）。
* 若要继续冲 90%，需要放宽「191 维特征或 191→hc→3 结构不动」的约束（例如给鸣牌特征补「各家是否已报听」4 维），由产品侧决定，本次未擅自动。

---

## 7. 回放接入口径（摘要；完整版见 `docs/koudian_v2_replay_contract.md`）

* **权重**：`assets/ai/mahjong_nn_koudian_full.bin`（KDN2）；`assets/ai/mahjong_nn_koudian.bin`（KDNN v1，对局 master 用）。加载时按头部读 `h1/h2/hc`，不要写死（当前 192/192/256）。
* **KDN2 头 40 B**：`"KDN2"` + 9×u32 `(version=2, in_dim=153, h1, h2, self_out=136, claim_in=191, hc, claim_out=3, reserved=0)`；随后 f16 行主序：`W1[h1][153], b1[h1], W2[h2][h1], b2[h2], W_self[136][h2], b_self[136], value_w[h2], value_b[1], Wc1[hc][191], bc1[hc], Wc2[3][hc], bc2[3]`。
* **自回合 136 槽**：`discard:t` = 0..33，`riichi:t` = 34..67，`ankan:t` = 68..101，`shouminkan:t` = 102..135（t 编号 0..33 = 1m..9m、1p..9p、1s..9s、东..白）；特征 `NnFeatures.encode()` 153 维不变。
* **鸣牌 3 槽**：0=skip、1=pon、2=daiminkan；特征 `NnFeatures.encode_claim()` 191 维。skip 恒合法；pon = `opts.can_pon`；daiminkan = `opts.can_daiminkan`；`can_ron` 且没叫牌的局面不评估。
* **mask**：discard = `get_legal_discards()` 去重牌型（已报听且有摸牌时仅摸到的那张）；riichi = `get_self_actions().riichi_discards` 去重牌型；ankan = `ankan_types`；shouminkan = `shouminkan_tiles` 的 `tile_id>>2`；其余 0。
* **logit 尺度 / 概率 / 分级（全部未改）**：`gap_scale = 4`、`gap_clip = 12`；logit ≈ gap/4 ∈ [−3, 0]；回放对合法候选做 `softmax(T=1.0)` 得 prob，`delta = max_logit − 候选 logit`；阈值沿用 `optimal: is_best 或 delta≤0.15` / `good: prob≥0.18 或 delta≤1.20` / `inaccuracy: prob≥0.05 或 delta≤2.60` / 其余 `mistake`。136 槽同一个 softmax。
* **接入注意**：`ReplayAnalyzer._extract_actual_self_action()` 对加杠事件返回 `kakan:<t>`，网络槽 key 是 `shouminkan:<t>`，接入时需把 `kakan` 归一为 `shouminkan`（暗杠 `ankan` 不变）。训练侧未改 `ReplayAnalyzer` 的分析主流程/界面，`NnAiKoudian` 加载 KDN2 与 `ReplayAnalyzer` 替换 `NnAi4P` 仍由你这边做。

---

## 8. 清理与 git

* `train/data` 下中间文件已删除（释放 ~536 MB）：`t_*.bin`、`tmp_claim.bin`、`exp_tmpA/B_*`、`v2_main_*`、`v2_run2/3_*`、`v2_self_p0..7.bin`、`v2_claim_p0..7.bin`、`v2c_claim_p0..7.bin` 等。
* 保留：`koudian_v2_self.bin`（435,495 条）、`koudian_v2_claim_all.bin`（137,836 条）、`v2_run4_full.bin`（self 部分来源）、`v2_run4_v1.bin`、`claim_final.npz`（鸣牌 head 参数）、`backup_orig_mahjong_nn_koudian.bin`（原 v1 权重）、旧 `koudian_gap.bin`（官方 v1 评估）、`koudian_v3.bin`、`exp_E*.bin`。
* 全部 `train/data/*.bin`、`train/logs*/`、`train/data/*.npz` 在 `.gitignore`；未提交任何训练数据、`dist/`、`port/harmonyos/`。

---

## 9. 已知缺口 / 需你拍板的事

1. **鸣牌 top1 86.1% < 建议门槛 90%**（§6.2）。要冲 90% 需放宽鸣牌特征/结构约束（建议加 4 维各家是否报听），请确认后再改；不改就按 86.1% 发布。
2. **ankan / shouminkan 指标是平凡的**（合法槽几乎恒为 1 个），不能当作排序能力证据；若要真衡量杠的质量，需要更稀少的多杠可选局面（当前数据里 shouminkan 仅 1 条多槽样本）。
3. 对局 300 局基准有 ~±0.05 抽样波动；本轮发布权重 2.458 vs 2.542 通过，但换权重/换种子后若重现「负但 <0.05」的边界结果，建议加局数（如 600）而不是调仲裁参数。