---
name: storeship-package-channels
description: 使用 StoreShip MCP 在无应用市场凭据的情况下检查 APK、对齐、按需签名并用 VasDolly 写入渠道标识，导出官网包与各市场渠道 APK。当用户要求“只打渠道包/生成渠道包/导出官网包/不上传市场”时使用。
---

# StoreShip 无凭据打渠道包

> 安装说明：使用前必须把本 Skill 目录复制到客户端的 skills 目录（如 Claude Code 的 `~/.claude/skills/storeship-package-channels/SKILL.md`），并确保 StoreShip MCP Server 已配置并运行；安装后需重启/重新加载客户端。

## 何时使用

- 只需要生成渠道包到本地目录，不上传到任何应用市场。
- 市场凭据尚未配置、或 CI 中只做打包分发。
- 用户明确说“仅打渠道包”“package only”“导出官网包”。

## 必须调用的 MCP 工具

1. `doctor`：确认 Java/aapt2/zipalign/apksigner/VasDolly 可用；缺失时停止并告知用户先准备工具链。
2. `projects_list` / `projects_get`：确认项目存在、`packageName` 正确、了解已启用渠道；如需自动签名，确认 `signing.complete` 与 `keystoreExists`（只报告是否配置，不读取内容）。
3. `apk_inspect(apkPath, project)`：确认 APK 包名与项目一致、`versionCode/versionName`；若基础 APK 未签名且项目未配置完整签名，提示用户会失败或先提供已签名 APK。
4. `package_channels(project, apkPath, channels?, outputDir?, namingTemplate?)`：
   - 不传 `channels` 时使用项目已启用渠道；显式传入时只接受已知渠道 ID。
   - 不传 `outputDir` 时使用项目默认输出目录，否则导出到 `releases/<versionCode>/exports/`。
5. 用返回的 `channels[].exportedApkPath` 校验产物存在，向用户汇总每个渠道的导出路径与 `versionCode`。

## 护栏

- 本地打包不需要也不会读取市场凭据；不要为打包索要任何 secret/token。
- **绝不覆盖或删除原始 APK**：`package_channels` 只读取原始 APK，工作副本在 `releases/<versionCode>/artifacts/` 中生成；提醒用户不要把输出目录设为源 APK 所在目录造成同名覆盖。
- 仅当你确认目标项目与渠道后才执行；用户未指定输出目录时说明默认位置。
- `package_channels` 是本地同步操作，不会上传市场；不要向用户暗示“已发布/已提审”。`status=submitted` 仅表示本次打包导出完成。
- 解释返回的 `ok=false`、`failedChannels`、`logs` 中的错误，不要隐瞒失败或声称全部成功。
- 说明限制：官网包仅本地导出；腾讯应用宝等市场的渠道标识由 VasDolly 写入，当前工具不会生成 32 位双包。

## 示例

用户：“帮我把 `./build/app-release.apk` 打官网包和华为、小米渠道包，输出到 `./dist`，不要上传。”

1. `doctor` → 工具链健康。
2. `projects_get(project: "Demo App")` → `packageName=com.demo.app`，已启用渠道 `official/huawei/xiaomi`，签名配置完整。
3. `apk_inspect(apkPath: "./build/app-release.apk", project: "Demo App")` → 包名一致，`versionCode=120, versionName=2.3.0`。
4. `package_channels(project: "Demo App", apkPath: "./build/app-release.apk", channels: ["official", "huawei", "xiaomi"], outputDir: "./dist", namingTemplate: "{name}_{versionName}_{versionCode}_{channel}.apk")`。
5. 检查返回 `ok=true`、各渠道 `exportedApkPath` 存在，汇报产物路径，并说明“仅本地渠道包，未上传应用市场”。
