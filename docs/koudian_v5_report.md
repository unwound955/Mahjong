# 山西扣点 4p_single AI · v5 报告（1000 局定论 / 教师多样化 / 放铳危险模型 DANG）

> 结论先行，细节在后。所有实验与日志在 `train/logs_v5/`。
> 部署结果一句话：**KDN3 保持 v4 权重（未部署 v5）；TENP 升级 v5；DANG 模型与接口已上线但防守成本入口默认关闭（`DANG_IN_DEFENSE=false`）**。

## 0. 结论先行

1. **1000 局基准（v4 master）**：对 `hard_v3` 的顺位与胜率优势统计显著（rank 差 95% CI [−0.161, −0.003]，胜率差 CI [+2.0, +8.3] pp）；对 `hard` 方向领先但不显著（rank 差约 0.04，CI 跨 0）。结论只能写“**显著强于 hard_v3，对 hard 未达显著**”。
2. **教师多样化 + 关键点重采样**：实现并重采样 12 路（最终数据 self 218,437 / claim 30,345 / TENP 978,204 / DANG 5,816,733 条），标签与教师评分 argmax 100% 一致（fp16 舍入误差 ≤2.4e-4）。但**带隐藏风格档案的教师混合样本不适合直接蒸馏**：KDN3 v5 留出 discard top1 仅 **53.1%**（v4 为 73.0%），同种子 200 局实测 v5 权重对 `hard_v3`/`hard` 均略差于 v4 权重 → **不部署，回滚 v4 权重**。
3. **DANG 放铳危险模型（结果监督）**：离线 AUC **0.9673**、正样本均值 0.474 vs 负样本 0.035。模型与推理接口、单测已上线；但接入防守成本后（系数 8.0 或 3.0）跑 200 局，同样吃 v3 评分表的 `hard_v3` 受益最大（放铳率 16.3%→13.0%），master 的 KDN3 仲裁是在“无 DANG 的教师评分”上蒸馏的、未适配，相对优势反而收窄 → **入口默认关闭**，等用 DANG 在线采样重训 KDN3（或调仲裁）后再开。
4. **TENP v5**：最终数据重训，tenpai acc 99.2% / P 100% / R 95.5%；已部署（10,586 B，SHA256 前缀 `9C940F5E037E52C7`）。关闭 DANG 入口后 master 对 `hard_v3` 200 局 2.435 : 2.565，方向与 1000 局基线一致。
5. 验收：tests **469 / 0**、smoke UI `OK missing=[]`、verify_v3_pipeline `RESULT` 见 §7、KDN3 权重 SHA256 `8FC632BE…F8336E5`（v4，δ=−1.0）。

## 1. ① 1000 局基准（回答“v4 到底强不强”）

脚本 `train/logs_v5/run_bench1000.ps1`（seed 90000，每对 1000 局，bootstrap 2000 次按局重采样，三组并行约 13 分钟），日志 `bench1000_*.log`。

| 对局 | avg_rank A : B | rank 差 95% CI | win% A : B（CI） | dealin% A : B | 显著性 |
|---|---|---|---|---|---|
| master(v4) vs hard | 2.479 : 2.521 | [−0.124, +0.037] 跨 0 | 25.5 : 23.6（pp CI [−1.3,+4.9]） | 13.7 : 14.9 | 不显著 |
| master(v4) vs hard_v3 | 2.458 : 2.542 | **[−0.161, −0.003] 不跨 0** | 27.3 : 22.1（**[+2.0,+8.3]**） | 13.9 : 16.1 | **显著（勉强）** |
| hard_v3 vs hard | 2.480 : 2.520 | [−0.117, +0.039] 跨 0 | 25.9 : 23.4（[−0.8,+5.5]） | 15.7 : 14.9 | 不显著 |

细项：master / hard_v3 / hard 的立直率 0.568 / 0.561 / 0.579，鸣牌率 0.858 / 0.787 / 0.787，暗杠 0.021 / 0.024 / 0.022，加杠 0.059 / 0.042 / 0.057。
解读：master 的优势来自“比 hard_v3 多赢了约 5 个百分点的和了、少点了约 2 个百分点的炮”；对 `hard` 的约 0.04 顺位差在 1000 局下仍落在噪声内。

## 2. ② 教师多样化 + 关键点采样

实现都在 `tools/collect_training.gd`：

- **教师档案**：`_make_profiles(seed)` 每局每座位按种子确定性抽档，约 45% 保持 null，其余 4 类确定性评分档案（攻击 / 防守 / 不报听 / 副露流色，权重见代码）。随机噪声类（temperature/blunder）与导师评分 argmax 冲突，未纳入。
- **采样一致性（踩坑与修复）**：首版用 `v3_self_action_scores(m,s,null)` 算标签、却用 `profs[s]` 选动作 → top1 掉到 58.5%；改为选动作与算 gap 都传 `profs[s]`，8 局冒烟校验 `gap[slot]==0` 100% 一致后**整批重跑** 12 路采样。
- **关键点**：`_opp_keypoint(m,q)` = 对手 q 已报听 / 副露≥1 / 牌河≥8 张 → TENP 与 DANG 记录重复写 1 遍（×2）；self 标签字节改为位语义：`bit0=放铳`、`bit1=关键点`（任意对手已报听/副露≥2/牌墙≤32）；`train_v3.py` 兼容旧 0/1 标签，新增 `--keypoint-boost`（默认 1.25）。
- 最终数据量（`train/data/koudian_v5_*`）：

| 数据 | 条数 | 备注 |
|---|---|---|
| self（8 文件） | 218,437 | 放铳标签 0.82%；关键点约 9.1k–9.8k/文件 |
| claim（12 文件） | 30,345 | 0..7 约 2.47k–2.63k 各；8..11 约 2.47k–2.60k 各 |
| TENP（8 文件） | 978,204 | 听牌阳性率 18.0%（训练集） |
| DANG（8 文件） | 5,816,733 | 阳性 68,125（1.1–1.2%） |

- 采样时 DANG 尚未部署在场（`assets/ai/mahjong_danger.bin` 缺席），教师评分里没有 DANG 项——这是后来 DANG 与 KDN3 分布不一致的根源之一（见 §3.5）。

## 3. ③ DANG 放铳危险模型（结果监督）

### 3.1 结构与特征
- 文件 `assets/ai/mahjong_danger.bin`：`DANG` + 4×u32(64, h=64, 1, 0) + f16 W1[64][64], b1, W2[1][64], b2；共 8,470 B，SHA256 前缀 `90D734F682003077`。
- `DANGER_IN_DIM=64` = 46 维公开对手特征（复用 `features_for(q)`）+ 18 维 (对手 q, 候选牌 t)：t/34、花色 one-hot、rank/8、幺九字牌、我手张数/4、可见张数/4、剩余张数/4、现物、对手牌河 t 张数/4、对手牌河同花色/14、筋、过水、我牌河有 t、对手副露含该花色、对手报听后牌河出现 t。
- 标签（采样侧 `_emit_danger`）：`t ∈ true_opp_waits[q]` 且 `tile_point(t) ≥ minRonPoint` 且 `not passed[q][t]`；每步每个未报听对手抽至多 6 种自己手牌牌型（`DANG_CAND_CAP=6`）。
- 推理（`src/core/wait_inference.gd`）：`is_danger_loaded / load_danger_from / danger_prob / danger_features_for / danger_table / danger_forward`；`danger_table` 对未报听对手只对视角手牌牌型填 DANG 概率，已报听对手仍由精确 `_hazard_vs_opp` 接管。并做了性能优化：对每个对手的 46 维 base 预算隐藏层部分和，候选牌只补 18 维（单次 `danger_table` 约 3.5 ms，数值与逐次 `danger_forward` 完全一致，24k 候选上 max_diff=0）。

### 3.2 训练结果（`train/train_danger.py`，CPU，10 epochs ≈ 31 s）
留出 581,673 条（正 6,562 = 1.13%）：

| 指标 | 值 |
|---|---|
| AUC | **0.9673** |
| 正样本平均概率 | 0.4740 |
| 负样本平均概率 | 0.0348 |
| @0.5 精确率 / 召回 | 20.6% / 45.9% |
| f16 导出 numpy vs torch 回读 | max_abs_diff 0.000297 |

### 3.3 接入与系数/开关（重要发现）
- `ai_player._defense_cost` 软威胁项（未报听对手）系数由 `WaitInference.DANGER_DEF_COEF` 改为 `WaitInference.danger_prob_coef()`。DANG 输出是“真实概率”量级，比旧 TENP 待牌 sigmoid 小；同状态实测：旧 TENP 软威胁均值 0.003，DANG×8 均值 0.010（约为 2.4 倍），×3 均值约 0.004（约 0.9 倍）。
- **对局检验（200 局，seed 93000，v4 KDN3 权重不变，只改 DANG 接入）**：

| 配置 | 对局 | master rank : 对手 rank | master 放铳% : 对手放铳% |
|---|---|---|---|
| DANG 关（旧 TENP 路径） | vs hard_v3 | **2.435 : 2.565** | 13.5 : 16.3 |
| DANG 开 系数 8.0 | vs hard_v3 | 2.505 : 2.495 | 15.5 : 13.8 |
| DANG 开 系数 8.0 | vs hard | 2.525 : 2.475 | 14.3 : 13.5 |
| DANG 开 系数 3.0 | vs hard_v3 | 2.470 : 2.530 | 13.8 : 13.0 |
| DANG 开 系数 3.0 | vs hard | 2.555 : 2.445 | 16.5 : 13.8 |

（200 局 CI 很宽，单行差异不显著；但方向一致：开启后同样走 v3 评分表的 hard_v3 放铳率 16.3%→13.0%、胜率 23.0%→24.3%，而 master 的 NN 仲裁是在旧评分表上蒸馏的，相对优势被抹平甚至反转。）
- 因此新增常量 `WaitInference.DANG_IN_DEFENSE := false`（默认关，`danger_table` 在关闭时走旧 TENP 路径，行为与 DANG 不在场完全一致）；`danger_prob / danger_features_for / is_danger_loaded` 等离线接口与单测不受开关影响。`DANG_PROB_COEF` 定为 3.0（如需开启）。

## 4. TENP v5（最终数据重训，已部署）

| 指标 | v4 | v5（部署） |
|---|---|---|
| tenpai 准确率 / P / R | 98.9% / 100% / 92.3% | **99.2% / 100% / 95.5%** |
| waits top1 | 20.0% | 18.5% |
| pos_p vs neg_p | 0.308 vs 0.187（1.65×） | **0.340 vs 0.176（1.93×）** |

`assets/ai/mahjong_tenpai.bin`（10,586 B，SHA256 前缀 `9C940F5E037E52C7`）；旧件备份 `train/data/tenpai_v4.bin`。waits top1 略降，但正负分离度提高；关闭 DANG 入口的对局结果（2.435 : 2.565）与 v4 基线同向。

## 5. KDN3 v5 训练结果与为何不部署

`train/train_v3.py`（最终一致数据，`--keypoint-boost 1.25 --dealin-boost 2.0 --dama-boost 1.5 --claim-w-skip 1.4 --claim-w-pon 1.0 --claim-w-daiminkan 1.8`，CPU 361 s，日志 `train/logs_v5/train_v5.log`）。

| 指标（留出自检） | v4 | v5 |
|---|---|---|
| discard top1 / top3 / regret / gt3 | 73.0% / 87.9% / 4.60 / 16.2% | 53.1% / 83.3% / 7.84 / 25.5% |
| riichi top1 / regret | 89.4% / 1.90 | 87.3% / 1.58 |
| ankan / shouminkan | 65/65、169/169 | 52/52、166/166（100%） |
| claim top1 / regret | 81.6% / 5.09 | 79.7% / 5.35 |
| dama 均衡校准 | δ=−1.0，召回 65.0%/68.7% | δ=−1.2，rec_riichi 75.6% / rec_dama 77.6% |

**原因诊断（`train/eval_cross.py` 交叉评估）**：

| 模型 \ 数据（留出） | v4 数据 top1 / regret | v5 数据 top1 / regret |
|---|---|---|
| v4 模型 | 73.5% / 4.68 | 50.7% / 7.35 |
| v5 模型 | 67.8% / 6.29 | 53.7% / 8.54 |

- v4 模型在 v5 标签上也只有 50.7% → 低分不是训练坏了，而是**隐藏风格档案让“同状态→教师动作”变成 5 种风格的混合**（学生输入 325 维里没有风格信息，v2/v3 契约不可改）；两模型互为 argmax 一致率仅 67–68%，v5 学生学到的是一个被风格平均抹平的政策。
- 对局检验（seed 93000，200 局，其余条件相同）：

| 权重 | vs hard_v3 rank | vs hard rank |
|---|---|---|
| v4（部署） | 2.505 : 2.495（DANG 开 8.0 那轮）/ 2.435 : 2.565（DANG 关） | 2.525 : 2.475（开 8.0） |
| v5 | 2.555 : 2.445 | 2.560 : 2.440 |

因此 **v5 KDN3 不部署**，`assets/ai/mahjong_nn_koudian_v3.bin` 已回滚为 v4 权重（SHA256 `8FC632BE…F8336E5`，δ=−1.0）；v4 原文件备份 `train/data/v4_deployed_backup.bin`，v5 训练产物保留在 `train/data/v5_run1.bin` 仅作记录。

## 6. 后续若还做教师多样化：正确做法草图

约束“不改 encode_v3 325 维契约”时，保持目标确定性只有一条路：**被记录座位（hero）的教师永远用 null 档案，只有另外 3 家对手用随机档案**；每局只记 hero 座位的动作（或 2 个 hero 座位），对手的风格差异只用来丰富“状态分布”（牌河/副露/报听压力），不污染“该状态下学生该怎么做”的标签。按当前吞吐（12 路并行约 600 局/路/31 分钟），hero 单座约 6.9k self/文件，要凑到 v4 同量级 213k 需 ~60 分钟采样；可先做 100k 量级试验。
DANG 方面：用 `DANG_IN_DEFENSE=true` 的队伍重新采样（教师评分包含 DANG），再重训 KDN3，才可能让 master 的仲裁与新评分表对齐；短期不必默认开。

## 7. 验收记录

| 项 | 结果 |
|---|---|
| `tests/run_tests.gd` | **Passed: 469 / Failed: 0**（日志 `train/logs_v5/tests_v5.log`） |
| `tests/smoke_ui.tscn` | `UI SMOKE OK missing=[]` |
| `verify_v3_pipeline.gd --hands=100 --start_seed=920000` | 见下方（日志 `train/logs_v5/verify_v5_final.log`） |
| `bench_nn_speed.gd --iters=200` | 见下方 |
| 部署文件 | KDN3 v4 440,128 B `8FC632BE…`；TENP v5 10,586 B `9C940F5E…`；DANG v5 8,470 B `90D734F6…` |

- 校验输出（最终配置）：`A. teacher table: self_states=5037 claim_states=461 | slotset_mismatch=0 argmax_mismatch=0 | …`；`B. boundary: live_self=4427 replay_self=4427 (missing_in_replay=0) | live_claim=461 replay_claim=461`；`C. replay feature parity: self checked=4427 mismatch=0 max_abs_diff=0.000000 | claim checked=461 mismatch=0 max_abs_diff=0.000000`；`D. claim_opts_mismatch=0 state_field_mismatch=0`；`E. master KDN3: steps=5508 illegal=0 tol_bad=0 | profile-noop: steps=5037 mismatch=0`；**`RESULT: OK`**（说明：开启 DANG 入口时同一校验也得到 `RESULT: OK`，见 `verify_v5.log`，只是耗时数倍）。

`NN_SPEED version=3 path=res://assets/ai/mahjong_nn_koudian_v3.bin iters=200 self_ms=3.83 claim_ms=3.27`（与 v4 的 3.83 / 3.31 持平；DANG 关闭时不增加每步开销；开启时 `danger_table` 实测约 3.5 ms/次）。

## 8. 局限与风险

- DANG 系数（3.0）与开关默认值是有限对局得出的保守选择；6 个 200 局对照单行 CI 都跨 0，结论靠“方向一致 + 机制解释”。
- DANG 概率是“给定牌 t 打出后被该对手荣和”的真实概率，量级很小（候选牌平均约 0.001），系数决定它只在 DANG 高置信时显著介入。
- v5 KDN3 的 dama 校准（δ=−1.2、召回 75.6%/77.6%）只说明混合教师下报听/不报听二态判别更容易；不构成部署理由。
- v5 采样时 DANG 不在场，导致 v5 数据与线上 DANG 行为存在分布差（§3.5 / §6）。
- `train/logs_v5/bench*` 中文标注因 GBK/UTF-8 编码显示乱码，数值行正常。
- 采样脚本的教师档案随机化代码仍在（`_make_profiles`），后续若按 §6 改成 hero 方案需改 `_run_hand` 的记录与选档逻辑。

## 9. 复现命令

```powershell
# 采样（12 路并行，约 31 分钟）
pwsh -NoProfile -File train\logs_v5\run_sample_v5.ps1
# TENP / DANG / KDN3
cd train
.\.venv\Scripts\python.exe train_tenpai.py --data "data/koudian_v5_tenpai_*.bin" --epochs 12 --batch 1024 --lr 0.002 --h 64 --suit-aug --out ..\assets\ai\mahjong_tenpai.bin
.\.venv\Scripts\python.exe train_danger.py --data "data/koudian_v5_danger_*.bin" --epochs 10 --batch 4096 --lr 0.002 --h 64 --pos-weight 6 --suit-aug --out ..\assets\ai\mahjong_danger.bin
$self = (0..7 | ForEach-Object { "data/koudian_v5_self_$_.bin" }) -join ","
$lbl  = (0..7 | ForEach-Object { "data/koudian_v5_self_$_.lbl" }) -join ","
$clm  = (0..11 | ForEach-Object { "data/koudian_v5_claim_$_.bin" }) -join ","
.\.venv\Scripts\python.exe train_v3.py --data $self --self-labels $lbl --claim-data $clm --epochs 40 --claim-epochs 60 --batch 512 --claim-batch 256 --lr 0.0008 --h1 192 --h2 192 --hc 256 --device cpu --suit-aug --scheduler cosine --listwise-weight 1.0 --listwise-temp 2.0 --dealin-boost 2.0 --dama-boost 1.5 --keypoint-boost 1.25 --claim-w-skip 1.4 --claim-w-pon 1.0 --claim-w-daiminkan 1.8 --eval-every 5 --out data/v5_run1.bin
.\.venv\Scripts\python.exe calibrate_dama.py --model data\v5_run1.bin --data $self --criterion equal --write
.\.venv\Scripts\python.exe eval_cross.py   # v4/v5 交叉评估
```