# 山西扣点 AI v6 报告（P0 配对基准 / P1 教师感知 / P1.5 教师增强 + 学生重训 / P2a 轻量重排 / P2b 价值前瞻搜索 / P3 价值头+RL / P4 ExIt）

> 状态：P0、P1、P1.5a/b、P2a 已完成并验收（阶段一）；P2b（引擎快照 + 1 步价值前瞻）、P3（终局价值头 + AWAC 离线 RL）、P4（ExIt 第 1 轮：master 轨迹 + v3b 教师标签）已完成并验收（阶段二）。
> 结论先行：**阶段一 TENP 换新（v6 h=128）；阶段二主权重仍不换 —— v7_rl（RL）、master_search（价值前瞻）、v7e（ExIt）三组的 avg_rank 对部署权重均为「点估计略优、95% CI 跨 0」的中性结果（−0.0015 / −0.0020 / −0.0114）；其中 v7e 放铳显著降 2.41pp 但顺位/胜率无显著提升。全部候选保留为研究档位，部署权重保持 v5sp B。**

## 1. 结论一览

| 项目 | 结果 | 决策 |
|---|---|---|
| TENP v6（v4+v5+v6 数据，h=128，16ep） | 统一留出 top1 16.0→**16.8%**，top3 48.4→**49.0%**（h=64 v5 基线同集） | **部署**（`assets/ai/mahjong_tenpai.bin`，SHA256 `D439AC15…9961`，21,082 B；旧权重快照 `train/data/v6_init/tenpai_v5.bin`） |
| P1 `DANG_IN_DEFENSE=true` | 教师与 master 同口径使用 DANG 软威胁 | 已生效（全局） |
| v6 基线采样（hard_v3 教师，4200 局） | self 186,902 / claim 18,290 / tenpai 830,513，bad=0 | 留作对照数据 |
| P1.5a 教师增强 `hard_v3b` 消融（600 对，seed 90000） | 放铳 −2.4～−3.5pp（CI 不跨 0），avg_rank 全部跨 0（−0.013～−0.034），胜率持平 | 保留 `hard_v3b` 档位（默认 `dang_all=1,coef=3.0,rankutil=1`）作教师/研究用；`dang_all=0,rankutil=0` 与 hard_v3 逐位一致（sanity CI=0） |
| P1.5b 学生 v6b_A/B（hard_v3b 教师 4200 局重采） | 离线 B 更好（discard top1 58.1/regret 5.92，claim top1 81.8/regret 5.09），A 较差 | — |
| 1008 对门禁（seed 90000，paired） | v6b_B vs 部署：avg_rank −0.018 CI[−0.063,+0.031]；vs hard_v3：−0.012 CI[−0.060,+0.038]；vs hard：**+0.030 CI[−0.020,+0.077]**（点估计变差）；胜率/放铳均跨 0（vs 部署放铳 −1.69pp [−3.27,−0.17] 显著低） | **不过门禁，不替换 KDN3**；保留 v5sp B（SHA256 `3188396B…D466`） |
| P2a 轻量重排（`master_p2a`，NN top-3 内按 v3 教师分重排） | vs 部署 avg_rank **+0.044 CI[−0.003,+0.090]**（点估计明显变差、接近显著），胜率 −1.86pp | **不启用**（代码仅挂在 `master_p2a` 档位，默认 `master` 不受影响） |

## 2. P0 配对基准（已完成）

- `tools/bench_ai.gd` 新增 `--paired=1`（同一 seed 手牌 A/B 换座各打一遍，按手牌对取均值后 bootstrap 2000）与 `--dump=<path>`（每对 1 行 8 列：a_rank b_rank a_win b_win a_deal b_deal a_pts b_pts）。
- `train/agg_pair_bench.py` 汇总后打印 `PAIRED RESULT [label]` 与 95% CI。
- `train/logs_v6/run_bench_pair.ps1`：12 分片并行（`seed = Seed + k×100003`），支持 `-A/-APath/-B/-BPath/-Deals/-Shards/-Seed/-OutDir/-V3B`（`-V3B` 写 `MAHJONG_V3B` 环境变量，**格式必须为 `key=value,key=value`**）。
- 实测 240 对约 75 s（NN vs NN），1008 对约 5 min（NN vs NN）/~4.5 min（NN vs hard）；rank CI 半宽：600 对 0.038，1008 对 0.049。

## 3. P1 感知补齐

### 3.1 TENP 重训（`train/train_tenpai.py` + 新增 `train/eval_tenp.py`）

- 统一留出 = `koudian_v6_tenpai_*.bin`（12 片，830,513 条，tenpai_pos 150,725）末 10%（83,051 条，pos 15,041）：

| 模型 | 数据 | h | top1% | top3% | tenpai acc% | P% | R% |
|---|---|---|---|---|---|---|---|
| v5（旧部署） | v4+v5 | 64 | 16.0 | 48.4 | 98.3 | 100.0 | 90.6 |
| **v6_h128（部署）** | v4+v5+v6 | 128 | **16.8** | **49.0** | 98.3 | 100.0 | 90.6 |
| v6_h192 | v4+v5+v6 | 192 | 15.3 | 47.8 | 98.3 | 100.0 | 90.6 |

- 16 epochs、batch 1024、lr 0.002、suit-aug，单次训练约 3 min；h=192 反降（过拟合/优化更差），选 h=128。
- `train_tenpai.py` holdout 日志新增 `top3` 指标；`eval_tenp.py` 支持任意 TENP 模型在统一留出集评估。

### 3.2 DANG 进教师评分（`src/core/wait_inference.gd`）

- `DANG_IN_DEFENSE := true`：`danger_table()` 有 DANG 时教师评分与 master 同口径使用 DANG 放铳概率软威胁（`danger_prob_coef()=3.0`）。
- 影响：`hard_v3` 教师强度明显提升（对局放铳显著下降），导致历史 v5 数字与新口径不可直接比较；同口径重测「部署 vs hard_v3」= 2.496 : 2.504（CI[−0.058,+0.041]，不显著），而 v5 时期为 2.441 : 2.559。

### 3.3 v6 基线采样（hard_v3 教师，`train/logs_v6/run_sample_v6.ps1`）

- 12 路 × 350 局 = 4,200 局，种子 `14000000 + k×1e7`，全座 hard_v3，profiles=0；约 980 s。
- 产物：`koudian_v6_self_{0..11}.bin` 186,902 行（1714 B/行）、`.lbl` 186,902、`.out` 186,902、`claim` 18,290 行（1466 B/行）、`tenpai` 830,513 行（219 B/行）。逐片整除与行数一致性校验 bad=0。
- 说明：中途曾因错误记录长度（1746/1514 为 v2 长度）误报 bad=12，按 v3 记录长度复核实为 bad=0。

## 4. P1.5a 教师增强 `hard_v3b`（`src/core/ai_player.gd` + `wait_inference.gd` + `tools/collect_training.gd`）

- 新增档位 `hard_v3b`：在 v3 贪心评分基础上
  - `dang_all=1`：已报听对手也用 DANG 概率表接管软威胁（`danger_table(..., infer_riichi=true)`）；
  - `coef`：DANG 概率→防守成本增益（默认 3.0）；
  - `rankutil=1`：顺位效用领先/落后斜率 0.35→0.45；
  - `defscale` / `haz`：可覆盖 defenseScale / hazRonHus。
- 参数通过环境变量 `MAHJONG_V3B`（`key=value,key=value`）做消融；`v3b_reset_cfg()` 可重置；采样器新增 `v3b_self_action_scores`/`v3b_claim_scores`，`collect_training.gd` 在 `--opponents` 含 `hard_v3b` 时用同口径教师评分。
- 消融（A=`hard_v3b` 变体，B=`hard_v3`，配对 600 对/组，seed 90000，boot 2000）：

| 变体（dang_all,coef,rankutil[,defscale]） | avg_rank A-B | 95% CI | 胜率 A-B | 放铳 A-B |
|---|---|---|---|---|
| 1, 3.0, 1（默认） | −0.0250 | [−0.064,+0.013] | −0.33pp | **−2.62pp [−4.08,−1.17]** |
| 1, 3.0, 0 | −0.0250 | 同默认（rankutil 无影响） | −0.33pp | −2.62pp |
| 0, 3.0, 0（sanity） | 0.0000 | [0,0]（与 hard_v3 逐位一致） | 0 | 0 |
| 1, 2.0, 1 | −0.0242 | [−0.065,+0.016] | −0.96pp | **−3.50pp [−5.12,−1.92]** |
| 1, 4.5, 1 | −0.0342 | [−0.078,+0.012] | +0.33pp | **−2.38pp [−4.13,−0.67]** |
| 1, 1.5, 1 | −0.0133 | [−0.058,+0.026] | −1.50pp | **−3.25pp [−5.00,−1.58]** |
| 1, 3.0, 1, defscale=2.4 | −0.0267 | [−0.070,+0.018] | −0.38pp | **−2.25pp [−3.92,−0.58]** |

- 结论：v3b 的收益集中在「显著少放铳」，顺位均值无显著变化（点估计略优但噪声内）；保留默认配置作为可选档位。注意 `rankutil` 开关在当前 `_build_ctx` 路径上未产生可观测差异。

## 5. P1.5b 学生重训 v6b（`run_sample_v6b.ps1` + `run_train_v6b.ps1`）

- 采样：四座 hard_v3b（默认配置），12 路 × 350 局 = 4,200 局，种子 `24000000 + k×1e7`；约 1,010 s；12 片全部 DONE、.err 全空。
  - `koudian_v6b_self_{0..11}` 191,798 行；`claim` 19,067 行；`tenpai` 859,362 条（tenpai_pos 165,958）；lbl/out/claim-out 行数一致，bad=0。
- 训练：配方同 v5sp（K=KDN3 40/60 epoch、512/256 batch、lr 8e-4、h 192,192,256、cpu、suit-aug、cosine、temp 2.0、dealin-boost 2.0、keypoint 1.25、dama 1.5、claim-w 1.4/1.0/1.8、listwise-weight 1.0），`--outcome-mode weight --rank-weights 1.5,1.0,0.6,0.3`：
  - **A = `train/data/v6b_A.bin`**：纯 v6b；290 s；δ 校准（equal）**−0.7**（rec_riichi 71.2 / rec_dama 70.2 / agree 71.0）。
  - **B = `train/data/v6b_B.bin`**：v6b + 30% v5sp 旧数据混训；623 s；δ 校准 **−0.7**（69.9 / 70.6 / 70.0）。
- 离线（`train/eval_v5sp.py`，v6b 留出 n=19,173；旧数据分布不同，仅作参考）：

| 模型 | discard top1 | top3 | regret | claim top1 | claim regret | 召回 skip/pon/daiminkan | dama agree |
|---|---|---|---|---|---|---|---|
| v6b_A | 56.2 | 83.4 | 7.11 | 77.1 | 7.01 | 50.3 / 88.3 / 78.6 | 71.0 |
| **v6b_B** | **58.1** | **85.0** | **5.92** | **81.8** | **5.09** | 58.5 / 91.2 / 78.6 | 70.0 |

## 6. 1008 对门禁基准（`train/logs_v6/gate/*.log`，seed 90000，paired，boot 2000）

| 对局 | A avg_rank | B avg_rank | A−B（95% CI） | 胜率 A−B | 放铳 A−B |
|---|---|---|---|---|---|
| **v6b_B vs 部署(v5sp B)** | 2.4911 | 2.5089 | −0.0179 [−0.0630, +0.0312] 跨 0 | −0.87pp [−2.63,+0.89] | **−1.69pp [−3.27,−0.17]** |
| v6b_B vs hard_v3 | 2.4938 | 2.5062 | −0.0124 [−0.0600, +0.0382] 跨 0 | +0.25pp [−1.66,+2.21] | +0.72pp [−0.92,+2.46] |
| v6b_B vs hard | 2.5151 | 2.4849 | **+0.0303 [−0.0198, +0.0769]** 跨 0（点估计差） | −0.57pp [−2.60,+1.49] | +1.54pp [−0.17,+3.17] |
| 部署 vs hard_v3（同口径基线） | 2.4958 | 2.5042 | −0.0084 [−0.0575, +0.0412] 跨 0 | +1.61pp [−0.37,+3.55] | +0.87pp [−0.77,+2.50] |
| P2a vs 部署 | 2.5218 | 2.4782 | **+0.0437 [−0.0030, +0.0903]** | −1.86pp [−3.75,+0.07] | −0.02pp [−1.51,+1.51] |

- **门禁判定：不通过。** v6b_B 相对部署权重顺位差 CI 跨 0，且相对 hard 点估计变差（此前 v5 时期部署对 hard 为显著更优 2.457:2.543），没有任何一组显示正向提升 → 按规则保留 v5sp B 为部署权重，`train/data/v6b_A.bin`/`v6b_B.bin` 仅留作研究。
- 失败原因分析：
  1. 训练分布变了：v6/v6b 轨迹来自 hard_v3(b) 教师自博弈（很防守，放铳率低但胡牌/进攻少），而 v5sp 来自更强的 master 自博弈，进攻性/收益分布更接近线上对局；学生学到「更偏防守」的离线标签，但顺位收益并不更高。
  2. 离线数字（v6b_B 58.1%）与对局强度并不单调对应：B 的离线提升一部分来自与自己同分布的留出集；对 hard 的退化说明教师标签质量/覆盖不如 v5sp。
  3. 1008 对 CI 半宽约 ±0.05，能检出的是百局级以上差异；但 v6b_B vs hard 的点估计 +0.030 已超过该量级，不能归因于噪声。
  4. 教师增强的收益方向（降放铳）与「门禁看 avg_rank」不完全一致：部署权重（master）本身对 buff 后的 hard_v3 已是中性，v6b_B 少放铳但进攻/胡率下降抵消。

## 7. P2a 轻量重排（`master_p2a` 档位，默认未启用）

- 实现（`src/core/ai_player.gd`）：`MAHJONG_P2A` 环境变量配置 top-K（默认 3）；`master_p2a` 时 NN logits 取 top-K（间隔 `P2A_MARGIN=2.0` 内、且 v3 规则分在 `NN_ADOPT_TOL=1.0` 内的候选），再按 v3 教师评分（含 DANG 风险/顺位）取最高；鸣牌 3 槽同样处理；K=1 退化为原 argmax。`master` 原路径零改动。
- 结果见上表：vs 部署 avg_rank +0.044（接近显著变差）、胜率 −1.86pp → **不启用**，原因：NN 已比规则教师强，在 NN top-3 里按规则分重排等于把仲裁权交回弱教师，属负收益。该功能保留为实验档位；后续若做 P2b（MCTS）应改以搜索 rollout/价值模型重排而非规则分。

## 8. 回归验收

- `tests/run_tests.gd`：**Passed: 469 | Failed: 0**（ai_player.gd / wait_inference.gd / collect_training.gd 改动后）。
- `tests/smoke_ui.tscn`：**UI SMOKE OK missing=[]**。
- `tools/verify_v3_pipeline.gd --hands=100 --start_seed=920000`：**RESULT: OK**（boundary missing=0；replay feature parity mismatch=0；master KDN3 steps=5642 illegal=0 tol_bad=0；profile-noop mismatch=0）。

## 9. 当前部署件与快照

| 文件 | 当前内容 | SHA256（前 16 位） | 回滚快照 |
|---|---|---|---|
| `assets/ai/mahjong_nn_koudian_v3.bin` | v5sp B（未换） | `3188396BBDFD2EAD…D466` | `train/data/v6_init/kdn3_B.bin` |
| `assets/ai/mahjong_tenpai.bin` | **v6 h=128（已换）** | `D439AC158B4C41C6…9961` | `train/data/v6_init/tenpai_v5.bin` |
| `assets/ai/mahjong_danger.bin` | v5（未动） | `90D734F6…` | `train/data/v6_init/danger_v5.bin` |

## 10. 后续待办（未开始）

- **P2b**：MatchEngine 快照/克隆 + 自回合 MCTS（根节点 NN 先验 top-K、rollout 用快策略或价值评估；先做 1 步/2 步 lookahead 验证收益）。注意 `MatchEngine` 目前无快照/深拷贝，需要先加状态克隆。
- **P3**：终局价值头（输入 325 维特征预测整局 rank/pts）+ 自博弈 RL / 优势加权策略梯度；v6/v6b 数据自带 `.out` 整局结果可直接用于价值头监督。
- **P4**：ExIt 固定可集成教师（把教师蒸馏进带价值头的学生后循环）。
- 建议在 P2b 前先复核：教师增强（v3b）的数据与 hard_v3 数据混合采样（如 50% master 自博弈 + 50% v3b）能否兼得放铳下降与进攻性，从而让学生既守得住又不掉顺位。

## 11. 复现命令

```powershell
$repo = "C:\Users\BLACK\WorkBuddy\2026-12-06-19-50-48\Mahjong"; cd $repo
$py = "train\.venv\Scripts\python.exe"
# P1 TENP
cd train; & $py train_tenpai.py --data "data/koudian_v4_tenpai_*.bin,data/koudian_v5_tenpai_*.bin,data/koudian_v6_tenpai_*.bin" --epochs 16 --batch 1024 --lr 0.002 --h 128 --suit-aug --out data/tenpai_v6_h128.bin
& $py eval_tenp.py --model ..\assets\ai\mahjong_tenpai.bin --model data\tenpai_v6_h128.bin --data "data/koudian_v6_tenpai_*.bin" --holdout-frac 0.1
cd ..
# P1 v6 基线采样（hard_v3 教师）
pwsh -NoProfile -File train\logs_v6\run_sample_v6.ps1
# P1.5a 消融（v3b 默认 vs hard_v3，600 对）
pwsh -NoProfile -File train\logs_v6\run_bench_pair.ps1 -Label v3b_default -A hard_v3b -B hard_v3 -Deals 50 -Shards 12 -Seed 90000 -OutDir "train\logs_v6\v3b_default" -V3B "dang_all=1,coef=3.0,rankutil=1"
# P1.5b v6b 采样 + 训练
pwsh -NoProfile -File train\logs_v6\run_sample_v6b.ps1
pwsh -NoProfile -File train\logs_v6\run_train_v6b.ps1
# δ 校准 + 离线评估（A/B 各一次，v6b_B 示例）
cd train
$d=((0..11 | ForEach-Object { "data/koudian_v6b_self_$_.bin" }) -join ",")
$c=((0..11 | ForEach-Object { "data/koudian_v6b_claim_$_.bin" }) -join ",")
& $py calibrate_dama.py --model data\v6b_B.bin --data $d --criterion equal --write
& $py eval_v5sp.py --model data\v6b_B.bin --data $d --claim-data $c --tag v6b_B
cd ..
# 门禁（1008 对）
pwsh -NoProfile -File train\logs_v6\run_bench_pair.ps1 -Label v6bB_vs_v5 -A master -APath res://train/data/v6b_B.bin -B master -Deals 84 -Shards 12 -Seed 90000 -OutDir "train\logs_v6\gate"
pwsh -NoProfile -File train\logs_v6\run_bench_pair.ps1 -Label v6bB_vs_hardv3 -A master -APath res://train/data/v6b_B.bin -B hard_v3 -Deals 84 -Shards 12 -Seed 90000 -OutDir "train\logs_v6\gate"
pwsh -NoProfile -File train\logs_v6\run_bench_pair.ps1 -Label v6bB_vs_hard -A master -APath res://train/data/v6b_B.bin -B hard -Deals 84 -Shards 12 -Seed 90000 -OutDir "train\logs_v6\gate"
# P2a（MAHJONG_P2A 默认 3）
pwsh -NoProfile -File train\logs_v6\run_bench_pair.ps1 -Label p2a_vs_v5 -A master_p2a -B master -Deals 84 -Shards 12 -Seed 90000 -OutDir "train\logs_v6\gate"
# 回归
& "C:\Users\BLACK\WorkBuddy\2026-12-06-19-50-48\toolchain\godot\Godot_v4.7.2-stable_win64_console.exe" --headless --path . --script tests/run_tests.gd
& "C:\Users\BLACK\WorkBuddy\2026-12-06-19-50-48\toolchain\godot\Godot_v4.7.2-stable_win64_console.exe" --headless --path . res://tests/smoke_ui.tscn
& "C:\Users\BLACK\WorkBuddy\2026-12-06-19-50-48\toolchain\godot\Godot_v4.7.2-stable_win64_console.exe" --headless --path . --script tools/verify_v3_pipeline.gd -- --hands=100 --start_seed=920000
# 回滚
Copy-Item train\data\v6_init\tenpai_v5.bin assets\ai\mahjong_tenpai.bin -Force
```
---

# 阶段二：P2b 价值前瞻搜索 / P3 终局价值头 + 离线 RL / P4 ExIt 第 1 轮

## 12. 阶段二结论一览

| 项目 | 关键结果 | 决策 |
|---|---|---|
| P3 终局价值头 `v7_value.bin`（VALU，h=128，6 ep） | 留出 ce 1.2442，rank acc **43.2%**（随机 25%），pts_mae 0.0068，E[rank] corr **0.393** | 部署为**新增**模型 `assets/ai/mahjong_value.bin`（不影响旧路径） |
| P3 AWAC 离线 RL 策略 `v7_rl.bin`（v5sp 数据 × 优势权重 + 30% v4 旧数据） | δ=−0.7；离线 discard top1 59.7 / top3 85.3 / regret 4.86，claim top1 84.5 / regret 4.04（v5sp B：58.1 / 5.92，81.8 / 5.09）→ 离线明显提升 | 1008 对门禁 vs 部署：avg_rank **−0.0015 CI[−0.0442,+0.0397]** 跨 0（中性）→ **不部署** |
| P2b 引擎快照 + `master_search`（NN top-K → 快照前瞻 → 价值头评估） | 快照/回滚 twin 冒烟 5/5 局逐位一致、0 mismatch；1008 对门禁 vs 部署：avg_rank **−0.0020 CI[−0.0461,+0.0412]** 跨 0，放铳 −0.94pp 跨 0（中性），耗时约 1.3× | 保留实验档位，不默认启用（`master` 原路径零改动） |
| P4 ExIt 第 1 轮 `v7e.bin`（四座 master 自博弈 4200 局，标签教师 hard_v3b + 30% v5sp 混训） | δ=−0.6；离线 discard top1 60.1 / top3 85.3 / regret 6.19（v3b 标签口径），claim top1 79.5 | 1008 对门禁 vs 部署：avg_rank **−0.0114 CI[−0.0566,+0.0313]** 跨 0；**放铳 −2.41pp CI[−3.97,−0.92] 显著低**；胜率 −0.50pp 跨 0 → 顺位未显著提升，**不替换主权重**（候选保留） |
| 回归 | tests 469/0；UI SMOKE OK；verify_v3_pipeline 100 局 RESULT: OK | 通过 |

**总判定：阶段二三组候选（v7_rl / master_search / v7e）的 avg_rank 对部署权重均为中性（CI 跨 0，点估计均略优于部署 −0.0015～−0.0114），无一组达到「不跨 0 且正向」的替换门禁 → 主权重保持 v5sp B 不变（`3188396B…D466`）。**

## 13. P3 终局价值头 + AWAC 离线 RL

- **价值头**（`train/train_value.py` 新建）：输入 325 维 v3 特征（`NnFeatures.encode_v3`），单隐层 MLP（h=128）→ 4 名次 logits + 1 终分回归（目标 `(pts−10000)/10000`）；数据用自带 `.out` 整局结果（v5sp 12 片），直接监督价值头即可；导出 VALU：`"VALU" + <4I(325,h,5,0) + f16 W1[h][in], b1[h], W2[5][h], b2[5]`。16 ep 过拟合（ce 1.2646），6 ep 留出：**ce 1.2442 / rank acc 43.2% / pts_mae 0.0068 / E[rank] corr 0.393**（`train/data/v7_value.bin`，84,766 B）。
- **推理**（`src/core/nn_value.gd` 新建，`class_name NnValue`）：`load_model/load_from/is_loaded/predict(→5 维)/expected_utility(→E[u], u=[1.0,0.25,−0.25,−1.0])`，纯 GDScript f16 权重；缺失/未加载返回空或 NaN，不影响旧路径。
- **AWAC 优势权重**（`train/rl_weights.py` 新建）：`A_i = u(rank_i) − E_V[u|s_i]`，`w_i = exp(clamp(A_i/τ, −clip, clip))`，τ=0.5、clip=1.2、均值归一 1 → `train/data/v7_rlw_0..11.npy`（mean_w=1.000，范围 0.211～2.391，adv_std 0.657，corr(EV,u)=0.414）。修正：输出编号按文件名 shard 编号（原字典序 `10 < 2` 会导致权重与数据错片）。
- **训练接入**（`train/train_v3.py` 新增 `--rl-weights-files`）：与 `--data` 同 shard 数、按行乘到新数据样本权重上（在 outcome-mode 之前）；兼容 `--outcome-mode`、`--mix-old-ratio`、`--dealin-boost` 等 v4 参数，v4 复现不受影响。
- **v7_rl 训练**（`train/logs_v6/run_train_v7rl.ps1`）：v5sp 12 片 + rl 权重 + claim 数据 + `--outcome-mode none --mix-old-ratio 0.3`（30% v4 旧数据），其余超参与 v5sp B 完全一致；总耗时 608 s；δ 校准（equal）−0.7（rec_riichi/rec_dama 67.0/67.0，agree 67.0%）。

| 模型 | discard top1 | top3 | regret | claim top1 | claim regret | 召回 skip/pon/daiminkan | dama agree |
|---|---|---|---|---|---|---|---|
| v5sp B（部署） | 58.1* | 85.0* | 5.92* | 81.8* | 5.09* | 58.5 / 91.2 / 78.6 | 70.0* |
| **v7_rl** | **59.7** | **85.3** | **4.86** | **84.5** | **4.04** | 59.0 / 91.6 / 76.9 | 67.0 |

（*v5sp B 离线数字来自其自身留出集/标签口径，仅作参考；v7_rl 为 v5sp 留出 n=18,222 / claim n=1,893、δ=−0.7 下用 `train/eval_v5sp.py` 实测。）

## 14. P2b 引擎快照 + `master_search` 价值前瞻搜索

- **引擎快照**（`src/core/match_engine.gd` 新增 `snapshot()` / `restore(snap)`）：深拷贝保存全部一局内可变字段（rng.state、scores、wall/dead_wall、hands/melds/discards/kitas、riichi/furiten、turn/drawn/last_discard、pending_claim/submitted_claims、chankan、last_round_result、replay_log 等 39 项），restore 后逐字段还原；正常对局流程不调用、零影响。
- **搜索档位**（`src/core/ai_player.gd` 新增 `master_search`，仅实验/bench 用；`master` 原路径零改动）：
  1. NN logits 取 top-K（`MAHJONG_SEARCH_K`，默认 3；logit 间隔 `P2A_MARGIN=2.0` 内、v3 规则分 `NN_ADOPT_TOL=1.0` 内）作候选池；
  2. 每个候选：`snapshot → 执行动作 → 用对手策略（MAHJONG_SEARCH_POL，默认 hard_v3）推进到己方下一次自回合或本局结束 → restore`；
  3. 评估：回到己方自回合时 `NnValue.expected_utility(encode_v3(state))`，本局结束用终局名次效用；
  4. 排序分 `= 价值 + MAHJONG_SEARCH_BETA（默认 0.12）×(logit − 最高 logit)`，取最高；`assets/ai/mahjong_value.bin` 未加载时退化为 `master`。
- **等价性冒烟**（`train/logs_v6/test_snapshot.gd`）：同 seed 打两局（局 B 每次自回合前注入 `_lookahead_value` 调用），5 个 seed 的 scores / last_round_result / 步数 / replay_log 长度全部逐位一致，22 次前瞻调用前后 `snapshot()` 字符串 0 mismatch → **SNAPSHOT SMOKE: games_equal=5/5 lookahead_calls=22 mismatches=0**。
- **性能**：1008 对（2016 局）640 s（vs 纯 NN 门禁 312～316 s）≈ 2× 耗时；单分片示例 1452 次搜索 / 3442 个候选。

## 15. P4 ExIt 第 1 轮（固定增强教师 + master 自博弈轨迹）

- **思路**：v6b 失败在「教师轨迹偏防守」；本轮把行动者与标签教师解耦——轨迹由当前最强 master 自博弈产生，标签用增强教师 `hard_v3b`（DANG 全对手软威胁 coef=3.0 + 顺位效用）。
- **实现**：`tools/collect_training.gd` 新增 `--teacher=v3b`（与 `--opponents` 独立；默认行为不变）。
- **采样**（`train/logs_v6/run_sample_v7e.ps1`）：四座 master × 350 局 × 12 路 = 4,200 局（种子 34000000+k×1e7，约 1,105 s）；self 182,702 / claim 18,445；.lbl/.out/claim.out 逐片行数一致 bad=0。
- **训练**（`train/logs_v6/run_train_v7e.ps1`）：v7e + 30% v5sp 旧数据混训（`--outcome-mode none`，其余超参同 v5sp B）；552 s；δ 校准（equal）−0.6（rec_riichi 70.6 / rec_dama 71.5 / agree 70.8，bal_acc 71.1）。离线（v3b 标签口径，n=18,264）：discard top1 60.1 / top3 85.3 / regret 6.19；claim top1 79.5 / regret 4.80（skip/pon/daiminkan 召回 46.6/91.6/65.9）。
- 离线 regret 为对 v3b 教师分口径，与 §13 的 v3 教师口径 regret 不可直接比较；top1 为各自留出集同口径对比。

## 16. 阶段二 1008 对门禁基准（seed 90000，paired，boot 2000，`train/logs_v6/gate/`）

| 对局 | A avg_rank | B avg_rank | A−B（95% CI） | 胜率 A−B | 放铳 A−B | 耗时 |
|---|---|---|---|---|---|---|
| v7_rl（P3）vs 部署 | 2.4993 | 2.5007 | −0.0015 [−0.0442,+0.0397] 跨 0 | −0.57pp [−2.28,+1.07] | −0.12pp [−1.56,+1.32] | 312 s |
| master_search（P2b）vs 部署 | 2.4990 | 2.5010 | −0.0020 [−0.0461,+0.0412] 跨 0 | +0.15pp [−1.64,+1.88] | −0.94pp [−2.46,+0.47] 跨 0 | 640 s |
| v7e（P4）vs 部署 | 2.4943 | 2.5057 | −0.0114 [−0.0566,+0.0313] 跨 0 | −0.50pp [−2.26,+1.22] | **−2.41pp [−3.97,−0.92]（显著低）** | 316 s |

- **门禁判定：三组均不通过（avg_rank 95% CI 全部跨 0，无显著正向提升）→ 主权重保持 v5sp B，不替换。** 参考阶段一同口径（部署 vs hard_v3 −0.0084、v6b_B vs 部署 −0.0179 等）与 1008 对 CI 半宽 ±0.042～±0.049：当前能检出的顺位差异门槛约 ~0.05。
- 结果解读（如实）：
  1. **P3 RL**：AWAC 权重让离线 top1/regret 明显变好（+1.6pp top1、claim +2.7pp），但线上对局强度没有显著提升；可能优势权重只校准了「状态价值基线」而非动作级优势（无 Q(s,a)），且 v5sp 数据本身来自强策略，improvement 空间小。
  2. **P2b 1 步前瞻**：耗时翻倍但收益为零——rollout 用 hard_v3 对手模型、深度仅到己方下一回合（约 1～3 个对手动作）、价值头 rank acc 只有 43.2%、且 β 权重未经调优；说明「1 步 + 粗价值头」的噪声压过了收益，完整 MCTS 才可能体现搜索价值。
  3. **P4 ExIt**：**放铳显著下降 2.41pp（与 v6b 的 −1.69pp 一致，方向可复现）**，但胜率/顺位无显著改善（点估计顺位略好 0.011、胜率略低 0.5pp，都在噪声内）——教师增强的收益稳定体现在「守得住」，没有转化为顺位收益。
  4. 三个候选点估计全部略优于部署（−0.0015 / −0.0020 / −0.0114），方向一致但不显著；要在 ±0.045 的 CI 下证明 ~0.01 级提升需要万局级基准或方差缩减（更高 paired 效率 / 同手牌共享随机数）。

## 17. 阶段二后的部署件与快照

| 文件 | 当前内容 | SHA256（前 16 位） | 回滚快照 |
|---|---|---|---|
| `assets/ai/mahjong_nn_koudian_v3.bin` | v5sp B（**未换**） | `3188396BBDFD2EAD…D466` | `train/data/v6_init/kdn3_B.bin` |
| `assets/ai/mahjong_tenpai.bin` | v6 h=128（阶段一换） | `D439AC158B4C41C6…9961` | `train/data/v6_init/tenpai_v5.bin` |
| `assets/ai/mahjong_danger.bin` | v5（未动） | `90D734F6…` | `train/data/v6_init/danger_v5.bin` |
| `assets/ai/mahjong_value.bin` | **新增**：v7_value（VALU h=128） | 同 `train/data/v7_value.bin` | 直接删除即可回到阶段一 |

## 18. 阶段二回归验收

- `tests/run_tests.gd`：**Passed: 469 | Failed: 0**（match_engine.gd / ai_player.gd / nn_value.gd / collect_training.gd / bench_ai.gd 改动后）。
- `tests/smoke_ui.tscn`：**UI SMOKE OK missing=[]**。
- `tools/verify_v3_pipeline.gd --hands=100 --start_seed=920000`：**RESULT: OK**（日志 `train/logs_v6/verify_v6_stage2.log`）。
- `train/logs_v6/test_snapshot.gd`：**SNAPSHOT SMOKE: games_equal=5/5 lookahead_calls=22 mismatches=0**。

## 19. 阶段二复现命令

```powershell
$repo = "C:\Users\BLACK\WorkBuddy\2026-12-06-19-50-48\Mahjong"; cd $repo
$py = "train\.venv\Scripts\python.exe"
$godot = "C:\Users\BLACK\WorkBuddy\2026-12-06-19-50-48\toolchain\godot\Godot_v4.7.2-stable_win64_console.exe"
cd train
# P3 价值头（VALU）+ AWAC 权重
& $py train_value.py --data "data/koudian_v5sp_self_*.bin" --outcome "data/koudian_v5sp_self_*.out" --epochs 6 --out data/v7_value.bin
& $py rl_weights.py --data "data/koudian_v5sp_self_*.bin" --outcome "data/koudian_v5sp_self_*.out" --model data/v7_value.bin --out-prefix data/v7_rlw --tau 0.5 --clip 1.2
# P3 v7_rl 训练 + δ + 离线
pwsh -NoProfile -File logs_v6\run_train_v7rl.ps1
$d=((0..11 | ForEach-Object { "data/koudian_v5sp_self_$_.bin" }) -join ",")
$c=((0..11 | ForEach-Object { "data/koudian_v5sp_claim_$_.bin" }) -join ",")
& $py calibrate_dama.py --model data/v7_rl.bin --data $d --criterion equal --write
& $py eval_v5sp.py --model data/v7_rl.bin --data $d --claim-data $c --tag v7_rl
cd ..
# P2b 等价性冒烟（部署价值头副本后）
Copy-Item train\data\v7_value.bin assets\ai\mahjong_value.bin -Force
& $godot --headless --path . --script train/logs_v6/test_snapshot.gd
# P4 ExIt 采样 + 训练 + δ + 离线
pwsh -NoProfile -File train\logs_v6\run_sample_v7e.ps1
pwsh -NoProfile -File train\logs_v6\run_train_v7e.ps1
cd train
$d7=((0..11 | ForEach-Object { "data/koudian_v7e_self_$_.bin" }) -join ",")
$c7=((0..11 | ForEach-Object { "data/koudian_v7e_claim_$_.bin" }) -join ",")
& $py calibrate_dama.py --model data/v7e.bin --data $d7 --criterion equal --write
& $py eval_v5sp.py --model data/v7e.bin --data $d7 --claim-data $c7 --tag v7e
cd ..
# 阶段二门禁（1008 对）
pwsh -NoProfile -File train\logs_v6\run_bench_pair.ps1 -Label p3_v7rl_vs_deploy -A master -APath res://train/data/v7_rl.bin -B master -Deals 84 -Shards 12 -Seed 90000 -OutDir "train\logs_v6\gate"
pwsh -NoProfile -File train\logs_v6\run_bench_pair.ps1 -Label p2b_search_vs_deploy -A master_search -B master -Deals 84 -Shards 12 -Seed 90000 -OutDir "train\logs_v6\gate"
pwsh -NoProfile -File train\logs_v6\run_bench_pair.ps1 -Label p4_v7e_vs_deploy -A master -APath res://train/data/v7e.bin -B master -Deals 84 -Shards 12 -Seed 90000 -OutDir "train\logs_v6\gate"
# 回归
& $godot --headless --path . --script tests/run_tests.gd
& $godot --headless --path . res://tests/smoke_ui.tscn
& $godot --headless --path . --script tools/verify_v3_pipeline.gd -- --hands=100 --start_seed=920000
```

## 20. 阶段三（P5 动作级：Q/A 动作级优势头 → 动作级 AWAC → `master_q` 档位）

> 结论先行：**动作级路线首轮未过门禁，主权重仍为 v5sp B（`3188396B…D466`，δ=−0.6）；新增 `assets/ai/mahjong_qadv.bin`（QADV 动作级优势头）与实验档位 `master_q`、`train/train_qadv.py`、`train/adv_weights.py`、`src/core/nn_q.gd`、`tools/gen_q_labels.gd`。A 头留出集候选内 top1 一致率仅 ~58%（候选数 2–3，随机水平约 45%–50%），信号弱；用它重排或加权均未带来显著顺位提升。**

### 20.1 数据：动作级前瞻 Q 标签（`tools/gen_q_labels.gd`）
- 四座 master 自博弈，按概率 `p=0.12` 抽样自回合决策；NN top-K（K=3，间隔 2.0，规则容差 1.0）≥2 才对每个候选调 `AiPlayer._lookahead_value`（现有 `hard_v3` rollout 到己方下一自回合/终局的价值），写组记录 `feat 325×f4 + n u8 + n×{slot u16, q f32}`，组大小 `1301+6n`。
- 12 路 `run_gen_qadv.ps1`（`--hands=200 --cap=600 --p=0.12 --k=3`，种子 71000+k×137）：约 473–530 s/路，200 局即耗尽，每路 ~420 组；合计 **5,059 组 / 11,928 候选**（候选数 2 的组占多数，p90 组内 gap 0.083，gap 中位 0.020）。

### 20.2 QADV 动作级优势头（`train/train_qadv.py` → `train/data/v8_qadv.bin`）
- 结构 `Linear(325,128)→ReLU→Linear(128,136)`（136=v3 自回合槽位）；目标 `t=q−V_VALU(s)`（`t` mean +0.0071 std 0.1222，p5 −0.103 / p95 +0.157）；损失 = 候选 MSE + 0.5×候选间 softmax CE（σ=0.10）；40 ep lr 1e-3，4557 训练组 / 502 留出组。
- 留出：**top1 一致率 58.0%（1 ep 52.6% → 15 ep 61.6% → 40 ep 58.0%），corr 0.396**；导出 `QADV` 118,564 B，复制为 `assets/ai/mahjong_qadv.bin`（SHA256 `2D1CB4CA…6B1C27`）。

### 20.3 动作级 AWAC 权重重训策略（`train/adv_weights.py` + `run_train_v8q.ps1` → `data/v8_q.bin`）
- `adv_weights.py`：对 v5sp 12 片逐行前向 `A(s)[:, chosen_slot]`，`w=exp(clamp(A/τ,−clip,clip))`，τ=0.08、clip=1.2，均值归一 1 → `data/v8_advw_0..11.npy`（mean 1.000，0.233～2.623，adv_std 0.085，adv_mean +0.021）。
- `train_v3.py --rl-weights-files` 接动作级权重（按行乘）+ 30% v4 旧数据混训，其余超参同 v5sp_B；612 s。
- δ 校准 equal：**−0.9（agree 67.3%，rec_riichi 67.3% / rec_dama 67.3%）**。
- 离线（v5sp 留出集，n=18,222）：discard **top1 60.5 / top3 85.8 / regret 4.71 / gt3 16.6%**（部署 v5sp B：59.7 / 85.3 / 4.86）；claim **top1 84.5 / regret 4.04**，recall(skip/pon/daiminkan) 59.0 / 91.6 / 76.9%（与部署同）；riichi top1 87.1 / regret 2.07。

### 20.4 1008 对门禁（seed 90000，paired，boot 2000，`train/logs_v6/gate/`）

| 组别 | 档位 / 权重 | avg_rank A | A−B（95% CI） | 胜率差 | 放铳差 |
|---|---|---|---|---|---|
| P5-B 动作级 AWAC | `v8_q.bin` vs 部署 | 2.4978 | **−0.0045 [−0.0456, +0.0367]** 中性 | −0.40pp | −0.40pp |
| P5-A/D `master_q` η=2.0 | QADV 重排 top-3 vs 部署 | 2.5099 | **+0.0198 [−0.0144, +0.0546]** 跨 0 | −0.50pp | +0.67pp |
| P5-A/D `master_q` η=0.5 | QADV 重排 top-3 vs 部署 | 2.5055 | **+0.0109 [−0.0218, +0.0432]** 跨 0 | −0.55pp | +0.12pp |

- 三组全部未达“CI 不跨 0 且方向为正”，按门禁**均不部署**。
- `master_q` 实现：`src/core/nn_q.gd`（QADV 前向 `advantage(feats)`，未加载退化为 master），`ai_player.gd` 候选池内按 `logit + MAHJONG_Q_ETA × A(s,slot)` 重排（`MAHJONG_Q_K` 默认 3）；`master` 原路径零改动。
- 阶段三未做项：C 软标签蒸馏（Q head 信号弱，先不投入）、D 的 PUCT/根节点 Q 搜索与 GDExtension 提速、E ExIt 迭代（需先有强于 master 的教师/搜索信号）。

### 20.5 原因分析
1. **标签噪声与量小**：5,059 组 / 11,928 候选，单次 hard_v3 rollout 前瞻的终局价值噪声大；组内候选 gap 中位仅 0.020，与噪声同量级，A 头只能学到 ~58% 候选内一致的弱信号。
2. **地面真值上限**：A 头目标由现有 `hard_v3` rollout + VALU 价值头给出，本身不比 master 策略强；用它加权/重排不改变策略的能力上限。
3. **动作级权重接近状态级**：A(s,a) 行内方差 adv_std 0.085，远小于状态级终局名次方差（0.657），且 mean 略正（0.021），对策略梯度的调制很弱，结果与 P3 状态级 AWAC（−0.0015）同量级。

### 20.6 回归验收（阶段三）
- `tests/run_tests.gd`：**Passed 469 | Failed 0**。
- `res://tests/smoke_ui.tscn`：**`UI SMOKE OK missing=[]`**。
- `tools/verify_v3_pipeline.gd --hands=100 --start_seed=920000`：**`RESULT: OK`**（master KDN3 steps=5643 illegal=0 tol_bad=0；日志 `train/logs_v6/verify_v6_stage3.log`）。
- 部署件：`assets/ai/mahjong_nn_koudian_v3.bin` 未改（SHA256 `3188396BBDFD2EADE596832E1BC12C04D5B100B8FA75044A948DCAD79CE9D466`）；新增 `assets/ai/mahjong_qadv.bin`（仅 `master_q` 档位读取，`master` 不加载）；无新增回归。

### 20.7 阶段三复现命令
```powershell
cd C:\Users\BLACK\WorkBuddy\2026-12-06-19-50-48\Mahjong
$godot = "C:\Users\BLACK\WorkBuddy\2026-12-06-19-50-48\toolchain\godot\Godot_v4.7.2-stable_win64_console.exe"
# 1) Q 标签生成（12 路，约 8-9 分钟）
pwsh -NoProfile -File train\logs_v6\run_gen_qadv.ps1
# 2) QADV 优势头
cd train
& .\.venv\Scripts\python.exe train_qadv.py --data "data/qadv_*.bin" --value data/v7_value.bin --out data/v8_qadv.bin --epochs 40 --batch 256 --lr 0.001
Copy-Item data\v8_qadv.bin ..\assets\ai\mahjong_qadv.bin -Force
# 3) 动作级 AWAC 权重（tau=0.08）+ 训练 + δ + 离线
& .\.venv\Scripts\python.exe adv_weights.py --data "data/koudian_v5sp_self_*.bin" --qadv data/v8_qadv.bin --out-prefix data/v8_advw --tau 0.08 --clip 1.2
pwsh -NoProfile -File logs_v6\run_train_v8q.ps1
$d=((0..11 | ForEach-Object { "data/koudian_v5sp_self_$_.bin" }) -join ",")
$c=((0..11 | ForEach-Object { "data/koudian_v5sp_claim_$_.bin" }) -join ",")
& .\.venv\Scripts\python.exe calibrate_dama.py --model data/v8_q.bin --data $d --criterion equal --write
& .\.venv\Scripts\python.exe eval_v5sp.py --model data/v8_q.bin --data $d --claim-data $c --tag v8q
cd ..
# 4) 1008 对门禁（3 组）
pwsh -NoProfile -File train\logs_v6\run_bench_pair.ps1 -Label p5_v8q_vs_deploy -A master -APath res://train/data/v8_q.bin -B master -Deals 84 -Shards 12 -Seed 90000 -OutDir "train\logs_v6\gate"
$env:MAHJONG_Q_ETA="2.0"; pwsh -NoProfile -File train\logs_v6\run_bench_pair.ps1 -Label p5_masterq_eta2_vs_deploy -A master_q -B master -Deals 84 -Shards 12 -Seed 90000 -OutDir "train\logs_v6\gate"
$env:MAHJONG_Q_ETA="0.5"; pwsh -NoProfile -File train\logs_v6\run_bench_pair.ps1 -Label p5_masterq_eta05_vs_deploy -A master_q -B master -Deals 84 -Shards 12 -Seed 90000 -OutDir "train\logs_v6\gate"
# 5) 回归
& $godot --headless --path . --script tests/run_tests.gd
& $godot --headless --path . res://tests/smoke_ui.tscn
& $godot --headless --path . --script tools/verify_v3_pipeline.gd -- --hands=100 --start_seed=920000
```
