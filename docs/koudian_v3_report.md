# 扣点 v3：态势感知 / 读牌软威胁 / 真实「不报听」/ 顺位管理 / 陪玩层 / master 全动作 NN 仲裁闭环

> 后续版本（读牌小模型、放铳加权、dama 校准、鸣牌扩容、对手待牌提示、CI 基准、工程收尾）见 `docs/koudian_v4_report.md`；`assets/ai/mahjong_nn_koudian_v3.bin` 自 v4 起已替换为 v4 权重（本文 §4/§6 的 v3 指标为历史记录）。

> 目标：在**不改 v2 契约**（`encode()` 153 维、`encode_claim()` 191 维、`hard_self_action_scores`、`hard_claim_scores`、`_hard_turn`/`_hard_claim` 在 `profile=null` 时的既有行为逐位/数值不变）的前提下，补齐上一轮列出的能力缺口（持续学习/人类牌谱蒸馏由你自己的牌谱记录导出功能后续训练，不在本轮范围内）。

## 1. 能力对照

| 能力 | v2 状态 | v3 落地 |
|---|---|---|
| ① 读牌 / 对手听口推断 | 仅硬档 `_hazard_vs_opp` 对**已报听**对手用粗放铳概率表 | `_opp_tenpai_prob(q)`：已报听=1.0；未报听按牌河张数 `clamp((n-5)/16, 0, 0.60) + 0.11×副露数`，近 4 张手切中张(3..7)≥2 张 +0.10，4 副露=0.85 → 进入 `_tenpai_equity` 威胁折损 `1 − 0.10×ΣoppProb`、`_deferred_tenpai_equity` 存活率 `clamp(1−0.10×ΣoppProb, 0.55, 1)`；三家对手的报听/牌河张数/宣言牌位置/摸切数/牌河 34 型/副露与杠型全部进入 `encode_v3` 特征 |
| ② 网络进入对局决策闭环 | master 只在硬档前二分差≤8 时对 34 种出牌做仲裁；报听/杠/鸣牌不走网络 | `master` 档在 KDN3 在场时改走 `_master_turn_slot` / `_master_claim_v3`：v3 教师 136 槽（discard/riichi/ankan/shouminkan）评分打底，网络对 136 槽 argmax，网络首选与教师最高分差 ≤ `NN_ADOPT_TOL`(1.0) 才采纳；鸣牌 3 槽同口径 |
| ③ 报听时机 / 真实「不报听」价值 | 可报听牌型的 `discard:t` 被钉成 −1000 代理分，硬档必然报听（死听才回退） | `_deferred_tenpai_equity`：保持听牌观望一巡，枚举下一巡摸牌 x 与切牌 d，在「摸切报听（原听口）」与「切牌改听更优听口」间取优（`pT/pR` 按剩余摸牌数缩放、乘对手软威胁存活率）；`v3_self_action_scores` 输出成对 `riichi:t = 立即报听期望 − 报听口径防守` 与 `discard:t = 观望期望 − 未报听口径防守（包胡×3）`，真实可比；死听（听口全过水/无剩余）`riichi:t = 不报听分 − 1.0` 严格劣于不报听 |
| ④ 分数 / 顺位管理 | `_score_placement_context` 为空桩 | `_score_situation`：`leadNorm = clamp((my − max_other)/4000, −1, 1)`，`defMult = 1 + 0.35×leadNorm` 乘入 v3 `defScale`（领先更保守、落后更积极）；顺位 one-hot / 分差 / 均分差进特征；保留 `_score_placement_context` 空桩不动旧接口 |
| ⑤ 前瞻 / 搜索 | 无 | v3 先做**解析式一巡前瞻**（`_deferred_tenpai_equity`）+ 软威胁听牌期望；完整 rollout / MCTS / CFR 因 `MatchEngine` 无快照/深拷贝、成本过高，本轮**明确不做**（可在后续训练框架里升级） |
| ⑥ 陪玩体验层 | 角色 `ai_profile` 的 `profile` 参数从未使用 | `_active_profile` 识别角色 `ai_profile`（`call_tendency / defense_bias / flush_weight / dama_bias / riichi_aggression` + 可选 `temperature / blunder_rate / blunder_temp`）：`defense_bias` 缩放防守系数、`flush_weight` 调清一色偏好、`call_tendency` 调鸣牌加分、`dama_bias / riichi_aggression` 重选报听 vs 不报听、`temperature / blunder_rate` 做温度采样与拟人失误；**默认权重（0.45/0.50/0.30/0.20/0.60）与 `profile=null` 逐位一致**（verify 5104 步 0 失配） |
| ⑦ 人类牌谱蒸馏 / 持续学习 | 预留 | 你已预留牌谱记录导出功能，后续自行导出再训练（v3 采样/训练格式已固定，可直接复用 `train_v3.py` 同构管线） |

## 2. 特征与权重格式（KDN3）

- `NnFeatures.encode_v3()`：**325 维** = 153 基础块（与 v2 逐元素一致）+ 三家对手块（相对座次下家/对家/上家，各 43 维：已报听、牌河张数/30、报听宣言牌位置、摸切数、牌河 34 牌型/4、副露组数、碰/明杠/暗杠/加杠组数）+ 自己 34 维「切该牌后允许报听」mask + 向听/8 + 顺位 one-hot(4) + 与最高对手分差 + 与对手均分差 + 已报听对手数/3 + 累计杠数/4。只读回放可重建字段（不读 `tenpai_turn` / `turn_seat` 等）。
- `NnFeatures.encode_claim_v3()`：**363 维** = 325 + 被鸣牌牌型 one-hot(34) + 打牌者座位 one-hot(4)。
- `assets/ai/mahjong_nn_koudian_v3.bin`（KDN3）：`magic "KDN3"` + `<9I (3, 325, 192, 192, 136, 363, 256, 3, 0)` + 12 个 f16 张量 `W1[h1][325], b1, W2[h2][h1], b2, W_self[136][h2], b_self, value_w, value_b, Wc1[256][363], bc1, Wc2[3][256], bc2`，共 **440,128 B**，SHA256 `06195F15E6764DB6DDC9761AE4E913AF8787581656176940A7BD17ABAC586AC0`。
- `NnAiKoudian` 现在支持三种格式：`KDNN` v1（旧 34 牌型出牌网）、`KDN2`（`mahjong_nn_koudian_full.bin`，v2 回放分析用，保持不动）、`KDN3`（v3 对局网）。`is_loaded()` 缺省优先加载 v3（存在时），否则回退旧 `mahjong_nn_koudian.bin`（v1）；`is_kdn3()` / `loaded_version()` / `predict_claim_logits()` 已补齐。
- 旧权重 `mahjong_nn_koudian.bin`（v1）与 `mahjong_nn_koudian_full.bin`（KDN2）**未改动**，v2 回放契约与 `eval_regret.py` 继续有效。

## 3. 训练数据与训练

- 采样：`tools/collect_training.gd --ver=3`（自对弈四家 `hard_v3` 教师，8 路并行，每路 600 局，种子 `8100000 + k×10^7`），总耗时约 18 分钟（每路约 1100s，0.54–0.58 局/秒）。
- 样本：自回合 **210,540** 条（1714 B/条：325×f32 + 136 mask + u16 槽位 + f32 价值 + 136×f16 评分差；train 189,490 / 各文件末尾 10% 诚实留出 21,050）；鸣牌 **22,194** 条（1466 B/条：363×f32 + 3 mask + u8 槽位 + f32 价值 + 3×f16；train 19,979 / 留出 2,215）。
- 教师「不报听」占比：采样日志 `dama_choice=1,891` vs `riichi_choice=10,813`（可报听选择的 14.9% 主动选不报听）；留出集可报听样本 1,293 条里教师最优=不报听 187 条（14.5%）。
- 训练：`train/train_v3.py`，CPU，h1=h2=192、hc=256，batch 512/256，lr 0.0008（鸣牌头 2×），cosine，花色对称增广 ×6（置换块：手牌/可见/自己副露/过水/三家牌河/可报听 mask + 鸣牌特征被鸣牌牌型），136 槽全局 listwise（权重 1.0，温度 2.0）+ 分组 masked smooth-L1 + 价值头 0.1；去掉 v2 的 `riichi_sample_boost` 假设。40 epochs（273s）+ 60 claim epochs（22s），总计 **295s**。
- 训练稳定无过拟合：epoch 35 与 epoch 40 留出指标持平（discard top1 75.0%，riichi top1 89.9%）。

## 4. 诚实留出集指标（KDN3，holdout = 各文件末尾 10%）

| 组 | n | top1 | top3 | regret（评分点） | gt3 |
|---|---|---|---|---|---|
| discard（前 34 槽，v1 口径） | 21,050 | **75.0%** | 88.7% | 3.83 | 14.5% |
| riichi（34..67） | 1,293 | **89.9%** | 99.8% | 1.39 | 8.3% |
| ankan（68..101） | 75 | **100.0%** | 100.0% | 0.00 | 0.0% |
| shouminkan（102..135） | 174 | **100.0%** | 100.0% | 0.00 | 0.0% |
| 报听二态方向（报听 vs 不报听） | 1,293 | 一致率 **83.5%**（教师报听 1,106 / 模型报听 1,214） | — | — | — |

| 鸣牌（3 槽） | n | top1 | regret |
|---|---|---|---|
| skip / pon / daiminkan | 2,215 | **81.0%**（预测分布 [408, 1766, 41]） | 5.27 |

- 教师最优集合召回：skip 309/641=48.2%、pon 1454/1565=92.9%、daiminkan 32/51=62.7%。
- 说明：与 v2（discard 78.4%/92.2%/1.83、riichi 91.1%/99.7%/0.97、claim 86.1%/3.72）不是同一教师/同一分布（v2 可报听时 discard 被压死、v3 有 14.5% 真实不报听样本），不可直接横比；v3 的报听方向一致率 83.5% 反映出模型对「何时不报听」仍偏保守（模型报听 1214 > 教师 1106），后续可通过报听/不报听样本加权或直接对 `softmax(报听, 不报听)` 二分类辅助损失改进（未在本次改动）。
- 鸣牌 top1 低于 v2 主要因 v3 鸣牌样本量 22k vs v2 137k（本轮 8 路 × 600 局，时间受限）；如需提升可加采鸣牌专项数据后复用 `train_v3.py --claim-data` 重训（不影响自回合权重外的接口）。

## 5. 对局接入与档位

- **`hard_v3`（别名 `v3`）**：直接走 `v3_self_action_scores` / `v3_claim_scores` 教师 argmax（含真实不报听、读牌软威胁、顺位防守）。
- **`master`**：KDN3 在场 → `_master_turn_slot` / `_master_claim_v3`：v3 教师 136 槽 / 3 槽评分打底，网络全动作 argmax 仲裁（仅当网络首选评分不低于教师最高分 −1.0 才采纳，保证网络不会选明显更差的动作；能抓胡/暗杠/加杠/报听/不报听/鸣牌全动作）。KDN3 缺失时回退旧 v1 仲裁路径（行为与 v2 一致）。
- **`hard` / `normal` / `easy`**：决策逻辑不变；角色 `ai_profile` 现在会真正生效（见 §1⑥）。
- 陪玩层参数见各角色 `data/characters/*/character.json` 的 `ai_profile`（如 eris 0.56/0.25/0.35/0.06/0.94、mutsumi 0.22/0.82/0.45/0.38/0.58 等）。

## 6. 验收

- `tools/verify_v3_pipeline.gd --hands=100 --start_seed=920000`（KDN3 已加载）：**RESULT: OK**
  - 导师表：self_states=5,104 / claim_states=457，slotset/argmax 失配 0/0，riichi/discard 成对缺失 0、并列 0，`dama_better` 75（教师主动不报听分支）、`dama_choice` 36，claim mask/argmax 失配 0/0；
  - 回放一致性：live/replay 边界 4,414/4,414 自回合 + 457/457 鸣牌全部对应（缺失 0）；`encode_v3` 4,414 步、`encode_claim_v3` 457 步逐元素 max_abs_diff = 0.000000；状态字段/鸣牌选项失配 0；
  - master KDN3 仲裁闭环 5,568 步：非法槽 0、超出采纳容差 0；
  - 陪玩层默认权重 no-op：5,104 步 0 失配。
- `tools/bench_nn_speed.gd`：KDN3 推理 `self_ms=4.26`、`claim_ms=3.43`（v1 34 牌型 ~2.5ms，约 1.7×，可接受）。
- `train/check_kdn3.py`：头/张量形状/纯 numpy 前向 OK；numpy vs torch f16 量化 max_abs_diff：self_logits=0.0030、value=0.000002、claim_logits=0.0004。
- `tests/run_tests.gd`：431 / 0。
- smoke UI（`godot --headless --path . res://tests/smoke_ui.tscn`）：`UI SMOKE OK missing=[]`。
- 对局基准（`tools/bench_ai.gd`，各 200 局，seed 90000，4p_single，每局 4 人各 n=400；日志 `train/logs_v3/bench_*.log`）：

| 对局 | A avg_rank / 一位率 / 放铳率 | B avg_rank / 一位率 / 放铳率 | 结论 |
|---|---|---|---|
| master(KDN3) vs hard | 2.473 / 27.3% / 26.0% | 2.527 / 22.3% / 23.5% | master 顺位更好、一位率 +5.0pp，略更能攻 |
| master(KDN3) vs hard_v3 | 2.467 / 28.3% / 26.5% | 2.533 / 21.3% / 23.0% | NN 仲裁闭环在 v3 教师之上再 +7.0pp 一位率 |
| hard_v3 vs hard | 2.493 / 27.3% / 26.8% | 2.507 / 22.0% / 22.5% | v3 教师进攻性更强（一位 +5.3pp、放铳 +4.3pp），顺位仅微幅领先 |

说明：200 局配对基准的顺位差异（≈0.01–0.05）在统计噪声范围内，不能单独作为强弱证据；一位率差异（+5pp 量级）更稳定。v2 同期 master vs hard 为 2.458 vs 2.542（300 局），本轮 master 对 hard 的 2.473 vs 2.527 保持同一优势，没有退化。

## 7. 复现命令

```powershell
# 采样（8 路并行，约 18 分钟）
pwsh -NoProfile -File train\logs_v3\run_sample_v3.ps1
# 训练 + 导出（CPU，约 5 分钟）
cd train; .venv\Scripts\python.exe train_v3.py --data data/koudian_v3_self_0.bin,...,data/koudian_v3_self_7.bin `
  --claim-data data/koudian_v3_claim_0.bin,...,data/koudian_v3_claim_7.bin `
  --epochs 40 --claim-epochs 60 --batch 512 --claim-batch 256 --lr 0.0008 --h1 192 --h2 192 --hc 256 `
  --device cpu --suit-aug --scheduler cosine --listwise-weight 1.0 --listwise-temp 2.0 --eval-every 5 --out data/v3_run1.bin
.venv\Scripts\python.exe check_kdn3.py data/v3_run1.bin
# 部署（保留旧 v1 / KDN2 文件不动）
Copy-Item data\v3_run1.bin ..\assets\ai\mahjong_nn_koudian_v3.bin -Force
# 自检 / 速度 / 基准
godot --headless --path . --script tools/verify_v3_pipeline.gd -- --hands=100 --start_seed=920000
godot --headless --path . --script tools/bench_nn_speed.gd -- --iters=200
godot --headless --path . --script tools/bench_ai.gd -- --hands=200 --a=master --b=hard --mode=4p_single --seed=90000
```

## 8. 已知取舍/待办

1. 完整 MCTS / rollout / CFR 未做（本轮为解析式一巡前瞻），`MatchEngine` 仍无快照接口。
2. 报听 vs 不报听二态模型仍偏保守（83.5%），可加二态辅助损失或对不报听样本加权。
3. v3 鸣牌样本量偏少（22k），top1 81.0% 低于 v2 的 86.1%，需要更多鸣牌数据或多训几轮（`--claim-data` 可独立增量）。
4. `_score_placement_context` 仍保留空桩（顺位逻辑内联在 v3 `_score_situation`），未改旧回放分析接口。
5. 人类牌谱蒸馏/持续学习：按约定由你后续用牌谱导出功能产出数据后再训练。