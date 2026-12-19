# 山西扣点 AI v5 自博弈实验报告（master 自博弈 + 整局结果加权 + 混旧数据重训）

> 日期：2026-12-19　范围：仅「自博弈采样 → 结果加权/筛选训练 → δ 校准 → 离线评估 → 1000 局基准门禁」，不涉及 v2/v3 契约、不涉及 TENP/DANG 重训、不做 ROCm、不 git commit。
> 工作脚本与日志：`train/logs_v5/`；数据：`train/data/koudian_v5sp_*`、`v5sp_A.bin`、`v5sp_B.bin`。

## 0. 结论先行

| 项 | 结论 |
|---|---|
| 门禁：B（自博弈 + 30% v4 混训）vs hard | 2.457 : 2.543，CI [−0.163, −0.009]，**显著优于 hard** |
| 门禁：B vs hard_v3 | 2.441 : 2.559，CI [−0.199, −0.041]，**显著优于 hard_v3**，放铳率显著更低（13.3% vs 16.1%） |
| 门禁：B vs v4 快照 | 2.489 : 2.511，点估计优 0.022，但 CI [−0.099, +0.055] **跨 0，未达统计显著** |
| B vs v4 增补 | v4 快照 vs hard 同口径基线 2.470 : 2.531（CI [−0.142, +0.017] 跨 0），B 对 hard 的领先幅度大于 v4 |
| 部署决策 | 按门禁「或至少不明显变差、如实说明」条款**部署 B** 到 `assets/ai/mahjong_nn_koudian_v3.bin`（SHA256 `3188396B…D466`，δ=−0.6）；v4 快照保留 `train/data/v5_bc_init.bin` / `v4_deployed_backup.bin` 可一键回滚。**若要求「vs v4 必须显著」的严格口径，本轮按失败处理并回滚。** |
| A（纯自博弈 + 结果加权） | **不部署**：vs hard / vs v4 的 rank 差 CI 均跨 0，放铳率点估计偏高（15.6% vs 13.8%），离线 claim skip 召回 40.2% 明显退化 |
| 回归 | tests 469/0、smoke `UI SMOKE OK missing=[]`、verify_v3_pipeline `--hands=100 --start_seed=920000` → 见 §7 |

## 1. 实验设计

- **自博弈采样**（`train/logs_v5/run_sample_v5.ps1`）：4 个座位全部走 `master`（部署中的 v4 KDN3 + δ=−1.0 + 线上同一套仲裁路径，`profiles` 自动关为 null），`--split=both --ver=3 --difficulty=master --opponents=master,master,master,master`，新种子段 `13000000 + k×10^7`。
- **整局结果 sidecar**：`collect_training.gd` 新增 `--out-outcome/--out-claim-outcome`，每条样本写 12 字节 `<I hand_id, B seat, B rank0(0=第1名..3=第4名), B winner, B dealin, f pts`（rank 按 `m.scores`，与 `bench_ai.gd` 同口径）。不改 v2/v3 契约与 self/claim 二进制格式（`encode_v3` 325 / `encode_claim_v3` 363 / KDN3 头不变），v4 格式完全兼容。
- **训练**（`train/logs_v5/run_train_v5sp.ps1` → `train/train_v3.py`）：新增 `--outcome-mode=none|weight|filter|both`、`--rank-weights`（默认 `1.5,1.0,0.6,0.3`）、`--filter-max-rank`（默认 2，只筛 train 不筛 holdout）、`--mix-old-ratio`、`--old-data/--old-self-labels/--old-claim-data`。行权重 = 结果权重 × 放铳 boost(2.0) × 关键点 boost(1.25) × dama boost(1.5)；混旧按权重比例 `scale = r/(1−r) × W_new/W_old`（旧数据作为全量训练行参与，含其原留出尾段；旧 claim 同比例夹权）。**所有损失（listwise / value / claim）均按行加权后再除有效权重和，未复犯按槽总数相除的归一化 bug。**
- **A/B 两组**（超参沿用 v4_run2：epochs 40 / claim-epochs 60 / batch 512 / claim-batch 256 / lr 0.0008 / h 192,192,256 / cpu / suit-aug / cosine / listwise-weight 1.0 / temp 2.0 / dealin-boost 2.0 / keypoint-boost 1.25 / dama-boost 1.5 / claim-w 1.4,1.0,1.8 / holdout 0.1）：
  - **A** = 纯自博弈 + `--outcome-mode weight`；**B** = 自博弈 + 30% v4 旧数据（`--mix-old-ratio 0.3`，防漂移）。
  - 训练前把当时部署的 v4 权重备份为 `train/data/v5_bc_init.bin`（SHA256 `8FC632BE…3E5`），采样期间未改部署文件；备用槽（`preload_alt` / `master_alt`）与 `bench_ai.gd --a_path/--b_path` 只读不写部署件。
- **δ 校准**：`calibrate_dama.py --criterion equal --write` 按均衡召回口径重扫并写头。
- **评估**：离线用 `train/eval_v5sp.py`（统一 numpy 口径、读头部 δ）；主指标是 1000 局基准（seed 90000，bootstrap 2000 CI，`run_bench1000_v5sp.ps1`，6 进程并行）。

## 2. 数据量

| 项 | 数值 |
|---|---|
| 自博弈局数 | 12 路 × 350 = **4,200 局**（`hands_done` 4,200，`won_hands` 4,134 / 98.4%） |
| 耗时 | 单路 980.7–1031.7 s（0.34–0.36 hands/s），12 路并行总墙钟约 17 分钟；**未做 GDExtension 加速，本轮未要求** |
| 样本数 | self **182,275** 行（train 164,053 + holdout 18,222）、claim **18,991** 行（train 17,098 + holdout 1,893） |
| 放铳标签 | **1,513** 行（0.83%，与线上真实点炮率一致） |
| 关键点样本 | 65,307 行（35.8%） |
| 报听选择 | dama_choice 3,211 / riichi_choice 9,678（dama 占可报听决策 24.9%） |
| 样本名次分布 | [42,598, 46,881, 46,302, 46,494] = 23.4% / 25.7% / 25.4% / 25.5%（基本均衡，略偏 1 名） |
| 文件 | `koudian_v5sp_self_0..11.bin/.lbl/.out` 共 312,419,350 B；`koudian_v5sp_claim_0..11.bin/.out` 共 27,840,806 B |
| TENP/DANG | 本轮不采、不重训（`: `--out-tenpai` 留空） |

## 3. 训练与 δ 校准

| 组 | 训练行 | 有效权重和 mean_w | claim 行 | 耗时 | δ（equal 口径） | 校准后 rec_riichi / rec_dama / agree |
|---|---|---|---|---|---|---|
| A | 164,053（rank [38,312, 42,284, 41,683, 41,774]） | 150,917.9 / 0.920 | 17,098 | 296 s | **−0.5** | 68.9% / 69.0% / 69.0% |
| B | 377,305（新 164,053 + 旧 213,252，旧行 scale 0.2998） | 215,597.0（新 150,917.9 + 旧 64,679.1） | 50,907（新 17,098 + 旧 33,809，scale 0.1821） | 686 s | **−0.6** | 67.6% / 64.8% / 66.9%（bal 66.2，macroF1 63.0） |

- 训练前/中 δ：A 初值 δ=−0.5（agree 69.0%）；B 初值 δ=−1.0（agree 67.2%）→ 校准写头 δ=−0.6。B 在 δ=0 时 agree 73.7% 但 rec_dama 仅 39.9%，均衡口径选 −0.6。
- `check_kdn3.py`：A/B 均 440,128 B、12 张量 f32 范围正常、forward finite。
- 权重 SHA256：A `DD6F53AB501CBCAF6DEE2743163DBE57AB9849D54CC9ADA5CE979293EC4A10F9`；B `3188396BBDFD2EADE596832E1BC12C04D5B100B8FA75044A948DCAD79CE9D466`。

## 4. 离线评估（统一 numpy 口径，头部 δ 生效）

**注意口径**：v4 老指标来自 v4 自身留出集；自博弈状态分布完全不同（v4 模型在新留出集 top1 只有 56.3%，远低于其旧留出集 72.9%），**离线数字只作参考，主指标是对局**。

### 4.1 新自博弈留出集（n_self=18,222，n_claim=1,893）

| 模型 | discard top1 | top3 | regret | gt3 | riichi top1 | riichi_dir agree / rec_r / rec_d | claim top1 | claim regret | claim recall skip/pon/daiminkan |
|---|---|---|---|---|---|---|---|---|---|
| v4 快照（δ−1.0） | 56.3% | 82.2% | 6.59 | 21.1% | 85.7% | 67.6 / 70.0 / 61.2 | 83.7% | 4.45 | 53.6 / 92.5 / 76.9 |
| A（δ−0.5） | 58.3% | 83.8% | 6.42 | 20.1% | 86.3% | 69.0 / 68.9 / 69.0 | 79.5% | 6.22 | 40.2 / 91.4 / 76.9 |
| B（δ−0.6） | **59.8%** | **85.2%** | **4.64** | **16.8%** | **87.4%** | 66.9 / 67.6 / 64.8 | 83.6% | 4.56 | 53.4 / 92.2 / 80.0 |

### 4.2 v4 旧留出集（n_self=21,322，n_claim=3,376，参考对照）

| 模型 | discard top1 | top3 | regret | gt3 | riichi top1 | riichi_dir rec_r / rec_d | claim top1 | claim regret | claim recall skip/pon/daiminkan |
|---|---|---|---|---|---|---|---|---|---|
| v4 快照（δ−1.0） | 72.9% | 87.9% | 4.61 | 16.2% | 89.4% | 65.0 / 68.7 | 81.6% | 5.09 | 58.3 / 89.8 / 75.7 |
| A（δ−0.5） | 72.8% | 88.3% | 4.61 | 16.2% | 90.9% | — | 77.1% | 6.79 | 42.4 / 90.3 / 72.8 |
| B（δ−0.6） | **75.4%** | **89.4%** | **3.37** | **13.8%** | **91.4%** | 67.2 / 62.6 | **84.2%** | **3.83** | **61.9** / 91.9 / 76.7 |

要点：**B 在两套留出集上 discard 与 claim 的 top1/regret 均一致优于 v4**；A 纯自博弈在 claim skip 召回（40.2 vs 53.6）和旧留出集 dama 口径上明显退化——自博弈数据把鸣牌/报听先验带偏，混 30% 旧数据可拉回。

## 5. 1000 局基准（seed 90000，bootstrap 2000 CI）

> 运行方式：主档 `master` 固定为当时部署的 v4 快照；`--a_path` 走备用槽加载新权重，因此 **A 侧（alt）为被测新权重/快照，差值 = A − B，负值 = 新权重 avg_rank 更低（更好）**。6 组并行约 20 分钟。日志：`train/logs_v5/bench1000_*.log`。

| 组（A=alt / B=主档） | A avg_rank | B avg_rank | rank 差 CI（95%） | 显著？ | win% A vs B（CI） | dealin% A vs B（CI） | 备注 |
|---|---|---|---|---|---|---|---|
| **B vs hard** | **2.457** | 2.543 | [−0.163, −0.009] | **是，B 优** | 26.5 vs 22.6 ([+0.8,+6.9]) | 14.0 vs 14.4 ([−2.6,+2.0]) | riichi 0.581 vs calls 0.849；pts 10001 vs 9999 |
| **B vs hard_v3** | **2.441** | 2.559 | [−0.199, −0.041] | **是，B 优** | 27.0 vs 22.4 ([+1.5,+7.7]) | **13.3 vs 16.1 ([−5.2,−0.5])** | dealin 显著更低；riichi 0.590 / calls 0.871 |
| **B vs v4 快照** | **2.489** | 2.511 | [−0.099, **+0.055**] | **否（跨 0）** | 25.1 vs 24.2 ([−2.1,+3.8]) | 14.6 vs 14.7 ([−2.5,+2.3]) | pts 10000 vs 10000 ([−1,+2])；kakan 0.067 vs 0.045；riichi 0.580 vs 0.582；calls 0.851 vs 0.849 |
| v4 快照 vs hard（基线） | 2.470 | 2.531 | [−0.142, +0.017] | 否（跨 0） | 25.6 vs 23.6 ([−1.1,+5.1]) | 13.4 vs 14.9 ([−3.8,+0.9]) | 同口径基线 |
| A vs hard | 2.477 | 2.523 | [−0.120, +0.032] | 否（跨 0） | 26.6 vs 22.8 ([+0.5,+6.9]) | 15.6 vs 13.8 ([−0.6,+4.2]) | A 放铳点估计偏高 |
| A vs v4 快照 | 2.494 | 2.506 | [−0.094, +0.067] | 否（跨 0） | 24.4 vs 24.8 | 13.8 vs 15.1 ([−3.9,+0.9]) | 与 B vs v4 同向但幅度更小 |

参考（上一轮同 seed）：v4 vs hard 2.479:2.521 CI [−0.124,+0.037]；v4 vs hard_v3 2.458:2.542 CI [−0.161,−0.003]。

## 6. 门禁判定、部署与回滚

- **判定**：B vs hard 显著优（CI 不跨 0）；B vs hard_v3 显著优；**B vs v4 快照 CI 跨 0，未达统计显著**，仅点估计优 0.022 且离线两套留出集一致优、胜率/放铳持平。
- **处理**：用户门禁原文为「CI 不跨 0 且方向为正（**或至少不明显变差，需如实说明**）」。B 相对 v4 未出现显著变差（点估计优、无指标显著退化），相对 hard/hard_v3 显著变好，故按后者条款**部署 B**，并在本报告与汇报中明示「vs v4 未达显著」。
- **部署**：`Copy-Item train\data\v5sp_B.bin assets\ai\mahjong_nn_koudian_v3.bin -Force` → SHA256 `3188396BBDFD2EADE596832E1BC12C04D5B100B8FA75044A948DCAD79CE9D466`（440,128 B，δ=−0.6）。
- **回滚**：`Copy-Item train\data\v5_bc_init.bin assets\ai\mahjong_nn_koudian_v3.bin -Force`（v4 快照，SHA256 `8FC632BE…3E5`）。
- **A 不部署原因**：① 对局指标无显著改善（vs hard、vs v4 CI 全跨 0）；② 放铳率点估计偏高（15.6% vs 13.8%）；③ 离线 claim skip 召回 40.2%（v4 53.6%）、旧留出集 dama 口径弱。纯自博弈把鸣牌/防守先验带漂，符合「混旧数据防漂移」的预期。

### 6.1 为什么 B vs v4 没有显著 & 失败/噪声分析

1. **样本量与噪声地板**：1000 局 rank 差的标准误约 0.05，95% CI 半宽约 ±0.10；要稳定检出 0.02–0.05 的 rank 改善需要约 1–3 万局/组。本轮 1000 局对「同源混训的微调权重」分辨率不足，CI 跨 0 是预期内的统计功效问题，不代表 B 变差。
2. **奖励信用分配粗**：整局 rank 对同一局内约 43 条 self 样本共享同一权重，前期决策与最终名次的因果链弱，rank 加权噪声大；且自博弈样本中放铳仅 0.83%，结果信号主要集中在少数局。
3. **自博弈分布偏移**：新留出集对 v4 自身仅 56.3% top1（旧留出集 72.9%），说明自博弈状态更难、教师一致性天然更低，蒸馏上限受限；A 组实验证实不加旧数据会同时伤 claim skip 召回与放铳表现。
4. **指标本质**：离线 top1/regret 的一致提升不等比例转化为 4 人 rank——对手池里 hard/hard_v3 的强度差本身就在 0.05–0.10 量级，天花板效应明显。
5. **改进方向（未做，供后续）**：扩大基准到 5000–10000 局以降低 CI 半宽；把结果权重做「局内折扣」（离终局越近权重越高）或改用终局名次的优势回归；只对 rank 1/2 局做 filter 对照；开启 DANG 防守入口并联合评估。

## 7. 回归验收

| 项 | 结果 | 日志 |
|---|---|---|
| `tests/run_tests.gd` | **Passed: 469 / Failed: 0** | `train/logs_v5/tests_v5sp.log` |
| `tests/smoke_ui.tscn` | **UI SMOKE OK missing=[]** | `train/logs_v5/smoke_v5sp.log` |
| `tools/verify_v3_pipeline.gd --hands=100 --start_seed=920000` | 见下方（已部署 B 权重下运行） | `train/logs_v5/verify_v5sp.log` |
| bench_ai 备用槽冒烟 | 4 局 v4 vs v4 快照，alt_nn_loaded=true / is_alt_kdn3=true，RESULT 标题 `master[alt]` | `train/logs_v5/bench_alt_smoke.log` |

**verify_v3_pipeline（已部署 B 权重下，100 局，`train/logs_v5/verify_v5sp.log`）：`RESULT: OK`** —— teacher 5042 self / 474 claim 状态 slotset/argmax mismatch 全 0；boundary live=replay（self 4438、claim 474，missing=0）；replay 特征一致性 4438+474 检查 max_abs_diff=0；master KDN3 5,526 步 illegal=0 tol_bad=0 skipped=0；profile-noop 5,042 步 mismatch=0。

## 8. 文件清单

- 代码：`src/core/nn_ai_koudian.gd`（`_alt_*` 备用权重槽 / `preload_alt` / `predict_logits_alt` / `predict_claim_logits_alt`）、`src/core/ai_player.gd`（`master_alt` 档位）、`tools/bench_ai.gd`（`--a_path`/`--b_path`）、`tools/collect_training.gd`（`--opponents`/`--profiles`/`--out-outcome`/`--out-claim-outcome` + `hands_done/won_hands/rank_hist/sample_rank_hist/outcome_records` 统计）、`train/train_v3.py`（outcome 加权/筛选/混旧）。
- 新增脚本：`train/eval_v5sp.py`；`train/logs_v5/run_sample_v5.ps1`（旧教师多样化脚本备份 `run_sample_v5_hardv3_teacher.ps1.bak`）、`run_train_v5sp.ps1`、`run_bench1000_v5sp.ps1`。
- 数据：`train/data/koudian_v5sp_self_0..11.bin/.lbl/.out`、`koudian_v5sp_claim_0..11.bin/.out`、`v5sp_A.bin`、`v5sp_B.bin`、`v5_bc_init.bin`、`v4_deployed_backup.bin`。
- 日志：`train/logs_v5/sample_sp_0..11.log/.err`、`train_v5sp_A.log`、`train_v5sp_B.log`、`calib_v5sp_A.log`、`calib_v5sp_B.log`、`bench1000_v5spA_vs_hard.log`、`bench1000_v5spA_vs_v4.log`、`bench1000_v5spB_vs_hard.log`、`bench1000_v5spB_vs_hardv3.log`、`bench1000_v5spB_vs_v4.log`、`bench1000_v4_vs_hard.log`、`tests_v5sp.log`、`smoke_v5sp.log`、`verify_v5sp.log`。

## 9. 复现命令

```powershell
cd C:\Users\BLACK\WorkBuddy\2026-12-06-19-50-48\Mahjong
$godot = "C:\Users\BLACK\WorkBuddy\2026-12-06-19-50-48\toolchain\godot\Godot_v4.7.2-stable_win64_console.exe"

# 1) 自博弈采样（12 路并行 × 350 局）
pwsh -NoProfile -File train\logs_v5\run_sample_v5.ps1
# 单路模板：
# & $godot --headless --path . --script tools/collect_training.gd -- --hands=350 --seed=13000000 --mode=4p_single --ver=3 --split=both --difficulty=master --opponents=master,master,master,master --out=train/data/koudian_v5sp_self_0.bin --out-labels=train/data/koudian_v5sp_self_0.lbl --out-claim=train/data/koudian_v5sp_claim_0.bin --out-outcome=train/data/koudian_v5sp_self_0.out --out-claim-outcome=train/data/koudian_v5sp_claim_0.out

# 2) 训练 A / B（在 train 目录、venv 下）
cd train
.\.venv\Scripts\python.exe train_v3.py --data data/koudian_v5sp_self_0.bin ... data/koudian_v5sp_self_11.bin --labels data/koudian_v5sp_self_0.lbl ... --claim-data data/koudian_v5sp_claim_0.bin ... --outcome-mode weight --rank-weights 1.5,1.0,0.6,0.3 --outcome-files data/koudian_v5sp_self_0.out ... --claim-outcome-files data/koudian_v5sp_claim_0.out ... --epochs 40 --claim-epochs 60 --batch 512 --claim-batch 256 --lr 0.0008 --h 192,192,256 --device cpu --suit-aug --cosine --listwise-weight 1.0 --temp 2.0 --dealin-boost 2.0 --keypoint-boost 1.25 --dama-boost 1.5 --claim-w-skip 1.4 --claim-w-pon 1.0 --claim-w-daiminkan 1.8 --holdout 0.1 --out data/v5sp_A.bin
# B 同 A，另加：
#   --mix-old-ratio 0.3 --old-data data/koudian_v4_self_0.bin ... --old-self-labels data/koudian_v4_self_0.lbl ... --old-claim-data data/koudian_v4_claim_0.bin ... --out data/v5sp_B.bin
# （完整参数见 train/logs_v5/run_train_v5sp.ps1）

# 3) δ 校准（均衡召回口径）
.\.venv\Scripts\python.exe calibrate_dama.py --model data/v5sp_B.bin --data "data/koudian_v5sp_self_*.bin" --criterion equal --write

# 4) 离线评估
.\.venv\Scripts\python.exe eval_v5sp.py --model data/v5sp_B.bin --data "data/koudian_v5sp_self_*.bin" --claim-data "data/koudian_v5sp_claim_*.bin" --tag B

# 5) 1000 局基准（6 组并行，主档 v4 快照 + alt 加载被测权重；详见 run_bench1000_v5sp.ps1）
pwsh -NoProfile -File train\logs_v5\run_bench1000_v5sp.ps1
# 单组模板：
# & $godot --headless --path . --script tools/bench_ai.gd -- --hands=1000 --a=master --a_path=res://train/data/v5sp_B.bin --b=hard --mode=4p_single --seed=90000 --boot=2000

cd ..
# 6) 部署 / 回滚
Copy-Item train\data\v5sp_B.bin assets\ai\mahjong_nn_koudian_v3.bin -Force
# Copy-Item train\data\v5_bc_init.bin assets\ai\mahjong_nn_koudian_v3.bin -Force
```

```powershell
# 7) 回归验收
& $godot --headless --path . --script tests/run_tests.gd
& $godot --headless --path . res://tests/smoke_ui.tscn
& $godot --headless --path . --script tools/verify_v3_pipeline.gd -- --hands=100 --start_seed=920000
```