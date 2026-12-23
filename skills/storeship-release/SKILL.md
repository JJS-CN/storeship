---
name: storeship-release
description: 使用 StoreShip MCP 工具完成 Android 应用多市场端到端发布：检查工具链、检查 APK、预检与刷新线上状态、展示变更并取得用户二次确认后提交异步发布任务，最后汇总渠道结果。当用户要求“发版/发布到应用市场/上传应用宝华为小米 OPPO vivo 荣耀”时使用。
---

# StoreShip 端到端发版

> 安装说明：使用前必须把本 Skill 目录复制到客户端的 skills 目录（如 Claude Code 的 `~/.claude/skills/storeship-release/SKILL.md`），并确保 StoreShip MCP Server 已在客户端配置完成；安装或修改后需重启/重新加载客户端。

## 何时使用

- 用户希望把一个 APK 发布到已启用的国内安卓应用市场（华为、荣耀、小米、OPPO、vivo、腾讯应用宝、官网渠道包）。
- 需要先做发布前检查、更新说明/截图确认，再执行真实上传提审。
- 不适用于 Google Play（工具不支持）、计划发布（未开放时间参数）或仅打渠道包（改用 `storeship-package-channels`）。

## 必须调用的 MCP 工具

按顺序使用：

1. `doctor`：确认 Java/aapt2/zipalign/apksigner/VasDolly 可用。`healthy=false` 时停止并说明缺失工具，不要继续发布。
2. `projects_list` / `projects_get`：定位项目并检查启用渠道、签名与凭据字段 `configured/missing/invalid`。
3. `apk_inspect`（传 `project` 校验包名）：确认 `packageName`、`versionCode`、`versionName`、`sha256`。
4. `status_query`（必要时 `refresh: true`）或 `preflight_check`（`apkPath` + `updateDesc` + 可选 `screenshots` + `refreshStatus: true`）：展示线上版本、审核中/驳回/下架状态与预检问题。
5. `publish`：
   - 先以默认 `dryRun: true` 创建预检任务（或直接依赖 `preflight_check` 结果），用 `job_status` 等待完成并读取结果。
   - 向用户展示**项目、APK 路径、versionName/versionCode、目标渠道、更新说明、截图数量、将跳过的审核中渠道、预检警告**，并明确询问是否确认提交真实发布。
   - 只有用户明确确认后，才调用 `publish` 并传入 `dryRun: false, confirm: true`。
6. 真实发布后，轮询 `job_status`（直到 `state` 为 `succeeded`/`failed`/`cancelled`）；用户要求取消时调用 `job_cancel` 并继续用 `job_status` 确认最终为 `cancelled`。
7. 完成后调用 `status_query` 与 `releases_get` 汇总各渠道状态、回执、失败原因和下一步建议。

## 护栏

- 绝不请求、打印或复述任何密钥、密码、token、keystore 内容；只报告字段是“已配置/缺失/无效”。若凭据缺失，列出缺失字段名并引导用户在本机 StoreShip 客户端或通过 `${ENV_VAR}` 环境变量配置，不要要求用户在对话中发送 secret。
- **二次确认不可省略**：没有用户明确同意，不得调用 `publish(dryRun: false, confirm: true)`；不得通过循环或重试绕过 `confirmation_required`。
- 发布不可逆：提交前向用户复述版本与目标渠道；失败渠道重试前也要再次确认。
- 不自动重试驳回渠道，不伪造回执或成功状态；`job_status` 的 `failed`/`cancelled` 要如实报告。
- 不修改原始 APK；不使用 MCP 工具外的方式上传或修改 `project.yaml`。
- 解释市场限制：华为/荣耀仅处理 `zh-CN`；小米无法从状态区分驳回/下架；应用宝线上版本号依赖网页推算，不应作为严格版本判断依据；`refreshStatus` 未开启时状态可能来自 5 分钟缓存。

## 示例

用户：“把 `./build/app-release.apk` 发到 Demo App 已启用的所有渠道，更新说明是‘修复崩溃问题’。”

1. `doctor` → 健康。
2. `projects_list(query: "Demo")` → 找到项目 `demo-app`；`projects_get(project: "demo-app")` → `huawei`、`xiaomi`、`official` 启用，`xiaomi` 的 `publicCerFile` 缺失。
3. 告知用户小米凭据不完整，当前只能发布到华为和官网；用户表示先发这两个渠道。
4. `apk_inspect(apkPath: "./build/app-release.apk", project: "demo-app")` → `packageName=com.demo.app, versionCode=120, versionName=2.3.0`。
5. `preflight_check(project: "demo-app", apkPath: "./build/app-release.apk", channels: ["huawei", "official"], mode: "publish", updateDesc: "修复崩溃问题", refreshStatus: true)` → `hasErrors=false`，提示华为线上在审时将跳过。
6. `publish(project: "demo-app", apkPath: "./build/app-release.apk", channels: ["huawei", "official"], updateDesc: "修复崩溃问题", dryRun: true)` → 返回 `jobId`；`job_status` 等待到 `succeeded`。
7. 向用户展示预检结果并询问：“确认将 2.3.0 (120) 正式发布到华为（审核中会自动跳过）和官网包吗？” 用户回复“确认发布”。
8. `publish(..., dryRun: false, confirm: true)` → 返回 `jobId`；反复 `job_status(jobId)` 直到终态。
9. `status_query(project: "demo-app", refresh: true)`、`releases_get(project: "demo-app", versionCode: 120)` → 汇总成功/失败/跳过渠道与回执。
