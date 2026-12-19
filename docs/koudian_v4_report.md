# 扣点 v4：读牌小模型 / 放铳与不报听加权 / 鸣牌扩容 / 对手待牌提示 / CI 基准 / 工程收尾

> 目标：在**不改 v2 契约**（`encode()` 153 / `encode_claim()` 191 / `hard_*`）与 v3 特征契约（`encode_v3()` 325 / `encode_claim_v3()` 363）的前提下，把 v3 报告 §8 与改进清单中的 6 项一次性补齐。训练全程 CPU（未用 ROCm / DML），人类牌谱蒸馏与持续学习由用户自己的牌谱导出功能后续训练，不在本轮范围。

## 1. 六项改进落地对照

| # | 改进项（v3 缺口） | v4 落地 | 产物 |
|---|---|---|---|
| ① | 放铳率偏高、`_opp_tenpai_prob` 为手写公式、无放铳监督 | 新训练一个读牌小模型 **TENP**（46→64 ReLU→35，输出 34 种待牌概率 + 1 听牌 logit，10,586 B）。线上 `WaitInference.danger_table()` 对 3 家对手给出 `tenpai` 概率与 `waits[34]` 待牌分布；`_defense_cost` 新增对**未报听**对手的软威胁项（`tile_point≥minRonPoint` 时 `dp×hazRonHus×mult×def_scale`，`DANGER_DEF_COEF=1.0`）。训练侧 `collect_training.gd` 新增 `--out-tenpai` / `--out-labels`：每个自回合样本对 3 家对手写 46 维特征+34 待牌 mask+1 听牌标签（真手牌 shanten==0 时的真实听口），出牌动作再写 1 字节“是否放铳”标签；`train_v3.py` 按 `--dealin-boost` 给放铳样本加权。模型缺失时 `WaitInference` 自动回退到 v3 启发式公式，行为与 v3 一致。 | `src/core/wait_inference.gd`、`train/train_tenpai.py`、`assets/ai/mahjong_tenpai.bin` |
| ② | 报听/不报听偏保守（教师报听 1106 / 模型 1214，dama 召回低） | KDN3 头第 9 个 u32（原 reserved）改存 f32 **报听 logit 偏置 δ**（`NnAiKoudian.dama_logit_bias()`，`|δ|≤10` 校验，v1/KDN2 为 0）；`_master_turn_slot` 对 136 槽中 `riichi` 槽（34..67）加 δ 后再 argmax（仍受 `NN_ADOPT_TOL=1.0` 与教师分差约束）。采样给 dama 教师动作（教师未报听而可报听的 `discard:t`）按 `--dama-boost` 加权；新增独立脚本 `train/calibrate_dama.py` 扫描 δ 并原地写头。**选优口径改为“两类召回均衡（|rec_riichi−rec_dama| 最小）替代一致率**：因教师 88% 倾向报听，一致率在退化方向反而更高（δ=0 一致率 85.0% 但 dama 召回仅 23.1%），改用均衡口径选 δ。 | `src/core/nn_ai_koudian.gd`、`src/core/ai_player.gd`、`train/calibrate_dama.py` |
| ③ | 鸣牌 22k 样本少、skip 召回 ~48%、大明杠 63%、top1 81.0% < v2 86.1% | 采样扩至 **8 路 both（各 600 局）+ 4 路 claim-only（各 600 局）= 12 路**，鸣牌样本 22k → **33.9k**（留出 3,376）；`train_v3.py` 新增 `--claim-w-skip/pon/daiminkan` 类别加权。 | `train/logs_v4/run_sample_v4.ps1`、`train/train_v3.py` |
| ④ | 对手牌型/待牌只有隐含特征，无显式“下家像清一色/听 3、6 万”输出 | `WaitInference` 公开三类陪玩/调试 API：`analyze_seat(engine, q, perspective)` 返回 `tenpai_prob / wait_probs / wait_types / suit_hint / text`（如“下家 已报听，警戒 3万/6万（偏万色）”）；`AiPlayer.opponent_read(engine, seat)`；`AiPlayer.hint_opponent_waits(engine, seat)`（三句文本提示）。`WaitInference.describe_seat / hint_lines` 亦可用。 | `src/core/wait_inference.gd`、`src/core/ai_player.gd` |
| ⑤ | bench 统计置信度不够、缺报听/副露细项 | `tools/bench_ai.gd` 重写：新增 `--boot`（默认 2000）按局 bootstrap 95% CI（A/B 各自与差值 rank/pts/win%/dealin%，跨 0 标“噪声”）；每座位统计 `riichi/seat-hand`、`calls/seat-hand`、`ankan`、`kakan`。**同时修复旧口径 bug**：旧代码把 `from_player` 无条件当 loser，**自摸也被计成放铳**，导致此前“放铳率 26%”被严重高估。 | `tools/bench_ai.gd` |
| ⑥ | 空桩、ReplayAnalyzer 仍用 NnAi4P、临时脚本、推理耗时 | `_score_placement_context` / `_build_defense_context` 实装；新增 `src/core/kdn3_analyzer.gd`，`replay_analyzer.gd` 的自回合/鸣牌复盘优先走 KDN3（含 dama bias），不可用时回退 NnAi3P/NnAi4P；删除 `tools/_v3_smoke.gd`；刷新 `.godot/global_script_class_cache.cfg`。`WaitInference` 单次前向实测 **0.20 ms**（3 家合计 ≈0.6 ms/步，无卡顿）。 | `src/core/ai_player.gd`、`src/core/kdn3_analyzer.gd`、`src/core/replay_analyzer.gd` |

## 2. 训练数据（v4）

- 采样：12 路并行（0..7 `split=both` 600 局 seed 8300000+k×1e7；8..11 `split=claim` 600 局 seed 9300000+(k−8)×1e7），约 19 分钟。
- 自回合样本 213,252 条（8 个 `.lbl` 各 26.3k–27.0k，放铳正样本共 1,509 条 ≈0.71%）；读牌记录 639,756 条（3 对手/样本，听牌阳性率 13.8%–14.6%）；鸣牌样本约 33,900 条（12 文件）。
- **v4 数据为全新种子**，其留出集比 v3 数据固有更难：同代码在新 `train_v3.py` 下对照（train/logs_v4/parity_*.log）：
  - 旧 v3 数据（不加权）→ discard top1 74.9% / top3 88.9% / regret 3.94 / gt3 14.6%，riichi 89.0%/1.65，claim 81.4%/5.08 —— 基本复现 v3 官方 75.0%/3.83，证明训练代码无回归。
  - v4 数据不加权 → 73.4% / 88.2% / 4.39 / 15.7%，riichi 90.1%/1.66，claim 81.5%/4.73。
  - v4 数据加权（最终 v4_run2）→ 73.0% / 87.9% / 4.60 / 16.2%，riichi 89.4%/1.90，claim 81.6%/5.09。
  - 结论：加权对 top1 的代价约 −0.4pp / regret +0.21，换来 skip 召回 49.5%→58.3%、daiminkan 召回 66%→74.8% 与放铳/不报听监督，属可接受权衡。

## 3. 最终权重与格式

- `assets/ai/mahjong_nn_koudian_v3.bin` = `train/data/v4_run2.bin`（KDN3 440,128 B，SHA256 `8FC632BEFB8D005423B439823DDC96AD82843B45D8CFA0240F4D3BDADF8336E5`，头 reserved 位 f32 = **δ = −1.0**）。`mahjong_nn_koudian.bin`(KDNN v1) 与 `mahjong_nn_koudian_full.bin`(KDN2) 不动。
- `assets/ai/mahjong_tenpai.bin`（TENP 10,586 B，h=64，46→64 ReLU→35，f16 权重）。
- 训练超参（v4_run2）：`--epochs 40 --claim-epochs 60 --batch 512 --claim-batch 256 --lr 0.0008 --h1 192 --h2 192 --hc 256 --device cpu --suit-aug --scheduler cosine --listwise-weight 1.0 --listwise-temp 2.0 --dealin-boost 2.0 --dama-boost 1.5 --claim-w-skip 1.4 --claim-w-pon 1.0 --claim-w-daiminkan 1.8`（315 s）。读牌：`train_tenpai.py --epochs 12 --batch 1024 --lr 0.002 --h 64 --suit-aug`（≈30 s，pos_weight wait=6/tenpai=1）。

> 训练期间修复了一个**加权损失归一化 bug**：旧写法把组内损失再除以合法槽总数，导致组损失量级塌缩（loss 1.94 vs 正常 2.35）；已改为按行权重加权均值，修复后 v3 数据对照复现官方指标。

## 4. 诚实留出集指标（v4_run2，holdout = 各文件末尾 10%）

| 项 | v3 官方（v3 数据） | v4 不加权对照（v4 数据） | **v4_run2 最终（v4 数据，加权）** |
|---|---|---|---|
| discard n / top1 / top3 | 75.0% / 88.7%（n 未记录） | 73.4% / 88.2%（n=21,322） | 73.0% / 87.9%（n=21,322） |
| discard regret / gt3 | 3.83 / 14.5% | 4.39 / 15.7% | 4.60 / 16.2% |
| riichi top1 / regret | 89.9% / 1.39 | 90.1% / 1.66（n=1,263） | 89.4% / 1.90（n=1,263） |
| ankan / shouminkan | 75/75、174/174 | 65/65、169/169 | 65/65、169/169 |
| 报听方向一致率（含 δ） | 83.5%（δ=0） | 86.2%（δ=0） | 85.0%（δ=0）→ 校准后见下 |
| claim n / top1 / regret | 22k 级 / 81.0% / 5.27 | 3,376 / 81.5% / 4.73 | **3,376 / 81.6% / 5.09** |
| claim 召回 skip / pon / daiminkan | ~48% / — / 63% | 49.5% / 91.6% / 66.0% | **58.3% / 87.8% / 74.8%** |

**读牌模型 TENP**（holdout 63,975 条）：tenpai 准确率 98.9%、P 100%、R 92.3%；待牌 top1（预测首选落在真实待牌集合）20.0%、阳性样本平均概率 0.308 vs 阴性 0.187 —— **非报听对手的待牌信号偏弱但非随机**（报听对手的待牌主要由启发式表主导，模型主要贡献在“猜谁可能听牌”）。线上软威胁项因此只在 `tenpai_prob` 高时显著起作用；numpy vs torch 前向一致性 diff 0.0009。

**dama 偏置校准（均衡召回口径）**：扫描 δ∈[−2,2] 后取 δ=−1.0（两类召回 65.0% / 68.7%，bal_acc 66.8%，δ=0 时 93.1% / 23.1%）。这使模型报听次数由 1152 回到约等于教师（1116），保守倾向被纠正；代价是与教师的原始一致率从 85.0% 降到 65.4%，属有意为之。

## 5. 对局验收（v4 权重 + 新代码）

| 检查 | 结果 |
|---|---|
| `tests/run_tests.gd` | **Passed: 445 | Failed: 0**（v3 基线 431 + 新增 14 条：WaitInference 提示/特征/真待牌、Kdn3Analyzer 一致性与概率归一） |
| `tests/smoke_ui.tscn` | `UI SMOKE OK missing=[]` |
| `tools/verify_v3_pipeline.gd --hands=100 --start_seed=920000` | `RESULT: OK`；replay 状态 0 失配、claim_opts 0 失配；master KDN3 5,380 步 0 非法 0 tol_bad；profile-noop 4,938 步 0 失配 |
| `WaitInference.raw_outputs` 单次 | 0.198 ms（×3 家 ≈0.6 ms/步） |
| KDN3 推理（v3 测得） | self 4.26 ms / claim 3.43 ms |

### 5.1 200 局 4p_single 基准（seed 90000，bootstrap 2000 次按局重采样）

| 对局 | avg_rank A / B | A−B rank 95% CI | win% A / B | A−B win% CI | dealin% A / B | A−B dealin CI |
|---|---|---|---|---|---|---|
| master(KDN3 v4) vs hard | **2.435 / 2.565** | [−0.300, +0.045] 跨0 | 26.5 / 22.8 | [−3.0, +10.3] pp 跨0 | 13.5 / 14.8 | [−6.3, +4.0] pp 跨0 |
| master(KDN3 v4) vs hard_v3 | **2.450 / 2.550** | [−0.280, +0.075] 跨0 | 27.3 / 22.5 | [−1.8, +11.5] pp 跨0 | 15.5 / 15.5 | [−5.8, +5.5] pp 跨0 |
| hard_v3 vs hard | **2.458 / 2.543** | [−0.255, +0.085] 跨0 | 28.3 / 21.3 | [+0.3, +13.8] pp **不跨0** | 17.8 / 13.8 | [−1.8, +9.5] pp 跨0 |

细项（每座位每局 hand 数口径）：

| 对局方 | riichi/seat-hand | calls/seat-hand | ankan | kakan |
|---|---|---|---|---|
| master vs hard：master / hard | 0.605 / 0.575 | 0.880 / 0.795 | 0.015 / 0.030 | 0.077 / 0.037 |
| master vs hard_v3：master / hard_v3 | 0.600 / 0.568 | 0.865 / 0.815 | 0.018 / 0.022 | 0.058 / 0.035 |
| hard_v3 vs hard：hard_v3 / hard | 0.583 / 0.547 | 0.800 / 0.762 | 0.028 / 0.018 | 0.055 / 0.055 |

**怎么读这张表（结论先行）**：

1. **排名优势方向一致但 200 局不足以显著**：master 对 hard/hard_v3、hard_v3 对 hard 的 avg_rank 均领先 0.09–0.12，但三组 rank 差值 95% CI 都跨 0（仅 hard_v3 对 hard 的 win% 差值 +7.0pp 刚过显著线）。要证明 2.44 vs 2.56 这类效应需 ≥1000 局。
2. **放铳率并没有“偏高”**：旧 bench 把自摸也记成放铳（`loser=from_player` 无自摸判断），上一轮引用的 26%/26.8% 是错误口径；修正后 master 真实点炮率 13.5%/15.5%，与 hard 的 14.8%/15.5% 持平，没有恶化也没有显著改善。
3. 报听/鸣牌频率：master 比 hard 更常报听（0.60 vs 0.55–0.575）和副露（0.80–0.88 vs 0.76–0.80），符合 dama δ=−1.0 放宽报听、skip 加权后更积极鸣牌的预期。
4. 与 v3 旧日志的 `avg_rank`（master vs hard 2.473、master vs hard_v3 2.467）相比，v4 的 2.435/2.450 方向更好但差异在 CI 噪声内，**不能宣称 v4 比 v3 强**；能确认的是没有变差、且口径更可信。

## 6. 已知局限 / 待办

- TENP 模型对未报听对手的待牌分布判别力弱（pos_p 0.308 vs neg_p 0.187，top1 20%）；它目前更像“听牌倾向检测器 + 启发式待牌表的开关”，要再强需要更多放铳/听牌正样本（本轮正样本仅 1,509 放铳、~88k 听牌阳性）。
- 加权对 KDN3 的 top1 有约 −0.4pp 的代价；若后续更看重打牌准确率，可尝试 `--dealin-boost 1.5 --dama-boost 1.0` 轻权重。
- `hard_v3` 的放铳率（17.8% vs hard 13.8%）有偏高迹象但 CI 跨 0，值得在 1000 局基准里复核。
- 权威对局结论建议用 `--hands=1000`（约 12 分钟/组）复跑三组。

## 7. 复现命令

```powershell
# 1) 采样（12 路并行，约 19 分钟）
pwsh -NoProfile -File train\logs_v4\run_sample_v4.ps1

# 2) 读牌模型（约 30 秒）→ assets/ai/mahjong_tenpai.bin
cd train
.\.venv\Scripts\python.exe train_tenpai.py --data "data/koudian_v4_tenpai_*.bin" --epochs 12 --batch 1024 --lr 0.002 --h 64 --suit-aug --out ..\assets\ai\mahjong_tenpai.bin

# 3) KDN3 训练（CPU，约 5 分钟）→ data/v4_run2.bin
$self = (0..7 | ForEach-Object { "data/koudian_v4_self_$_.bin" }) -join ","
$lbl  = (0..7 | ForEach-Object { "data/koudian_v4_self_$_.lbl" }) -join ","
$clm  = (0..11 | ForEach-Object { "data/koudian_v4_claim_$_.bin" }) -join ","
.\.venv\Scripts\python.exe train_v3.py --data $self --self-labels $lbl --claim-data $clm --epochs 40 --claim-epochs 60 --batch 512 --claim-batch 256 --lr 0.0008 --h1 192 --h2 192 --hc 256 --device cpu --suit-aug --scheduler cosine --listwise-weight 1.0 --listwise-temp 2.0 --dealin-boost 2.0 --dama-boost 1.5 --claim-w-skip 1.4 --claim-w-pon 1.0 --claim-w-daiminkan 1.8 --eval-every 5 --out data/v4_run2.bin

# 4) 报听偏置校准并写头（均衡召回口径，预期 δ=-1.0）
.\.venv\Scripts\python.exe calibrate_dama.py --model data\v4_run2.bin --data $self --criterion equal --write
.\.venv\Scripts\python.exe check_kdn3.py data\v4_run2.bin

# 5) 部署（旧 v1 / KDN2 不动）
Copy-Item data\v4_run2.bin ..\assets\ai\mahjong_nn_koudian_v3.bin -Force
cd ..

# 6) 验收
godot --headless --path . --script tests/run_tests.gd
godot --headless --path . res://tests/smoke_ui.tscn
godot --headless --path . --script tools/verify_v3_pipeline.gd -- --hands=100 --start_seed=920000
pwsh -NoProfile -File train\logs_v4\run_bench_v4.ps1
```