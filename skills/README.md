# StoreShip Agent Skills

本目录提供 4 个面向 StoreShip MCP Server 的 Agent Skill：

| Skill | 用途 |
| :--- | :--- |
| `storeship-release` | 端到端发版流程（含二次确认护栏） |
| `storeship-audit-monitor` | 审核状态查询与驳回原因解读 |
| `storeship-package-channels` | 无凭据生成渠道包 |
| `storeship-release-diagnose` | 发布失败排障 |

## 使用前准备

1. 先按根 README 构建/配置 StoreShip MCP Server，确保客户端可以调用 `doctor`、`projects_list` 等工具。
2. **将 Skill 安装到客户端约定的 skills 目录后重启/重新加载客户端**，Agent 才会发现这些 Skill。不同客户端目录不同，例如 Claude Code 通常为 `~/.claude/skills/<skill-name>/SKILL.md`（项目级可用 `<repo>/.claude/skills/`）；OpenCode 等客户端请按其文档中的 skills 目录放置。示例（Claude Code）：

```bash
mkdir -p ~/.claude/skills
cp -R skills/storeship-release ~/.claude/skills/
cp -R skills/storeship-audit-monitor ~/.claude/skills/
cp -R skills/storeship-package-channels ~/.claude/skills/
cp -R skills/storeship-release-diagnose ~/.claude/skills/
```

3. MCP Server 默认读取 StoreShip 数据目录（可用 `STORESHIP_HOME` 指定）；若项目凭据使用 `${ENV_VAR}` 占位符，请在 MCP Server 进程环境中注入对应变量，不要在对话中粘贴密钥。
