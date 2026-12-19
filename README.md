# 山西扣点麻将（朔州版）

用 Godot 4.7.2 做的山西扣点麻将，规则按朔州本地玩法实现：**牌点算胡、报听加分、包胡包杠、过水不胡、杠分单独结算**。支持单机 AI 对战、局域网联机、牌谱记录与导出，可打包运行在 Windows / Android / HarmonyOS Next。

本项目是在开源项目 [Neon Mahjong Parlor](https://github.com/xuda-ye-math/Mahjong)（日式立直麻将）基础上改造而来：保留其 3D 牌桌、角色演出、联机框架与美术音频资源，替换了整套规则内核、AI、计分与牌谱系统。

## 规则要点

| 项目 | 规则 |
| --- | --- |
| 牌点 | 万/筒/索 1–9 点，风牌字牌各 10 点 |
| 胡牌门槛 | 1/2 点不能胡；3/4/5 点只能自摸；6 点及以上可点炮可自摸（十三幺 1 点可自摸） |
| 自摸 | 番数翻倍（可在规则中关闭） |
| 牌型倍率 | 十三幺底分 +50；豪华七对 / 风一色 / 清一色一条龙 ×4；七对 / 一条龙 / 清一色 ×2（不叠加，取最高） |
| 报听 | 需要至少一个 6 点以上的听口才能报听，报听后不能换张，点炮时享受对应倍率 |
| 包胡 | 点炮者尚未报听 → 由他一家包赔三家 |
| 包杠 | 放杠者尚未报听 → 由他一家包赔杠分 |
| 过水不胡 | 放过的胡牌整局锁死，其他听口不受影响 |
| 杠分 | 杠几点算几胡，暗杠翻倍，由三家各付；杠分在结算中单独列出 |
| 吃牌 | 不允许吃，只能碰、杠 |
| 赛制 | 一局（单局）/ 一圈（四家各坐一次庄）/ 两圈（四家各坐两次庄）；扣点轮庄：庄家胡牌或黄庄连庄，闲家胡牌由庄家下家坐庄，连庄额外加手不推进一圈。支持自选玩法：七对、一条龙、清一色、十三幺、豪华七对、风一色、清一色一条龙 |

## 功能

- **单机 AI 四档**：入门（牌效 + 有效听口即报听）、标准（胡数期望 + 番型导向 + 危险牌防守）、困难（点数 EV + 二步看 + 危险度模型 + 鸣杠 EV）、大师（在困难基础上改用轻量神经网络出牌）。
- **局域网联机**：同一网络自动发现房间、4 位房号直连、指定 IP 连接；空位可用 AI 补位，玩家掉线后由 AI 接管不中断牌局；难度与玩法由房主建房时确定。
- **牌谱系统**：每局自动记录为 JSONL（含洗牌种子、四家手牌、全部摸打/鸣牌/报听/胡牌事件），支持局内回放校验、设置页合并导出，可直接用于 AI 训练与复盘。字段说明见 [`docs/patrol_schema.md`](docs/patrol_schema.md)。
- **辅助与结算**：听牌与剩余枚数提示、危险牌联动高亮、最后一张打出牌强高亮、AI 碰/杠播报；结算页可最小化查看牌桌，并翻开四家手牌复盘；杠分独立显示。
- **四语言界面**：简体中文 / 繁體中文 / English / 日本語。
- **三端运行**：Windows 桌面、Android（已签名 APK）、HarmonyOS Next（DevEco 宿主工程）。

## 快速开始（桌面）

需要 **Godot 4.7.2**（标准版即可，无需 .NET）。

```powershell
# 直接运行
godot --path .

# 或导出单文件 exe（使用 export_presets.cfg 中的 "Windows Desktop" 预设）
godot --headless --path . --export-release "Windows Desktop" "dist/山西扣点麻将.exe"
```

### 自动化测试

规则、状态机、AI 与牌谱共 431 项 headless 测试：

```powershell
godot --headless --path . --script tests/run_tests.gd
# 期望输出：Passed: 431 | Failed: 0
```

界面冒烟（四语言文案键完整性）用场景方式跑：

```powershell
godot --headless --path . res://tests/smoke_ui.tscn
# 期望输出：UI SMOKE OK missing=[]
```

## 打包移动端

### Android

1. 安装 JDK 17 与 Android SDK（build-tools + platform）。
2. 把官方 `android_source.zip` 解压到 `android/build/`，并在 `android/.build_version` 写入 `4.7.2.stable`。
3. 确认 `project.godot` 中已开启 `rendering/textures/vram_compression/import_etc2_astc`（Android 导出必需）。
4. 在 Godot 编辑器设置里指向 JDK / SDK 路径，然后在导出面板使用 `Android` 预设，首次导出前配置自己的 keystore。

```powershell
godot --headless --path . --export-release "Android" "dist/山西扣点麻将.apk"
```

### HarmonyOS Next

`port/harmonyos/` 是基于社区 Godot OpenHarmony 导出模板（[oheco/godot](https://github.com/oheco/godot)）的 DevEco Studio 宿主工程：

1. 用 Godot 导出 PCK：`godot --headless --path . --export-pack "Windows Desktop" "dist/ShanxiKoudian.pck"`。
2. 把 PCK 复制为 `port/harmonyos/entry/src/main/resources/rawfile/template.pck`。
3. 从模板中取回 `entry/libs/arm64-v8a/libgodot.so`（体积大，未纳入版本库）。
4. 用 DevEco Studio 打开 `port/harmonyos`，登录华为账号后自动签名，或自行配置签名证书与 Profile，再构建安装。
5. 鸿蒙版牌谱导出由宿主 `entry/src/main/ets/runtime/PatrolExportBridge.ets` 接管：游戏在 `user://patrols_bridge` 写入请求，宿主拉起系统 `DocumentViewPicker.save()` 让用户选文件夹并落盘。修改宿主工程后需连同 `libentry.so` 一起重新打 HAP。

更细的流程、踩坑记录与重新打包命令见 [`docs/mobile_port.md`](docs/mobile_port.md)。

### GitHub Actions 自动打包

仓库已配置 [`.github/workflows/build.yml`](.github/workflows/build.yml)，推送到 `main`、推送 `v*` 标签或手动触发后自动执行：

- `test`：Godot headless 单元测试 + UI 冒烟
- `build-android`：产出 Android APK（Artifacts 下载）
- `build-windows`：产出 Windows 单文件 exe 压缩包
- `build-harmony`：配置 `HARMONY_CLT_URL` 后产出未签名 HAP
- `release`：推送 `v*` 标签时自动创建 GitHub Release 并挂上安装包

Android APK 默认使用 CI 临时密钥签名（可安装但不能覆盖本地发布版）；把 `koudian.keystore` 的 Base64、别名和密码配置成仓库 Secrets 后会用发布密钥签名。完整说明见 [`docs/ci_build.md`](docs/ci_build.md)。

## 目录结构

| 路径 | 说明 |
| --- | --- |
| `src/core/` | 规则内核与逻辑：`shansi_rules.gd`（牌点/番型/胡数/杠分）、`match_engine.gd`（对局状态机）、`ai_player.gd`（三档规则 AI）、`nn_ai_koudian.gd`（大师档网络推理）、`shanten.gd`、`patrol_*.gd`（牌谱记录/重放/导出） |
| `src/scenes/` | 标题页、牌桌、联机大厅 |
| `src/ui/` | 3D 牌桌（高清/像素双风格）、设置、角色选择、回放、霓虹风格控件 |
| `src/autoload/` | 全局单例：设置、对局会话、联机、音效/BGM、统计、国际化 |
| `data/i18n/` | 四语言文案 |
| `assets/` | 牌面、角色立绘与语音、BGM、字体、UI 素材 |
| `tests/` | headless 测试与 GUI 冒烟脚本 |
| `tools/` | 牌谱重放、训练数据采集、美术资源生成脚本 |
| `train/` | Python 训练脚本与模型产物（`.venv` 不入库） |
| `port/harmonyos/` | HarmonyOS Next 宿主工程 |
| `docs/` | 牌谱格式、移动端移植、训练流程、新增角色说明 |

## 牌谱与 AI 训练

- 牌谱默认写入 `user://patrols/patrols_YYYYMMDD.jsonl`。Windows 在 `%APPDATA%\Godot\app_userdata\山西扣点麻将 · Shanxi Koudian Mahjong\patrols\`；Android/HarmonyOS 在应用私有目录（`/data/data/<包名>/files/patrols`）。
- **手机上导出不用连电脑**：设置 → 牌谱 → 「导出到…」会拉起系统文件选择器（Android 走 SAF，HarmonyOS Next 走宿主桥接的 `DocumentViewPicker`），自己挑「下载」或任意文件夹保存；桌面端则是「导出全部牌谱」+「另存为…」，也可「打开文件夹」直接定位。宿主桥接不可用时（旧宿主）自动回退到应用私有目录 `user://exports`，并在页面显示完整路径。
- 格式为一行一局，可直接用于行为克隆、策略评估或作为自对弈的初始数据。
- 重放校验：`godot --headless --path . --script tools/replay_patrols.gd -- user://patrols`。
- 训练脚本见 `train/train_policy.py`，山西扣点这套网络的实际训练过程、指标与结论见 [`docs/train_koudian.md`](docs/train_koudian.md)（上游日式立直版方案见 [`docs/train.md`](docs/train.md)）。
- 自对弈采样：`godot --headless --path . --script tools/collect_training.gd -- --hands=2000 --out=res://train/data/part1.bin --start_seed=31000`；档位对局基准：`godot --headless --path . --script tools/bench_ai.gd -- --hands=300 --a=master --b=hard`。

## 已知限制

- 「大师」档使用 `assets/ai/mahjong_nn_koudian.bin`（已随仓库附带，143 KB）做**硬档评分表 + 网络仲裁**的出牌：网络只在与最优差 1 分以内的接近平手局面改判，实测与「困难」档统计打平（300 局 2.503 vs 2.497）。权重文件缺失时大师档自动回落到纯硬档。受教师强度所限，纯神经网络版本明显弱于硬档（见 `docs/train_koudian.md` §4），因此没有直接上线纯网络策略。
- HarmonyOS Next 只完成构建验证，尚未在真机上运行验证；签名需自行用 DevEco Studio 完成。
- 联机为局域网直连，没有公网服务器与账号体系。
- 仓库不包含构建产物（`dist/`、`export/`）、Android 构建模板与鸿蒙 `libgodot.so`，需按上文自行准备。

## 致谢

- 上游项目 [xuda-ye-math/Mahjong](https://github.com/xuda-ye-math/Mahjong)（Neon Mahjong Parlor）：牌桌渲染、角色演出、联机框架与大部分美术/音频素材来自该项目。
- 角色形象与语音版权归原作品及素材作者所有，仅供个人学习交流使用。
- 上游与本仓库均未附带 LICENSE 文件；如需公开分发或商用，请先确认素材授权并补充许可证。