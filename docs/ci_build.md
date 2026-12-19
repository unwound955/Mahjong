# GitHub Actions 自动打包

流水线定义在 [`.github/workflows/build.yml`](../.github/workflows/build.yml)，推送到 `main`、推送 `v*` 标签或手动 `workflow_dispatch` 时触发。

## 任务组成

| Job | 运行环境 | 产物 | 说明 |
| --- | --- | --- | --- |
| `test` | ubuntu-latest | — | 下载 Godot 4.7.2 Linux 版，跑 `tests/run_tests.gd`（469 项）和 `tests/smoke_ui.tscn` |
| `build-android` | ubuntu-latest | `ShanxiKoudian_v<版本>_android_<签名类型>.apk` | JDK 17 + Android SDK 36 + build-tools 36.1.0，从导出模板解出 `android_source.zip` 到 `android/build`，Gradle 构建 APK，`apksigner verify` 校验签名 |
| `build-windows` | ubuntu-latest | `ShanxiKoudian_v<版本>_windows.zip` | 导出单文件 `ShanxiKoudian.exe`（已内嵌 PCK）后压缩 |
| `build-harmony` | ubuntu-latest | `ShanxiKoudian_v<版本>_harmony_unsigned.hap` | 仅在配置了仓库变量 `HARMONY_CLT_URL` 时运行；导出 PCK、下载 [oheco/godot](https://github.com/oheco/godot) `4.7.2-ohos.11` 的 `libgodot.so`，用华为命令行工具构建**未签名** HAP |
| `release` | ubuntu-latest | GitHub Release | 仅在推送 `v*` 标签时运行，把成功构建的安装包挂到 Release |

每次成功构建的产物都可以在对应 Actions 运行页面的 **Artifacts** 区域下载。

## Android 签名配置（可选但推荐）

仓库里的 `export_presets.cfg` 保留的是本机路径。CI 会在构建前临时改写签名配置，不影响仓库文件。

- **未配置 Secrets 时**：用 CI 临时生成的密钥签名，产物名带 `_ci-debug-signed`。APK 可以安装，但和本地发布版签名不同，不能直接覆盖安装已装的 v12。
- **配置发布密钥后**：用你自己的 keystore 签名，产物名带 `_release-signed`，与本地发布版一致，可以直接覆盖升级。

在仓库 **Settings → Secrets and variables → Actions** 添加：

| Secret | 内容 |
| --- | --- |
| `ANDROID_KEYSTORE_BASE64` | `koudian.keystore` 的 Base64 文本 |
| `ANDROID_KEY_ALIAS` | 密钥别名（本地为 `koudian`） |
| `ANDROID_KEYSTORE_PASSWORD` | keystore 与 key 的密码 |

PowerShell 示例（在仓库根目录执行，keystore 路径按实际修改）：

```powershell
$b64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes("C:\Users\BLACK\WorkBuddy\2026-12-06-19-50-48\toolchain\koudian.keystore"))
gh secret set ANDROID_KEYSTORE_BASE64 --body $b64
gh secret set ANDROID_KEY_ALIAS --body "koudian"
gh secret set ANDROID_KEYSTORE_PASSWORD --body "koudian123"
```

> `export_presets.cfg` 历史提交里已经包含过本机 keystore 路径和默认密码，建议后续更换一组新的发布密钥；如果更换，请同步更新上面的 Secrets。

## 鸿蒙 HAP 配置

华为 Command Line Tools 需要登录华为开发者账号并同意协议后下载，GitHub 托管 runner 无法匿名自动获取，所以鸿蒙任务默认跳过。要让 Actions 自动出 HAP：

1. 下载包含 `sdk/` 目录的 HarmonyOS Command Line Tools 压缩包（zip 或 tar）。
2. 把它上传到你能用直链访问的地方（例如本仓库的 Release 资产、自己的对象存储预签名链接）。
3. 在仓库 **Settings → Secrets and variables → Actions → Variables** 添加：

| Variable | 必填 | 说明 |
| --- | --- | --- |
| `HARMONY_CLT_URL` | 是 | 命令行工具压缩包的直链 |
| `HARMONY_CLT_SHA256` | 否 | 压缩包 SHA-256，填写后下载完会校验 |
| `HARMONY_CLT_TOKEN` | 否 | 放到 **Secrets**；需要 Bearer 鉴权下载时使用 |

配置后 `build-harmony` 会在下一次运行自动执行。CI 只产出 `_harmony_unsigned.hap`，签名仍需在 DevEco Studio 里用华为账号或自己的证书完成（与本地流程一致）。

## 版本号覆盖

`workflow_dispatch` 支持两个可选输入：

- `version_name`：例如 `1.5.1`，写入 Android 预设的 `version/name` 和鸿蒙 `AppScope/app.json5` 的 `versionName`
- `version_code`：例如 `13`，写入 Android `version/code`；鸿蒙 `versionCode` 自动写成 `1000000 + version_code`

留空则沿用仓库当前版本（Android `1.5.0` / `12`，鸿蒙 `1.5.0` / `1000012`）。这些修改只发生在 CI 工作区，不会提交回仓库。

## 发版

```powershell
git tag v1.5.0
git push origin v1.5.0
```

标签推送会跑完整流水线，并在 Android / Windows（以及已配置时的鸿蒙）构建成功后创建 GitHub Release，自动生成更新说明并上传安装包。

## 辅助脚本

- `.github/scripts/setup_godot.sh`：下载 Godot 4.7.2 Linux 编辑器与导出模板，设置 `GODOT_BIN`
- `.github/scripts/ci_patch_presets.py`：按 CI 环境改写 `export_presets.cfg` 的 Android 签名/版本和鸿蒙 `app.json5` 版本号

## 本地复现要点

- Android 的 Gradle 模板版本来自导出模板里的 `android_source.zip`，与 `android/.build_version`（`4.7.2.stable`）对应；不要提交 `android/build/`。
- Windows 产物在 Linux 上用官方导出模板导出，不依赖 Windows runner。
- 鸿蒙构建前会自动清理 `port/harmonyos` 下误生成的 `*.import`。