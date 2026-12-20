# 山西扣点神经网络训练实录（`docs/train_koudian.md`）

本文档记录朔州版（`1.4.0`）为 `master`（雀圣）档训练策略网络的全过程、实测指标和结论边界。上游日式立直版的大模型方案见 [`train.md`](train.md)，本文只针对山西扣点（4 人 1 局、牌点算胡、包胡包杠）这套规则。

---

## 1. 为什么从"回归教师评分"起步，而不是直接模仿出牌

第一轮尝试用**硬档 AI 出牌做硬标签**（分类任务，153 维特征 → 34 类牌型）。33 万个样本、15 个 epoch 后：

- 验证集 top-1 只有 **52.3%**，且第 12 个 epoch 后就不再上涨；
- 对局基准立刻打回原形：`master` 平均顺位 **2.660**，`hard` **2.340**（200 局交换座位），一位率 15.0% vs 32.3%。

根因在标签本身：硬档引擎的评分表里，**平均有 1.7 张牌并列最优**（孤张字牌、无关中张），此时"人类/引擎挑了哪一张"几乎是随机噪声。分类网络被迫去拟合这种矛盾标签，学到的不是评价，而是噪声的平均值。

因此改为**回归教师的整张评分表**：每条样本除了特征，还记录 34 个牌型各自"比最优低多少分"（float16，`≤0`，非法牌型填哨兵 `-30`）。网络输出重解释为"评分差"（logits 越大越好），推理端仍然只做 `argmax`，与原来的网络格式完全兼容。

---

## 2. 数据采集

`tools/collect_training.gd`（headless 自对弈，硬档 AI 四家同桌，每条决策都采样）：

```powershell
godot --headless --path . --script tools/collect_training.gd -- --hands=2000 --out=res://train/data/part1.bin --start_seed=31000 --difficulty=hard
```

- 单样本 **719 字节**：`153×f32 特征 + 34×u8 合法 mask + u8 动作 + f32 价值目标 + 34×f16 评分差`。
- 单进程约 **0.7 局/秒、43 条样本/局**；本机 6 核 12 线程，开 5 路并行（`train/logs2`），约 **30 分钟**拿到 **281,829 条**样本（193 MB，`train/data/koudian_gap.bin`，已在 `.gitignore` 中）。
- 特征编码见 `src/core/nn_features.gd`（手牌张数/副露/听口/安全度/场况等 153 维），教师评分来自 `AiPlayer.hard_discard_scores()`（对 `_hard_turn` 内部的候选评分表的只读暴露，不改变原有出牌逻辑）。

## 3. 训练

`train/train_policy.py`（PyTorch，CPU 即可，20 epoch 约 20 秒）：

```powershell
cd train
.venv\Scripts\python.exe train_policy.py --data data/koudian_gap.bin --epochs 20 --batch 512 --lr 0.0008 `
    --h1 192 --h2 192 --out data/koudian_v3.bin
```

- 损失：`SmoothL1(logits, clamp(评分差, -12, 0) / 4)` × mask + `0.1 × MSE(价值头, 单局分数变化)`。
- 评分差下限截到 `-12` 点：远端的差距对排序没有意义，截断后梯度集中在"接近的分歧"上。

## 4. 实测指标

**逐决策离线评估**（`train/eval_regret.py`，前 4 万条样本，教师=硬档）：

| 模型 | 命中教师最优集合 | 前三含最优 | 平均评分损失 | 损失 > 3 点占比 |
| :--- | :---: | :---: | :---: | :---: |
| 分类版（v2, 128×128） | 73.3% | 89.3% | 4.27 点 | 16.1% |
| **回归版（v3, 192×192）** | **74.0%** | **89.3%** | **2.68 点** | **13.7%** |

**对局基准**（`tools/bench_ai.gd`，4 人单局、两家对两家、逐局交换座位）：

| 对阵 | 局数 | 高档平均顺位 | 低档平均顺位 | 一位率 | 放铳率 |
| :--- | :---: | :---: | :---: | :---: | :---: |
| 纯神经网络 master vs hard | 200 | 2.565 | 2.435 | 20.0% vs 28.0% | 21.8% vs 26.3% |
| 分类版 master vs hard | 200 | 2.660 | 2.340 | 15.0% vs 32.3% | 21.3% vs 26.0% |
| **仲裁版 master vs hard** | **300** | **2.503** | **2.497** | **25.2% vs 24.3%** | **24.7% vs 24.8%** |

结论很清楚：**纯网络（哪怕回归版）仍然弱于硬档**，因为它是在"模仿一个比自己更强的搜索型启发式"，蒸馏最多只能逼近、不可能超过教师。

## 5. 最终采用的 master 档结构：硬档评分打底 + 网络仲裁

`AiPlayer._nn_arbitrate_discard()`：

1. 先跑硬档 `_hard_turn` 拿到全部候选评分表（这一步本来就要跑，无额外成本）；
2. 若**前二评分差 > 8 点**，说明硬档很确定，直接采纳，**不跑网络**（省 4–6 ms）；
3. 否则此时是"接近平手"的模糊局面，才编码特征、跑网络；
4. 网络首选若与硬档最优**分差 ≤ 1 点**才采纳，否则仍用硬档。

这样单步最坏损失被钳在 1 分以内，300 局实测与硬档**统计上打平（2.503 vs 2.497，差异约 0.006，远小于抽样误差 ±0.05）**，既把权重接进了对局，又没有牺牲强度。

## 6. 权重与复现

- 权重：`assets/ai/mahjong_nn_koudian.bin`（143 KB，`KDNN` 头 + f16 权重，192-192-34，纯 GDScript 推理，单步约 10 ms）。
- 加载器：`src/core/nn_ai_koudian.gd`（`predict()` 出牌，`predict_logits()` 供仲裁/调试）。
- 重新训练后覆盖该文件即可生效；未放权重时 `master` 档自动回落到硬档行为（与之前一致）。
- 因 `.bin` 走 `export_presets.cfg` 的 `include_filter="*.json,*.bin"`，APK/HAP 重新导出时会自动带上。

## 7. 若要真的超过硬档，下一步只能换教师

按现有规则内核，可行方向（按性价比排序）：

1. **人类牌谱蒸馏**：手机版已经在记录 JSONL 牌谱（含四家完整手牌与全部决策），攒够几千局自己的对局后，用"人类实际怎么打 + 结果"做模仿学习，再和硬档评分做混标。这是唯一能引入硬档启发式之外信息的路子。
2. **搜索型教师**：对每个决策做 K 次完整 rollout（用硬档策略打到底）取平均得分作为标签。等价于把硬档的 2 步预读扩到"打完整局"，理论上强于硬档，但采样成本会涨两个数量级（单样本从毫秒级变成秒级），需要先给 `MatchEngine` 加深拷贝/快照能力。
3. **自对弈强化学习（PPO）**：上游项目的实践结论（见 `train.md` §5）是——在这个特征规模下，PPO 需要百万局级自对弈才能稳定超过蒸馏基线，否则会在留出集上退化。不建议作为下一步。

## 8. 复现命令汇总

```powershell
# 1) 采样（多开几个窗口跑不同 --start_seed / --out）
godot --headless --path . --script tools/collect_training.gd -- --hands=2000 --out=res://train/data/part1.bin --start_seed=31000 --difficulty=hard

# 2) 合并分片（按 719 字节记录边界截断，防止进程被结束时留下半条记录）
#    见 docs 同目录脚本片段，或直接用 python 顺序拼接

# 3) 训练
cd train; .venv\Scripts\python.exe train_policy.py --data data/koudian_gap.bin --epochs 20 --h1 192 --h2 192 --out data/koudian_v3.bin

# 4) 离线指标
.venv\Scripts\python.exe eval_regret.py --data data/koudian_gap.bin --model data/koudian_v3.bin

# 5) 对局基准
cd ..; godot --headless --path . --script tools/bench_ai.gd -- --hands=300 --a=master --b=hard
```
## 9. v2：回放分析模型（自回合 136 槽 + 鸣牌 3 槽，KDN2）

> 详细交付报告见 `docs/koudian_v2_report.md`，回放接入口径见 `docs/koudian_v2_replay_contract.md`。本节只记要点与数据，方便查历史。

- **目标**：给回放分析产出「全动作统一评分表」——自回合 136 槽（`discard:t` 0..33、`riichi:t` 34..67、`ankan:t` 68..101、`shouminkan:t` 102..135）+ 鸣牌 3 槽（skip / pon / daiminkan）。对局 master 仍用 v1 34 类权重，接口不动。
- **特征不变**：`NnFeatures.encode()` 153 维布局原样保留；鸣牌新增 `NnFeatures.encode_claim()` 191 维 = 153 + 被鸣牌牌型 one-hot 34 + 打牌者座位 one-hot 4。
- **导师分接口**（`AiPlayer.hard_self_action_scores()` / `hard_claim_scores()`，只读，`_hard_turn` / `_hard_claim` 的既有决策未变）：与硬档评分同式；「引擎允许报听但 `_eval_state` 判死听」的牌型，`riichi:t` 封顶到硬档当前最高候选分（`min(discard+1.0, hard_best)`），保证评分表 argmax 恒等于硬档实际动作。
- **数据**：`tools/collect_training.gd --split=self|claim|both --out=... --out-claim=...`。记录格式：self 1026 B/条（153×f32 + 136×u8 mask + u16 action + f32 value + 136×f16 gap）、claim 778 B/条（191×f32 + 3×u8 mask + u8 action + f32 value + 3×f16 gap）。gap = `clamp(score − 本状态合法槽最高分, -60, 0)`，非法槽 −30；value = `clamp(局末分数变化/4000, -2, 2)`。
  - 自回合 8 路×1250 局（`--split=both`，种子 `3100000+k*10000000`）→ `koudian_v2_self.bin` 435,495 条（446.8 MB）；其中可报听 22,806、有暗杠选项 1,369、有加杠选项 3,357。
  - 鸣牌：上述 `both` 得 45,999 条，再 8 路×2500 局 `--split=claim`（种子 `6100000+k*10000000`）得 91,837 条 → 合并 `koudian_v2_claim_all.bin` 137,836 条。
  - 留出：每个文件取尾部 10%（self 43,549 条 / claim 13,783 条），训练脚本与评估脚本用同一规则。
- **模型**：主干 153→192→192（ReLU）→ self head 136 + value 1；鸣牌独立小 MLP 191→256→3。KDN2 文件 286,016 B（头 40 B `"KDN2"` + 9×u32 + 12 组 f16 张量）；v1 文件 146,782 B 由同一主干 `W_self` 前 34 行 / `b_self` 前 34 项直接切出（逐张量核对相等）。
- **训练配方**（`train/train_v2.py`，CPU 12 线程 512 s；`--device dml:1` 也可用，见报告 DirectML 结论）：
  `--epochs 40 --batch 512 --lr 0.0008 --h1 192 --h2 192 --suit-aug --scheduler cosine --w-discard 1 --w-riichi 0.3 --w-ankan 0.1 --w-shouminkan 0.1 --listwise-weight 1.0 --listwise-temp 2.0 --riichi-sample-boost 4.0 --seed 42`
  - 教训 1：四组等权（1,1,1,1）时，稀有组的梯度方差压倒 discard，8 epoch 后 discard 仅 56.1% / 11.35 点 → 改 `1 / 0.3 / 0.1 / 0.1` 并加 discard 34 槽的 listwise 辅助交叉熵（教师软分布 `softmax(clamp(gap,-12,0)/2)`）。
  - 教训 2：可报听局面的 `discard:t` 槽在 discard 组均值里权重只有 ~5%，模型会给它偏高的 logit 导致「报听二态方向」错；给「可报听局面」的 discard 槽损失行加权 4×（`--riichi-sample-boost 4.0`）后方向一致率 82% → 87%。
- **鸣牌 head**（`train/train_claim.py`）：`--hc 256 --epochs 80 --lr 0.0012 --batch 128 --suit-aug --skip-boost 2.0 --seed 42`，holdout top1 86.1%（hc 128/256/384 与数据 4.1 万→13.8 万、skip 加权 1/2 倍都在 85–86% 平台；90% 门槛未达，报告里给了按 margin 拆分的证据）。

**最终 holdout 指标**（`train/eval_v2.py`）：

| 组 | n | top1 | top3 | 平均评分损失（点） |
| :--- | ---: | ---: | ---: | ---: |
| discard | 43,549 | 78.4% | 92.2% | 1.83 |
| riichi | 2,277 | 91.1% | 99.9% | 0.97 |
| ankan | 140 | 100% | 100% | 0.00 |
| shouminkan | 304 | 100% | 100% | 0.00 |
| 鸣牌 3 槽 | 13,783 | 86.1% | — | 3.72 |

- 报听二态方向一致率 87.2%（2,277 可报听局面，教师最优=报听 2,259，模型最优=报听 1,999）。
- 注意：ankan 140/140、shouminkan 303/304 样本的合法槽只有 1 个（平凡 100%）；riichi 1,690/2,277 也只有 1 个合法报听槽。
- 回退保护：对局用的 `assets/ai/mahjong_nn_koudian.bin`（v1 切片）在官方 `eval_regret.py` 上 77.2% / 91.6% / 2.48 点（regret>3 点占比 11.9%），300 局 `bench_ai.gd --a=master --b=hard` 2.458 vs 2.542（master 更好）。

**复现命令汇总（v2）**：

```powershell
# 1) 自回合 + 鸣牌采样（8 路并行，脚本见 train/logs_v2/run_sample.ps1、run_claim_sample.ps1）
godot --headless --path . --script tools/collect_training.gd -- --hands=1250 --split=both --out=res://train/data/v2_self_p0.bin --out-claim=res://train/data/v2_claim_p0.bin --difficulty=hard --start_seed=3100000
godot --headless --path . --script tools/collect_training.gd -- --hands=2500 --split=claim --out-claim=res://train/data/v2c_claim_p0.bin --difficulty=hard --start_seed=6100000
cd train; .venv\Scripts\python.exe merge_v2.py            # → data/koudian_v2_self.bin、data/koudian_v2_claim.bin
# 把 data/koudian_v2_claim.bin 与 v2c_claim_p0..7.bin 顺序拼接 → data/koudian_v2_claim_all.bin（137,836 条）

# 2) 自回合 136 槽训练 → v2_run4_full.bin（hc=128 占位，仅 self 部分会被采用）+ v2_run4_v1.bin
.venv\Scripts\python.exe train_v2.py --data data/koudian_v2_self.bin --epochs 40 --batch 512 --lr 0.0008 --h1 192 --h2 192 --hc 128 --device cpu --suit-aug --scheduler cosine --w-discard 1 --w-riichi 0.3 --w-ankan 0.1 --w-shouminkan 0.1 --listwise-weight 1.0 --listwise-temp 2.0 --riichi-sample-boost 4.0 --eval-every 5 --seed 42 --out-full data/v2_run4_full.bin --out-v1 data/v2_run4_v1.bin

# 3) 鸣牌 head 训练 + 打包部署（替换 KDN2 的鸣牌张量，并重写 v1）
.venv\Scripts\python.exe train_claim.py --claim-data data/koudian_v2_claim_all.bin --hc 256 --epochs 80 --lr 0.0012 --batch 128 --suit-aug --skip-boost 2.0 --out-npz data/claim_final.npz --pack-self-full data/v2_run4_full.bin --out-full ../assets/ai/mahjong_nn_koudian_full.bin --out-v1 ../assets/ai/mahjong_nn_koudian.bin

# 4) 评估与自检
.venv\Scripts\python.exe eval_v2.py --full ../assets/ai/mahjong_nn_koudian_full.bin --data data/koudian_v2_self.bin --claim-data data/koudian_v2_claim_all.bin --holdout-frac 0.1
.venv\Scripts\python.exe eval_regret.py --data data/koudian_gap.bin --model ../assets/ai/mahjong_nn_koudian.bin
.venv\Scripts\python.exe check_kdn2.py ../assets/ai/mahjong_nn_koudian_full.bin
cd ..; godot --headless --path . --script tools/verify_v2_pipeline.gd -- --hands=120 --start_seed=910000
godot --headless --path . --script tools/bench_ai.gd -- --hands=300 --a=master --b=hard --mode=4p_single
```

## 10. v3（KDN3：态势感知 325 维 + 真实「不报听」+ 陪玩层 + master 全动作 NN 仲裁闭环）

> 详细报告见 `docs/koudian_v3_report.md`。不改变 §9（v2）的 `encode()` 153 维 / `encode_claim()` 191 维 / `hard_self_action_scores` / `hard_claim_scores` 契约；v3 另起 `encode_v3()` 325 维、`encode_claim_v3()` 363 维、`v3_self_action_scores` / `v3_claim_scores`、`hard_v3`（别名 `v3`）档位；`master` 档在 `assets/ai/mahjong_nn_koudian_v3.bin`（KDN3）存在时走 136 槽 + 3 槽 NN 仲裁闭环，缺失时回退旧 KDNN v1 路径。角色 `ai_profile`（dama_bias / riichi_aggression / defense_bias / flush_weight / call_tendency 及可选 temperature / blunder_rate）自 v3 起真正生效（默认权重与 `profile=null` 逐位一致）。

```powershell
# 1) 采样（8 路并行 hard_v3 教师自对弈，每路 600 局，约 18 分钟）→ train/data/koudian_v3_self_{0..7}.bin / koudian_v3_claim_{0..7}.bin
pwsh -NoProfile -File train\logs_v3\run_sample_v3.ps1

# 2) 训练 + 导出 KDN3（CPU，约 5 分钟）
cd train
.venv\Scripts\python.exe train_v3.py --data data/koudian_v3_self_0.bin,data/koudian_v3_self_1.bin,data/koudian_v3_self_2.bin,data/koudian_v3_self_3.bin,data/koudian_v3_self_4.bin,data/koudian_v3_self_5.bin,data/koudian_v3_self_6.bin,data/koudian_v3_self_7.bin --claim-data data/koudian_v3_claim_0.bin,data/koudian_v3_claim_1.bin,data/koudian_v3_claim_2.bin,data/koudian_v3_claim_3.bin,data/koudian_v3_claim_4.bin,data/koudian_v3_claim_5.bin,data/koudian_v3_claim_6.bin,data/koudian_v3_claim_7.bin --epochs 40 --claim-epochs 60 --batch 512 --claim-batch 256 --lr 0.0008 --h1 192 --h2 192 --hc 256 --device cpu --suit-aug --scheduler cosine --listwise-weight 1.0 --listwise-temp 2.0 --eval-every 5 --out data/v3_run1.bin
.venv\Scripts\python.exe check_kdn3.py data/v3_run1.bin

# 3) 部署（旧 mahjong_nn_koudian.bin(v1) 与 mahjong_nn_koudian_full.bin(KDN2) 保持不动）
Copy-Item data\v3_run1.bin ..\assets\ai\mahjong_nn_koudian_v3.bin -Force

# 4) 自检与基准
cd ..
godot --headless --path . --script tools/verify_v3_pipeline.gd -- --hands=100 --start_seed=920000
godot --headless --path . --script tools/bench_nn_speed.gd -- --iters=200
godot --headless --path . --script tools/bench_ai.gd -- --hands=200 --a=master --b=hard --mode=4p_single --seed=90000
```

v3 最终权重：`assets/ai/mahjong_nn_koudian_v3.bin`（KDN3，440,128 B，h1=h2=192、hc=256，SHA256 `06195F15E6764DB6DDC9761AE4E913AF8787581656176940A7BD17ABAC586AC0`）。留出指标：discard top1 75.0% / top3 88.7% / regret 3.83；riichi 89.9% / 99.8% / 1.39；ankan 75/75；shouminkan 174/174；报听方向一致率 83.5%；鸣牌 top1 81.0% / regret 5.27。verify_v3_pipeline 100 局全项 0 失配（含 master KDN3 5,568 步 0 越界、陪玩默认权重 5,104 步 no-op）；KDN3 推理 self 4.26ms / claim 3.43ms；tests 431/0；smoke UI OK。

## 11. v4（读牌小模型 TENP + 放铳/不报听/鸣牌加权 + 对手待牌提示 + CI 基准 + 工程收尾）

> 详细报告见 `docs/koudian_v4_report.md`。不改 v2/v3 任何特征或权重契约；`assets/ai/mahjong_nn_koudian_v3.bin` 已替换为 v4 权重（KDN3 440,128 B，SHA256 `8FC632BEFB8D005423B439823DDC96AD82843B45D8CFA0240F4D3BDADF8336E5`，头 reserved 位 f32 报听偏置 δ=−1.0）；新增 `assets/ai/mahjong_tenpai.bin`（TENP 10,586 B，46→64→35）。

```powershell
# 1) 采样（12 路并行 both/claim，约 19 分钟）→ train/data/koudian_v4_{self,claim}_*.bin / self_*.lbl / tenpai_*.bin
pwsh -NoProfile -File train\logs_v4\run_sample_v4.ps1

# 2) 读牌模型（约 30 秒）
cd train
.\.venv\Scripts\python.exe train_tenpai.py --data "data/koudian_v4_tenpai_*.bin" --epochs 12 --batch 1024 --lr 0.002 --h 64 --suit-aug --out ..\assets\ai\mahjong_tenpai.bin

# 3) KDN3 训练（CPU，约 5 分钟）
$self = (0..7 | ForEach-Object { "data/koudian_v4_self_$_.bin" }) -join ","
$lbl  = (0..7 | ForEach-Object { "data/koudian_v4_self_$_.lbl" }) -join ","
$clm  = (0..11 | ForEach-Object { "data/koudian_v4_claim_$_.bin" }) -join ","
.\.venv\Scripts\python.exe train_v3.py --data $self --self-labels $lbl --claim-data $clm --epochs 40 --claim-epochs 60 --batch 512 --claim-batch 256 --lr 0.0008 --h1 192 --h2 192 --hc 256 --device cpu --suit-aug --scheduler cosine --listwise-weight 1.0 --listwise-temp 2.0 --dealin-boost 2.0 --dama-boost 1.5 --claim-w-skip 1.4 --claim-w-pon 1.0 --claim-w-daiminkan 1.8 --eval-every 5 --out data/v4_run2.bin

# 4) 报听偏置校准（均衡召回口径）并部署
.\.venv\Scripts\python.exe calibrate_dama.py --model data\v4_run2.bin --data $self --criterion equal --write
.\.venv\Scripts\python.exe check_kdn3.py data\v4_run2.bin
Copy-Item data\v4_run2.bin ..\assets\ai\mahjong_nn_koudian_v3.bin -Force
```

v4 留出指标（v4_run2）：discard top1 73.0% / top3 87.9% / regret 4.60 / gt3 16.2%（n=21,322，数据集为新种子；不加权对照 73.4%/4.39，v3 旧数据同代码对照 74.9%/3.94 复现 v3）；riichi 89.4% / 1.90；ankan 65/65、shouminkan 169/169；claim n=3,376 top1 81.6% / regret 5.09，召回 skip 58.3% / pon 87.8% / daiminkan 74.8%（原始 49.5/91.6/66.0）；dama δ=−1.0 后两类召回 65.0% / 68.7%。TENP：tenpai acc 98.9%、P 100%、R 92.3%；waits top1 20.0%、pos_p 0.308 vs neg_p 0.187。验收：tests 445/0、smoke UI OK、verify_v3_pipeline `RESULT: OK`（KDN3 5,380 步 0 越界 0 tol_bad）；bench 200 局：master vs hard 2.435/2.565、master vs hard_v3 2.450/2.550、hard_v3 vs hard 2.458/2.543（rank 差 CI 均跨 0，仅 hard_v3 对 hard win% +7.0pp 显著）。**口径修正：旧 bench 把自摸计成放铳，真实点炮率 master 13.5%–15.5% 与 hard 14.8%–15.5% 持平。**

## 12. v5（1000 局基准定论 / 教师多样化与关键点采样 / 放铳危险模型 DANG）

> 详细报告见 `docs/koudian_v5_report.md`。**最终部署：KDN3 仍为 v4 权重（v5 不部署，已回滚）；TENP 升级 v5；DANG 模型与接口上线但防守成本入口默认关闭（`WaitInference.DANG_IN_DEFENSE=false`，系数 `DANG_PROB_COEF=3.0` 仅在开启时生效）。** v2/v3 的 encode/encode_claim/hard_* 契约未改。

- **① 1000 局基准（seed 90000，`train/logs_v5/bench1000_*.log`）**：master(v4) vs hard：rank 2.479:2.521（差 CI [−0.124,+0.037] 跨 0，不显著）；master vs hard_v3：2.458:2.542（CI [−0.161,−0.003] 不跨 0，胜率差 +2.0~+8.3pp，**显著但勉强**）；hard_v3 vs hard：2.480:2.520（不显著）。结论：v4 显著强于 hard_v3，对 hard 只能写“方向领先、未达显著”。
- **② 教师多样化 + 关键点采样**：`collect_training.gd` 新增 `_make_profiles`（每局每座位约 45% null + 4 类确定性档案）、`_opp_keypoint`（TENP/DANG 关键点重复写）、self 标签位语义（bit0 放铳 / bit1 关键点）、`--out-danger`/`_emit_danger`；`train_v3.py` 读位语义并新增 `--keypoint-boost`（默认 1.25）。踩坑：选动作与算 gap 必须传同一个 `profs[s]`（否则 top1 58.5%），修复后整批重采样。最终数据：self 218,437（放铳 0.82%）、claim 30,345、TENP 978,204、DANG 5,816,733（阳 1.1–1.2%）。
- **KDN3 v5 结果与决策**：discard top1 53.1% / top3 83.3% / regret 7.84 / gt3 25.5%（v4：73.0 / 87.9 / 4.60 / 16.2）；claim top1 79.7%；dama δ=−1.2（rec_riichi 75.6% / rec_dama 77.6%）。交叉评估（`train/eval_cross.py`）：v4 模型在 v5 留出也只有 50.7%，两模型互为一致率 67–68% → 隐藏风格档案使“同状态→教师动作”成为混合分布，学生输入无风格信息（契约不可改），不适合直接蒸馏；200 局同种子对照 v5 权重亦略差（vs hard_v3 2.555:2.445，vs hard 2.560:2.440）→ **不部署，资产回滚 v4（SHA256 8FC632BE…）**；`train/data/v5_run1.bin` 仅留档。
- **③ DANG**：`train/train_danger.py`（64→64→1，BCE，pos_weight 6，花色增广），留出 581,673 条：AUC 0.9673、pos_p 0.474 / neg_p 0.0348、@0.5 P 20.6% / R 45.9%；导出 `assets/ai/mahjong_danger.bin`（8,470 B，h=64）。`wait_inference.gd` 新增加载/前向/特征/`danger_prob`/`danger_table` 分支与 `_danger_partial` 优化（单次约 3.5 ms，数值一致）；`ai_player._defense_cost` 系数改 `danger_prob_coef()`。**开启（系数 8 或 3）200 局：hard_v3 放铳率 16.3%→13.0%，master 相对优势被抹平（2.505:2.495 / 2.470:2.530），关闭时 2.435:2.565 与基线同向** → 默认关，待用含 DANG 的教师评分重采样重训后再开。
- **TENP v5（部署）**：tenpai acc 99.2% / P 100% / R 95.5%；waits top1 18.5%，pos_p 0.340 vs neg_p 0.176；`assets/ai/mahjong_tenpai.bin` 10,586 B（SHA256 前缀 `9C940F5E037E52C7`），旧件 `train/data/tenpai_v4.bin`。
- **验收**：tests 469/0、smoke `UI SMOKE OK missing=[]`、verify_v3_pipeline（见 `train/logs_v5/verify_v5_final.log`）。

```powershell
# 复现（详见 docs/koudian_v5_report.md §9）
pwsh -NoProfile -File train\logs_v5\run_sample_v5.ps1
cd train
.\.venv\Scripts\python.exe train_tenpai.py --data "data/koudian_v5_tenpai_*.bin" --epochs 12 --batch 1024 --lr 0.002 --h 64 --suit-aug --out ..\assets\ai\mahjong_tenpai.bin
.\.venv\Scripts\python.exe train_danger.py --data "data/koudian_v5_danger_*.bin" --epochs 10 --batch 4096 --lr 0.002 --h 64 --pos-weight 6 --suit-aug --out ..\assets\ai\mahjong_danger.bin
# KDN3 v5（已评估：不部署）命令见 docs/koudian_v5_report.md §9
```

## 13. v5 自博弈（master 自博弈采样 + 整局结果加权 + 混 30% v4 旧数据重训 + 1000 局门禁）

> 详细报告见 `docs/koudian_v5_selfplay_report.md`。**部署：KDN3 更新为 B 权重（自博弈 + 30% v4 混训，δ=−0.6，SHA256 `3188396B…D466`，440,128 B）；v4 快照保留 `train/data/v5_bc_init.bin` 可回滚。** v2/v3 契约未改，TENP/DANG 未动。

- **① 采样（`train/logs_v5/run_sample_v5.ps1`）**：4 座全 master（部署 v4 KDN3 + δ=−1.0 + 线上 AiPlayer 仲裁，profiles 自动关），12 路 × 350 局 = 4,200 局（种子 `13000000 + k×1e7`，单路 981–1032 s，并行约 17 分钟）。产出 `train/data/koudian_v5sp_self_0..11.bin/.lbl/.out`（182,275 行，放铳 1,513 = 0.83%，关键点 65,307）、`koudian_v5sp_claim_0..11.bin/.out`（18,991 行）。`collect_training.gd` 新增 `--opponents=` / `--profiles=` / `--out-outcome=` / `--out-claim-outcome=`，每条样本 12B sidecar `<I hand_id, B seat, B rank0, B winner, B dealin, f pts>`（rank 同 bench_ai 口径）；样本名次分布 23.4/25.7/25.4/25.5%。
- **② 训练（`train/train_v3.py` 扩展 + `train/logs_v5/run_train_v5sp.ps1`）**：新增 `--outcome-mode=none|weight|filter|both`、`--rank-weights`（默认 1.5,1.0,0.6,0.3）、`--filter-max-rank`（默认 2，仅筛 train）、`--mix-old-ratio`、`--old-data/--old-self-labels/--old-claim-data`。行权重 = 结果权重 × 放铳 2.0 × 关键点 1.25 × dama 1.5，损失全部按行归一化加权；混旧按权重比例 `scale = r/(1−r)·W_new/W_old`。超参沿用 v4_run2（40/60 epoch、512/256 batch、lr 8e-4、h 192,192,256、cpu、suit-aug、cosine、temp 2.0）。
  - **A = `train/data/v5sp_A.bin`**（纯自博弈 + weight）：train 164,053 行，w_sum 150,917.9，296 s；δ 校准（equal）−0.5（rec_riichi 68.9 / rec_dama 69.0 / agree 69.0）。
  - **B = `train/data/v5sp_B.bin`**（A + 30% v4 旧数据）：新 164,053 + 旧 213,252 = 377,305 行（旧行 scale 0.2998，w_sum 新 150,917.9 + 旧 64,679.1）；claim 新 17,098 + 旧 33,809 = 50,907；686 s；δ 校准 −0.6（67.6 / 64.8 / 66.9，bal 66.2）。
- **③ 离线（`train/eval_v5sp.py`，统一 numpy 口径）**。新自博弈留出 n=18,222：v4 快照 56.3/82.2/6.59（top1/top3/regret），A 58.3/83.8/6.42，B **59.8/85.2/4.64**；claim top1 v4 83.7 / A 79.5 / B 83.6，skip 召回 53.6 / **40.2** / 53.4。v4 旧留出 n=21,322：v4 72.9/87.9/4.61，A 72.8/88.3/4.61，B **75.4/89.4/3.37**；claim top1 81.6 / 77.1 / **84.2**，skip 召回 58.3 / 42.4 / 61.9。→ B 两套留出集全面优于 v4；A 纯自博弈鸣牌 skip 召回退化。
- **④ 1000 局基准（seed 90000，boot 2000，6 组并行，`train/logs_v5/bench1000_v5sp*.log`；主档=当时部署 v4，`--a_path` 走备用槽加载被测权重，差 = A−B）**：
  - B vs hard：2.457 : 2.543，CI [−0.163, −0.009] **显著优**（win 26.5 vs 22.6 [+0.8,+6.9]）。
  - B vs hard_v3：2.441 : 2.559，CI [−0.199, −0.041] **显著优**；放铳 13.3 vs 16.1（[−5.2,−0.5]）显著更低。
  - B vs v4：2.489 : 2.511，CI [−0.099, +0.055] **跨 0 不显著**（点估计优 0.022；win/dealin/pts 持平）。
  - v4 vs hard（同口径基线）：2.470 : 2.531，CI [−0.142, +0.017] 跨 0。
  - A vs hard：2.477 : 2.523，CI [−0.120, +0.032] 跨 0，放铳 15.6 vs 13.8；A vs v4：2.494 : 2.506，CI [−0.094, +0.067] 跨 0。
- **⑤ 门禁与决策**：B vs hard / hard_v3 显著优，B vs v4 未达显著但无明显变差（离线一致优、对局无指标显著退化）→ 按「或至少不明显变差、如实说明」条款部署 B；**A 不部署**。回滚：`Copy-Item train\data\v5_bc_init.bin assets\ai\mahjong_nn_koudian_v3.bin -Force`。未显著原因：1000 局 rank 差 CI 半宽约 ±0.10，检出 0.02 级差异需万局级样本；整局 rank 行权信用分配粗、自博弈状态分布更难（v4 自身在新留出 top1 仅 56.3%）。
- **⑥ 验收**：tests 469/0（`tests_v5sp.log`）、smoke `UI SMOKE OK missing=[]`（`smoke_v5sp.log`）、verify_v3_pipeline 100 局 `RESULT: OK`（`verify_v5sp.log`：master KDN3 5,526 步 illegal=0 tol_bad=0，profile-noop mismatch=0）。
- **工具新增**：`nn_ai_koudian.gd` 备用权重槽（`preload_alt` / `predict_logits_alt` / `predict_claim_logits_alt`）、`ai_player.gd` `master_alt` 档位、`bench_ai.gd --a_path/--b_path`（只读不覆盖部署件）。

```powershell
# 复现（完整命令见 docs/koudian_v5_selfplay_report.md §9；单组基准模板）
pwsh -NoProfile -File train\logs_v5\run_sample_v5.ps1
pwsh -NoProfile -File train\logs_v5\run_train_v5sp.ps1
pwsh -NoProfile -File train\logs_v5\run_bench1000_v5sp.ps1
& $godot --headless --path . --script tools/bench_ai.gd -- --hands=1000 --a=master --a_path=res://train/data/v5sp_B.bin --b=hard --mode=4p_single --seed=90000 --boot=2000
# 部署 / 回滚
Copy-Item train\data\v5sp_B.bin assets\ai\mahjong_nn_koudian_v3.bin -Force
# Copy-Item train\data\v5_bc_init.bin assets\ai\mahjong_nn_koudian_v3.bin -Force
```

## 14. v6 阶段一（P0 配对基准 + P1 教师感知 + P1.5 教师增强/学生重训 + P2a 轻量重排）

> 详细报告见 `docs/koudian_v6_report.md`。**部署变更：仅 TENP 换为 `train/data/tenpai_v6_h128.bin`（SHA256 `D439AC15…9961`，h=128，21,082 B；旧快照 `train/data/v6_init/tenpai_v5.bin`）；KDN3 主权重保持 v5sp B（`3188396B…D466`），v6b_B 未过门禁不部署；P2a 负收益不启用。**

- **P0 配对基准**：`tools/bench_ai.gd` 新增 `--paired=1`（同 seed 手牌 A/B 换座各打一遍，按牌对取均值后 bootstrap）与 `--dump`；新增 `train/agg_pair_bench.py`、`train/logs_v6/run_bench_pair.ps1`（12 分片，支持 `-A/-APath/-B/-BPath/-Deals/-Shards/-Seed/-OutDir/-V3B`，`-V3B` 格式 `key=value,key=value`）。600 对 CI 半宽 0.038，1008 对 0.049。
- **P1 TENP**：`train/eval_tenp.py` 统一留出评估（v6 tenpai 末 10%，n=83,051）。v5(h64) top1/top3 16.0/48.4 → v6_h128 **16.8/49.0** → v6_h192 15.3/47.8；部署 h=128（训练：v4+v5+v6 tenpai，16 ep，batch 1024，lr 0.002，suit-aug）。`train_tenpai.py` 日志新增 top3。
- **P1 DANG 进教师**：`wait_inference.gd` `DANG_IN_DEFENSE := true`（教师与 master 同口径，`danger_prob_coef()=3.0`）；同口径下 hard_v3 变强（部署 vs hard_v3 由 v5 时期 −0.118 变为 −0.008 CI 跨 0），跨时期数字不可直接比较。
- **v6 基线采样**（hard_v3 教师，`train/logs_v6/run_sample_v6.ps1`，12×350=4,200 局，种子 14000000+k×1e7）：self 186,902 / claim 18,290 / tenpai 830,513，bad=0。
- **P1.5a hard_v3b 教师增强**（`ai_player.gd`+`wait_inference.gd`+`collect_training.gd`）：`MAHJONG_V3B=dang_all=1,coef=3.0,rankutil=1,defscale=0,haz=0`；`danger_table(..., infer_riichi)` 让已报听对手也走 DANG；`v3b_self_action_scores`/`v3b_claim_scores` 供采样器同口径记录教师分。消融（600 对/组，vs hard_v3）：默认 avg_rank −0.025 CI[−0.064,+0.013]，放铳 **−2.62pp [−4.08,−1.17]**；coef 2.0/4.5/1.5、defscale 2.4 放铳均显著降 2.2～3.5pp，avg_rank 均跨 0；`dang_all=0,rankutil=0` 与 hard_v3 逐位一致；`rankutil` 无可观测影响。
- **P1.5b v6b 学生**（`run_sample_v6b.ps1` + `run_train_v6b.ps1`）：四座 hard_v3b 自博弈 4,200 局（种子 24000000+k×1e7，约 1,010 s）→ self 191,798 / claim 19,067 / tenpai 859,362，bad=0。A=纯 v6b 名次加权（δ=−0.7，离线 top1/regret 56.2/7.11，claim 77.1/7.01）；B=A+30% v5sp 混训（δ=−0.7，离线 58.1/5.92，claim 81.8/5.09）。1008 对门禁（seed 90000）：B vs 部署 −0.0179 CI[−0.063,+0.031]；B vs hard_v3 −0.0124 CI[−0.060,+0.038]；B vs hard **+0.0303 CI[−0.020,+0.077]**（点估计变差，仅放铳显著低于部署 −1.69pp）→ **不过门禁，不部署**。原因：v3b 教师轨迹偏防守（低放铳/低胡率），顺位收益不高于 v5sp master 自博弈数据。
- **P2a 轻量重排**：`master_p2a` 档位（`MAHJONG_P2A`=top-K，默认 3；NN top-K 内按 v3 教师分重排，`P2A_MARGIN=2.0`、`NN_ADOPT_TOL=1.0`）。vs 部署 avg_rank **+0.0437 CI[−0.003,+0.090]**、胜率 −1.86pp → 负收益，不启用；`master` 原路径零改动。
- **回归**：tests 469/0；smoke `UI SMOKE OK missing=[]`；verify_v3_pipeline 100 局 `RESULT: OK`（master KDN3 steps=5642 illegal=0 tol_bad=0）。
- **复现**：见 `docs/koudian_v6_report.md` §11。

## 15. v6 阶段二（P2b 价值前瞻搜索 + P3 终局价值头/离线 RL + P4 ExIt 第 1 轮）

> 详细报告见 `docs/koudian_v6_report.md` §12～§19。**部署结论：主权重仍不换（三组候选 avg_rank CI 全跨 0）；新增 `assets/ai/mahjong_value.bin`（VALU 价值头，`train/data/v7_value.bin` 副本，84,766 B），不影响旧路径；`master`、`master_alt`、`hard_v3b` 等旧档位行为不变，新增实验档位 `master_search`（bench 用）。** 不提交 `train/data/*.bin`。

- **P3 价值头**（`train/train_value.py` 新建）：325 维 v3 特征 → 单隐层 MLP h=128 → 4 名次 logits + 1 终分回归（`(pts−10000)/10000`）；VALU 格式 `"VALU" + <4I(325,h,5,0) + f16 W1[h][in], b1[h], W2[5][h], b2[5]`。16 ep 过拟合（ce 1.2646）→ 6 ep：留出 **ce 1.2442 / rank acc 43.2% / pts_mae 0.0068 / E[rank] corr 0.393**。`--predict-out` 可导出逐行预测 npy。
- **P3 AWAC 权重**（`train/rl_weights.py` 新建）：`A=u(rank)−E_V[u|s]`，`w=exp(clamp(A/τ,−clip,clip))`，τ=0.5、clip=1.2、均值归一 1 → `train/data/v7_rlw_0..11.npy`（mean 1.000，0.211～2.391，adv_std 0.657，corr(EV,u)=0.414）。**注意输出编号按文件名 shard 编号**（`_10` 与 `_2` 的字典序坑）。
- **P3 训练接入**（`train/train_v3.py`）：新增 `--rl-weights-files`（逗号分隔 npy 列表，数量同 `--data`；按行乘到新数据样本权重，在 outcome-mode 之前；`split_holdout` 后按训练行数切片对齐，兼容全 shard 权重）。
- **P3 v7_rl**（`train/logs_v6/run_train_v7rl.ps1`）：v5sp 12 片 + rl 权重 + 30% v4 旧数据，`--outcome-mode none --mix-old-ratio 0.3`，其余超参同 v5sp_B；608 s；δ=−0.7（equal，67.0/67.0，agree 67.0）；离线 discard **59.7 / top3 85.3 / regret 4.86**，claim **84.5 / 4.04**（skip/pon/daiminkan 59.0/91.6/76.9）；门禁 vs 部署 **−0.0015 CI[−0.0442,+0.0397]**、胜率 −0.57pp、放铳 −0.12pp → 中性，不部署。
- **P2b 引擎快照**（`src/core/match_engine.gd`）：`snapshot()` / `restore(snap)` 深拷贝 39 项局内可变状态（含 `rng.state`、`replay_log`）。`train/logs_v6/test_snapshot.gd` twin 对照：**games_equal=5/5, lookahead_calls=22, mismatches=0**。
- **P2b 搜索档位**（`src/core/ai_player.gd` + `src/core/nn_value.gd`）：`master_search` = NN top-K（`MAHJONG_SEARCH_K` 默认 3，`P2A_MARGIN=2.0`，`NN_ADOPT_TOL=1.0`）→ 快照执行 → 对手策略（`MAHJONG_SEARCH_POL` 默认 hard_v3）推进到己方下一次自回合/本局结束 → `NnValue.expected_utility`（终局用名次效用）→ 排序 `价值 + MAHJONG_SEARCH_BETA(0.12)×(logit−max)`；未加载价值头退化 `master`。1008 对 640 s（约 2× 耗时）：vs 部署 **−0.0020 CI[−0.0461,+0.0412]**、放铳 −0.94pp [−2.46,+0.47] → 中性，不默认启用。
- **P4 ExIt 第 1 轮**：`tools/collect_training.gd` 新增 `--teacher=v3b`（行动者/标签教师解耦）；`train/logs_v6/run_sample_v7e.ps1`（四座 master 自博弈 4,200 局，种子 34000000+k×1e7，约 1,105 s，标签 hard_v3b）→ self 182,702 / claim 18,445（bad=0）；`run_train_v7e.ps1`（v7e + 30% v5sp 混训，552 s）→ δ=−0.6（equal 70.6/71.5）；离线 discard top1 60.1 / top3 85.3 / regret 6.19（v3b 标签口径）；门禁 vs 部署 **−0.0114 CI[−0.0566,+0.0313]**、胜率 −0.50pp [−2.26,+1.22]、**放铳 −2.41pp [−3.97,−0.92] 显著低** → 顺位不显著，不替换主权重。
- **回归**：tests 469/0；smoke `UI SMOKE OK missing=[]`；verify_v3_pipeline 100 局 `RESULT: OK`（`train/logs_v6/verify_v6_stage2.log`）；test_snapshot 5/5 一致。
- **复现**：见 `docs/koudian_v6_report.md` §19。

## 16. v6 阶段三（P5 动作级：Q/A 动作级优势头 + 动作级 AWAC + `master_q` 重排档位）

> 详细报告见 `docs/koudian_v6_report.md` §20。**部署结论：三组门禁全未过，主权重仍为 v5sp B（δ=−0.6）；新增 `assets/ai/mahjong_qadv.bin`（QADV 动作级优势头，118,564 B，SHA256 `2D1CB4CA…6B1C27`）与实验档位 `master_q`；`master` 原路径不变。** 不提交 `train/data/*.bin`。

- **Q 标签生成**（`tools/gen_q_labels.gd` 新建 + `train/logs_v6/run_gen_qadv.ps1`）：四座 master 自博弈，按 p=0.12 抽样自回合决策，NN top-K（K=3，间隔 2.0，容差 1.0）≥2 时对每个候选调 `_lookahead_value`（hard_v3 rollout 前瞻价值）；二进制 `feat 325×f4 + n u8 + n×{slot u16, q f32}`（组 1301+6n 字节）。12 路 `--hands=200 --cap=600 --seed=71000+k×137` 约 8–9 分钟，每路 ~420 组；合计 **5,059 组 / 11,928 候选**（组内 gap 中位 0.020，p90 0.083）。
- **QADV 头**（`train/train_qadv.py` 新建）：`Linear(325,128)→ReLU→Linear(128,136)`；目标 `t=q−V_VALU(s)`（std 0.122）；loss = 候选 MSE + 0.5×候选间 softmax CE（σ=0.10）；40 ep lr 1e-3；留出 **候选内 top1 一致率 58.0%（峰值 61.6%），corr 0.396**；导出 `train/data/v8_qadv.bin`→`assets/ai/mahjong_qadv.bin`。
- **动作级 AWAC 权重**（`train/adv_weights.py` 新建）：读 QADV 对 v5sp 12 片逐行取 `A(s)[:, chosen_slot]`，`w=exp(clamp(A/0.08,−1.2,1.2))` 均值归一 1 → `data/v8_advw_0..11.npy`（0.233～2.623，adv_std 0.085，adv_mean +0.021）。
- **v8_q**（`train/logs_v6/run_train_v8q.ps1`）：v5sp 12 片 + 动作级权重 + 30% v4 混训（`--outcome-mode none --mix-old-ratio 0.3`），612 s；δ=−0.9（equal 67.3/67.3）；离线 discard **60.5 / 85.8 / 4.71**、claim **84.5 / 4.04**（skip/pon/daiminkan 59.0/91.6/76.9）；门禁 vs 部署 **−0.0045 CI[−0.0456,+0.0367]** → 中性，不部署。
- **`master_q` 档位**（`src/core/nn_q.gd` 新建 + `ai_player.gd`）：`MAHJONG_Q_ETA` 默认 2.0、`MAHJONG_Q_K` 默认 3；候选池按 `logit + ETA×A(s,slot)` 重排，QADV 未加载退化 master。1008 对 vs 部署：η=2.0 **+0.0198 CI[−0.0144,+0.0546]**；η=0.5 **+0.0109 CI[−0.0218,+0.0432]** → 均跨 0 且点估计偏负，不启用。
- **未做**：C 软标签蒸馏、D 的 PUCT/根节点 Q 搜索与 GDExtension 提速、E ExIt 迭代。
- **原因**：标签量小（5,059 组）+ 单次 hard_v3 rollout 前瞻噪声大，A 头仅学到 ~58% 候选内信号；其教师（hard_v3 rollout+VALU）本身不强于 master，重排/加权改变不了策略上限；A 行内方差小（0.085），对梯度调制弱。
- **回归**：tests 469/0；smoke `UI SMOKE OK missing=[]`；verify_v3_pipeline 100 局 `RESULT: OK`（master steps=5643 illegal=0 tol_bad=0，`train/logs_v6/verify_v6_stage3.log`）。
- **复现**：见 `docs/koudian_v6_report.md` §20.7。
