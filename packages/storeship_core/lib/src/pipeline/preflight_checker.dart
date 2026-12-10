import 'dart:io';

import '../channels/channel_registry.dart';
import '../domain/online_status.dart';
import '../domain/pipeline_event.dart';
import '../domain/project_config.dart';
import '../storage/storeship_paths.dart';

enum CheckSeverity {
  ok,
  warning,
  error,
}

class PreflightIssue {
  const PreflightIssue({
    required this.severity,
    required this.scope,
    required this.message,
  });

  final CheckSeverity severity;

  /// E.g. `project`, `signing`, `apk`, `notes`, or a `channelId`.
  final String scope;
  final String message;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'severity': severity.name,
        'scope': scope,
        'message': message,
      };
}

class PreflightReport {
  const PreflightReport(this.issues);

  final List<PreflightIssue> issues;

  bool get hasErrors => issues.any((i) => i.severity == CheckSeverity.error);
  bool get hasWarnings =>
      issues.any((i) => i.severity == CheckSeverity.warning);

  List<PreflightIssue> get errors =>
      issues.where((i) => i.severity == CheckSeverity.error).toList();
  List<PreflightIssue> get warnings =>
      issues.where((i) => i.severity == CheckSeverity.warning).toList();
}

/// Validates project health and release readiness before starting a pipeline.
class PreflightChecker {
  PreflightChecker({
    required this.paths,
    required this.registry,
  });

  final StoreShipPaths paths;
  final ChannelRegistry registry;

  /// Checks static project configuration completeness (used on Project/Config UI).
  PreflightReport checkProjectConfig(ProjectConfig project) {
    final issues = <PreflightIssue>[];
    if (project.name.trim().isEmpty) {
      issues.add(
        const PreflightIssue(
          severity: CheckSeverity.error,
          scope: 'project',
          message: '请填写项目名称',
        ),
      );
    }
    if (project.packageName.trim().isEmpty) {
      issues.add(
        const PreflightIssue(
          severity: CheckSeverity.error,
          scope: 'project',
          message: '请填写 Android 包名 (applicationId)',
        ),
      );
    }

    if (!project.signing.isComplete) {
      issues.add(
        const PreflightIssue(
          severity: CheckSeverity.warning,
          scope: 'signing',
          message: '签名配置未完善（若基础 APK 未签名则无法自动签名）',
        ),
      );
    } else {
      final ksPath =
          paths.resolveProjectPath(project.id, project.signing.keystoreFile);
      if (!File(ksPath).existsSync()) {
        issues.add(
          PreflightIssue(
            severity: CheckSeverity.error,
            scope: 'signing',
            message: '签名文件不存在: ${project.signing.keystoreFile}',
          ),
        );
      }
    }

    final enabled = project.enabledChannelIds;
    if (enabled.isEmpty) {
      issues.add(
        const PreflightIssue(
          severity: CheckSeverity.warning,
          scope: 'channels',
          message: '尚未启用任何发布渠道',
        ),
      );
    } else {
      final projectDir = paths.projectDir(project.id);
      for (final chId in enabled) {
        final plugin = registry.byId(chId);
        if (plugin == null) continue;
        final errors =
            plugin.validateCredentials(project.channelFor(chId), projectDir);
        for (final err in errors) {
          issues.add(
            PreflightIssue(
              severity: CheckSeverity.error,
              scope: chId,
              message: '${plugin.displayName}: $err',
            ),
          );
        }
      }
    }
    return PreflightReport(issues);
  }

  /// Checks readiness for an actual publish or package-only run.
  PreflightReport checkRun({
    required PublishContext context,
    Map<String, OnlineStatusSnapshot> onlineStatuses =
        const <String, OnlineStatusSnapshot>{},
  }) {
    final issues = <PreflightIssue>[];
    final project = context.project;
    final release = context.release;

    if (project.packageName.trim().isEmpty) {
      issues.add(
        const PreflightIssue(
          severity: CheckSeverity.error,
          scope: 'project',
          message: '项目包名未配置',
        ),
      );
    }

    if (context.targetChannels.isEmpty) {
      issues.add(
        const PreflightIssue(
          severity: CheckSeverity.error,
          scope: 'channels',
          message: '没有选中的目标渠道',
        ),
      );
    }

    final apkPath = release.apk.sourcePath;
    final workCopyAbs = release.apk.workCopyFile.isNotEmpty
        ? paths.resolveReleasePath(
            project.id,
            release.versionCode,
            release.apk.workCopyFile,
          )
        : '';
    final hasSourceApk = apkPath.isNotEmpty && File(apkPath).existsSync();
    final hasReusableWorkCopy = context.mode == PublishMode.retryFailed &&
        workCopyAbs.isNotEmpty &&
        File(workCopyAbs).existsSync();

    if (!hasSourceApk && !hasReusableWorkCopy) {
      issues.add(
        PreflightIssue(
          severity: CheckSeverity.error,
          scope: 'apk',
          message: '基础 APK 不存在: $apkPath',
        ),
      );
    } else if (release.apk.packageName.isNotEmpty &&
        project.packageName.isNotEmpty &&
        release.apk.packageName != project.packageName) {
      issues.add(
        PreflightIssue(
          severity: CheckSeverity.error,
          scope: 'apk',
          message:
              'APK 包名 (${release.apk.packageName}) 与项目配置 (${project.packageName}) 不一致',
        ),
      );
    }

    final needsMarketUpload = context.mode != PublishMode.packageOnly &&
        context.targetChannels.any((id) =>
            registry.byId(id)?.requiresMarketUpload == true);

    if (needsMarketUpload) {
      if (release.notes.updateDesc.trim().isEmpty) {
        issues.add(
          const PreflightIssue(
            severity: CheckSeverity.error,
            scope: 'notes',
            message: '请填写版本更新说明',
          ),
        );
      }
      final shotCount = release.notes.screenshots.length;
      if (shotCount > 0 && (shotCount < 3 || shotCount > 5)) {
        issues.add(
          PreflightIssue(
            severity: CheckSeverity.error,
            scope: 'notes',
            message: '应用截图数量需为 3~5 张（当前 $shotCount 张），或留空沿用线上截图',
          ),
        );
      }

      final projectDir = paths.projectDir(project.id);
      var marketChannelCount = 0;
      final auditingNames = <String>[];
      for (final chId in context.targetChannels) {
        final plugin = registry.byId(chId);
        if (plugin == null) {
          issues.add(
            PreflightIssue(
              severity: CheckSeverity.error,
              scope: chId,
              message: '未知渠道: $chId',
            ),
          );
          continue;
        }
        final credErrors =
            plugin.validateCredentials(project.channelFor(chId), projectDir);
        for (final err in credErrors) {
          issues.add(
            PreflightIssue(
              severity: CheckSeverity.error,
              scope: chId,
              message: '${plugin.displayName}: $err',
            ),
          );
        }

        if (plugin.requiresMarketUpload) {
          marketChannelCount++;
          final status = onlineStatuses[chId];
          if (status != null && status.queryState == QueryState.success) {
            if (status.onShelfVersionCode > release.versionCode &&
                !context.forceOlderVersion) {
              issues.add(
                PreflightIssue(
                  severity: CheckSeverity.error,
                  scope: chId,
                  message:
                      '${plugin.displayName} 线上版本 (${status.onShelfVersionCode}) 高于当前 APK (${release.versionCode})',
                ),
              );
            } else if (status.auditStatus == AuditStatus.auditing) {
              auditingNames.add(plugin.displayName);
            }
          }
        }
      }

      if (auditingNames.isNotEmpty) {
        if (marketChannelCount > 0 &&
            auditingNames.length == marketChannelCount) {
          issues.add(
            const PreflightIssue(
              severity: CheckSeverity.error,
              scope: 'channels',
              message: '所选渠道均在审核中，暂无可发布渠道',
            ),
          );
        } else {
          final summary = auditingNames.length <= 3
              ? '${auditingNames.join("、")} 正在审核中，发布时将自动跳过'
              : '${auditingNames.take(3).join("、")} 等 ${auditingNames.length} 个渠道审核中，发布时将自动跳过';
          issues.add(
            PreflightIssue(
              severity: CheckSeverity.warning,
              scope: 'channels',
              message: summary,
            ),
          );
        }
      }
    }

    return PreflightReport(issues);
  }
}
