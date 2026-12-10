import 'dart:convert';
import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:path/path.dart' as p;
import 'package:storeship_core/storeship_core.dart';

Future<int> runStoreShipCli(List<String> args) async {
  final runner = CommandRunner<int>(
    'storeship',
    'StoreShip — Android multi-market app packaging & publishing CLI.',
  )
    ..addCommand(_DoctorCommand())
    ..addCommand(_ProjectsCommand())
    ..addCommand(_StatusCommand())
    ..addCommand(_PackageCommand())
    ..addCommand(_PublishCommand())
    ..addCommand(_ExportCommand())
    ..addCommand(_ImportCommand());

  try {
    final exitCode = await runner.run(args);
    return exitCode ?? 0;
  } on UsageException catch (e) {
    stderr.writeln(e.message);
    stderr.writeln(e.usage);
    return 2;
  } catch (e) {
    stderr.writeln('Error: $e');
    return 1;
  }
}

ProjectRepository _repo() => ProjectRepository();

class _DoctorCommand extends Command<int> {
  _DoctorCommand() {
    argParser.addFlag('json', negatable: false, help: '以 JSON 格式输出结果');
  }

  @override
  String get name => 'doctor';

  @override
  String get description => '检测本机 Java 与 Android 打包工具链环境';

  @override
  Future<int> run() async {
    final repo = _repo();
    final settings = repo.loadSettings();
    final report = await DoctorService(ToolLocator(settings: settings)).run();
    final asJson = argResults?['json'] == true;
    if (asJson) {
      stdout.writeln(const JsonEncoder.withIndent('  ').convert(report.toJson()));
    } else {
      stdout.writeln('StoreShip Doctor — ${report.platform}');
      stdout.writeln('');
      for (final item in report.items) {
        final mark = item.ok ? '[OK]  ' : '[FAIL]';
        stdout.writeln('$mark ${item.name.padRight(15)} ${item.detail}');
        if (item.resolvedPath.isNotEmpty) {
          stdout.writeln('       -> ${item.resolvedPath}');
        }
      }
      stdout.writeln('');
      stdout.writeln(report.isHealthy ? '环境体检通过。' : '存在缺失工具，请根据上方提示补全。');
    }
    return report.isHealthy ? 0 : 1;
  }
}

class _ProjectsCommand extends Command<int> {
  _ProjectsCommand() {
    argParser.addFlag('json', negatable: false, help: '以 JSON 格式输出项目列表');
  }

  @override
  String get name => 'projects';

  @override
  String get description => '列出本地所有已配置的项目';

  @override
  Future<int> run() async {
    final projects = _repo().listProjects();
    if (argResults?['json'] == true) {
      stdout.writeln(
        const JsonEncoder.withIndent('  ').convert(
          projects
              .map(
                (proj) => <String, dynamic>{
                  'id': proj.id,
                  'name': proj.name,
                  'packageName': proj.packageName,
                  'enabledChannels': proj.enabledChannelIds,
                },
              )
              .toList(growable: false),
        ),
      );
      return 0;
    }
    if (projects.isEmpty) {
      stdout.writeln('暂无项目，请先在 StoreShip 桌面端创建项目或使用 import 导入配置。');
      return 0;
    }
    for (final proj in projects) {
      stdout.writeln(
        '${proj.id}  |  ${proj.name}  |  ${proj.packageName}  |  渠道: ${proj.enabledChannelIds.join(", ")}',
      );
    }
    return 0;
  }
}

class _StatusCommand extends Command<int> {
  _StatusCommand() {
    argParser
      ..addOption('project', abbr: 'p', mandatory: true, help: '项目 ID / 包名 / 名称')
      ..addOption('channels', abbr: 'c', help: '指定渠道（逗号分隔），默认查询全部已启用渠道')
      ..addFlag('refresh', abbr: 'r', negatable: false, help: '忽略缓存强制刷新')
      ..addFlag('json', negatable: false, help: '以 JSON 格式输出');
  }

  @override
  String get name => 'status';

  @override
  String get description => '并发查询各应用市场的线上版本与审核状态';

  @override
  Future<int> run() async {
    final repo = _repo();
    final project = repo.findProject(argResults!['project'].toString());
    if (project == null) {
      stderr.writeln('未找到项目: ${argResults!['project']}');
      return 2;
    }

    final rawChannels = argResults?['channels']?.toString() ?? '';
    final channelIds = rawChannels.trim().isEmpty
        ? null
        : rawChannels
            .split(',')
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toList();

    final service = StatusService(
      repository: repo,
      registry: ChannelRegistry(),
    );
    final results = await service.queryChannels(
      project: project,
      channelIds: channelIds,
      forceRefresh: argResults?['refresh'] == true,
    );

    if (argResults?['json'] == true) {
      stdout.writeln(
        const JsonEncoder.withIndent('  ').convert(
          results.map((k, v) => MapEntry(k, v.toJson())),
        ),
      );
      return 0;
    }

    stdout.writeln('项目: ${project.name} (${project.packageName})');
    for (final entry in results.entries) {
      final snap = entry.value;
      final stateStr = snap.queryState == QueryState.failed
          ? 'FAILED: ${snap.errorMessage}'
          : '${snap.auditStatus.name} | 线上 ${snap.onShelfVersionName}(${snap.onShelfVersionCode})';
      stdout.writeln('  - ${entry.key.padRight(10)} $stateStr');
    }
    return results.values.any((s) => s.queryState == QueryState.failed) ? 1 : 0;
  }
}

class _PackageCommand extends Command<int> {
  _PackageCommand() {
    argParser
      ..addOption('project', abbr: 'p', mandatory: true, help: '项目 ID / 包名 / 名称')
      ..addOption('apk', abbr: 'f', mandatory: true, help: '基础 APK 文件路径')
      ..addOption('channels', abbr: 'c', help: '目标渠道（逗号分隔），默认使用项目已启用渠道')
      ..addOption('out', abbr: 'o', help: '渠道包导出目录')
      ..addFlag('json', negatable: false, help: '以 NDJSON 格式输出事件流');
  }

  @override
  String get name => 'package';

  @override
  String get description => '仅对齐、签名并生成指定渠道包（不上传市场）';

  @override
  Future<int> run() => _runPipelineCommand(
        argResults: argResults!,
        mode: PublishMode.packageOnly,
      );
}

class _PublishCommand extends Command<int> {
  _PublishCommand() {
    argParser
      ..addOption('project', abbr: 'p', mandatory: true, help: '项目 ID / 包名 / 名称')
      ..addOption('apk', abbr: 'f', mandatory: true, help: '基础 APK 文件路径')
      ..addOption('notes', abbr: 'n', help: '版本更新说明文本')
      ..addOption('notes-file', help: '从文件读取版本更新说明')
      ..addOption('channels', abbr: 'c', help: '目标渠道（逗号分隔），默认使用项目已启用渠道')
      ..addOption('screenshots', help: '应用截图路径（逗号分隔，3~5 张）')
      ..addOption('out', abbr: 'o', help: '官网包导出目录')
      ..addOption('concurrency', help: '最大并发数（默认 3）')
      ..addFlag('retry-failed', negatable: false, help: '仅重试该版本上次失败的渠道')
      ..addFlag('dry-run', negatable: false, help: '仅执行前置校验，不打包不上传')
      ..addFlag('json', negatable: false, help: '以 NDJSON 格式输出事件流');
  }

  @override
  String get name => 'publish';

  @override
  String get description => '执行完整发布流水线（对齐/签名/打渠道包/并发上传提审）';

  @override
  Future<int> run() => _runPipelineCommand(
        argResults: argResults!,
        mode: argResults?['retry-failed'] == true
            ? PublishMode.retryFailed
            : PublishMode.publish,
      );
}

Future<int> _runPipelineCommand({
  required dynamic argResults,
  required PublishMode mode,
}) async {
  final repo = _repo();
  final settings = repo.loadSettings();
  final project = repo.findProject(argResults['project'].toString());
  if (project == null) {
    stderr.writeln('未找到项目: ${argResults['project']}');
    return 2;
  }
  if (!isValidAndroidPackageName(project.packageName)) {
    stderr.writeln('项目包名未配置或格式非法: "${project.packageName}"');
    return 2;
  }

  final apkPath = p.normalize(p.absolute(argResults['apk'].toString()));
  final toolchain = ApkToolchain(ToolLocator(settings: settings));
  final tempIconPath = p.join(
    Directory.systemTemp.path,
    'storeship_icon_${DateTime.now().millisecondsSinceEpoch}.png',
  );
  final apkMeta = await toolchain.inspectApk(
    apkPath,
    iconOutputPath: tempIconPath,
  );
  if (apkMeta.packageName != project.packageName) {
    if (apkMeta.iconFile.isNotEmpty && await File(apkMeta.iconFile).exists()) {
      await File(apkMeta.iconFile).delete();
    }
    stderr.writeln(
      'APK 包名不匹配：项目配置为 ${project.packageName}，实际为 ${apkMeta.packageName}',
    );
    return 2;
  }

  // Move extracted icon into the release directory.
  var relIcon = '';
  if (apkMeta.iconFile.isNotEmpty && await File(apkMeta.iconFile).exists()) {
    final dstIcon = p.join(
      repo.paths.releaseDir(project.id, apkMeta.versionCode),
      'icon.png',
    );
    await File(dstIcon).parent.create(recursive: true);
    await File(apkMeta.iconFile).copy(dstIcon);
    await File(apkMeta.iconFile).delete();
    relIcon = 'icon.png';
  }

  final existing = repo.getRelease(project.id, apkMeta.versionCode);
  final previousReleases = repo
      .listReleases(project.id)
      .where((r) => r.versionCode < apkMeta.versionCode)
      .toList();
  final prevIconMd5 =
      previousReleases.isNotEmpty ? previousReleases.first.apk.iconMd5 : '';
  final iconChanged = apkMeta.iconMd5.isNotEmpty &&
      (prevIconMd5.isEmpty || prevIconMd5 != apkMeta.iconMd5);

  var updateDesc = existing?.notes.updateDesc ?? '';
  if (mode != PublishMode.packageOnly) {
    final notesInline = argResults['notes']?.toString() ?? '';
    final notesFile = argResults['notes-file']?.toString() ?? '';
    if (notesInline.isNotEmpty) {
      updateDesc = notesInline;
    } else if (notesFile.isNotEmpty && await File(notesFile).exists()) {
      updateDesc = await File(notesFile).readAsString();
    }
  }

  var screenshots = existing?.notes.screenshots ?? const <String>[];
  if (mode != PublishMode.packageOnly) {
    final rawShots = argResults['screenshots']?.toString() ?? '';
    if (rawShots.trim().isNotEmpty) {
      final shotPaths = rawShots
          .split(',')
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
      screenshots = await repo.importScreenshots(
        project.id,
        apkMeta.versionCode,
        shotPaths,
      );
    }
  }

  final now = DateTime.now().toUtc();
  final release = (existing ??
          ReleaseRecord(
            versionCode: apkMeta.versionCode,
            versionName: apkMeta.versionName,
            createdAt: now,
            updatedAt: now,
          ))
      .copyWith(
    versionName: apkMeta.versionName,
    updatedAt: now,
    apk: apkMeta.copyWith(iconFile: relIcon),
    notes: (existing?.notes ?? const ReleaseNotes()).copyWith(
      updateDesc: updateDesc,
      screenshots: screenshots,
      iconChanged: iconChanged,
    ),
  );
  await repo.saveRelease(project.id, release);

  final rawChannels = argResults['channels']?.toString() ?? '';
  List<String> targetChannels;
  if (rawChannels.trim().isNotEmpty) {
    targetChannels = rawChannels
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
  } else if (mode == PublishMode.retryFailed) {
    targetChannels = release.failedChannelIds;
  } else {
    targetChannels = project.enabledChannelIds;
  }

  final outDir = (argResults['out']?.toString() ?? '').trim().isNotEmpty
      ? argResults['out'].toString().trim()
      : project.defaultOutputDir;
  final concurrency = int.tryParse(
        (mode != PublishMode.packageOnly
                ? argResults['concurrency']?.toString()
                : null) ??
            '',
      ) ??
      settings.defaultConcurrency;
  final dryRun =
      mode != PublishMode.packageOnly && argResults['dry-run'] == true;
  final asJson = argResults['json'] == true;

  final ctx = PublishContext(
    project: project,
    projectDir: repo.paths.projectDir(project.id),
    release: release,
    releaseDir: repo.paths.releaseDir(project.id, release.versionCode),
    mode: mode,
    targetChannels: targetChannels,
    concurrency: concurrency,
    outputDir: outDir,
    outputNamingTemplate: settings.outputNamingTemplate,
    dryRun: dryRun,
  );

  final pipeline = PublishPipeline(
    repository: repo,
    registry: ChannelRegistry(),
    toolchain: toolchain,
  );
  final cachedStatuses = repo.loadRuntimeCache(project.id).onlineStatuses;

  PipelineFinishedEvent? finished;
  await for (final event in pipeline.run(ctx, onlineStatuses: cachedStatuses)) {
    if (asJson) {
      stdout.writeln(jsonEncode(event.toJson()));
    } else {
      switch (event) {
        case StageChangedEvent(:final stage, :final message):
          stdout.writeln('==> [${stage.name}] $message');
        case ChannelProgressEvent(:final channelId, :final phase, :final message):
          stdout.writeln('  [$channelId] (${phase.name}) $message');
        case PipelineLogEvent(:final level, :final channelId, :final message):
          final prefix = channelId != null ? '[$channelId] ' : '';
          stdout.writeln('  ${level.name.toUpperCase()}: $prefix$message');
        case PipelineFinishedEvent():
          stdout.writeln(
            '\n完成: 成功 ${event.succeededChannels.length} / 失败 ${event.failedChannels.length} / 跳过 ${event.skippedChannels.length}',
          );
      }
    }
    if (event is PipelineFinishedEvent) {
      finished = event;
    }
  }

  return (finished != null && finished.isAllSuccess) ? 0 : 1;
}

class _ExportCommand extends Command<int> {
  _ExportCommand() {
    argParser
      ..addOption('out', abbr: 'o', mandatory: true, help: '导出 .zip 文件路径')
      ..addOption('projects', abbr: 'p', help: '导出指定项目 ID（逗号分隔），默认全部')
      ..addFlag('secrets', defaultsTo: true, help: '是否包含签名文件与渠道凭据')
      ..addFlag('releases', defaultsTo: false, help: '是否包含发布历史文案与截图');
  }

  @override
  String get name => 'export';

  @override
  String get description => '导出自描述项目配置归档 (.zip)';

  @override
  Future<int> run() async {
    final service = BackupArchiveService(_repo());
    final rawProjects = argResults?['projects']?.toString() ?? '';
    final ids = rawProjects.trim().isEmpty
        ? const <String>[]
        : rawProjects.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    final manifest = await service.exportArchive(
      argResults!['out'].toString(),
      options: ExportOptions(
        projectIds: ids,
        includeSecrets: argResults?['secrets'] == true,
        includeReleases: argResults?['releases'] == true,
      ),
    );
    stdout.writeln(
      '导出成功: ${manifest.projects.length} 个项目 -> ${argResults!['out']}',
    );
    return 0;
  }
}

class _ImportCommand extends Command<int> {
  _ImportCommand() {
    argParser
      ..addOption(
        'on-conflict',
        allowed: const <String>['skip', 'overwrite', 'copy'],
        defaultsTo: 'skip',
        help: '冲突处理策略: skip / overwrite / copy',
      )
      ..addFlag('preview', negatable: false, help: '仅预览归档内容与冲突，不写入本地');
  }

  @override
  String get name => 'import';

  @override
  String get description => '从 .zip 归档导入项目配置';

  @override
  Future<int> run() async {
    final rest = argResults?.rest ?? const <String>[];
    if (rest.isEmpty) {
      throw UsageException('请提供待导入的 .zip 路径', usage);
    }
    final zipPath = rest.first;
    final service = BackupArchiveService(_repo());
    final preview = await service.previewImport(zipPath);

    stdout.writeln(
      '归档包含 ${preview.manifest.projects.length} 个项目（含凭据: ${preview.manifest.includesSecrets}，含历史: ${preview.manifest.includesReleases}）',
    );
    for (final proj in preview.manifest.projects) {
      stdout.writeln('  - ${proj.name} (${proj.packageName}) [${proj.id}]');
    }
    if (preview.hasConflicts) {
      stdout.writeln('检测到 ${preview.conflicts.length} 个冲突:');
      for (final c in preview.conflicts) {
        stdout.writeln(
          '  ! ${c.incoming.name} 与本地 ${c.existing.name} 冲突 (id=${c.matchedById}, pkg=${c.matchedByPackage})',
        );
      }
    }
    if (argResults?['preview'] == true) {
      return 0;
    }

    final strategy = ConflictResolution.values.byName(
      argResults!['on-conflict'].toString(),
    );
    final res = await service.importArchive(zipPath, onConflict: strategy);
    stdout.writeln(
      '导入完成: 新增 ${res.importedIds.length}, 覆盖 ${res.overwrittenIds.length}, 副本 ${res.copiedIds.length}, 跳过 ${res.skippedIds.length}',
    );
    return 0;
  }
}
