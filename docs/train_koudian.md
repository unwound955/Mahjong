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