import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:nx_base/nx_base.dart';
import 'package:path/path.dart' as p;
import 'package:storeship_core/storeship_core.dart';

import '../state/storeship_providers.dart';
import '../theme/storeship_theme.dart';
import '../widgets/storeship_ui.dart';

class SystemSettingsPage extends ConsumerWidget {
  const SystemSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.ssColors;

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(28, 22, 28, 32),
        child: Align(
          alignment: Alignment.topLeft,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 840),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Text(
                  '系统设置',
                  style: StoreShipTokens.pageTitle(c.foreground),
                ),
                const SizedBox(height: 4),
                Text(
                  '外观主题、状态巡检、内置工具链与数据备份',
                  style: StoreShipTokens.meta(c.mutedForeground),
                ),
                const SizedBox(height: 24),
                const _GeneralSettingsSection(),
                const SizedBox(height: 22),
                const _MonitorAndNotifySection(),
                const SizedBox(height: 22),
                const _ToolchainSection(),
                const SizedBox(height: 22),
                const _DataAndBackupSection(),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// 1. General Settings (Appearance)
// -----------------------------------------------------------------------------

class _GeneralSettingsSection extends ConsumerWidget {
  const _GeneralSettingsSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.ssColors;
    final themeMode = ref.watch(nxThemeModeProvider);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const StoreShipSectionHeader(title: '常规'),
        StoreShipSurface(
          padding: const EdgeInsets.all(20),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '外观主题',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: c.foreground,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '切换浅色、深色或跟随系统外观',
                      style: StoreShipTokens.meta(c.mutedForeground),
                    ),
                  ],
                ),
              ),
              SegmentedTabBar<ThemeMode>(
                value: themeMode,
                items: const <SegmentedTabItem<ThemeMode>>[
                  SegmentedTabItem<ThemeMode>(
                    value: ThemeMode.system,
                    label: '跟随系统',
                    icon: LucideIcons.monitor,
                  ),
                  SegmentedTabItem<ThemeMode>(
                    value: ThemeMode.light,
                    label: '浅色',
                    icon: LucideIcons.sun,
                  ),
                  SegmentedTabItem<ThemeMode>(
                    value: ThemeMode.dark,
                    label: '深色',
                    icon: LucideIcons.moon,
                  ),
                ],
                onChanged: (ThemeMode next) => ref
                    .read(nxThemeModeProvider.notifier)
                    .setThemeMode(next),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// 2. Background Status Monitoring & Notifications
// -----------------------------------------------------------------------------

class _MonitorAndNotifySection extends ConsumerStatefulWidget {
  const _MonitorAndNotifySection();

  @override
  ConsumerState<_MonitorAndNotifySection> createState() =>
      _MonitorAndNotifySectionState();
}

class _MonitorAndNotifySectionState
    extends ConsumerState<_MonitorAndNotifySection> {
  final TextEditingController _webhookCtrl = TextEditingController();
  final TextEditingController _secretCtrl = TextEditingController();
  final TextEditingController _appKeyCtrl = TextEditingController();
  final TextEditingController _appSecretCtrl = TextEditingController();
  final TextEditingController _robotCodeCtrl = TextEditingController();
  final TextEditingController _templateIdCtrl = TextEditingController();
  final TextEditingController _conversationIdCtrl = TextEditingController();
  bool _synced = false;
  bool _testing = false;
  String? _testError;
  String? _lastTestCardTrackId;
  Timer? _saveDebounce;

  @override
  void dispose() {
    _saveDebounce?.cancel();
    _webhookCtrl.dispose();
    _secretCtrl.dispose();
    _appKeyCtrl.dispose();
    _appSecretCtrl.dispose();
    _robotCodeCtrl.dispose();
    _templateIdCtrl.dispose();
    _conversationIdCtrl.dispose();
    super.dispose();
  }

  void _syncFromSettings(AppSettings settings) {
    if (_synced) return;
    _synced = true;
    _webhookCtrl.text = settings.dingTalkWebhookUrl;
    _secretCtrl.text = settings.dingTalkSecret;
    _appKeyCtrl.text = settings.dingTalkAppKey;
    _appSecretCtrl.text = settings.dingTalkAppSecret;
    _robotCodeCtrl.text = settings.dingTalkRobotCode;
    _templateIdCtrl.text = settings.dingTalkTemplateId;
    _conversationIdCtrl.text = settings.dingTalkOpenConversationId;
  }

  void _scheduleAutoSave() {
    _saveDebounce?.cancel();
    _saveDebounce = Timer(const Duration(milliseconds: 500), () {
      if (!mounted) return;
      _persistDingTalk(ref.read(settingsProvider), showToast: false);
    });
  }

  Future<void> _persistDingTalk(
    AppSettings settings, {
    bool showToast = true,
  }) async {
    _saveDebounce?.cancel();
    await ref.read(settingsProvider.notifier).update(
          settings.copyWith(
            dingTalkWebhookUrl: _webhookCtrl.text.trim(),
            dingTalkSecret: _secretCtrl.text.trim(),
            dingTalkAppKey: _appKeyCtrl.text.trim(),
            dingTalkAppSecret: _appSecretCtrl.text.trim(),
            dingTalkRobotCode: _robotCodeCtrl.text.trim(),
            dingTalkTemplateId: _templateIdCtrl.text.trim(),
            dingTalkOpenConversationId: _conversationIdCtrl.text.trim(),
          ),
        );
    if (showToast) {
      NxToast.success('钉钉通知配置已保存');
    }
  }

  Future<void> _sendTest(
    String mode, {
    String scenario = 'auditing',
    bool reuseCard = false,
  }) async {
    if (_testing) return;
    await _persistDingTalk(ref.read(settingsProvider), showToast: false);
    setState(() {
      _testing = true;
      _testError = null;
    });
    try {
      if (mode == 'card') {
        final trackId = await DingTalkCardNotifier.sendTest(
          appKey: _appKeyCtrl.text.trim(),
          appSecret: _appSecretCtrl.text.trim(),
          robotCode: _robotCodeCtrl.text.trim(),
          templateId: _templateIdCtrl.text.trim(),
          openConversationId: _conversationIdCtrl.text.trim(),
          scenario: scenario,
          existingOutTrackId: reuseCard ? _lastTestCardTrackId : null,
        );
        final wasUpdate = reuseCard && _lastTestCardTrackId != null;
        _lastTestCardTrackId = trackId;
        NxToast.success(wasUpdate ? '已原地更新测试卡片，请在钉钉群查看' : '测试互动卡片已发送，请在钉钉群查看');
      } else {
        final url = _webhookCtrl.text.trim();
        if (url.isEmpty) {
          NxToast.warning('请先填写钉钉机器人 Webhook URL');
          return;
        }
        await DingTalkWebhookNotifier.sendTest(
          webhookUrl: url,
          secret: _secretCtrl.text.trim(),
        );
        NxToast.success('测试消息已发送，请在钉钉群查看');
      }
    } catch (e) {
      final msg = e
          .toString()
          .replaceFirst('Bad state: ', '')
          .replaceFirst('Invalid argument(s): ', '');
      if (mounted) {
        setState(() => _testError = msg);
      }
      NxToast.error(msg);
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  void _showTemplateVariablesDialog(BuildContext context) {
    showNxDialog<void>(
      context: context,
      builder: (BuildContext dialogCtx) {
        final c = dialogCtx.ssColors;
        return NxDialog(
          maxWidth: 460,
          title: const Text('互动卡片模板变量'),
          actions: <Widget>[
            OutlineButton(
              size: ButtonSize.small,
              onPressed: () => Navigator.of(dialogCtx).pop(),
              child: const Text('关闭'),
            ),
          ],
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                '在钉钉卡片平台（card.dingtalk.com）新建模板，只需放置 1 个 Markdown 组件并绑定下方变量即可：',
                style: StoreShipTokens.meta(c.mutedForeground),
              ),
              const SizedBox(height: 12),
              for (final spec in DingTalkCardNotifier.templateVariables)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color: c.muted.withValues(alpha: 0.55),
                      borderRadius: BorderRadius.circular(9),
                      border: Border.all(color: c.border, width: 0.75),
                    ),
                    child: Row(
                      children: <Widget>[
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Row(
                                children: <Widget>[
                                  Text(
                                    spec.placeholder,
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600,
                                      color: c.primary,
                                      fontFamily: 'monospace',
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Flexible(
                                    child: Text(
                                      spec.label,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w500,
                                        color: c.foreground,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 3),
                              Text(
                                '示例：${spec.example.replaceAll("\n", "  ")}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11,
                                  color: c.mutedForeground,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        OutlineButton(
                          size: ButtonSize.small,
                          density: ButtonDensity.compact,
                          onPressed: () {
                            Clipboard.setData(
                              ClipboardData(text: spec.placeholder),
                            );
                            NxToast.info('已复制 ${spec.placeholder}');
                          },
                          child: const Text('复制', style: TextStyle(fontSize: 11.5)),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.ssColors;
    final settings = ref.watch(settingsProvider);
    _syncFromSettings(settings);

    final pollMinutes = settings.statusPollMinutes <= 0 ? 0 : 60;
    final pollEnabled = pollMinutes > 0;
    final isCardMode = settings.dingTalkMode == 'card';
    final dingTalkDirty = isCardMode
        ? (_appKeyCtrl.text.trim() != settings.dingTalkAppKey ||
            _appSecretCtrl.text.trim() != settings.dingTalkAppSecret ||
            _robotCodeCtrl.text.trim() != settings.dingTalkRobotCode ||
            _templateIdCtrl.text.trim() != settings.dingTalkTemplateId ||
            _conversationIdCtrl.text.trim() !=
                settings.dingTalkOpenConversationId)
        : (_webhookCtrl.text.trim() != settings.dingTalkWebhookUrl ||
            _secretCtrl.text.trim() != settings.dingTalkSecret);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const StoreShipSectionHeader(title: '巡检与通知'),
        StoreShipSurface(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          '后台状态巡检',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: c.foreground,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '审核中渠道每 1 小时单查，其余渠道每日自动巡检一次',
                          style: StoreShipTokens.meta(c.mutedForeground),
                        ),
                      ],
                    ),
                  ),
                  Switch(
                    value: pollEnabled,
                    onChanged: (bool next) => ref
                        .read(settingsProvider.notifier)
                        .update(
                          settings.copyWith(statusPollMinutes: next ? 60 : 0),
                        ),
                  ),
                ],
              ),
              SmoothCollapsible(
                expanded: pollEnabled,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    const SizedBox(height: 16),
                    Divider(
                      height: 1,
                      thickness: 0.75,
                      color: context.ssDivider,
                    ),
                    const SizedBox(height: 16),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            '通知策略',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                              color: c.foreground,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            settings.notifyOnAllChanges
                                ? '单个渠道通过、全部通过及驳回/下架均会通知'
                                : '仅在全部渠道审核通过或出现驳回/下架时通知',
                            style: StoreShipTokens.meta(c.mutedForeground),
                          ),
                        ],
                      ),
                    ),
                    SegmentedTabBar<bool>(
                      value: settings.notifyOnAllChanges,
                      items: const <SegmentedTabItem<bool>>[
                        SegmentedTabItem<bool>(value: false, label: '仅重要节点'),
                        SegmentedTabItem<bool>(value: true, label: '每次变更'),
                      ],
                      onChanged: (bool next) => ref
                          .read(settingsProvider.notifier)
                          .update(settings.copyWith(notifyOnAllChanges: next)),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Divider(height: 1, thickness: 0.75, color: context.ssDivider),
                const SizedBox(height: 16),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            '钉钉通知',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                              color: c.foreground,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            isCardMode
                                ? '同版本自动原地更新同一张卡片，群内零刷屏'
                                : '留空则不推送；如开启关键词校验，请在钉钉机器人中添加 StoreShip',
                            style: StoreShipTokens.meta(c.mutedForeground),
                          ),
                        ],
                      ),
                    ),
                    SegmentedTabBar<String>(
                      value: settings.dingTalkMode,
                      items: const <SegmentedTabItem<String>>[
                        SegmentedTabItem<String>(
                          value: 'webhook',
                          label: '群机器人',
                        ),
                        SegmentedTabItem<String>(
                          value: 'card',
                          label: '互动卡片',
                        ),
                      ],
                      onChanged: (String next) async {
                        await _persistDingTalk(
                          settings.copyWith(dingTalkMode: next),
                          showToast: false,
                        );
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                AnimatedSize(
                  duration: const Duration(milliseconds: 200),
                  curve: StoreShipTokens.easeOut,
                  alignment: Alignment.topCenter,
                  child: !isCardMode
                      ? Row(
                          key: const ValueKey<String>('dingtalk_webhook_fields'),
                          children: <Widget>[
                            Expanded(
                              flex: 3,
                              child: TextField(
                                key: const ValueKey<String>('dt_webhook_url'),
                                controller: _webhookCtrl,
                                placeholder: const Text(
                                  'Webhook URL（https://oapi.dingtalk.com/robot/send?access_token=...）',
                                ),
                                onChanged: (_) {
                                  setState(() {});
                                  _scheduleAutoSave();
                                },
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              flex: 2,
                              child: TextField(
                                key: const ValueKey<String>(
                                  'dt_webhook_secret',
                                ),
                                controller: _secretCtrl,
                                obscureText: true,
                                placeholder: const Text('加签 Secret（选填）'),
                                onChanged: (_) {
                                  setState(() {});
                                  _scheduleAutoSave();
                                },
                              ),
                            ),
                          ],
                        )
                      : Column(
                          key: const ValueKey<String>('dingtalk_card_fields'),
                          children: <Widget>[
                            Row(
                              children: <Widget>[
                                Expanded(
                                  child: TextField(
                                    key: const ValueKey<String>(
                                      'dt_card_app_key',
                                    ),
                                    controller: _appKeyCtrl,
                                    placeholder:
                                        const Text('AppKey (ClientId)'),
                                    onChanged: (_) {
                                      setState(() {});
                                      _scheduleAutoSave();
                                    },
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: TextField(
                                    key: const ValueKey<String>(
                                      'dt_card_app_secret',
                                    ),
                                    controller: _appSecretCtrl,
                                    obscureText: true,
                                    placeholder:
                                        const Text('AppSecret (ClientSecret)'),
                                    onChanged: (_) {
                                      setState(() {});
                                      _scheduleAutoSave();
                                    },
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: TextField(
                                    key: const ValueKey<String>(
                                      'dt_card_robot_code',
                                    ),
                                    controller: _robotCodeCtrl,
                                    placeholder: const Text('Robot Code'),
                                    onChanged: (_) {
                                      setState(() {});
                                      _scheduleAutoSave();
                                    },
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 10),
                            Row(
                              children: <Widget>[
                                Expanded(
                                  child: TextField(
                                    key: const ValueKey<String>(
                                      'dt_card_template',
                                    ),
                                    controller: _templateIdCtrl,
                                    placeholder: const Text(
                                      '卡片模板 ID (cardTemplateId)',
                                    ),
                                    onChanged: (_) {
                                      setState(() {});
                                      _scheduleAutoSave();
                                    },
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: TextField(
                                    key: const ValueKey<String>('dt_card_conv'),
                                    controller: _conversationIdCtrl,
                                    placeholder: const Text(
                                      '群会话 ID (openConversationId)',
                                    ),
                                    onChanged: (_) {
                                      setState(() {});
                                      _scheduleAutoSave();
                                    },
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  alignment: WrapAlignment.end,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    if (isCardMode) ...<Widget>[
                      GhostButton(
                        size: ButtonSize.small,
                        onPressed: () => _showTemplateVariablesDialog(context),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Icon(LucideIcons.code, size: 13),
                            SizedBox(width: 5),
                            Text('模板变量'),
                          ],
                        ),
                      ),
                      OutlineButton(
                        size: ButtonSize.small,
                        onPressed: _testing
                            ? null
                            : () => _sendTest(
                                  'card',
                                  scenario: 'auditing',
                                  reuseCard: false,
                                ),
                        child: Text(
                          _testing
                              ? '发送中...'
                              : (kDebugMode ? '测试·审核中' : '发送测试'),
                        ),
                      ),
                      if (kDebugMode) ...<Widget>[
                        OutlineButton(
                          size: ButtonSize.small,
                          onPressed: _testing
                              ? null
                              : () => _sendTest(
                                    'card',
                                    scenario: 'alert',
                                    reuseCard: true,
                                  ),
                          child: const Text('更新·异常'),
                        ),
                        OutlineButton(
                          size: ButtonSize.small,
                          onPressed: _testing
                              ? null
                              : () => _sendTest(
                                    'card',
                                    scenario: 'allApproved',
                                    reuseCard: true,
                                  ),
                          child: const Text('更新·全部通过'),
                        ),
                      ],
                    ] else
                      OutlineButton(
                        size: ButtonSize.small,
                        onPressed: _testing
                            ? null
                            : () => _sendTest(settings.dingTalkMode),
                        child: Text(_testing ? '发送中...' : '发送测试'),
                      ),
                    if (dingTalkDirty)
                      PrimaryButton(
                        size: ButtonSize.small,
                        onPressed: () => _persistDingTalk(settings),
                        child: const Text('保存'),
                      ),
                  ],
                ),
                if (_testError != null) ...<Widget>[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color: c.destructive.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(9),
                      border: Border.all(
                        color: c.destructive.withValues(alpha: 0.35),
                        width: 0.75,
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Expanded(
                          child: SelectableText(
                            _testError!,
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.4,
                              color: c.destructive,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        GhostButton(
                          size: ButtonSize.small,
                          density: ButtonDensity.compact,
                          onPressed: () {
                            Clipboard.setData(
                              ClipboardData(text: _testError!),
                            );
                            NxToast.info('已复制错误信息');
                          },
                          child: const Text('复制', style: TextStyle(fontSize: 11.5)),
                        ),
                        GhostButton(
                          size: ButtonSize.small,
                          density: ButtonDensity.icon,
                          onPressed: () => setState(() => _testError = null),
                          child: Icon(
                            LucideIcons.x,
                            size: 13,
                            color: c.mutedForeground,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// 2. Bundled Toolchain Versions (hover for full path; debug-only live updater)
// -----------------------------------------------------------------------------

class _ToolUpdateState {
  const _ToolUpdateState({
    required this.status,
    this.version = '',
    this.percent,
    this.detail = '',
  });

  /// `checking` | `upToDate` | `downloading` | `extracting` | `updated`
  final String status;
  final String version;
  final double? percent;
  final String detail;
}

class _ToolchainSection extends ConsumerStatefulWidget {
  const _ToolchainSection();

  @override
  ConsumerState<_ToolchainSection> createState() => _ToolchainSectionState();
}

class _ToolchainSectionState extends ConsumerState<_ToolchainSection> {
  Process? _updateProc;
  bool _updating = false;
  final Map<String, _ToolUpdateState> _stepStates =
      <String, _ToolUpdateState>{};

  @override
  void dispose() {
    _updateProc?.kill();
    super.dispose();
  }

  String _stepForTool(String toolName) => switch (toolName) {
        'Java' => 'java',
        'VasDolly' => 'vasDolly',
        _ => 'buildTools',
      };

  String? _findWorkspaceRoot() {
    final starts = <String>[
      Directory.current.path,
      p.dirname(Platform.resolvedExecutable),
    ];
    for (final start in starts) {
      var dir = Directory(start);
      for (var depth = 0; depth < 8; depth++) {
        if (File(p.join(dir.path, 'tool', 'update_tools.dart')).existsSync()) {
          return dir.path;
        }
        final parent = dir.parent;
        if (parent.path == dir.path) break;
        dir = parent;
      }
    }
    return null;
  }

  Future<void> _startUpdate() async {
    if (_updating) return;
    final workspaceRoot = _findWorkspaceRoot();
    if (workspaceRoot == null) {
      NxToast.error('未找到项目根目录下的 tool/update_tools.dart');
      return;
    }

    setState(() {
      _updating = true;
      _stepStates
        ..clear()
        ..['buildTools'] = const _ToolUpdateState(status: 'checking')
        ..['vasDolly'] = const _ToolUpdateState(status: 'checking')
        ..['java'] = const _ToolUpdateState(status: 'checking');
    });

    try {
      final proc = await Process.start(
        'dart',
        <String>['run', 'tool/update_tools.dart'],
        workingDirectory: workspaceRoot,
      );
      _updateProc = proc;

      final stderrBuf = StringBuffer();
      proc.stderr.transform(utf8.decoder).listen(stderrBuf.write);

      proc.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((String line) {
        if (!mounted || !line.startsWith('@@EVENT ')) return;
        try {
          final ev = jsonDecode(line.substring(8)) as Map<String, dynamic>;
          if (ev['type']?.toString() != 'tool') return;
          final step = ev['step']?.toString() ?? '';
          final status = ev['status']?.toString() ?? '';
          if (step.isEmpty || status.isEmpty) return;
          setState(() {
            _stepStates[step] = _ToolUpdateState(
              status: status,
              version: ev['version']?.toString() ?? '',
              percent: (ev['percent'] as num?)?.toDouble(),
              detail: ev['detail']?.toString() ?? '',
            );
          });
        } catch (_) {
          // ignore malformed event line
        }
      });

      final exitCode = await proc.exitCode;
      if (!mounted) return;
      final wasCancelled = _updateProc == null;
      _updateProc = null;
      setState(() => _updating = false);

      if (wasCancelled) {
        NxToast.warning('已取消工具链更新');
      } else if (exitCode == 0) {
        ref.invalidate(doctorReportProvider);
        final allUpToDate = _stepStates.values.isNotEmpty &&
            _stepStates.values.every((s) => s.status == 'upToDate');
        NxToast.success(allUpToDate ? '全部工具链均已是最新版本' : '内置工具链已更新完成');
      } else {
        final errText = stderrBuf.toString().trim();
        NxToast.error(
          errText.isEmpty ? '更新失败 (exit=$exitCode)' : errText.split('\n').last,
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _updating = false;
          _updateProc = null;
        });
        NxToast.error('启动更新脚本失败: $e');
      }
    }
  }

  void _cancelUpdate() {
    final proc = _updateProc;
    _updateProc = null;
    proc?.kill();
    setState(() {
      _updating = false;
      _stepStates.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.ssColors;
    final doctorAsync = ref.watch(doctorReportProvider);

    final missingCount = doctorAsync.maybeWhen(
      data: (DoctorReport r) => r.items.where((i) => !i.ok).length,
      orElse: () => 0,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        StoreShipSectionHeader(
          title: '内置工具链',
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (missingCount > 0) ...<Widget>[
                StatusPill(
                  label: '$missingCount 项缺失',
                  tone: BadgeTone.danger,
                ),
                const SizedBox(width: 8),
              ],
              if (kDebugMode)
                _updating
                    ? DestructiveButton(
                        size: ButtonSize.small,
                        onPressed: _cancelUpdate,
                        child: const Text('取消更新'),
                      )
                    : OutlineButton(
                        size: ButtonSize.small,
                        onPressed: _startUpdate,
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Icon(LucideIcons.download, size: 12.5),
                            SizedBox(width: 6),
                            Text('检查更新'),
                          ],
                        ),
                      ),
            ],
          ),
        ),
        StoreShipSurface(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: doctorAsync.when(
            loading: () => const SizedBox(
              height: 28,
              child: Center(
                child: SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            ),
            error: (Object err, _) => Text(
              '读取工具链失败: $err',
              style: TextStyle(fontSize: 12.5, color: c.destructive),
            ),
            data: (DoctorReport report) => Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                for (final item in report.items)
                  _ToolchainChip(
                    item: item,
                    updateState: _stepStates[_stepForTool(item.name)],
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _ToolchainChip extends StatelessWidget {
  const _ToolchainChip({
    required this.item,
    this.updateState,
  });

  final DoctorCheckItem item;
  final _ToolUpdateState? updateState;

  @override
  Widget build(BuildContext context) {
    final c = context.ssColors;
    final detail = item.resolvedPath.isNotEmpty
        ? '${item.detail}\n${item.resolvedPath}'
        : item.detail;
    final up = updateState;

    return Tooltip(
      tooltip: TooltipContainer(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: Text(
            detail,
            style: const TextStyle(fontSize: 12, height: 1.4),
          ),
        ),
      ).call,
      child: MouseRegion(
        cursor: SystemMouseCursors.help,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
          decoration: BoxDecoration(
            color: item.ok
                ? c.muted.withValues(alpha: 0.65)
                : c.destructive.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: up != null &&
                      (up.status == 'downloading' || up.status == 'extracting')
                  ? c.primary.withValues(alpha: 0.45)
                  : (item.ok
                      ? c.border
                      : c.destructive.withValues(alpha: 0.35)),
              width: 0.75,
            ),
          ),
          child: IntrinsicWidth(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(
                      item.ok ? LucideIcons.circleCheck : LucideIcons.circleX,
                      size: 13.5,
                      color: item.ok ? context.ssEmerald : c.destructive,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      item.name,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: item.ok ? c.foreground : c.destructive,
                      ),
                    ),
                    if (item.ok && item.version.isNotEmpty) ...<Widget>[
                      const SizedBox(width: 6),
                      Text(
                        item.version,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w500,
                          color: c.mutedForeground,
                          fontFeatures: StoreShipTokens.tabularNums,
                        ),
                      ),
                    ],
                  ],
                ),
                if (up != null) ...<Widget>[
                  const SizedBox(height: 5),
                  _buildInlineUpdateRow(context, c, up),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildInlineUpdateRow(
    BuildContext context,
    ColorScheme c,
    _ToolUpdateState up,
  ) {
    final (String text, Color color) = switch (up.status) {
      'checking' => ('检查中...', c.mutedForeground),
      'upToDate' => ('已是最新', context.ssEmerald),
      'downloading' => (
          up.percent != null
              ? '${(up.percent! * 100).toStringAsFixed(0)}%${up.detail.isNotEmpty ? " · ${up.detail}" : ""}'
              : '下载中...',
          c.primary,
        ),
      'extracting' => ('解压中...', c.primary),
      'updated' => (
          up.version.isNotEmpty ? '已更新至 ${up.version}' : '已更新',
          context.ssEmerald,
        ),
      _ => ('', c.mutedForeground),
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          text,
          style: TextStyle(
            fontSize: 10.5,
            fontWeight: FontWeight.w500,
            color: color,
            fontFeatures: StoreShipTokens.tabularNums,
          ),
        ),
        if (up.status == 'downloading' || up.status == 'extracting') ...<Widget>[
          const SizedBox(height: 3),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              value: up.status == 'downloading' ? up.percent : null,
              minHeight: 3,
            ),
          ),
        ],
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// 3. Data Storage, APK Cache & Configuration Backup
// -----------------------------------------------------------------------------

class _DataAndBackupSection extends ConsumerStatefulWidget {
  const _DataAndBackupSection();

  @override
  ConsumerState<_DataAndBackupSection> createState() =>
      _DataAndBackupSectionState();
}

class _DataAndBackupSectionState extends ConsumerState<_DataAndBackupSection> {
  bool _busy = false;
  bool _cleaningCache = false;

  String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    const units = <String>['B', 'KB', 'MB', 'GB'];
    var size = bytes.toDouble();
    var idx = 0;
    while (size >= 1024 && idx < units.length - 1) {
      size /= 1024;
      idx++;
    }
    return idx == 0
        ? '${size.toInt()} ${units[idx]}'
        : '${size.toStringAsFixed(idx >= 2 ? 2 : 1)} ${units[idx]}';
  }

  void _showHelpDialog(BuildContext context) {
    final c = context.ssColors;
    showNxDialog<void>(
      context: context,
      builder: (BuildContext dialogContext) => NxDialog(
        maxWidth: 420,
        title: const Text('配置备份与导入说明'),
        actions: <Widget>[
          PrimaryButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('知道了'),
          ),
        ],
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              '• 导出内容：完整包含所有项目配置、签名文件、渠道凭据，以及历史版本的更新说明与市场图。',
              style: StoreShipTokens.body(c.foreground),
            ),
            const SizedBox(height: 8),
            Text(
              '• 自动排除：不会打包临时登录 Token 缓存与大体积 APK 产物，保持归档轻便且安全。',
              style: StoreShipTokens.body(c.foreground),
            ),
            const SizedBox(height: 8),
            Text(
              '• 冲突处理：导入时若本地已存在同名项目，会自动保留副本，不会覆盖现有数据。',
              style: StoreShipTokens.body(c.foreground),
            ),
          ],
        ),
      ),
    );
  }

  String? _downloadsDir() {
    final home = Platform.isWindows
        ? Platform.environment['USERPROFILE']
        : Platform.environment['HOME'];
    if (home == null || home.trim().isEmpty) return null;
    final dir = Directory(p.join(home, 'Downloads'));
    return dir.existsSync() ? dir.path : null;
  }

  Future<void> _export(ProjectRepository repo) async {
    final outPath = await FilePicker.platform.saveFile(
      dialogTitle: '导出 StoreShip 配置归档',
      fileName: 'storeship_backup.zip',
      initialDirectory: _downloadsDir(),
      type: FileType.custom,
      allowedExtensions: <String>['zip'],
    );
    if (outPath == null) return;
    setState(() => _busy = true);
    try {
      final manifest = await BackupArchiveService(repo).exportArchive(
        outPath,
        options: const ExportOptions(
          includeSecrets: true,
          includeReleases: true,
        ),
      );
      NxToast.success('已导出 ${manifest.projects.length} 个项目配置');
    } catch (e) {
      NxToast.error('导出失败: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _import(ProjectRepository repo) async {
    final picked = await FilePicker.platform.pickFiles(
      initialDirectory: _downloadsDir(),
      type: FileType.custom,
      allowedExtensions: <String>['zip'],
    );
    final zipPath = picked?.files.firstOrNull?.path;
    if (zipPath == null) return;
    setState(() => _busy = true);
    try {
      final res = await BackupArchiveService(repo).importArchive(
        zipPath,
        onConflict: ConflictResolution.copy,
      );
      ref.read(projectsProvider.notifier).reload();
      final total = res.importedIds.length + res.copiedIds.length;
      NxToast.success(
        '导入完成：新增 ${res.importedIds.length}，副本 ${res.copiedIds.length}（共 $total 个项目）',
      );
    } catch (e) {
      NxToast.error('导入失败: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.ssColors;
    final repo = ref.watch(repositoryProvider);
    final cacheBytesAsync = ref.watch(apkCacheBytesProvider);
    final cacheBytes = cacheBytesAsync.valueOrNull ?? 0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        StoreShipSectionHeader(
          title: '数据与备份',
          trailing: GhostButton(
            density: ButtonDensity.icon,
            onPressed: () => _showHelpDialog(context),
            child: Icon(
              LucideIcons.circleHelp,
              size: 15,
              color: c.mutedForeground,
            ),
          ),
        ),
        StoreShipSurface(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              // Row 1: Data directory & APK cache cleanup
              Row(
                children: <Widget>[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            Text(
                              '数据目录：',
                              style: StoreShipTokens.meta(c.mutedForeground),
                            ),
                            Expanded(
                              child: Text(
                                repo.paths.rootDir,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: StoreShipTokens.meta(c.foreground),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          'APK 产物缓存：${cacheBytesAsync.isLoading ? "计算中..." : _formatBytes(cacheBytes)}（仅清理渠道包与临时 APK，保留全部配置）',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: c.mutedForeground,
                            fontFeatures: StoreShipTokens.tabularNums,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  OutlineButton(
                    size: ButtonSize.small,
                    onPressed: _cleaningCache || cacheBytes <= 0
                        ? null
                        : () async {
                            setState(() => _cleaningCache = true);
                            try {
                              final freed = await repo.cleanAllApkCaches();
                              ref.invalidate(apkCacheBytesProvider);
                              NxToast.success(
                                '已清理 APK 缓存，释放 ${_formatBytes(freed)}',
                              );
                            } catch (e) {
                              NxToast.error('清理失败: $e');
                            } finally {
                              if (mounted) {
                                setState(() => _cleaningCache = false);
                              }
                            }
                          },
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Icon(LucideIcons.trash2, size: 13.5),
                        SizedBox(width: 6),
                        Text('清理缓存'),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlineButton(
                    size: ButtonSize.small,
                    onPressed: () => revealInFileManager(repo.paths.rootDir),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Icon(LucideIcons.folderOpen, size: 13.5),
                        SizedBox(width: 6),
                        Text('打开目录'),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Divider(height: 1, thickness: 0.75, color: context.ssDivider),
              const SizedBox(height: 16),

              // Row 2: Configuration Export & Import
              Row(
                children: <Widget>[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          '跨设备迁移与备份',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: c.foreground,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '一键打包全部项目配置、凭据与发布文案（不含大体积 APK）',
                          style: StoreShipTokens.meta(c.mutedForeground),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 14),
                  PrimaryButton(
                    size: ButtonSize.small,
                    onPressed: _busy ? null : () => _export(repo),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Icon(LucideIcons.download, size: 13.5),
                        SizedBox(width: 6),
                        Text('导出配置'),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlineButton(
                    size: ButtonSize.small,
                    onPressed: _busy ? null : () => _import(repo),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Icon(LucideIcons.upload, size: 13.5),
                        SizedBox(width: 6),
                        Text('导入配置'),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}
