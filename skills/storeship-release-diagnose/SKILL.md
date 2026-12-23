---
name: storeship-release-diagnose
description: 使用 StoreShip MCP 排查发布失败原因：读取异步任务状态/日志、发布记录与渠道回执、线上状态、预检与工具链检查，按渠道定位问题（凭据失效、包体解析超时、证书缺失、网页抓取失败等）并给出修复建议。当用户说“发布失败/报错/为什么没发出去/帮我排障”时使用。
---

# StoreShip 发布失败排障

> 安装说明：使用前必须把本 Skill 目录复制到客户端的 skills 目录（如 Claude Code 的 `~/.claude/skills/storeship-release-diagnose/SKILL.md`），并确保 StoreShip MCP Server 已配置并运行；安装后需重启/重新加载客户端。

## 何时使用

- 用户反馈某次发布任务失败、部分渠道失败、卡住、或需要取消后排查。
- 需要解释 `job_status` 的失败渠道、日志、`releases_get` 的回执/错误，以及为什么重新发布会被阻塞。
- 不用于首次发版（用 `storeship-release`）或单纯审核状态查询（用 `storeship-audit-monitor`）。

## 必须调用的 MCP 工具

1. 如果用户提供 `jobId`：调用 `job_status(jobId)`，读取 `state`、`stage`、`channels`、`logs`、`error`、`result.failedChannels`；如果任务仍在运行，询问用户是否等待或调用 `job_cancel(jobId)`，不要创建重复任务。
2. 如果没有 `jobId`：`releases_list(project)` 找最近版本 → `releases_get(project, versionCode)` 读取 `channelResults`（`status`、`attemptCount`、`errorMessage`、`remoteReceipt`）。
3. `doctor`：确认 Java/aapt2/zipalign/apksigner/VasDolly 是否缺失（本地打包/签名失败常见原因）。
4. `projects_get(project)`：检查 `signing.complete/keystoreExists` 与渠道字段 `configured/missing/invalid`；只报告字段名和状态，绝不读取值。
5. `status_query(project, refresh: true)`：判断是否鉴权失败、审核中渠道被跳过、线上版本冲突、或线上状态查询失败。
6. 需要复现预检时调用 `preflight_check(project, versionCode)`（或传 `apkPath` + `updateDesc`）；需要重试失败渠道时，先向用户说明并取得确认，再在用户同意后按 `storeship-release` 的二次确认流程调用 `publish(mode: "retry_failed", dryRun: false, confirm: true)`。

## 按渠道/症状定位

- **华为**：凭据缺失/Token 失效表现为鉴权失败；若一直卡在包体解析轮询（约 3 分钟超时），检查应用是否有 `zh-CN` 语言项；确认 APK 版本号正确。华为仅处理 `zh-CN`。
- **荣耀**：检查 `zh-CN` 语言项；凭据/Token 失败按鉴权错误处理。荣耀仅更新 `zh-CN` 文案。
- **小米**：检查 `publicCerFile` 路径是否存在（`invalid`）、`userName`/`privateKey` 是否配置；状态查询无法区分驳回/下架，需到开发者后台确认。RSA 签名/证书错误通常表现为接口拒绝。
- **OPPO**：`clientId/clientSecret` 缺失或 token 过期会鉴权失败；上传与提交为串行请求，注意 `errno != 0` 的业务错误文本。
- **vivo**：`appId/accessKey/accessSecret`；线上版本依赖公开 H5 接口可能降级为空，如果只是线上版本为空但状态查询成功，不一定是发布失败。
- **腾讯应用宝**：`appId/userId/secretKey`；审核状态依赖接口，线上版本号由 `sj.qq.com` 网页 `version_name` 推算；网页抓取失败会导致状态查询失败或版本估算异常；当前仅提交 64 位 APK 字段。
- **官网 `official`**：本地导出失败多与输出目录权限、命名模板、磁盘空间有关，不涉及市场凭据。
- **通用**：`job_status` 日志与 release `errorMessage` 已脱敏，出现 `[REDACTED]` 属正常；若 MCP 进程退出，内存 job 会丢失，以 `releases_get` 为准。小米/华为/荣耀/OPPO/vivo/应用宝均可能出现网络超时，建议先检查网络与工具链再决定是否重试。

## 护栏

- 不输出、索要或回显任何密钥、密码、token、keystore 内容；只告知“某字段缺失/文件不存在/鉴权失败”。
- 不自动执行 `publish(dryRun: false, confirm: true)`，不自动重试驳回渠道；任何重试必须经用户明确确认。
- 不把失败原因猜测为事实：依据 `channelResults.errorMessage`、`job_status.logs`、`status_query` 结果给出结论与不确定性说明（特别是小米状态与应用宝版本号）。
- 只读排查优先；取消任务只在用户要求或任务卡住且用户同意后调用 `job_cancel`。
- `refreshStatus`/`refresh: true` 会访问真实市场 API；如果用户只想离线排查，使用缓存或 `releases_get`/`doctor`/`projects_get`。

## 示例

用户：“刚才发布 `job_...` 失败了，帮我看看原因。”

1. `job_status(jobId: "job_...")` → `state=failed`，`failedChannels=["xiaomi", "tencent"]`，日志显示小米“缺少必填项「开发者私钥」”，应用宝“网络请求超时”。
2. `projects_get(project: "Demo App")` → `xiaomi.privateKey` 字段 `missing`，`publicCerFile` 存在但为 `invalid`（路径不存在）；`tencent` 字段均已配置。
3. `doctor` → 工具链全部就绪。
4. `releases_get(project: "Demo App", versionCode: 120)` → 确认小米未提交、应用宝 `attemptCount=1` 失败。
5. `status_query(project: "Demo App", refresh: true)` → 应用宝查询超时（可能网络波动），华为已提交审核中（下次发布会跳过）。
6. 汇总：先在 StoreShip 客户端/环境变量补齐小米 `privateKey` 并导入证书文件；检查网络后仅重试失败渠道（需用户确认）：`publish(project: "Demo App", apkPath: "...", mode: "retry_failed", dryRun: false, confirm: true)`。
