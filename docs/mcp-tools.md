# StoreShip MCP 工具契约

本文档描述 `packages/storeship_mcp` 提供的 MCP Server 工具契约、参数、返回、错误语义与各应用市场已知限制。MCP Server 直接复用 `packages/storeship_core`，不依赖 Flutter，也不实现 Google Play。

## 1. 传输与协议

- 传输方式：**stdio**，每行一条 JSON-RPC 2.0 消息（newline-delimited JSON），`stdout` 只输出协议消息，日志请走 `stderr`。
- 支持方法：`initialize`、`ping`、`tools/list`、`tools/call`，以及客户端通知（如 `notifications/initialized` 被静默忽略）。工具执行期间可按 `_meta.progressToken` 发送 `notifications/progress`。
- `tools/call` 成功返回：

```json
{
  "content": [{ "type": "text", "text": "<结果的 JSON 文本>" }],
  "structuredContent": { "...": "结构化结果" },
  "isError": false
}
```

- 工具级错误（如参数校验失败、项目不存在、需要二次确认）返回 `isError: true`，并在 `content` / `structuredContent` 中给出统一结构：

```json
{
  "error": {
    "code": "invalid_input",
    "message": "人类可读错误说明",
    "details": { "validationErrors": ["..."] }
  }
}
```

- JSON-RPC 协议级错误使用标准错误码：`-32700` 解析失败、`-32600` 非法请求、`-32601` 方法不存在、`-32602` 非法参数（含未知工具名、`arguments` 不是对象）、`-32603` 内部错误。
- 所有工具调用参数采用 JSON Schema 子集校验：类型、必填项、枚举、数组项、最小/最大值、`additionalProperties: false`（**拒绝未知参数**）。文件路径会规范化为绝对路径且必须存在。

### 工具级错误码

| code | 含义 |
| :--- | :--- |
| `invalid_input` | 参数缺失/类型错误/未知渠道/文件不存在/模式非法/参数组合冲突（如同时或都未提供 `versionCode` 与 `apkPath`） |
| `project_not_found` | 未找到项目（按 ID、包名、名称匹配） |
| `release_not_found` | 未找到指定 `versionCode` 的发布记录 |
| `package_mismatch` | APK 包名与项目配置不一致 |
| `confirmation_required` | `publish` 传入 `dryRun=false` 但未显式传 `confirm=true` |
| `already_running` | 同一项目/APK 或同一项目/版本已有运行中的发布任务 |
| `no_failed_channels` | `retry_failed` 模式下该版本没有失败渠道 |
| `job_not_found` | 未找到 jobId（任务仅保存在当前 MCP 进程内存中） |
| `tool_error` | 未归类的执行错误（错误文本已脱敏） |

## 2. 脱敏与安全边界

- **绝不回显**任何凭据值、密码、私钥、AccessToken、Webhook URL、keystore 二进制内容；项目配置只返回凭据字段的 `key/label/type/required/status`，其中 `status` 为 `configured`、`missing` 或 `invalid`（文件凭据路径不存在）。
- 签名配置只返回 `complete`、`keystoreConfigured`、`keystoreExists`、`keystoreFile`、`keyAlias`、`storePasswordConfigured`、`keyPasswordConfigured`，不返回值。
- 所有 job 日志、渠道错误消息、`release` 的 `errorMessage` / `remoteReceipt` 都经过统一脱敏：既按敏感键名过滤，也会把当前已配置凭据值、`Bearer ...`、`token=...`、`password=...`、PEM 私钥块替换为 `[REDACTED]`。
- 不提供“任意写入密钥/凭据”的工具；凭据由桌面端或手工编辑 `project.yaml` / `${ENV_VAR}` 环境变量管理。
- `publish` 默认 `dryRun=true`；真正发布（`dryRun=false`）必须显式传 `confirm=true`。
- 任务状态仅保存在当前 MCP 进程内存中，进程退出后丢失；任务会被标记为失败/取消而不是假成功，发布记录仍以 `release.yaml` 为准。当前进程内会对 `projectId + apkPath` 以及 `projectId + versionCode` 加互斥锁，防止重复提交。

## 3. 工具总览（12 个）

| 工具 | 用途 | 是否访问远端市场 |
| :--- | :--- | :--- |
| `doctor` | 检查本机 Java / aapt2 / zipalign / apksigner / VasDolly | 否 |
| `projects_list` | 列出项目摘要、启用渠道与凭据就绪度 | 否 |
| `projects_get` | 获取单个项目脱敏配置与字段级凭据状态 | 否 |
| `apk_inspect` | 检查 APK 元数据，可选校验项目包名 | 否 |
| `preflight_check` | 发布前预检（只读） | 可选刷新状态时访问 |
| `status_query` | 查询各渠道线上版本与审核状态 | 是 |
| `package_channels` | 无凭据对齐/签名/写渠道/导出渠道包 | 否 |
| `publish` | 创建异步发布任务，立即返回 `jobId` | dry-run 不访问上传；真实发布访问 |
| `job_status` | 查询异步任务状态、进度、日志、结果 | 否 |
| `job_cancel` | 请求取消异步任务 | 否 |
| `releases_list` | 列出本地发布历史摘要 | 否 |
| `releases_get` | 获取指定版本完整发布记录 | 否 |

## 4. 工具定义

### 4.1 `doctor`

- 参数：`toolsDir?`（string，临时覆盖工具目录）、`javaPath?`（string，临时覆盖 Java 路径）。
- 返回：`{ platform, healthy, items: [{ name, ok, required, version, resolvedPath, detail }] }`。
- 错误：无特殊错误；工具缺失通过 `healthy=false` 与各 item 表达。
- 说明：只探测本地可执行文件；不会联网或更新工具链。

### 4.2 `projects_list`

- 参数：`query?`（string，按 ID / 名称 / 包名不区分大小写模糊过滤）。
- 返回：`{ count, projects: [{ id, name, packageName, enabledChannels: [], credentialReadiness: { <channelId>: { ready, known, missingFields: [] } } }] }`。
- 错误：`invalid_input`、`tool_error`。
- 说明：`missingFields` 只列字段 key，例如 `clientSecret`，不包含任何值。

### 4.3 `projects_get`

- 参数：`project`（string，必填；项目 ID / 包名 / 名称）。
- 返回：项目基本信息、`packageNameValid`、`signing` 脱敏摘要、`channels`（覆盖注册表中全部渠道，每个渠道含 `enabled`、`requiresMarketUpload`、`ready`、`fields: [{key,label,type,required,status}]`、`validationErrors`）、`enabledChannels`、`configIssues`（来自 `PreflightChecker.checkProjectConfig`）、`projectDir`。
- 错误：`invalid_input`、`project_not_found`。
- 说明：`validationErrors` 可能提示缺少必填项或文件凭据路径不存在，但绝不返回凭据值。

### 4.4 `apk_inspect`

- 参数：`apkPath`（string，必填）、`project?`（string，可选，校验包名一致性）。
- 返回：`apkPath`、`packageName`、`label`、`versionName`、`versionCode`、`abis`、`sha256`、`fileSize`；传入 `project` 时额外返回 `packageMatches` 与项目摘要。
- 错误：`invalid_input`（文件不存在等）、`project_not_found`、`tool_error`（如 aapt2 缺失）。
- 说明：调用 `ApkToolchain.inspectApk`，只读。

### 4.5 `preflight_check`

- 参数：
  - `project`（string，必填）。
  - `versionCode`（integer ≥1）或 `apkPath`（string）：**必须且只能提供一个**。
  - `channels?`（string[]，默认项目已启用渠道；`retry_failed` 模式默认该版本失败渠道）。
  - `mode?`：`publish`（默认）/ `package_only` / `retry_failed`。
  - `updateDesc?`（string，覆盖更新说明用于预检）。
  - `screenshots?`（string[]，本地路径必须存在；市场发布会校验 3~5 张或留空沿用线上截图）。
  - `refreshStatus?`（boolean，默认 `false`；`true` 时调用 `StatusService` 强制刷新目标渠道状态）。
  - `forceOlderVersion?`（boolean，默认 `false`）。
- 返回：`{ projectId, projectName, packageName, versionCode, versionName, mode, targetChannels, ok, hasErrors, hasWarnings, counts: {error, warning}, issues: [{severity, scope, message}], statusSource: "none"|"cache"|"refreshed", refreshStatus, dryRun: true, channelLimitations }`。
- 错误：`invalid_input`、`project_not_found`、`release_not_found`（传入 `versionCode` 但无记录）、`tool_error`。
- 说明：传入 `apkPath` 时不保存 release 记录；传入 `versionCode` 时读取已有记录，可临时覆盖 `updateDesc` / `screenshots` 做预检但不落盘。`refreshStatus=true` 会访问真实市场接口（需相应凭据/网络）。

### 4.6 `status_query`

- 参数：`project`（必填）、`channels?`（string[]，必须为已知渠道 ID）、`refresh?`（boolean，默认 `false`，忽略 5 分钟缓存）、`referenceVersionCode?`（integer ≥1）。
- 返回：`{ projectId, projectName, packageName, refreshed, queriedAt, channels: { <channelId>: { channelId, queryState, auditStatus, versionCode, versionName, onShelfVersionCode, onShelfVersionName, updateTime, message, errorMessage, queriedAtMs, fresh, limitations: [] } } }`。
- 错误：`invalid_input`、`project_not_found`；单个渠道查询失败会体现在该渠道 `queryState=failed` 与 `errorMessage` 中，不让整个工具失败。
- 说明：`message` 可包含平台返回的审核意见/驳回原因；不返回 `rawResponse` 原始响应；底层仍会按现有行为写入 `runtime_cache.json` 与 `status_raw.jsonl`。

### 4.7 `package_channels`

- 参数：`project`（必填）、`apkPath`（必填）、`channels?`（string[]，默认项目已启用渠道；至少一个目标渠道）、`outputDir?`（默认项目 `defaultOutputDir`，否则 `releases/<versionCode>/exports`）、`namingTemplate?`（支持 `{name}/{package}/{versionName}/{versionCode}/{channel}`）。
- 返回：`{ projectId, versionCode, versionName, mode: "package_only", ok, originalApk, outputDir, succeededChannels, failedChannels, skippedChannels, channels: [{ channelId, status, exportedApkPath, channelApkFile, errorMessage }], logs }`。
- 错误：`invalid_input`、`project_not_found`、`package_mismatch`、`tool_error`。
- 说明：**不需要市场凭据**；本地执行对齐/按需签名/VasDolly 写渠道/导出，绝不修改原始 APK。当前为同步调用，耗时取决于 APK 大小与本地工具链；失败详情在返回的 `ok=false`、`failedChannels` 与 `logs` 中。

### 4.8 `publish`

- 参数：
  - `project`（必填）、`apkPath`（必填）。
  - `channels?`、`updateDesc?`、`screenshots?`、`concurrency?`（1~16，默认 `settings.defaultConcurrency`）、`outputDir?`、`namingTemplate?`。
  - `mode?`：`publish`（默认）/ `retry_failed`（重试该版本失败渠道）。
  - `dryRun?`（boolean，**默认 `true`**）。
  - `confirm?`（boolean，默认 `false`；`dryRun=false` 时**必须为 `true`**，否则返回 `confirmation_required`）。
  - `refreshStatus?`（boolean，默认 `false`；为 `true` 时发布前强制刷新目标渠道线上状态）。
- 返回（立即）：`{ jobId, state: "queued", dryRun, mode, projectId, projectName, message }`。
- 错误：`invalid_input`、`project_not_found`、`confirmation_required`、`already_running`、`tool_error`。APK 检查、包名不匹配、预检失败等发生在异步任务内，通过 `job_status` 的 `state=failed` + `error` + `logs` 返回。
- 任务行为：
  - `dryRun=true`：执行前置校验后结束，不打包、不上传；通过即 `state=succeeded`，否则 `state=failed`。
  - `dryRun=false, confirm=true`：对齐/按需签名 → VasDolly 渠道包 → 并发上传提审；审核中渠道按核心默认 `skipAuditing=true` 跳过。
  - 支持 `_meta.progressToken`，任务阶段与渠道上传进度通过 `notifications/progress` 推送，`progress` 单调递增。
  - 同一 `projectId + apkPath` 与 `projectId + versionCode` 并发提交会被 `already_running` 拒绝；可用 `job_cancel` 取消。
  - 不支持计划发布（`scheduled`）、Google Play 与多语言扩展；固定使用立即发布。

### 4.9 `job_status`

- 参数：`jobId`（string，必填）。
- 返回：`{ jobId, projectId, mode, dryRun, versionCode, versionName, state: "queued"|"running"|"succeeded"|"failed"|"cancelled", stage, message, cancelRequested, createdAt, startedAt, finishedAt, channels: { <channelId>: {channelId, phase, message, progress?, sentBytes?, totalBytes?, updatedAt} }, logs: [{timestamp, level, channelId?, message}], result: {..., succeededChannels, failedChannels, skippedChannels, cancelled, isAllSuccess, channelResults}, error?: {code, message} }`。
- 日志最多保留最近 200 条，且全部经过脱敏。
- 错误：`invalid_input`、`job_not_found`。

### 4.10 `job_cancel`

- 参数：`jobId`（string，必填）。
- 返回：`{ jobId, state, cancelRequested, alreadyFinished, message }`。
- 错误：`invalid_input`、`job_not_found`。
- 说明：取消是请求式的，最终以 `job_status` 的 `state=cancelled` 为准；已结束任务返回 `cancelRequested=false, alreadyFinished=true`。

### 4.11 `releases_list`

- 参数：`project`（必填）、`limit?`（integer 1~200，默认 50）。
- 返回：`{ projectId, projectName, packageName, total, releases: [{ versionCode, versionName, releaseType, createdAt, updatedAt, submittedCount, failedCount, failedChannelIds, apk: {packageName, versionName, versionCode, sha256, fileSize, abis}, notes: {updateDesc, screenshotCount}, channelResults: { <channelId>: {status, attemptCount, errorMessage, submittedAt?, exportedApkPath} } }] }`。
- 错误：`invalid_input`、`project_not_found`。

### 4.12 `releases_get`

- 参数：`project`（必填）、`versionCode`（integer ≥1，必填）。
- 返回：`ReleaseRecord.toJson()` 的脱敏结果（含 `apk`、`notes`、完整 `channelResults` 含 `remoteReceipt`/`errorMessage`/`attemptCount`/`submittedAt`/`exportedApkPath`），附加 `projectId`、`projectName`、`packageName`。
- 错误：`invalid_input`、`project_not_found`、`release_not_found`。

## 5. 各应用市场限制与注意事项

| 渠道 | 已知限制 |
| :--- | :--- |
| `huawei` 华为 | 仅处理 `zh-CN` 语言项；无 `zh-CN` 时不会上传新包，但包体解析轮询可能持续约 3 分钟才超时；不显式调用更新版本号接口，依赖 APK 自身版本 |
| `honor` 荣耀 | 仅更新 `zh-CN` 语言项文案；无 `zh-CN` 时可能仍提交现有线上版本信息 |
| `xiaomi` 小米 | 状态仅能判断“可更新/已通过”或“否则审核中”，**无法区分驳回与下架**；依赖 `.cer` 证书与私钥签名，证书文件路径缺失会导致凭据校验失败 |
| `oppo` OPPO | Token 过期时间兼容秒/毫秒；文件上传与提交为多次串行请求；业务 `errno != 0` 即失败 |
| `vivo` vivo | 线上版本依赖公开 H5 接口 `detailInfo`，失败会降级为空；发布以包名为准 |
| `tencent` 腾讯应用宝 | 审核状态依赖开放平台接口；线上版本信息抓取 `sj.qq.com` 公开网页 `__NEXT_DATA__`，并由 `version_name` 推算 `versionCode`，**稳定性较差，不可用于严格版本比较**；当前仅提交 64 位 APK 字段，未上传 32 位 APK |
| `official` 官网包 | 仅本地导出渠道包，不访问市场 API；状态固定为通过 |
| Google Play | **不支持**，注册表中没有对应插件 |

其他通用限制：

- 支持范围仅 6 个国内安卓市场 + 官网渠道包；不支持 Cookie / 网页登录 / 扫码 / 2FA 式市场。
- 工具链检测与路径映射以 macOS / Windows 为主；Linux 下 `ToolLocator` 会沿用 macOS 路径规则，可能需要在 `settings.yaml` / `STORESHIP_HOME` 手动配置工具目录与 Java。
- 状态查询有 5 分钟缓存；`preflight_check` 与 `publish` 默认使用缓存中的线上状态，需要最新状态时请传 `refreshStatus: true` 或先调用 `status_query(refresh: true)`。
- 凭据以 `project.yaml` 明文或 `${ENV_VAR}` 占位符保存；MCP Server 不会收集或写入密钥，环境变量需在启动 MCP Server 的进程环境中提供。
- 所有测试均使用临时目录、Fake 插件与本地工具链替身，不发起真实市场 API 调用；真实发布前请先在测试应用上验证。
