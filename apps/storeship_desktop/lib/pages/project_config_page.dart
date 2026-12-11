import 'package:file_picker/file_picker.dart';
import 'package:nx_base/nx_base.dart';
import 'package:storeship_core/storeship_core.dart';
import 'package:url_launcher/url_launcher.dart';

import '../state/storeship_providers.dart';
import '../theme/storeship_theme.dart';
import '../widgets/project_manager_dialog.dart';
import '../widgets/storeship_ui.dart';

/// Unified single-page Project Configuration with collapsible rows.
///
/// Each row displays its readiness pill in the trailing slot and morphs
/// in-place into Revert + Save controls only when that section has unsaved
/// edits.
class ProjectConfigPage extends ConsumerStatefulWidget {
  const ProjectConfigPage({super.key});

  @override
  ConsumerState<ProjectConfigPage> createState() => _ProjectConfigPageState();
}

class _ProjectConfigPageState extends ConsumerState<ProjectConfigPage> {
  String? _loadedProjectId;

  // Expanded accordion section keys: 'basic', 'signing', or 'ch:<channelId>'
  final Set<String> _expanded = <String>{};

  // Basic & signing draft state
  final TextEditingController _nameCtrl = TextEditingController();
  final TextEditingController _pkgCtrl = TextEditingController();
  final TextEditingController _aliasCtrl = TextEditingController();
  final TextEditingController _storePwdCtrl = TextEditingController();
  final TextEditingController _keyPwdCtrl = TextEditingController();
  String _keystoreFile = '';

  // Per-channel draft state: file creds and text controllers
  final Map<String, Map<String, String>> _channelFileCreds =
      <String, Map<String, String>>{};
  final Map<String, Map<String, TextEditingController>> _channelCtrls =
      <String, Map<String, TextEditingController>>{};

  @override
  void dispose() {
    _nameCtrl.dispose();
    _pkgCtrl.dispose();
    _aliasCtrl.dispose();
    _storePwdCtrl.dispose();
    _keyPwdCtrl.dispose();
    for (final map in _channelCtrls.values) {
      for (final ctrl in map.values) {
        ctrl.dispose();
      }
    }
    super.dispose();
  }

  void _syncFromProject(ProjectConfig project, ChannelRegistry registry) {
    if (_loadedProjectId == project.id) return;
    _loadedProjectId = project.id;
    _expanded.clear();

    _resetBasic(project);
    _resetSigning(project);

    _channelFileCreds.clear();
    for (final plugin in registry.all) {
      _resetChannel(project, plugin);
    }
  }

  void _resetBasic(ProjectConfig project) {
    _nameCtrl.text = project.name;
    _pkgCtrl.text = project.packageName;
  }

  void _resetSigning(ProjectConfig project) {
    _aliasCtrl.text = project.signing.keyAlias;
    _storePwdCtrl.text = project.signing.storePassword;
    _keyPwdCtrl.text = project.signing.keyPassword;
    _keystoreFile = project.signing.keystoreFile;
  }

  void _resetChannel(ProjectConfig project, ChannelPlugin plugin) {
    final entry = project.channelFor(plugin.id);
    final fileMap = <String, String>{};
    final ctrlMap = _channelCtrls.putIfAbsent(
      plugin.id,
      () => <String, TextEditingController>{},
    );
    for (final schema in plugin.fieldSchemas) {
      final value = entry.credentials[schema.key] ?? '';
      if (schema.type == ChannelFieldType.file) {
        fileMap[schema.key] = value;
      } else {
        final ctrl = ctrlMap.putIfAbsent(
          schema.key,
          TextEditingController.new,
        );
        ctrl.text = value;
      }
    }
    _channelFileCreds[plugin.id] = fileMap;
  }

  void _toggleExpanded(String key) {
    setState(() {
      if (_expanded.contains(key)) {
        _expanded.remove(key);
      } else {
        _expanded.add(key);
      }
    });
  }

  bool _isBasicDirty(ProjectConfig project) {
    return _nameCtrl.text.trim() != project.name ||
        _pkgCtrl.text.trim() != project.packageName;
  }

  bool _isSigningDirty(ProjectConfig project) {
    return _keystoreFile != project.signing.keystoreFile ||
        _aliasCtrl.text.trim() != project.signing.keyAlias ||
        _storePwdCtrl.text != project.signing.storePassword ||
        _keyPwdCtrl.text != project.signing.keyPassword;
  }

  ChannelEntry _draftChannelEntry(ProjectConfig project, ChannelPlugin plugin) {
    final saved = project.channelFor(plugin.id);
    final creds = <String, String>{};
    final fileMap = _channelFileCreds[plugin.id] ?? const <String, String>{};
    final ctrlMap =
        _channelCtrls[plugin.id] ?? const <String, TextEditingController>{};
    for (final schema in plugin.fieldSchemas) {
      if (schema.type == ChannelFieldType.file) {
        creds[schema.key] = fileMap[schema.key] ?? '';
      } else {
        creds[schema.key] = ctrlMap[schema.key]?.text.trim() ?? '';
      }
    }
    return ChannelEntry(
      enabled: saved.enabled,
      credentials: Map<String, String>.unmodifiable(creds),
    );
  }

  bool _isChannelDirty(ProjectConfig project, ChannelPlugin plugin) {
    final saved = project.channelFor(plugin.id);
    final draft = _draftChannelEntry(project, plugin);
    return plugin.fieldSchemas.any(
      (s) =>
          (draft.credentials[s.key] ?? '') != (saved.credentials[s.key] ?? ''),
    );
  }

  Future<void> _saveBasic(ProjectConfig current) async {
    final name = _nameCtrl.text.trim();
    final pkg = _pkgCtrl.text.trim();
    if (name.isEmpty) {
      NxToast.error('项目名称不能为空');
      return;
    }
    if (!isValidAndroidPackageName(pkg)) {
      NxToast.error('Android 包名格式不正确（示例：com.example.app）');
      return;
    }
    await ref.read(projectsProvider.notifier).saveProject(
          current.copyWith(
            name: name,
            packageName: pkg,
          ),
        );
    NxToast.success('基础信息已保存');
  }

  Future<void> _saveSigning(ProjectConfig current) async {
    await ref.read(projectsProvider.notifier).saveProject(
          current.copyWith(
            signing: current.signing.copyWith(
              keystoreFile: _keystoreFile,
              keyAlias: _aliasCtrl.text.trim(),
              storePassword: _storePwdCtrl.text,
              keyPassword: _keyPwdCtrl.text,
            ),
          ),
        );
    NxToast.success('APK 签名配置已保存');
  }

  Future<void> _saveChannel(
    ProjectConfig current,
    ChannelPlugin plugin, {
    bool? enabledOverride,
    bool silent = false,
  }) async {
    final draft = _draftChannelEntry(current, plugin);
    final nextEntry = draft.copyWith(enabled: enabledOverride ?? draft.enabled);
    await ref.read(projectsProvider.notifier).saveProject(
          current.withChannel(plugin.id, nextEntry),
        );
    if (!silent) {
      NxToast.success('${plugin.displayName} 配置已保存');
    }
  }

  Widget _buildSaveSlot({
    required ColorScheme c,
    required bool dirty,
    required Widget statusBadge,
    required VoidCallback onRevert,
    required VoidCallback onSave,
  }) {
    if (!dirty) return statusBadge;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Tooltip(
          tooltip: const TooltipContainer(child: Text('还原修改')).call,
          child: GhostButton(
            density: ButtonDensity.icon,
            size: ButtonSize.small,
            onPressed: onRevert,
            child: Icon(
              LucideIcons.rotateCcw,
              size: 13.5,
              color: c.mutedForeground,
            ),
          ),
        ),
        const SizedBox(width: 4),
        PrimaryButton(
          size: ButtonSize.small,
          onPressed: onSave,
          child: const Text('保存'),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.ssColors;
    final project = ref.watch(currentProjectProvider);
    final repo = ref.watch(repositoryProvider);
    final registry = ref.watch(channelRegistryProvider);
    final isRunning = ref.watch(
      publishControllerProvider.select((PublishRunState s) => s.isRunning),
    );

    if (project == null) {
      return EmptyProjectView(
        onCreate: () async {
          await showProjectManagerDialog(
            context,
            initialCreating: true,
          );
        },
      );
    }

    _syncFromProject(project, registry);

    final projectDir = repo.paths.projectDir(project.id);
    final basicDirty = _isBasicDirty(project);
    final signingDirty = _isSigningDirty(project);
    final signingReady = _keystoreFile.isNotEmpty &&
        _aliasCtrl.text.trim().isNotEmpty &&
        _storePwdCtrl.text.isNotEmpty &&
        _keyPwdCtrl.text.isNotEmpty;
    final enabledCount = project.enabledChannelIds.length;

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
                // Minimal Page Header
                Text(
                  '项目配置',
                  style: StoreShipTokens.pageTitle(c.foreground),
                ),
                const SizedBox(height: 4),
                Text(
                  '${project.name} · 点击各项展开编辑，凭据支持 \${ENV_VAR} 占位',
                  style: StoreShipTokens.meta(c.mutedForeground),
                ),
                const SizedBox(height: 24),

                // Section 1: Basic & Signing
                const StoreShipSectionHeader(title: '基础与签名'),
                StoreShipSurface(
                  padding: EdgeInsets.zero,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      // Basic Info accordion
                      _AccordionTile(
                        expanded: _expanded.contains('basic'),
                        onToggle: () => _toggleExpanded('basic'),
                        leading: Icon(
                          LucideIcons.package,
                          size: 15,
                          color: c.primary,
                        ),
                        title: '基础信息',
                        summary:
                            '${_nameCtrl.text.trim().isEmpty ? "未命名" : _nameCtrl.text.trim()} · ${_pkgCtrl.text.trim().isEmpty ? "未填包名" : _pkgCtrl.text.trim()}',
                        trailing: _buildSaveSlot(
                          c: c,
                          dirty: basicDirty,
                          statusBadge: StatusPill(
                            label: isValidAndroidPackageName(_pkgCtrl.text) &&
                                    _nameCtrl.text.trim().isNotEmpty
                                ? '已就绪'
                                : '待完善',
                            tone: isValidAndroidPackageName(_pkgCtrl.text) &&
                                    _nameCtrl.text.trim().isNotEmpty
                                ? BadgeTone.success
                                : BadgeTone.danger,
                          ),
                          onRevert: () => setState(() => _resetBasic(project)),
                          onSave: () => _saveBasic(project),
                        ),
                        body: Row(
                          children: <Widget>[
                            Expanded(
                              child: LabeledField(
                                label: '项目名称',
                                child: TextField(
                                  controller: _nameCtrl,
                                  placeholder: const Text('例如：云迈助手'),
                                  onChanged: (_) => setState(() {}),
                                ),
                              ),
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: LabeledField(
                                label: 'Android 包名 (applicationId)',
                                child: TextField(
                                  controller: _pkgCtrl,
                                  placeholder: const Text('com.example.app'),
                                  onChanged: (_) => setState(() {}),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),

                      Divider(
                        height: 1,
                        thickness: 0.75,
                        color: context.ssDivider,
                      ),

                      // APK Signing accordion
                      _AccordionTile(
                        expanded: _expanded.contains('signing'),
                        onToggle: () => _toggleExpanded('signing'),
                        leading: Icon(
                          LucideIcons.keyRound,
                          size: 15,
                          color: signingReady
                              ? context.ssEmerald
                              : context.ssAmber,
                        ),
                        title: 'APK 签名',
                        summary: _keystoreFile.isEmpty
                            ? '未配置 Keystore（基础 APK 未签名时需配置）'
                            : '$_keystoreFile${_aliasCtrl.text.trim().isNotEmpty ? " · ${_aliasCtrl.text.trim()}" : ""}',
                        trailing: _buildSaveSlot(
                          c: c,
                          dirty: signingDirty,
                          statusBadge: StatusPill(
                            label: signingReady ? '已就绪' : '未完善',
                            tone: signingReady
                                ? BadgeTone.success
                                : BadgeTone.warning,
                          ),
                          onRevert: () =>
                              setState(() => _resetSigning(project)),
                          onSave: () => _saveSigning(project),
                        ),
                        body: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            LabeledField(
                              label: 'Keystore 签名文件',
                              hint: '选择后自动复制到项目 assets/ 目录',
                              child: Row(
                                children: <Widget>[
                                  Expanded(
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 9,
                                      ),
                                      decoration: BoxDecoration(
                                        color: c.muted,
                                        borderRadius: BorderRadius.circular(8),
                                        border: Border.all(
                                          color: c.border,
                                          width: 0.75,
                                        ),
                                      ),
                                      child: Text(
                                        _keystoreFile.isEmpty
                                            ? '未选择签名文件'
                                            : _keystoreFile,
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          color: _keystoreFile.isEmpty
                                              ? c.mutedForeground
                                              : c.foreground,
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  OutlineButton(
                                    size: ButtonSize.small,
                                    onPressed: () async {
                                      final picked =
                                          await FilePicker.platform.pickFiles(
                                        type: FileType.custom,
                                        allowedExtensions: <String>[
                                          'jks',
                                          'keystore',
                                        ],
                                      );
                                      final path =
                                          picked?.files.firstOrNull?.path;
                                      if (path == null) return;
                                      final rel = await repo.importProjectAsset(
                                        project.id,
                                        path,
                                      );
                                      setState(() => _keystoreFile = rel);
                                    },
                                    child: const Text('选择文件'),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 12),
                            Row(
                              children: <Widget>[
                                Expanded(
                                  child: LabeledField(
                                    label: 'Keystore 密码',
                                    child: TextField(
                                      controller: _storePwdCtrl,
                                      obscureText: true,
                                      placeholder: const Text(
                                        r'支持 ${STORE_PASSWORD}',
                                      ),
                                      onChanged: (_) => setState(() {}),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: LabeledField(
                                    label: 'Key Alias 别名',
                                    child: TextField(
                                      controller: _aliasCtrl,
                                      placeholder: const Text('release'),
                                      onChanged: (_) => setState(() {}),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: LabeledField(
                                    label: 'Key 密码',
                                    child: TextField(
                                      controller: _keyPwdCtrl,
                                      obscureText: true,
                                      placeholder: const Text(
                                        r'支持 ${KEY_PASSWORD}',
                                      ),
                                      onChanged: (_) => setState(() {}),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 24),

                // Section 2: Channels
                StoreShipSectionHeader(
                  title: '渠道凭据 ($enabledCount/${registry.all.length} 已启用)',
                ),
                StoreShipSurface(
                  padding: EdgeInsets.zero,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      for (int i = 0; i < registry.all.length; i++) ...<Widget>[
                        _buildChannelAccordion(
                          context: context,
                          c: c,
                          project: project,
                          plugin: registry.all[i],
                          projectDir: projectDir,
                          repo: repo,
                        ),
                        if (i < registry.all.length - 1)
                          Divider(
                            height: 1,
                            thickness: 0.75,
                            color: context.ssDivider,
                          ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 24),

                // Section 3: Danger Zone (project deletion)
                const StoreShipSectionHeader(title: '危险操作'),
                StoreShipSurface(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                  borderColor: c.destructive.withValues(alpha: 0.28),
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              '删除该项目',
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                                color: c.foreground,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '永久删除「${project.name.isEmpty ? "未命名项目" : project.name}」的全部配置、签名副本与发布历史，此操作不可撤销。',
                              style: StoreShipTokens.meta(c.mutedForeground),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 16),
                      DestructiveButton(
                        size: ButtonSize.small,
                        onPressed: isRunning
                            ? null
                            : () => _confirmDeleteProject(context, project),
                        child: const Text('删除项目'),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _confirmDeleteProject(
    BuildContext context,
    ProjectConfig project,
  ) async {
    final confirmed = await showNxDialog<bool>(
      context: context,
      builder: (BuildContext confirmCtx) {
        return NxDialog(
          maxWidth: 380,
          title: const Text('确认删除项目？'),
          actions: <Widget>[
            OutlineButton(
              onPressed: () => Navigator.of(confirmCtx).pop(false),
              child: const Text('取消'),
            ),
            DestructiveButton(
              onPressed: () => Navigator.of(confirmCtx).pop(true),
              child: const Text('确认删除'),
            ),
          ],
          child: Text(
            '将永久删除项目「${project.name.isEmpty ? "未命名项目" : project.name}」'
            '${project.packageName.isNotEmpty ? " (${project.packageName})" : ""}'
            '下的全部配置、签名副本与发布历史，此操作不可撤销。',
            style: StoreShipTokens.body(confirmCtx.ssColors.mutedForeground),
          ),
        );
      },
    );
    if (confirmed != true) return;
    await ref.read(projectsProvider.notifier).deleteProject(project.id);
    NxToast.info('已删除项目');
  }

  Widget _buildChannelAccordion({
    required BuildContext context,
    required ColorScheme c,
    required ProjectConfig project,
    required ChannelPlugin plugin,
    required String projectDir,
    required ProjectRepository repo,
  }) {
    final key = 'ch:${plugin.id}';
    final draft = _draftChannelEntry(project, plugin);
    final dirty = _isChannelDirty(project, plugin);
    final errors = draft.enabled
        ? plugin.validateCredentials(draft, projectDir)
        : const <String>[];

    final Color dotColor = !draft.enabled
        ? c.mutedForeground.withValues(alpha: 0.35)
        : (errors.isEmpty ? context.ssEmerald : c.destructive);

    final Widget statusBadge = !draft.enabled
        ? const StatusPill(label: '未启用', tone: BadgeTone.neutral)
        : (errors.isEmpty
            ? const StatusPill(label: '已就绪', tone: BadgeTone.success)
            : StatusPill(
                label: '待完善 (${errors.length})',
                tone: BadgeTone.danger,
              ));

    return _AccordionTile(
      expanded: _expanded.contains(key),
      onToggle: () => _toggleExpanded(key),
      leading: Container(
        width: 8,
        height: 8,
        decoration: BoxDecoration(
          color: dotColor,
          shape: BoxShape.circle,
        ),
      ),
      title: plugin.displayName,
      summary: plugin.id,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          _buildSaveSlot(
            c: c,
            dirty: dirty,
            statusBadge: statusBadge,
            onRevert: () => setState(() => _resetChannel(project, plugin)),
            onSave: () => _saveChannel(project, plugin),
          ),
          const SizedBox(width: 10),
          Switch(
            value: draft.enabled,
            onChanged: (bool value) async {
              setState(() {
                if (value && plugin.fieldSchemas.isNotEmpty) {
                  _expanded.add(key);
                } else if (!value) {
                  _expanded.remove(key);
                }
              });
              await _saveChannel(
                project,
                plugin,
                enabledOverride: value,
                silent: true,
              );
            },
          ),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (plugin.docsUrl.isNotEmpty) ...<Widget>[
            Align(
              alignment: Alignment.centerLeft,
              child: GestureDetector(
                onTap: () => launchUrl(
                  Uri.parse(plugin.docsUrl),
                  mode: LaunchMode.externalApplication,
                ),
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(
                        LucideIcons.externalLink,
                        size: 12,
                        color: c.primary,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        '查看开放平台接入文档',
                        style: TextStyle(
                          fontSize: 12,
                          color: c.primary,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
          ],
          if (plugin.fieldSchemas.isEmpty)
            Text(
              '该渠道无需 API 凭据，发布或打包时会自动生成渠道包并导出到默认输出目录。',
              style: StoreShipTokens.body(c.mutedForeground),
            )
          else ...<Widget>[
            if (draft.enabled && errors.isNotEmpty) ...<Widget>[
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: c.destructive.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '待完善项：${errors.join("；")}',
                  style: TextStyle(fontSize: 12, color: c.destructive),
                ),
              ),
            ],
            for (final schema in plugin.fieldSchemas) ...<Widget>[
              LabeledField(
                label: schema.label,
                child: schema.type == ChannelFieldType.file
                    ? Row(
                        children: <Widget>[
                          Expanded(
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 9,
                              ),
                              decoration: BoxDecoration(
                                color: c.muted,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: c.border,
                                  width: 0.75,
                                ),
                              ),
                              child: Text(
                                (draft.credentials[schema.key] ?? '').isEmpty
                                    ? '未选择文件'
                                    : draft.credentials[schema.key]!,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: c.foreground,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          OutlineButton(
                            size: ButtonSize.small,
                            onPressed: () async {
                              final picked =
                                  await FilePicker.platform.pickFiles(
                                type: schema.allowedExtensions.isEmpty
                                    ? FileType.any
                                    : FileType.custom,
                                allowedExtensions:
                                    schema.allowedExtensions.isEmpty
                                        ? null
                                        : schema.allowedExtensions,
                              );
                              final filePath = picked?.files.firstOrNull?.path;
                              if (filePath == null) return;
                              final rel = await repo.importProjectAsset(
                                project.id,
                                filePath,
                              );
                              setState(() {
                                _channelFileCreds
                                    .putIfAbsent(
                                      plugin.id,
                                      () => <String, String>{},
                                    )[schema.key] = rel;
                              });
                            },
                            child: const Text('选择文件'),
                          ),
                        ],
                      )
                    : TextField(
                        controller: _channelCtrls[plugin.id]?[schema.key],
                        obscureText: schema.type == ChannelFieldType.secret,
                        placeholder: Text(
                          schema.hint.isNotEmpty
                              ? schema.hint
                              : '请输入 ${schema.label}',
                        ),
                        onChanged: (_) => setState(() {}),
                      ),
              ),
              const SizedBox(height: 10),
            ],
          ],
        ],
      ),
    );
  }
}

/// Compact collapsible row matching Cairn's calm hairline surface language.
class _AccordionTile extends StatelessWidget {
  const _AccordionTile({
    required this.expanded,
    required this.onToggle,
    required this.leading,
    required this.title,
    required this.summary,
    required this.trailing,
    required this.body,
  });

  final bool expanded;
  final VoidCallback onToggle;
  final Widget leading;
  final String title;
  final String summary;
  final Widget trailing;
  final Widget body;

  @override
  Widget build(BuildContext context) {
    final c = context.ssColors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        StoreShipPressable(
          onTap: onToggle,
          scaleDown: 0.995,
          builder: (BuildContext context, bool hovered, bool pressed) {
            return AnimatedContainer(
              duration: StoreShipTokens.fast,
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
              color: hovered
                  ? context.ssHoverBg
                  : context.ssHoverBg.withValues(alpha: 0),
              child: Row(
                children: <Widget>[
                  SizedBox(
                    width: 18,
                    child: Center(child: leading),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: c.foreground,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      summary,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: StoreShipTokens.meta(c.mutedForeground),
                    ),
                  ),
                  const SizedBox(width: 10),
                  trailing,
                  const SizedBox(width: 8),
                  AnimatedRotation(
                    turns: expanded ? 0.5 : 0.0,
                    duration: StoreShipTokens.fast,
                    curve: StoreShipTokens.easeOut,
                    child: Icon(
                      LucideIcons.chevronDown,
                      size: 15,
                      color: c.mutedForeground,
                    ),
                  ),
                ],
              ),
            );
          },
          child: const SizedBox.shrink(),
        ),
        SmoothCollapsible(
          expanded: expanded,
          child: Container(
            padding: const EdgeInsets.fromLTRB(46, 4, 18, 18),
            child: body,
          ),
        ),
      ],
    );
  }
}
