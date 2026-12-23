/// MCP tool catalog and per-channel limitations surfaced to agents.
List<Map<String, dynamic>> buildToolDefinitions() => <Map<String, dynamic>>[
      <String, dynamic>{
        'name': 'doctor',
        'description':
            '检查本机 Java、aapt2、zipalign、apksigner 与 VasDolly 工具链是否可用。不访问应用市场。',
        'inputSchema': <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'toolsDir': <String, dynamic>{
              'type': 'string',
              'description': '临时覆盖 tools 目录（默认读取 settings.yaml / 仓库内置工具目录）',
            },
            'javaPath': <String, dynamic>{
              'type': 'string',
              'description': '临时覆盖 java 可执行文件路径',
            },
          },
          'additionalProperties': false,
        },
      },
      <String, dynamic>{
        'name': 'projects_list',
        'description': '列出本地 StoreShip 项目摘要、已启用渠道和凭据是否就绪（不返回任何密钥或凭据值）。',
        'inputSchema': <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'query': <String, dynamic>{
              'type': 'string',
              'description': '按项目名称、包名或 ID 模糊过滤（不区分大小写）',
            },
          },
          'additionalProperties': false,
        },
      },
      <String, dynamic>{
        'name': 'projects_get',
        'description': '获取单个项目的脱敏配置、签名完整度和各渠道凭据字段“已配置/缺失”状态。绝不回显密码、密钥或 token。',
        'inputSchema': <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'project': <String, dynamic>{
              'type': 'string',
              'minLength': 1,
              'description': '项目 ID、包名或名称',
            },
          },
          'required': <String>['project'],
          'additionalProperties': false,
        },
      },
      <String, dynamic>{
        'name': 'apk_inspect',
        'description':
            '使用 aapt2 检查 APK 的包名、版本号、版本名、ABI、SHA-256、体积等元数据；可选校验是否与项目包名一致。',
        'inputSchema': <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'apkPath': <String, dynamic>{
              'type': 'string',
              'minLength': 1,
              'description': 'APK 文件绝对路径（或相对当前进程目录的路径）',
            },
            'project': <String, dynamic>{
              'type': 'string',
              'minLength': 1,
              'description': '可选：项目 ID、包名或名称，用于校验 packageName 一致性',
            },
          },
          'required': <String>['apkPath'],
          'additionalProperties': false,
        },
      },
      <String, dynamic>{
        'name': 'preflight_check',
        'description':
            '执行发布前预检（包名、渠道、凭据、更新说明、截图 3~5 张、线上版本冲突、审核中渠道）。只读，不会上传或修改 APK。可用 versionCode 读取已有发布记录，或传 apkPath 现场检查。',
        'inputSchema': <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'project': <String, dynamic>{
              'type': 'string',
              'minLength': 1,
              'description': '项目 ID、包名或名称',
            },
            'versionCode': <String, dynamic>{
              'type': 'integer',
              'minimum': 1,
              'description': '已有发布记录的 versionCode（与 apkPath 二选一）',
            },
            'apkPath': <String, dynamic>{
              'type': 'string',
              'minLength': 1,
              'description': '待发布 APK 路径（与 versionCode 二选一）',
            },
            'channels': <String, dynamic>{
              'type': 'array',
              'minItems': 1,
              'items': <String, dynamic>{'type': 'string', 'minLength': 1},
              'description': '目标渠道 ID 列表，默认使用项目已启用渠道',
            },
            'mode': <String, dynamic>{
              'type': 'string',
              'enum': <String>['publish', 'package_only', 'retry_failed'],
              'description': '预检模式，默认 publish',
            },
            'updateDesc': <String, dynamic>{
              'type': 'string',
              'description': '可选：覆盖版本更新说明（仅在传入 apkPath 或读取已有记录时用于预检）',
            },
            'screenshots': <String, dynamic>{
              'type': 'array',
              'items': <String, dynamic>{'type': 'string', 'minLength': 1},
              'description': '可选：截图文件路径列表（应为 3~5 张或留空沿用线上截图）',
            },
            'refreshStatus': <String, dynamic>{
              'type': 'boolean',
              'description': '是否先强制刷新目标渠道线上状态以检查版本冲突/审核中渠道，默认 false（使用缓存）',
            },
            'forceOlderVersion': <String, dynamic>{
              'type': 'boolean',
              'description': '允许当前 APK versionCode 低于线上版本，默认 false',
            },
          },
          'required': <String>['project'],
          'additionalProperties': false,
        },
      },
      <String, dynamic>{
        'name': 'status_query',
        'description':
            '并发查询项目在各应用市场的线上版本与审核状态，返回结构化状态与各市场已知限制。使用缓存 5 分钟，refresh=true 强制刷新。',
        'inputSchema': <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'project': <String, dynamic>{
              'type': 'string',
              'minLength': 1,
              'description': '项目 ID、包名或名称',
            },
            'channels': <String, dynamic>{
              'type': 'array',
              'minItems': 1,
              'items': <String, dynamic>{'type': 'string', 'minLength': 1},
              'description': '可选：指定渠道 ID 列表，默认查询项目已启用渠道',
            },
            'refresh': <String, dynamic>{
              'type': 'boolean',
              'description': '忽略 5 分钟缓存强制刷新，默认 false',
            },
            'referenceVersionCode': <String, dynamic>{
              'type': 'integer',
              'minimum': 1,
              'description': '可选：参考 versionCode（用于应用宝等由版本名推算 versionCode 的渠道）',
            },
          },
          'required': <String>['project'],
          'additionalProperties': false,
        },
      },
      <String, dynamic>{
        'name': 'package_channels',
        'description':
            '无市场凭据打包：对 APK 执行 zipalign/apksigner（按需）、VasDolly 写渠道并导出渠道包，不上传任何应用市场。绝不修改原始 APK。',
        'inputSchema': <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'project': <String, dynamic>{
              'type': 'string',
              'minLength': 1,
              'description': '项目 ID、包名或名称',
            },
            'apkPath': <String, dynamic>{
              'type': 'string',
              'minLength': 1,
              'description': '基础 APK 文件路径',
            },
            'channels': <String, dynamic>{
              'type': 'array',
              'minItems': 1,
              'items': <String, dynamic>{'type': 'string', 'minLength': 1},
              'description': '目标渠道 ID 列表，默认使用项目已启用渠道',
            },
            'outputDir': <String, dynamic>{
              'type': 'string',
              'description':
                  '渠道包导出目录，默认使用项目 defaultOutputDir 或 release/exports',
            },
            'namingTemplate': <String, dynamic>{
              'type': 'string',
              'description':
                  '导出命名模板，支持 {name}/{package}/{versionName}/{versionCode}/{channel}',
            },
          },
          'required': <String>['project', 'apkPath'],
          'additionalProperties': false,
        },
      },
      <String, dynamic>{
        'name': 'publish',
        'description':
            '创建异步发布任务并立即返回 jobId。默认 dryRun=true 仅做预检；真正发布必须显式传入 dryRun=false 且 confirm=true。通过 job_status 查询进度、job_cancel 取消。',
        'inputSchema': <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'project': <String, dynamic>{
              'type': 'string',
              'minLength': 1,
              'description': '项目 ID、包名或名称',
            },
            'apkPath': <String, dynamic>{
              'type': 'string',
              'minLength': 1,
              'description': '基础 APK 文件路径',
            },
            'channels': <String, dynamic>{
              'type': 'array',
              'minItems': 1,
              'items': <String, dynamic>{'type': 'string', 'minLength': 1},
              'description': '可选：目标渠道 ID 列表，默认项目已启用渠道（retry_failed 模式默认上次失败渠道）',
            },
            'updateDesc': <String, dynamic>{
              'type': 'string',
              'description': '版本更新说明；省略时沿用该版本已有 notes.updateDesc',
            },
            'screenshots': <String, dynamic>{
              'type': 'array',
              'items': <String, dynamic>{'type': 'string', 'minLength': 1},
              'description': '应用截图本地路径（3~5 张或留空沿用已有/线上截图）',
            },
            'concurrency': <String, dynamic>{
              'type': 'integer',
              'minimum': 1,
              'maximum': 16,
              'description': '最大并发渠道数，默认使用 settings.yaml 的 defaultConcurrency',
            },
            'dryRun': <String, dynamic>{
              'type': 'boolean',
              'description': '是否只做预检不打包不上传，默认 true',
            },
            'confirm': <String, dynamic>{
              'type': 'boolean',
              'description': '真正发布（dryRun=false）时必须显式为 true，表示用户已二次确认',
            },
            'refreshStatus': <String, dynamic>{
              'type': 'boolean',
              'description': '发布前是否强制刷新目标渠道线上状态，默认 false（使用缓存）',
            },
            'mode': <String, dynamic>{
              'type': 'string',
              'enum': <String>['publish', 'retry_failed'],
              'description': 'publish（默认）或 retry_failed（仅重试该版本失败渠道）',
            },
            'outputDir': <String, dynamic>{
              'type': 'string',
              'description': '官网渠道包导出目录，默认使用项目 defaultOutputDir',
            },
            'namingTemplate': <String, dynamic>{
              'type': 'string',
              'description':
                  '官网包命名模板，支持 {name}/{package}/{versionName}/{versionCode}/{channel}',
            },
          },
          'required': <String>['project', 'apkPath'],
          'additionalProperties': false,
        },
      },
      <String, dynamic>{
        'name': 'job_status',
        'description':
            '查询异步发布任务的状态、阶段、各渠道进度/结果、脱敏日志摘要与最终渠道回执。任务仅保存在当前 MCP 进程内存中。',
        'inputSchema': <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'jobId': <String, dynamic>{
              'type': 'string',
              'minLength': 1,
              'description': 'publish 返回的 jobId',
            },
          },
          'required': <String>['jobId'],
          'additionalProperties': false,
        },
      },
      <String, dynamic>{
        'name': 'job_cancel',
        'description': '请求取消正在运行的发布任务。返回是否已请求取消；最终取消状态通过 job_status 查询。',
        'inputSchema': <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'jobId': <String, dynamic>{
              'type': 'string',
              'minLength': 1,
              'description': 'publish 返回的 jobId',
            },
          },
          'required': <String>['jobId'],
          'additionalProperties': false,
        },
      },
      <String, dynamic>{
        'name': 'releases_list',
        'description': '列出项目的本地发布历史摘要（版本、渠道状态、失败信息摘要），内容已脱敏。',
        'inputSchema': <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'project': <String, dynamic>{
              'type': 'string',
              'minLength': 1,
              'description': '项目 ID、包名或名称',
            },
            'limit': <String, dynamic>{
              'type': 'integer',
              'minimum': 1,
              'maximum': 200,
              'description': '最多返回条数，默认 50（按 versionCode 降序）',
            },
          },
          'required': <String>['project'],
          'additionalProperties': false,
        },
      },
      <String, dynamic>{
        'name': 'releases_get',
        'description': '获取指定 versionCode 的完整发布记录（APK 元数据、更新说明、各渠道结果与回执），内容已脱敏。',
        'inputSchema': <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'project': <String, dynamic>{
              'type': 'string',
              'minLength': 1,
              'description': '项目 ID、包名或名称',
            },
            'versionCode': <String, dynamic>{
              'type': 'integer',
              'minimum': 1,
              'description': '发布版本号 versionCode',
            },
          },
          'required': <String>['project', 'versionCode'],
          'additionalProperties': false,
        },
      },
    ];

/// Known limitations per market, surfaced in tool outputs and docs.
const Map<String, List<String>> channelLimitations = <String, List<String>>{
  'huawei': <String>[
    '仅处理 zh-CN 语言项；无 zh-CN 语言项时可能卡在包体解析轮询（最长约 3 分钟）',
  ],
  'honor': <String>[
    '仅更新 zh-CN 语言项文案；无 zh-CN 语言项时可能仍提交现有线上版本信息',
  ],
  'xiaomi': <String>[
    '状态仅能区分“可更新/已通过”与“否则审核中”，无法区分驳回或下架',
  ],
  'oppo': <String>[
    '上传与提交为多次串行请求；errno 非 0 即视为失败',
  ],
  'vivo': <String>[
    '线上版本依赖公开 H5 接口 detailInfo，可能失败并降级为空',
  ],
  'tencent': <String>[
    '审核状态依赖开放平台接口；线上版本号由 sj.qq.com 公开网页 version_name 推算，稳定性较差，不可用于严格版本比较',
    '当前仅提交 64 位 APK 字段（apk64_flag=1），未上传 32 位 APK',
  ],
  'official': <String>[
    '仅本地导出渠道包，无需查询线上状态，不访问远程 API',
  ],
};
