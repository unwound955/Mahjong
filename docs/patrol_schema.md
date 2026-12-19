# 牌谱 JSONL 格式（schema 1）

阶段 1 已接入：`MatchEngine` 在每局结束时调用 `PatrolRecorder.end_hand()`，向
`user://patrols/patrols_YYYYMMDD.jsonl` 追加一行（Windows 实际路径通常是
`%APPDATA%\Godot\app_userdata\山西扣点麻将 · Shanxi Koudian Mahjong\patrols\`）。

- 一局（一个 hand）一条记录；一圈/两圈战（含连庄额外局）会得到多条记录。
- 事件只在内存中累积，每局结束才做一次文件追加，不在出牌/摸牌循环里做磁盘 I/O。
- 不保存整副牌山；`seed` 是本局洗牌种子，`dealer` 是庄家，`start_scores` 是起始分数。

## 顶层字段

| 字段 | 说明 |
| --- | --- |
| `schema` | 固定 `1` |
| `game_id` | 本局 UUID（随机生成，不参与重放） |
| `rule_variant` | `shuozhou`（当前游戏为山西扣点朔州版） |
| `app_version` | `1.3.0` |
| `engine_version` | `ShanxiRules.ENGINE_VERSION`（当前 `shansi-koudian-v5.0.0`） |
| `seed` | 本局 `round_seed`，重放时作为洗牌种子 |
| `hand_index` / `match_seed` / `match_mode` / `dealer` | 局序号、整场种子、模式、庄家 |
| `start_scores` | 本局开始前四家分数 |
| `seats` | 每座 `{"seat":0,"type":"human"}` 或 `{"seat":1,"type":"ai","model":"rule_hard_v1"}` |
| `events` | 事件流，见下表 |
| `result` | `{"type":"ron|tsumo|draw","deltas":[...],"scores":[...]}` |

## 事件

牌名：`1m-9m` 万、`1p-9p` 筒、`1s-9s` 索、`1z-7z` 东/南/西/北/中/发/白。

| `t` | 额外字段 |
| --- | --- |
| `deal` | `seat`, `hand`（13 张牌名，四座各一条） |
| `draw` | `seat`, `tile`；杠后补牌带 `rinshan:true` |
| `discard` | `seat`, `tile`, `tsumogiri`（true 摸切 / false 手切） |
| `riichi` | `seat`, `tile`（紧跟对应 `discard` 之后） |
| `pon` | `seat`, `tile`, `from` |
| `kan` | `seat`, `tile`, `kind`（`ankan` / `kakan` / `minkan`），来源座位存在时带 `from` |
| `skip` | `seat`（鸣牌/荣和窗口中选择跳过，用于复现过水锁定） |
| `hora` | `seat`, `tile`, `from`（自摸为 -1）, `tsumo`, `hand`；抢杠带 `chankan:true` |
| `ryuukyoku` | 黄庄；可带 `tenpai` |

## 重放验证

```powershell
$g = "C:\Users\BLACK\WorkBuddy\2026-12-06-19-50-48\toolchain\godot\Godot_v4.7.2-stable_win64_console.exe"
& $g --headless --path . --script tools/replay_patrols.gd -- user://patrols
```

重放器：`PatrolReplayer.replay(record)`。它用 `seed + dealer + start_scores + match_mode`
重建同一局，再按事件流提交动作并核对摸牌/庄家/结果 deltas。被更高优先级压掉的落败宣言
不会出现在事件流里，重放器会在执行 `pon` / `minkan` / `hora` 时补齐未表态座位的跳过，
最终仍由引擎按胡 > 杠 > 碰裁决。