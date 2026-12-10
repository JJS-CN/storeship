import 'package:nx_base/nx_base.dart';
import 'package:storeship_core/storeship_core.dart';

import '../state/storeship_providers.dart';
import '../theme/storeship_theme.dart';
import 'storeship_ui.dart';

/// Opens the unified project switcher & manager dialog.
///
/// Supports switching projects, deleting projects (with confirmation), and
/// creating new projects inline inside the list without hopping to a second
/// dialog.
Future<ProjectConfig?> showProjectManagerDialog(
  BuildContext context, {
  bool initialCreating = false,
}) {
  return showNxDialog<ProjectConfig?>(
    context: context,
    builder: (BuildContext dialogContext) {
      return _ProjectManagerDialog(initialCreating: initialCreating);
    },
  );
}

class _ProjectManagerDialog extends ConsumerStatefulWidget {
  const _ProjectManagerDialog({required this.initialCreating});

  final bool initialCreating;

  @override
  ConsumerState<_ProjectManagerDialog> createState() =>
      _ProjectManagerDialogState();
}

class _ProjectManagerDialogState extends ConsumerState<_ProjectManagerDialog> {
  late bool _creating = widget.initialCreating;
  final TextEditingController _nameCtrl = TextEditingController();
  final TextEditingController _pkgCtrl = TextEditingController();
  String? _error;
  bool _submitting = false;

  @override
  void dispose() {
    _nameCtrl.dispose();
    _pkgCtrl.dispose();
    super.dispose();
  }

  void _startCreating() {
    setState(() {
      _creating = true;
      _error = null;
    });
  }

  void _cancelCreating() {
    setState(() {
      _creating = false;
      _error = null;
      _nameCtrl.clear();
      _pkgCtrl.clear();
    });
  }

  Future<void> _submitCreate() async {
    final name = _nameCtrl.text.trim();
    final pkg = _pkgCtrl.text.trim();
    if (name.isEmpty) {
      setState(() => _error = '请输入项目名称');
      return;
    }
    if (!isValidAndroidPackageName(pkg)) {
      setState(() => _error = '请输入合法的 Android 包名（例如：com.example.app）');
      return;
    }
    final existing = ref.read(projectsProvider);
    if (existing.any((p) => p.packageName == pkg)) {
      setState(() => _error = '已存在相同包名的项目：$pkg');
      return;
    }

    setState(() {
      _error = null;
      _submitting = true;
    });

    try {
      final created = await ref
          .read(projectsProvider.notifier)
          .createProject(name: name, packageName: pkg);
      if (mounted) {
        Navigator.of(context).pop(created);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _submitting = false;
        });
      }
    }
  }

  Future<void> _confirmDelete(ProjectConfig proj) async {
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
            '将永久删除项目「${proj.name.isEmpty ? "未命名项目" : proj.name}」'
            '${proj.packageName.isNotEmpty ? " (${proj.packageName})" : ""}'
            '下的全部配置、签名副本与发布历史，此操作不可撤销。',
            style: StoreShipTokens.body(confirmCtx.ssColors.mutedForeground),
          ),
        );
      },
    );
    if (confirmed != true) return;
    await ref.read(projectsProvider.notifier).deleteProject(proj.id);
    NxToast.info('已删除项目 ${proj.name}');
    if (ref.read(projectsProvider).isEmpty && mounted) {
      setState(() => _creating = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.ssColors;
    final projects = ref.watch(projectsProvider);
    final current = ref.watch(currentProjectProvider);
    final isRunning = ref.watch(
      publishControllerProvider.select((s) => s.isRunning),
    );
    final showInlineForm = _creating || projects.isEmpty;

    return NxDialog(
      maxWidth: 480,
      title: const Text('管理与切换项目'),
      actions: <Widget>[
        OutlineButton(
          onPressed: _submitting ? null : () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
        if (!showInlineForm)
          PrimaryButton(
            onPressed: isRunning ? null : _startCreating,
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(LucideIcons.plus, size: 14),
                SizedBox(width: 5),
                Text('新建项目'),
              ],
            ),
          ),
      ],
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 380),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              for (final proj in projects)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: StoreShipInteractiveSurface(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 9,
                    ),
                    radius: StoreShipTokens.radiusSm,
                    color: proj.id == current?.id
                        ? c.primary.withValues(alpha: 0.08)
                        : c.card,
                    borderColor: proj.id == current?.id
                        ? c.primary.withValues(alpha: 0.4)
                        : c.border,
                    onTap: isRunning
                        ? null
                        : () {
                            ref
                                .read(selectedProjectIdProvider.notifier)
                                .select(proj.id);
                            Navigator.of(context).pop();
                          },
                    child: Row(
                      children: <Widget>[
                        ProjectLogoAvatar(
                          avatarPath: proj.avatarFile.isNotEmpty
                              ? ref
                                  .read(repositoryProvider)
                                  .paths
                                  .resolveProjectPath(proj.id, proj.avatarFile)
                              : null,
                          size: 32,
                          radius: 8,
                          highlighted: proj.id == current?.id,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Row(
                                children: <Widget>[
                                  Flexible(
                                    child: Text(
                                      proj.name.isEmpty ? '未命名项目' : proj.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w600,
                                        color: c.foreground,
                                      ),
                                    ),
                                  ),
                                  if (proj.id == current?.id) ...<Widget>[
                                    const SizedBox(width: 6),
                                    Icon(
                                      LucideIcons.check,
                                      size: 14,
                                      color: c.primary,
                                    ),
                                  ],
                                ],
                              ),
                              if (proj.packageName.isNotEmpty)
                                Text(
                                  '${proj.packageName} · ${proj.enabledChannelIds.length} 渠道',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: StoreShipTokens.meta(
                                    c.mutedForeground,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 6),
                        GhostButton(
                          density: ButtonDensity.icon,
                          onPressed:
                              isRunning ? null : () => _confirmDelete(proj),
                          child: Icon(
                            LucideIcons.trash2,
                            size: 14,
                            color: c.mutedForeground,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

              // Inline creation card mirroring the exact 2-line project item layout
              if (showInlineForm)
                Padding(
                  padding: EdgeInsets.only(top: projects.isEmpty ? 0 : 2),
                  child: StoreShipSurface(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 9,
                    ),
                    radius: StoreShipTokens.radiusSm,
                    color: c.primary.withValues(alpha: 0.05),
                    borderColor: c.primary.withValues(alpha: 0.4),
                    showShadow: false,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: <Widget>[
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: <Widget>[
                                  TextField(
                                    controller: _nameCtrl,
                                    autofocus: true,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 5,
                                    ),
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                      color: c.foreground,
                                    ),
                                    placeholder: const Text(
                                      '项目名称',
                                      style: TextStyle(fontSize: 12.5),
                                    ),
                                    onChanged: (_) {
                                      if (_error != null) {
                                        setState(() => _error = null);
                                      }
                                    },
                                  ),
                                  const SizedBox(height: 5),
                                  TextField(
                                    controller: _pkgCtrl,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 4,
                                    ),
                                    style: StoreShipTokens.meta(c.foreground),
                                    placeholder: const Text(
                                      'Android 包名（如 com.example.app）',
                                      style: TextStyle(fontSize: 11.5),
                                    ),
                                    onChanged: (_) {
                                      if (_error != null) {
                                        setState(() => _error = null);
                                      }
                                    },
                                    onSubmitted: (_) => _submitCreate(),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            PrimaryButton(
                              density: ButtonDensity.icon,
                              size: ButtonSize.small,
                              onPressed: _submitting ? null : _submitCreate,
                              child: const Icon(LucideIcons.check, size: 14),
                            ),
                            if (projects.isNotEmpty) ...<Widget>[
                              const SizedBox(width: 4),
                              GhostButton(
                                density: ButtonDensity.icon,
                                size: ButtonSize.small,
                                onPressed: _submitting ? null : _cancelCreating,
                                child: Icon(
                                  LucideIcons.x,
                                  size: 14,
                                  color: c.mutedForeground,
                                ),
                              ),
                            ],
                          ],
                        ),
                        if (_error != null) ...<Widget>[
                          const SizedBox(height: 6),
                          Text(
                            _error!,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: c.destructive,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
