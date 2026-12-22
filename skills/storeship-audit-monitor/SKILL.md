---
name: storeship-audit-monitor
description: 使用 StoreShip MCP 查询各应用市场线上版本与审核状态，解读审核中/通过/驳回/下架与驳回原因，结合发布记录说明各市场状态语义限制。当用户询问“审核到哪了/为什么被驳回/各市场状态/上架了吗”时使用。
---

# StoreShip 审核巡检

> 安装说明：使用前必须把本 Skill 目录复制到客户端的 skills 目录（如 Claude Code 的 `~/.claude/skills/storeship-audit-monitor/SKILL.md`），并确保 StoreShip MCP Server 已配置并运行；安装后需重启/重新加载客户端。

## 何时使用

- 用户要求查询项目在华为、荣耀、小米、OPPO、vivo、应用宝等市场的审核状态、线上版本或驳回原因。
- 需要对比本地发布记录与线上版本，找出未通过/被驳回/已下架的渠道。
- 适合单次即时巡检或由外部定时任务触发；MCP stdio 进程随客户端会话生灭，不承担常驻 1 小时/24 小时后台轮询（后台巡检仍由 StoreShip 桌面端或独立调度器负责）。

## 必须调用的 MCP 工具

1. `projects_list` / `projects_get`：确认项目与已启用渠道；核对凭据字段是否 `configured`（不读取值）。
2. `status_query(project, channels?, refresh: true, referenceVersionCode?)`：强制刷新并获取各渠道结构化状态：
   - `queryState=failed`：查询本身失败，优先报告 `errorMessage` 与凭据/网络可能原因。
   - `auditStatus`：`auditing` 审核中、`approved` 通过、`rejected` 驳回、`offShelf` 下架、`unknown` 无法判断。
   - 对比 `onShelfVersionName/Code`、`versionName/Code`、`updateTime` 与 `message`（可能包含审核意见/驳回原因）。
3. `releases_get(project, versionCode)`（或 `releases_list` 找最近版本）：查看本地该版本的 `channelResults`、`errorMessage`、`remoteReceipt` 与尝试次数，判断是提交失败还是审核驳回。
4. 如需确认下次发布是否会被审核中渠道阻塞，可调用 `preflight_check(project, versionCode, mode: "publish", refreshStatus: true)`（只读，不会发布）。

## 护栏

- 只做查询与解读，不自动调用 `publish` 或 `job_cancel`；不修改项目配置或凭据。
- 不输出任何 credential/token/密码；`projects_get` 只报告缺失字段名。
- 解读状态时必须说明市场限制：
  - **小米**：现有状态仅能判断是否可更新/已通过，`auditing` 也可能实际是驳回或下架，不能把“非通过”直接断言为驳回，应建议到小米开发者后台核对。
  - **华为/荣耀**：驳回原因在 `message`/审核意见中；发布仅处理 `zh-CN` 语言项。
  - **应用宝**：审核状态来自接口，线上版本号由 `sj.qq.com` 网页 `version_name` 推算，不能用于严格版本比较；网页抓取失败会导致状态查询失败或版本为空。
  - **vivo**：线上版本依赖公开 H5 接口，可能降级为空。
  - **OPPO**：`is_freeze=1` 可能表现为下架。
- 状态缓存默认 5 分钟；巡检时传 `refresh: true`，并报告查询时间。
- `status_query` 可能写入本地 `runtime_cache.json` / `status_raw.jsonl`，这是 StoreShip 既有行为，但不要把原始响应或敏感信息展示给用户。

## 示例

用户：“Demo App 在各家审核得怎么样了？有没有被驳回的？”

1. `projects_get(project: "Demo App")` → 查看启用渠道与凭据就绪状态。
2. `releases_list(project: "Demo App", limit: 3)` → 最近版本 `versionCode=120`。
3. `status_query(project: "Demo App", refresh: true, referenceVersionCode: 120)`：
   - 华为：`approved`，线上 2.3.0 (120)。
   - 荣耀：`auditing`，`message` 为空。
   - 小米：`auditing`（提示：小米状态无法区分审核中/驳回，需后台确认）。
   - 应用宝：`rejected`，`message: "隐私政策链接无法访问"`；线上版本 2.2.0（版本号由版本名推算）。
   - OPPO：`queryState=failed`，`errorMessage: "鉴权失败..."`。
4. `releases_get(project: "Demo App", versionCode: 120)` → 确认各渠道回执与提交时间。
5. 汇总：通过渠道、审核中渠道、驳回原因、查询失败渠道，并给出“修正隐私政策链接后重新提交应用宝”“到小米后台核对状态”等建议；不自动发起发布。
