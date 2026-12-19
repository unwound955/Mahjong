# 山西扣点 v2 回放分析模型「接入口径说明」

本文档给回放分析侧（`src/core/nn_ai_koudian.gd` 加载器 + `src/core/replay_analyzer.gd` 把 `NnAi4P` 换成扣点网络）使用，说明训练侧产出的两个权重文件格式、136 槽 / 3 槽映射、mask 规则、logit 尺度与分级阈值。训练侧没有改动任何阈值 / 温度 / gap 缩放，也没有改动 `NnFeatures.encode()` 的 153 维布局与 `AiPlayer` 对局仲裁参数。

## 1. 权重文件

| 文件 | 用途 | 格式 |
|---|---|---|
| `assets/ai/mahjong_nn_koudian.bin` | 对局 master 档（`NnAiKoudian` 现有加载逻辑零改动可用） | KDNN v1（未变）：`"KDNN"` + 5×u32 `(1,153,h1,h2,34)` + f16 `W1[h1][153], b1[h1], W2[h2][h1], b2[h2], policy_w[34][h2], policy_b[34], value_w[h2], value_b[1]` |
| `assets/ai/mahjong_nn_koudian_full.bin` | 回放分析（自回合 136 槽 + 鸣牌 3 槽） | KDN2（新） |

KDN2 为小端，全部 f16 行主序：

```
头 40 字节： "KDN2" + 9×u32 = (version=2, in_dim=153, h1, h2, self_out=136, claim_in=191, hc, claim_out=3, reserved=0)
随后张量顺序（固定）：
  W1        [h1][153]     自回合主干第 1 层（ReLU）
  b1        [h1]
  W2        [h2][h1]      自回合主干第 2 层（ReLU）
  b2        [h2]
  W_self    [136][h2]     自回合 head（136 槽 = 4×34）
  b_self    [136]
  value_w   [h2]          value 头（辅助训练，回放不用；要算就是 relu 主干输出 · value_w + value_b，目标单位 = 分数变化/4000，未 clamp）
  value_b   [1]
  Wc1       [hc][191]     鸣牌小 MLP 第 1 层（ReLU，独立主干，不与自回合共享）
  bc1       [hc]
  Wc2       [3][hc]       鸣牌 head
  bc2       [3]
```

* `mahjong_nn_koudian.bin` 的 policy 部分就是同一主干下 `W_self` 的前 34 行 / `b_self` 前 34 项（即 `discard:<t>` 槽），f16 量化后另行写出，保证对局侧与回放侧对同一局面给出的 discard logits 一致到 f16 精度。
* 文件字节数 = `40 + 2*(h1*153 + h1 + h2*h1 + h2 + 136*h2 + 136 + h2 + 1 + hc*191 + hc + 3*hc + 3)`。纯 numpy 自检脚本：`train/check_kdn2.py`（打印头、各张量 shape/字节数/finite、总字节数校验，并做一次 numpy 前向）。
* 推理端加载时 **不要假设 h1/h2/hc 是固定值**，请按头部读出；当前发布权重为 `h1=192, h2=192, hc=256`（见交付报告）。

## 2. 自回合动作空间：136 槽（`kind="self"`）

槽位 = 组基址 + 牌型 `t`（`t=0..33`，编号与 `NnFeatures.encode()` / 引擎牌型编号完全一致：0..8 = 1m..9m，9..17 = 1p..9p，18..26 = 1s..9s，27..33 = 东..白）：

| 槽位区间 | 组 | key | 说明 |
|---|---|---|---|
| 0..33 | discard | `discard:<t>` | 不报听打出牌型 t |
| 34..67 | riichi | `riichi:<t>` | 打出牌型 t 并报听 |
| 68..101 | ankan | `ankan:<t>` | 暗杠牌型 t |
| 102..135 | shouminkan | `shouminkan:<t>` | 加杠牌型 t |

与 `AiPlayer.self_slot_index(action, tile_type)` 完全一致（该函数返回 `base + t`，未知动作返回 -1）。

特征：`NnFeatures.encode(engine, seat)`，153 维，布局未动。
评估范围（与采样一致，回放侧 `get_decision_steps()` 已对齐）：`not can_tsumo`；未报听时每个自回合都评估；已报听时仅当 `ankan_types` 或 `shouminkan_tiles` 非空才评估（此时 `discard` 只有摸切那一张）。自摸不分析。

合法 mask（必须与引擎一致；采样侧用的是同一组 API）：

* `discard:<t>`：`engine.get_legal_discards(seat)` 去重牌型；已报听且摸了牌时只有摸到的那张（`NnFeatures.discard_mask()` 给的是同一结果）。
* `riichi:<t>`：`engine.get_self_actions(seat).get("riichi_discards", [])` 去重牌型（仅未报听时可能非空）。
* `ankan:<t>`：`acts.get("ankan_types", [])`。
* `shouminkan:<t>`：`acts.get("shouminkan_tiles", [])` 每个 `tile_id >> 2` 去重。
* 其余槽 mask=0。

## 3. 鸣牌动作空间：3 槽（`kind="claim"`）

| 槽位 | key | 合法条件 |
|---|---|---|
| 0 | `skip` | 恒合法（mask=1） |
| 1 | `pon` | `opts.can_pon` |
| 2 | `daiminkan` | `opts.can_daiminkan` |

（山西扣点无吃；`can_ron` 且没叫牌的局面回放不评估。）

特征：`NnFeatures.encode_claim(engine, seat)`，191 维 = `encode()` 的 153 维（原顺序）+ 被鸣牌牌型 one-hot 34（`153..186`，取自 `last_discard_tile_id >> 2`）+ 打牌者座位 one-hot 4（`187..190`，取自 `last_discard_seat`）。只读持久字段，回放重建 `WAIT_CLAIMS` 后调用即可（`eng.phase = WAIT_CLAIMS; eng.last_discard_seat = pseat; eng.last_discard_tile_id = claim_tid`，这些 `_analyze_exact_step` 里已经设置）。

## 4. logit 尺度、概率与分级（口径未改）

* 训练目标：`target = clamp(gap, -12, 0) / 4.0`，`gap = 该槽硬档分 − 本状态全部合法槽最高分`（数据文件中 `gap` 已按 `clamp(score−best, -60, 0)` 存为 f16；非法槽哨兵 −30）。`gap_scale = 4`、`gap_clip = 12` 未改。
* 因此 **logit 单位 = 硬档评分 4 分**：`logit ≈ gap/4`，数值范围约 `[-3, 0]`（最好动作为 0，越差越负）。
* 推理：mask 外槽置 `-inf`/极小值后 **只做 argmax**（对局侧同前）；回放侧对**该决策的全部合法候选槽**（自回合 136 槽中 mask=1 的槽；鸣牌 3 槽中 mask=1 的槽）做 `softmax(logits, T=1.0)` 得到 `prob`，`delta = max_logit − 候选 logit`。
* 分级阈值（`ReplayAnalyzer._classify_grade` 未改）：`is_best` 或 `delta ≤ 0.15` → optimal；`prob ≥ 0.18` 或 `delta ≤ 1.20` → good；`prob ≥ 0.05` 或 `delta ≤ 2.60` → inaccuracy；其余 mistake。换算：0.15 logit = 0.6 分，1.20 logit = 4.8 分，2.60 logit = 10.4 分。
* 跨组注意：136 槽是**同一个 softmax**（报听/暗杠/加杠候选与普通出牌在同一分布里比较），这与「报听二态」是同一个决策相符。

## 5. 回放接入时需要做的映射

1. `ReplayAnalyzer._extract_actual_self_action()` 对 `event == "kan"` 返回 `key = "%s:%d" % [kan_kind, t]`。现有引擎的加杠事件 `kan_kind` 是 `"kakan"`（见 `replay_analyzer.gd` 里 `kan` 的处理），而网络槽 key 是 `shouminkan:<t>`——接入时请在 `_extract_actual_self_action`（或 `_finalize_analysis` 比较前）把 `kakan` 归一为 `shouminkan`，暗杠 `ankan` 不变。否则加杠动作永远匹配不到候选。
2. 自回合候选列表：按第 2 节四组生成（mask=1 的槽才进候选），`key / action / tile_type` 直接对应；`tile_id` 可用手牌里该牌型的任意一张（回放候选展示用）。
3. 鸣牌：`key ∈ {"skip","pon","daiminkan"}`，与 `_extract_actual_claim_action()` 返回值一致，无需改名。
4. 自回合 `is_best` 判定：候选里 logit 最大者（并列时按 key 顺序取第一个）即 `best`，与对局侧 argmax 一致。

## 6. 为对齐回放特征而做的小补丁（均已通过回归测试 431/0 与 `tools/verify_v2_pipeline.gd`）

为了用 `ReplayAnalyzer.build_engine_at()` 重建出的引擎算 `encode()` / `encode_claim()` 与采样时逐元素相等，改了 3 处（均向后兼容）：

* `src/core/match_engine.gd`：`do_discard` 写入 `replay_log` 的事件追加 `"passed": passed.duplicate(true)`（过胡锁定的逐牌 mask 是特征 117..150，原来回放无法恢复）；明杠 `_pay_gang` 之后把 `replay_log` 末条事件的 `scores` 更新为结算后的分数（特征 112..115）。
* `src/core/replay_analyzer.gd`：`_init_engine_from_start` 补建 `eng.shansi = eng.rules.shansi_rules; eng.passed = eng._make_passed(); eng.wait_types = [[],[],[],[]]`；`discard` 事件若带 `passed` 则恢复；`kan` 同时接受 `kakan`/`shouminkan`；非终局事件带 `scores` 时恢复分数；报听 discard 时重算 `wait_types[s]`（否则回放里「报听后加杠」会被误判为不在听口）；`get_decision_steps()` 与 `_analyze_exact_step()` 的「已报听也可评估」条件补上 `shouminkan_tiles`（与采样边界一致）。
* 旧回放日志（不含 `passed` / 杠后 `scores`）仍能读，只是这些特征会和采样时略有差异。

## 7. 训练侧口径备忘（便于对照）

* 自回合：回归 teacher gap，**按动作组（discard / riichi / ankan / shouminkan）分别对合法槽求 masked SmoothL1 均值再按组权重汇总**；发布权重组权重为 `discard=1.0, riichi=0.3, ankan=0.1, shouminkan=0.1`，另加仅作用于 discard 34 槽的辅助 listwise 交叉熵（权重 1.0，温度 2.0，教师分布 `softmax(clamp(gap,-12,0)/2)`），以及对「可报听局面」样本的 discard 槽做 4× 加权（服务报听二态方向）。这些只影响训练，不改变 logit 的含义与尺度。
* 鸣牌：3 槽 masked SmoothL1 回归，同一目标尺度，独立小 MLP（191→hc→3）。发布权重 `hc=256`，训练集 = 原始 `both` 采样的 45,999 条 + 追加 `--split=claim` 专采 91,837 条 = 137,836 条（holdout 取文件尾 10%，13,783 条）；`epochs=80, lr=0.0012, batch=128, suit-aug, cosine, seed=42`，并对「教师最优集合含 skip」的样本加权 2.0（`--skip-boost 2.0`）。
* 自回合发布权重：`h1=192, h2=192`，`epochs=40, lr=0.0008, batch=512, suit-aug, cosine, seed=42`，用 `train/train_v2.py` 训练 self 数据 435,495 条（holdout 尾 10% = 43,549 条）；对局用 `mahjong_nn_koudian.bin` 是同一主干 `W_self` 前 34 行 / `b_self` 前 34 项（即 KDN2 切出来的 KDNN v1），所以对局侧与回放侧的 discard logits 一致。
* 导师分边界（死听回退）：`hard_self_action_scores()` 遇到「引擎允许报听（`riichi_discards` 含 t）但 `_eval_state` 判定无有效听口（听口全过水/已无剩余）」的牌型时，硬档启发式不宣告报听而是按 1 向听代理分打普通出牌；该牌的 `discard:t` 取硬档普通出牌分，`riichi:t` 取 `min(discard + 1.0, 硬档当前最高候选分)`，即死听报听不优于硬档最优动作，同时保证评分表 argmax 恒等于硬档实际动作（`tools/verify_v2_pipeline.gd` 的 `argmax_mismatch=0`）。
* value 头 0.1×MSE 辅助损失保留，回放不用。
* 采样数据：硬档 `difficulty=hard` 自对弈，导师分 = `AiPlayer.hard_self_action_scores()` / `hard_claim_scores()`（只读接口，与 `_hard_turn` / `_hard_claim` 共用同一段计算，未改变硬档行为）。