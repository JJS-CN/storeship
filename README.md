# StoreShip

**Android 多市场应用打包、渠道分发与自动化发布工作台（Desktop GUI + CLI）**

> An open-source Android multi-store automated release workbench and CLI tool for China Android App Stores — **Huawei AppGallery, Honor, Xiaomi, OPPO, vivo, Tencent MyApp (应用宝)** + Official APK channel packaging with **VasDolly**, `zipalign`, and `apksigner`.

[![Flutter](https://img.shields.io/badge/Flutter-Desktop%20(macOS%20%26%20Windows)-02569B?logo=flutter)](https://flutter.dev)
[![Dart](https://img.shields.io/badge/Dart-Pub%20Workspace-0175C2?logo=dart)](https://dart.dev)
[![Platform](https://img.shields.io/badge/Platform-macOS%20%7C%20Windows-lightgrey)](#快速开始)

---

## 界面预览

![StoreShip Publish Workbench](docs/screenshots/publish-workbench.png)

---

## 核心特性

- **主流国内安卓应用市场一站式自动发布**：通过官方开放平台 API 完成 APK 上传、更新日志与宣传图同步、提交审核及线上审核状态查询。
- **内置完整工具链，开箱即用**：集成 Android Build-Tools（`aapt2`、`zipalign`、`apksigner`）、腾讯 `VasDolly` V2 多渠道写入与 Adoptium Temurin JRE 21；自动检测 APK 是否已对齐/已签名，在隔离副本中按需执行 `zipalign` 与签名，绝不改动原始安装包。
- **串行队列 + 实时可视化进度**：按市场队列依次上传与提审，渠道卡片实时展示上传百分比、线上在架版本与审核中版本；审核中渠道自动锁定跳过，失败渠道支持一键单独重试。
- **仅打渠道包模式**：不上传市场时可快速生成官网包及各市场 VasDolly V2 渠道包，直接导出至指定目录（默认下载文件夹）。
- **Desktop GUI + CLI 双形态共用配置**：macOS / Windows 原生桌面客户端（支持浅色/深色主题）与纯 Dart CLI 共用系统标准应用数据目录，兼顾本地可视化发版与 CI/CD 自动化流水线。
- **多项目管理与安全凭据**：按项目隔离 Keystore 与市场凭据，支持 `${ENV_VAR}` 环境变量占位符，支持一键导出/导入配置备份及一键清理 APK 缓存。

---

## 支持渠道一览

| 渠道 | 渠道 ID | 线上状态查询 | 自动上传提审 | VasDolly 渠道包 |
| :--- | :--- | :---: | :---: | :---: |
| **华为应用市场** (AppGallery Connect) | `huawei` | ✅ | ✅ | ✅ |
| **荣耀应用市场** (Honor Connect) | `honor` | ✅ | ✅ | ✅ |
| **小米应用商店** (Xiaomi Developer) | `xiaomi` | ✅ | ✅ | ✅ |
| **OPPO 软件商店** (OPPO Open) | `oppo` | ✅ | ✅ | ✅ |
| **vivo 应用商店** (vivo Open) | `vivo` | ✅ | ✅ | ✅ |
| **腾讯应用宝** (Tencent Open) | `tencent` | ✅ | ✅ | ✅ |
| **官网渠道包** (仅本地导出) | `official` | — | — | ✅ |

---

## 快速开始

### 环境要求

- Flutter SDK（建议 3.27+，启用 macOS / Windows 桌面端）
- Dart SDK 3.7+（随 Flutter 附带）

### 1. 克隆并安装依赖

```bash
git clone https://github.com/JJS-CN/storeship.git
cd storeship
flutter pub get
```

### 2. 下载内置工具链与 JRE（首次运行 / 打包前必做）

仓库默认忽略大体积 JRE 目录（`tools/*/jre/`），执行以下命令即可自动拉取最新稳定版 Android Build-Tools、`VasDolly` 与 Adoptium Temurin JRE 21：

```bash
# 下载当前平台（macOS 或 Windows）的工具链与 JRE
dart run tool/update_tools.dart

# 如需同时准备双平台工具链
dart run tool/update_tools.dart --platform=all
```

> 桌面端在 Debug 模式下也可直接在「系统设置 → 内置工具链」点击「检查更新」可视化完成下载与升级。

### 3. 启动桌面客户端

```bash
cd apps/storeship_desktop

# macOS
flutter run -d macos

# Windows
flutter run -d windows
```

### 4. 构建发行版安装包（自动打包完整 JRE 与工具链）

```bash
cd apps/storeship_desktop

# macOS Release (.app)
flutter build macos --release

# Windows Release
flutter build windows --release
```

打包产物会自动携带 `tools/` 下的构建工具与完整 JRE，分发给最终用户后**无需安装 Java 环境即可直接使用**。

---

## CLI 命令行使用（适合 CI/CD）

CLI 与桌面端共用同一份项目配置与凭据：

```bash
# 检查本地工具链与 Java 环境
dart run apps/storeship_cli/bin/storeship.dart doctor

# 查询某项目在各应用市场的线上版本与审核状态
dart run apps/storeship_cli/bin/storeship.dart status -p <projectNameOrId>

# 仅打渠道包并导出到指定目录
dart run apps/storeship_cli/bin/storeship.dart package \
  -p <projectNameOrId> \
  -f ./app-release.apk \
  -o ./dist

# 自动签名（如未签名）+ 写渠道 + 依次发布至已启用市场
dart run apps/storeship_cli/bin/storeship.dart publish \
  -p <projectNameOrId> \
  -f ./app-release.apk \
  --notes "优化性能，修复已知问题"
```

---

## MCP Server 与 Agent Skills

仓库新增纯 Dart 实现的 StoreShip MCP Server（`packages/storeship_mcp`，stdio 传输）与 4 个 Agent Skill，直接复用 `storeship_core`，无需 Flutter，也不实现 Google Play。MCP 工具契约、参数/返回、错误语义与各市场限制见 [docs/mcp-tools.md](docs/mcp-tools.md)。

### 构建与启动 MCP Server

```bash
# 在仓库根目录安装依赖
dart pub get

# 直接以 stdio 启动（stdout 仅输出 MCP JSON-RPC，日志走 stderr）
dart run packages/storeship_mcp/bin/storeship_mcp.dart

# 或编译为独立可执行文件
dart compile exe packages/storeship_mcp/bin/storeship_mcp.dart \
  -o build/storeship_mcp
./build/storeship_mcp
```

- 数据目录与桌面端/CLI 共用，默认使用各平台应用数据目录；可用环境变量 `STORESHIP_HOME` 指定，例如 `STORESHIP_HOME=/path/to/data ./build/storeship_mcp`。
- 若项目凭据使用 `${ENV_VAR}` 占位符，请在启动 MCP Server 的进程环境中注入对应变量，不要在对话中提供密钥。
- 工具默认只读/预检；`publish` 默认 `dryRun=true`，真正发布必须显式 `dryRun=false` 且 `confirm=true`；所有工具输出严格脱敏（只报告凭据“已配置/缺失”，不回显密钥、密码、token、keystore 内容）。

### 客户端配置示例（stdio）

以 Claude Desktop / Claude Code 等支持 `mcpServers` 配置的客户端为例（路径替换为本机仓库绝对路径）：

```json
{
  "mcpServers": {
    "storeship": {
      "command": "dart",
      "args": [
        "run",
        "/absolute/path/to/storeship/packages/storeship_mcp/bin/storeship_mcp.dart"
      ],
      "env": {
        "STORESHIP_HOME": "/optional/custom/storeship-data"
      }
    }
  }
}
```

若使用编译产物，将 `command` 改为 `/absolute/path/to/storeship/build/storeship_mcp`，`args` 留空即可。

### 安装 Agent Skills

`skills/` 目录提供：

| Skill | 用途 |
| :--- | :--- |
| `storeship-release` | 端到端发版流程与二次确认护栏 |
| `storeship-audit-monitor` | 审核状态查询与驳回原因解读 |
| `storeship-package-channels` | 无凭据生成/导出渠道包 |
| `storeship-release-diagnose` | 发布失败排障 |

**Skill 运行前需要先安装到客户端的 skills 目录**（不同客户端目录可能不同，例如 Claude Code 通常为 `~/.claude/skills/<skill-name>/SKILL.md`；安装后重启或重新加载客户端）。以 Claude Code 为例：

```bash
mkdir -p ~/.claude/skills
cp -R skills/storeship-release ~/.claude/skills/
cp -R skills/storeship-audit-monitor ~/.claude/skills/
cp -R skills/storeship-package-channels ~/.claude/skills/
cp -R skills/storeship-release-diagnose ~/.claude/skills/
```

更多说明见 [skills/README.md](skills/README.md)。

---

## 数据存储与目录结构

### 本地应用数据目录

默认存储在各平台标准应用数据目录（可通过环境变量 `STORESHIP_HOME` 自定义）：

- **macOS**：`~/Library/Application Support/StoreShip`
- **Windows**：`%APPDATA%\StoreShip`
- **Linux**：`${XDG_DATA_HOME:-~/.local/share}/storeship`

### Workspace 结构

```text
storeship/
├── pubspec.yaml                  # Dart Pub Workspace
├── tool/
│   └── update_tools.dart         # 自动更新 Android Build-Tools / VasDolly / Temurin JRE
├── tools/
│   ├── manifest.json             # 内置工具链版本清单
│   ├── common/                   # apksigner.jar, VasDolly.jar
│   ├── macos/                    # aapt2, zipalign, jre/ (gitignored)
│   └── windows/                  # aapt2.exe, zipalign.exe, jre/ (gitignored)
├── packages/
│   ├── storeship_core/           # 纯 Dart 核心引擎（模型、存储、备份、工具链、6+1 渠道插件、流水线）
│   └── storeship_mcp/            # 纯 Dart MCP Server（stdio，复用 storeship_core，不依赖 Flutter）
├── skills/                       # Agent Skills（storeship-release / audit-monitor / package-channels / release-diagnose）
├── docs/
│   └── mcp-tools.md              # MCP 工具契约、错误语义与各市场限制
└── apps/
    ├── storeship_cli/            # 纯 Dart CLI（CI/CD 与终端调用）
    └── storeship_desktop/        # Flutter 桌面客户端（macOS & Windows）
```

---

## 单元测试与静态检查

```bash
# 静态分析
dart analyze packages/storeship_core packages/storeship_mcp apps/storeship_cli apps/storeship_desktop

# 核心单元测试
dart test packages/storeship_core

# MCP Server 单元测试（临时目录 + Fake 插件，不调用真实市场 API）
dart test packages/storeship_mcp
```

---

## 关键词 / Keywords

Android 应用市场自动发布 · 安卓多渠道打包工具 · 国内应用商店自动化上传 · 华为应用市场 API · 荣耀应用市场 API · 小米应用商店 API · OPPO 开放平台 API · vivo 开放平台 API · 应用宝开放平台 API · VasDolly V2 渠道包 · Flutter Desktop · Android App Store Publisher
