# 移动端移植说明（Android / HarmonyOS Next）

本版游戏版本 `1.5.0`（versionCode 12），基于 Godot `4.7.2.stable`，牌谱格式与桌面版一致。

## 移动端适配内容

- 横屏显示：`project.godot` 设置手持设备为传感器横屏，并保持屏幕常亮；桌面版仍按原逻辑最大化窗口。
- 两段式出牌：触屏点击手牌第一次只选中并抬起，再次点击同一张牌才打出，避免误触；桌面版仍是单击出牌。
- 操作区重排：吃/碰/杠/胡/过按钮改为屏幕右侧一列大按钮（约 124×252 区域），吃碰选择按钮加大到 78×52。
- 性能降档：移动端 3D 牌桌内部渲染分辨率限制在 1280×720～1600×900（桌面保持 1920×1080 以上）；关闭 MSAA 和 debanding，各向异性过滤降到 4X；像素风 3D 视图移动端使用 1152×648。
- 设置页精简：移动端隐藏“显示模式（窗口/全屏）”一行。
- 牌谱导出（1.5.0）：移动端点「导出到…」直接拉起系统文件选择器，由用户自己指定保存目录（下载、网盘目录、SD 卡等），不再需要 `adb pull` 或 root。Android 为 SAF `DocumentsUI`，拿到 `content://` URI 后由 `FileAccess` 直接写入；鸿蒙版 Godot 的 `DisplayServer` 没有原生文件对话框，改由宿主桥接（`port/harmonyos/entry/src/main/ets/runtime/PatrolExportBridge.ets`）接管：游戏在 `user://patrols_bridge` 写入请求与合并后的 payload，宿主每 300ms 轮询并拉起系统 `DocumentViewPicker.save()`，用户选好文件夹后宿主写入目标 URI 并回写结果文件。牌谱页隐藏「打开文件夹」等桌面专属按钮，路径行只显示「系统所选位置 / 相对路径」，避免一长串 URI 刷屏。宿主桥接 2.5 秒内未接管（旧宿主）时自动回退到应用私有目录 `user://exports` 并显示完整路径。
- 渲染兼容：开启 ETC2/ASTC 纹理压缩导入设置，满足 Android 导出校验；使用 Compatibility（OpenGL ES 3.1）渲染。

## Android 端

### 交付物

- `dist/山西扣点麻将_v12.apk`（约 195 MB）
  - 包名 `com.shanxikoudian.mahjong`，应用名“山西扣点麻将”，versionName `1.5.0` / versionCode `12`
  - minSdk 24（Android 7.0+），targetSdk 36
  - 内置 `arm64-v8a` 与 `armeabi-v7a`，支持真机主流 ARM 设备
  - 已用个人发布密钥签名（APK Signature Scheme v2 校验通过）
  - 权限：仅网络权限（`android.permission.INTERNET`），用于后续联机预留；单机不需要联网
  - 横屏沉浸式、edge-to-edge，屏幕方向 userLandscape

### 安装

直接把 APK 传到手机点击安装，或连接电脑后执行：

```powershell
adb install -r "dist\山西扣点麻将_v12.apk"
```

首次安装需在手机上允许“安装未知来源应用”。已在 LDPlayer9 安卓 9 模拟器（ARM 转译）完成安装、启动、进入牌桌、两段式出牌与设置页冒烟验证，启动日志无脚本错误。

### 签名与后续升级

- 发布密钥：`toolchain/koudian.keystore`，alias `koudian`，storepass/keypass 均为 `koudian123`。**后续升级 APK 必须使用同一密钥签名**，否则无法覆盖安装，只能卸载重装。
- 导出预设：`export_presets.cfg` 的 `[preset.3]`（Android）。
- 重新导出命令（在 `Mahjong` 目录）：

```powershell
$env:JAVA_HOME='C:\Users\BLACK\WorkBuddy\2026-12-06-19-50-48\toolchain\jdk17'
$env:ANDROID_HOME='C:\Users\BLACK\WorkBuddy\2026-12-06-19-50-48\toolchain\android-sdk'
& 'C:\Users\BLACK\WorkBuddy\2026-12-06-19-50-48\toolchain\godot\Godot_v4.7.2-stable_win64_console.exe' --headless --path . --export-release "Android" "dist/山西扣点麻将_v12.apk"
```

注意：`Mahjong/android/.build_version` 必须保持内容 `4.7.2.stable`；`Mahjong/android/.gdignore` 与 `Mahjong/port/.gdignore`、`Mahjong/dist/.gdignore` 必须保留，否则 Godot 会扫描构建产物/截图并可能把测试图片打进资源包。构建模板在 `Mahjong/android/build`（来自官方 `android_source.zip`）。

## HarmonyOS Next 端

### 交付物

- `dist/山西扣点麻将_v12_harmony_unsigned.hap`（约 133.5 MB，**未签名**）
  - 包名 `com.shanxikoudian.mahjong`，应用名“山西扣点麻将”，versionName `1.5.0`
  - 仅 `arm64-v8a`；设备类型 phone / tablet；横屏自动旋转；声明 `ohos.permission.INTERNET`
  - 内含 `libs/arm64-v8a/libgodot.so`（约 79.4 MB）与 `resources/rawfile/template.pck`（约 52.4 MB，即最新游戏资源包）
- 完整宿主工程：`Mahjong/port/harmonyos`，可直接用 DevEco Studio 打开

### 为什么是未签名 HAP

Godot 4.7.2 官方不导出 OpenHarmony/HarmonyOS。本工程使用社区移植的预构建导出模板（`oheco/godot` 的 `4.7.2-ohos.11` 版本，`openharmony_release_arm64-v8a.zip`，已解压到 `toolchain/ohos/tpl_release`）作为宿主，并通过 DevEco Studio 26 的 hvigor 构建成功。本机没有华为开发者签名证书/Profile，hvigor 只能产出 `entry-default-unsigned.hap`，而 HarmonyOS Next 真机安装必须签名，因此这个 HAP **不能直接安装到手机**，需要完成一次签名。

### 在真机安装的步骤

1. 用 DevEco Studio 26 打开目录 `C:\Users\BLACK\WorkBuddy\2026-12-06-19-50-48\Mahjong\port\harmonyos`。
2. 登录华为开发者账号。
3. 打开 `File → Project Structure → Signing Configs`，勾选 `Automatically generate signature`（自动生成签名），等待自动签名完成（首次需要联网并可能要求同意协议）。
4. 手机开启开发者模式与 USB 调试，连接电脑；点击 Run 运行到真机，或执行 `Build → Build Hap(s)/APP(s)` 生成已签名 HAP。
5. 已签名的 HAP 也可以用 `hdc install -r <签名后的.hap>` 安装。

如果自动签名因账号/实名/设备 UDID 限制失败，需要改用华为 AppGallery Connect 的发布证书与含设备 UDID 的调试 Profile 手动配置签名。

### 修改游戏后重新打包鸿蒙版

1. 在 `Mahjong` 目录先重新导出 PCK：

```powershell
& 'C:\Users\BLACK\WorkBuddy\2026-12-06-19-50-48\toolchain\godot\Godot_v4.7.2-stable_win64_console.exe' --headless --path . --export-pack "Windows Desktop" "dist/ShanxiKoudian.pck"
```

2. 覆盖宿主工程中的资源包：

```powershell
Copy-Item 'dist\ShanxiKoudian.pck' 'port\harmonyos\entry\src\main\resources\rawfile\template.pck' -Force
```

3. 清理 Godot 误生成的导入文件（如有）：

```powershell
Get-ChildItem 'port\harmonyos' -Recurse -Filter '*.import' -ErrorAction SilentlyContinue | Remove-Item -Force
```

4. 在 `Mahjong\port\harmonyos` 目录执行 hvigor 构建（已验证可用）：

```powershell
$env:JAVA_HOME='D:\Softwares\DevEco Studio\jbr'
$env:DEVECO_SDK_HOME='D:\Softwares\DevEco Studio\sdk'
$env:PATH="D:\Softwares\DevEco Studio\jbr\bin;D:\Softwares\DevEco Studio\tools\node;D:\Softwares\DevEco Studio\tools\hvigor\bin;D:\Softwares\DevEco Studio\tools\ohpm\bin;$env:PATH"
& 'D:\Softwares\DevEco Studio\tools\hvigor\bin\hvigorw.bat' --mode module -p product=default -p module=entry@default -p buildMode=release assembleHap --no-daemon --no-incremental
```

产物位于 `port\harmonyos\entry\build\default\outputs\default\entry-default-unsigned.hap`。

### 已知限制与注意

- 鸿蒙版未做真机/模拟器运行验证（本机无 hdc 设备，且未签名无法安装）；已完成构建成功与包内容校验。
- 鸿蒙版牌谱导出：`libgodot.so` 不提供 `DisplayServer.file_dialog_show`（无 `DisplayServerOpenHarmony::file_dialog_show` 符号），因此 1.5.0 新增宿主桥接 `PatrolExportBridge.ets` + `PatrolExporter.bridge_*`。构建已通过并确认 `ets/modules.abc` 内含 `patrols_bridge` / `DocumentViewPicker`；因本机无鸿蒙设备，真机上的系统选择器界面与写文件流程尚未实测，如遇异常可用日志关键字 `patrol bridge:` 排查。
- 游戏逻辑与 Android 版共用同一份 GDScript 和 PCK，出牌、结算、牌谱记录等功能一致；如后续发现鸿蒙端触控或字体/资源兼容问题，可在真机调试时反馈。
- 模板 `entry/src/main/ets/pages/Index.ets` 为 NAPI 宿主入口，启动后从 `resources/rawfile/template.pck` 加载游戏，所以更新游戏只需替换 PCK，不必改宿主代码。
- `port/harmonyos/build-profile.json5` 的 `runtimeOS` 已改为 `HarmonyOS`，目标 API 为 SDK 26.0.0。
- 工程内 `AppScope/resources/base/media/foreground.png`、`background.png` 与 `entry/src/main/resources/base/media/` 下同名图标已替换为生成的 432×432 图标（来自 `assets/ui/app_icon.png`）。
- 卡片/应用市场发布还需要补齐鸿蒙应用上架所需的隐私声明、图标分层规范与签名材料，本交付物定位为可自行签名安装的移植版本。

## 测试与验收状态

- 由同一份代码运行 headless 测试：431 项全部通过（含新增「碰后报听 / 荣和 / 自摸」与鸿蒙宿主导出桥协议断言），无回归。
- Android（1.4.0 / v11）：release APK 已通过 `apksigner verify`；LDPlayer9（Android 9）上实测「导出到…」全流程——点按钮拉起系统保存对话框（标题「下载」，预填 `koudian_patrols_YYYYMMDD_HHMMSS.jsonl`），点「保存」后文件落在 `/sdcard/Download/`，大小 29,261 B 与源牌谱一致，6 行 JSONL 全部可解析，游戏内提示「已导出 6 局 → 系统所选位置 / 文件名」。
- Android：APK 已通过 `apksigner verify`；LDPlayer9 模拟器上安装、冷启动成功，已验证标题页、设置页（移动端隐藏显示模式）、进入牌桌、第一次点击选中、第二次点击打出、局内设置弹窗。
- HarmonyOS：hvigor `assembleHap` 构建成功；校验 HAP 内含 `libs/arm64-v8a/libgodot.so`、`libs/arm64-v8a/libentry.so`、`resources/rawfile/template.pck`，且 `ets/modules.abc` 含 `PatrolExportBridge` / `patrols_bridge` / `DocumentViewPicker`。
- 1.5.0 修复：碰/吃后 `drawn_tile_id == -1` 时 `get_self_actions()` 不再跳过报听分支（此前副露后既不能报听也无法胡牌）；导出过滤新增 `train/*`，避免 193 MB 训练数据打进 PCK/APK。
- 桌面版（`dist/山西扣点麻将_v9.exe` 及源码）保持可用，桌面导出预设未改动。