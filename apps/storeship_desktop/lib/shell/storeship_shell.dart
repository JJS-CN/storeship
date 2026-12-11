import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:nx_base/nx_base.dart';
import 'package:storeship_core/storeship_core.dart';

import '../pages/project_config_page.dart';
import '../pages/publish_workbench_page.dart';
import '../pages/releases_page.dart';
import '../pages/system_settings_page.dart';
import '../services/desktop_tray_service.dart';
import '../state/storeship_providers.dart';
import '../theme/storeship_theme.dart';
import '../widgets/storeship_ui.dart';

final GlobalKey<NavigatorState> storeShipNavigatorKey =
    GlobalKey<NavigatorState>(debugLabel: 'storeShipRootNavigator');

class StoreShipApp extends ConsumerStatefulWidget {
  const StoreShipApp({super.key});

  @override
  ConsumerState<StoreShipApp> createState() => _StoreShipAppState();
}

class _StoreShipAppState extends ConsumerState<StoreShipApp> {
  late final GoRouter _router = createNxRouter(
    navigatorKey: storeShipNavigatorKey,
    initialLocation: '/publish',
    routes: <RouteBase>[
      ShellRoute(
        builder: (BuildContext context, GoRouterState state, Widget child) {
          return _WorkbenchShell(
            currentLocation: state.uri.path,
            child: child,
          );
        },
        routes: <RouteBase>[
          GoRoute(
            path: '/publish',
            builder: (_, __) => const PublishWorkbenchPage(),
          ),
          GoRoute(
            path: '/releases',
            builder: (_, __) => const ReleasesPage(),
          ),
          GoRoute(
            path: '/project',
            builder: (_, __) => const ProjectConfigPage(),
          ),
          GoRoute(
            path: '/settings',
            builder: (_, __) => const SystemSettingsPage(),
          ),
        ],
      ),
    ],
  );

  @override
  void initState() {
    super.initState();
    DesktopTrayService.instance.init();
  }

  @override
  Widget build(BuildContext context) {
    // Keep global adaptive status monitor active while the app is running.
    ref.watch(globalStatusMonitorProvider);
    return NxApp(
      title: 'StoreShip',
      theme: StoreShipTheme.light(),
      darkTheme: StoreShipTheme.dark(),
      routerConfig: _router,
      showEnvBanner: false,
    );
  }
}

class _NavItem {
  const _NavItem({
    required this.path,
    required this.label,
    required this.icon,
    this.badgeCount = 0,
    this.showWarningDot = false,
  });

  final String path;
  final String label;
  final IconData icon;
  final int badgeCount;
  final bool showWarningDot;
}

class _WorkbenchShell extends ConsumerWidget {
  const _WorkbenchShell({
    required this.currentLocation,
    required this.child,
  });

  final String currentLocation;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.ssColors;
    final projects = ref.watch(projectsProvider);
    final currentProject = ref.watch(currentProjectProvider);
    final isRunning = ref.watch(
      publishControllerProvider.select((s) => s.isRunning),
    );
    final doctorAsync = ref.watch(doctorReportProvider);
    final doctorHasIssue = doctorAsync.maybeWhen(
      data: (DoctorReport report) => report.items.any((i) => !i.ok),
      orElse: () => false,
    );

    final configErrorCount = currentProject == null
        ? 0
        : PreflightChecker(
            paths: ref.read(repositoryProvider).paths,
            registry: ref.read(channelRegistryProvider),
          ).checkProjectConfig(currentProject).errors.length;

    final mq = MediaQuery.of(context);
    final isMac = NxPlatform.isMacOS;
    final macTopInset = isMac ? math.max(mq.padding.top, 32.0) : mq.padding.top;

    final projectNavItems = <_NavItem>[
      const _NavItem(
        path: '/publish',
        label: '发布',
        icon: LucideIcons.rocket,
      ),
      const _NavItem(
        path: '/releases',
        label: '版本历史',
        icon: LucideIcons.history,
      ),
      _NavItem(
        path: '/project',
        label: '项目配置',
        icon: LucideIcons.slidersHorizontal,
        badgeCount: configErrorCount,
      ),
    ];

    final settingsNavItem = _NavItem(
      path: '/settings',
      label: '系统设置',
      icon: LucideIcons.settings,
      showWarningDot: doctorHasIssue,
    );

    final Widget content = isMac
        ? MediaQuery(
            data: mq.copyWith(
              padding: mq.padding.copyWith(top: macTopInset),
              viewPadding: mq.viewPadding.copyWith(top: macTopInset),
            ),
            child: child,
          )
        : child;

    final body = Scaffold(
      child: Row(
        children: <Widget>[
          // Cairn-inspired quiet inset sidebar
          Container(
            width: 218,
            decoration: BoxDecoration(
              color: context.ssSidebarBg,
              border: Border(
                right: BorderSide(color: context.ssDivider, width: 0.75),
              ),
            ),
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    SizedBox(height: isMac ? 40 : 18),
                    // Brand header (Cairn style: monochrome dark mark + tight tracking)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Row(
                        children: <Widget>[
                          Container(
                            width: 24,
                            height: 24,
                            decoration: BoxDecoration(
                              color: c.foreground,
                              borderRadius: BorderRadius.circular(7),
                            ),
                            alignment: Alignment.center,
                            child: Icon(
                              LucideIcons.packageCheck,
                              color: c.background,
                              size: 13,
                            ),
                          ),
                          const SizedBox(width: 9),
                          Text(
                            'StoreShip',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.3,
                              color: c.foreground,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 18),

                    // Compact Project Switcher
                    _ProjectSwitcherButton(
                      projects: projects,
                      current: currentProject,
                      disabled: isRunning,
                    ),
                    const SizedBox(height: 18),

                    Padding(
                      padding: const EdgeInsets.fromLTRB(10, 0, 10, 6),
                      child: Text(
                        '工作区',
                        style: StoreShipTokens.sectionTitle(c.mutedForeground)
                            .copyWith(fontSize: 11),
                      ),
                    ),

                    for (final item in projectNavItems) ...<Widget>[
                      _SidebarItem(
                        item: item,
                        selected: currentLocation.startsWith(item.path),
                        onTap: () => context.go(item.path),
                      ),
                      const SizedBox(height: 3),
                    ],

                    const Spacer(),

                    // Active pipeline status pill
                    if (isRunning) ...<Widget>[
                      StoreShipPressable(
                        onTap: () => context.go('/publish'),
                        scaleDown: 0.99,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: c.primary.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(9),
                            border: Border.all(
                              color: c.primary.withValues(alpha: 0.25),
                              width: 0.75,
                            ),
                          ),
                          child: Row(
                            children: <Widget>[
                              const SizedBox(
                                width: 13,
                                height: 13,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  '流水线运行中...',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: c.primary,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                    ],

                    // Global footer pinned to bottom
                    Divider(
                      height: 1,
                      thickness: 0.75,
                      color: context.ssDivider,
                    ),
                    const SizedBox(height: 10),
                    _SidebarItem(
                      item: settingsNavItem,
                      selected: currentLocation.startsWith(settingsNavItem.path),
                      onTap: () => context.go(settingsNavItem.path),
                    ),
                    const SizedBox(height: 14),
                  ],
                ),
              ),
            ),
          ),

          // Main Content Area
          Expanded(
            child: Container(
              color: c.background,
              child: content,
            ),
          ),
        ],
      ),
    );

    if (!isMac) return body;
    return Stack(
      children: <Widget>[
        body,
        const Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: NxWindowTitleBar(),
        ),
      ],
    );
  }
}

/// Middle-truncates very long package names so both prefix and distinguishing
/// suffix remain visible (e.g. `com.company.…app.pro`).
String _middleEllipsis(String value, {int maxChars = 28}) {
  if (value.length <= maxChars) return value;
  const keepStart = 8;
  final keepEnd = maxChars - keepStart - 1;
  if (keepEnd <= 4) return value;
  return '${value.substring(0, keepStart)}…${value.substring(value.length - keepEnd)}';
}

/// Compact dropdown project selector styled with Cairn surface elevation.
/// Opens an anchored popover directly below the switcher with inline project
/// creation so switching and creating projects requires minimal pointer travel.
class _ProjectSwitcherButton extends ConsumerStatefulWidget {
  const _ProjectSwitcherButton({
    required this.projects,
    required this.current,
    required this.disabled,
  });

  final List<ProjectConfig> projects;
  final ProjectConfig? current;
  final bool disabled;

  @override
  ConsumerState<_ProjectSwitcherButton> createState() =>
      _ProjectSwitcherButtonState();
}

class _ProjectSwitcherButtonState
    extends ConsumerState<_ProjectSwitcherButton> {
  final LayerLink _layerLink = LayerLink();
  final OverlayPortalController _portalCtrl = OverlayPortalController();
  final TextEditingController _nameCtrl = TextEditingController();
  final TextEditingController _pkgCtrl = TextEditingController();

  bool _creating = false;
  bool _submitting = false;
  String? _error;

  @override
  void dispose() {
    _nameCtrl.dispose();
    _pkgCtrl.dispose();
    super.dispose();
  }

  void _toggleMenu() {
    if (widget.disabled) return;
    if (_portalCtrl.isShowing) {
      _closeMenu();
    } else {
      setState(() {
        _creating = widget.projects.isEmpty;
        _submitting = false;
        _error = null;
        _nameCtrl.clear();
        _pkgCtrl.clear();
      });
      _portalCtrl.show();
    }
  }

  void _closeMenu() {
    if (!_portalCtrl.isShowing) return;
    _portalCtrl.hide();
    if (mounted) {
      setState(() {
        _creating = false;
        _submitting = false;
        _error = null;
      });
    }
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
      await ref
          .read(projectsProvider.notifier)
          .createProject(name: name, packageName: pkg);
      _closeMenu();
      if (mounted) {
        context.go('/project');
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

  Widget _buildDropdownOverlay(BuildContext context) {
    final c = context.ssColors;
    final isDark = context.ssIsDark;
    final repo = ref.read(repositoryProvider);
    final projects = ref.watch(projectsProvider);
    final current = ref.watch(currentProjectProvider);
    final showInlineForm = _creating || projects.isEmpty;

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): _closeMenu,
      },
      child: Focus(
        autofocus: !showInlineForm,
        child: Stack(
          children: <Widget>[
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: _closeMenu,
                child: const SizedBox.expand(),
              ),
            ),
            CompositedTransformFollower(
              link: _layerLink,
              showWhenUnlinked: false,
              targetAnchor: Alignment.bottomLeft,
              followerAnchor: Alignment.topLeft,
              offset: const Offset(0, 6),
              child: SizedBox(
                width: 194,
                child: Container(
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    color: c.popover,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: isDark
                          ? Colors.white.withValues(alpha: 0.12)
                          : c.border,
                      width: 0.75,
                    ),
                    boxShadow: <BoxShadow>[
                      BoxShadow(
                        color: Colors.black.withValues(
                          alpha: isDark ? 0.45 : 0.10,
                        ),
                        blurRadius: 24,
                        offset: const Offset(0, 8),
                      ),
                    ],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      if (projects.isNotEmpty)
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxHeight: 260),
                          child: SingleChildScrollView(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: <Widget>[
                                for (final proj in projects)
                                  _buildDropdownProjectRow(
                                    context: context,
                                    c: c,
                                    proj: proj,
                                    isCurrent: proj.id == current?.id,
                                    avatarPath: proj.avatarFile.isNotEmpty
                                        ? repo.paths.resolveProjectPath(
                                            proj.id,
                                            proj.avatarFile,
                                          )
                                        : null,
                                  ),
                              ],
                            ),
                          ),
                        ),
                      if (projects.isNotEmpty) ...<Widget>[
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: Divider(
                            height: 1,
                            thickness: 0.75,
                            color: context.ssDivider,
                          ),
                        ),
                      ],
                      if (showInlineForm)
                        _buildInlineCreateCard(
                          c: c,
                          canCancel: projects.isNotEmpty,
                        )
                      else
                        StoreShipPressable(
                          onTap: () => setState(() {
                            _creating = true;
                            _error = null;
                          }),
                          scaleDown: 1.0,
                          builder: (
                            BuildContext ctx,
                            bool hovered,
                            bool pressed,
                          ) {
                            return Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                color: hovered
                                    ? context.ssHoverBg
                                    : Colors.transparent,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Row(
                                children: <Widget>[
                                  Icon(
                                    LucideIcons.plus,
                                    size: 14,
                                    color: c.primary,
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    '新建项目',
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600,
                                      color: c.primary,
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                          child: const SizedBox.shrink(),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDropdownProjectRow({
    required BuildContext context,
    required ColorScheme c,
    required ProjectConfig proj,
    required bool isCurrent,
    required String? avatarPath,
  }) {
    final fullPkg = proj.packageName.isEmpty ? '未配置包名' : proj.packageName;
    final displayPkg = _middleEllipsis(fullPkg, maxChars: 28);
    Widget row = StoreShipPressable(
      onTap: () {
        ref.read(selectedProjectIdProvider.notifier).select(proj.id);
        _closeMenu();
      },
      scaleDown: 1.0,
      builder: (BuildContext ctx, bool hovered, bool pressed) {
        final bg = isCurrent
            ? c.primary.withValues(alpha: 0.08)
            : (hovered ? context.ssHoverBg : Colors.transparent);
        return Container(
          margin: const EdgeInsets.only(bottom: 2),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  ProjectLogoAvatar(
                    avatarPath: avatarPath,
                    size: 18,
                    radius: 5,
                    highlighted: isCurrent,
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      proj.name.isEmpty ? '未命名项目' : proj.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: c.foreground,
                      ),
                    ),
                  ),
                  if (isCurrent) ...<Widget>[
                    const SizedBox(width: 4),
                    Icon(
                      LucideIcons.check,
                      size: 13.5,
                      color: c.primary,
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 3),
              Text(
                displayPkg,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10.5,
                  color: c.mutedForeground,
                ),
              ),
            ],
          ),
        );
      },
      child: const SizedBox.shrink(),
    );

    if (displayPkg != fullPkg) {
      row = Tooltip(
        tooltip: TooltipContainer(
          child: Text(fullPkg, style: const TextStyle(fontSize: 12)),
        ).call,
        child: row,
      );
    }
    return row;
  }

  Widget _buildInlineCreateCard({
    required ColorScheme c,
    required bool canCancel,
  }) {
    return Container(
      padding: const EdgeInsets.all(9),
      decoration: BoxDecoration(
        color: c.primary.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(9),
        border: Border.all(
          color: c.primary.withValues(alpha: 0.35),
          width: 0.75,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          TextField(
            controller: _nameCtrl,
            autofocus: true,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: c.foreground,
            ),
            placeholder: const Text('项目名称', style: TextStyle(fontSize: 12)),
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
          ),
          const SizedBox(height: 5),
          TextField(
            controller: _pkgCtrl,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            style: StoreShipTokens.meta(c.foreground),
            placeholder: const Text(
              'Android 包名',
              style: TextStyle(fontSize: 11.5),
            ),
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
            onSubmitted: (_) => _submitting ? null : _submitCreate(),
          ),
          if (_error != null) ...<Widget>[
            const SizedBox(height: 6),
            Text(
              _error!,
              style: TextStyle(fontSize: 11, color: c.destructive),
            ),
          ],
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: <Widget>[
              if (canCancel) ...<Widget>[
                GhostButton(
                  size: ButtonSize.small,
                  density: ButtonDensity.compact,
                  onPressed: _submitting
                      ? null
                      : () => setState(() {
                            _creating = false;
                            _error = null;
                            _nameCtrl.clear();
                            _pkgCtrl.clear();
                          }),
                  child: const Text('取消', style: TextStyle(fontSize: 12)),
                ),
                const SizedBox(width: 6),
              ],
              PrimaryButton(
                size: ButtonSize.small,
                density: ButtonDensity.compact,
                onPressed: _submitting ? null : _submitCreate,
                child: Text(
                  _submitting ? '创建中...' : '创建',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.ssColors;
    final isDark = context.ssIsDark;
    final current = widget.current;
    final hasProject = current != null;
    final fullPkg = hasProject
        ? (current.packageName.isEmpty ? '未配置包名' : current.packageName)
        : '添加 Android 应用';
    final displayPkg = _middleEllipsis(fullPkg, maxChars: 28);
    final avatarPath = hasProject && current.avatarFile.isNotEmpty
        ? ref
            .read(repositoryProvider)
            .paths
            .resolveProjectPath(current.id, current.avatarFile)
        : null;

    Widget trigger = CompositedTransformTarget(
      link: _layerLink,
      child: OverlayPortal(
        controller: _portalCtrl,
        overlayChildBuilder: _buildDropdownOverlay,
        child: StoreShipPressable(
          onTap: widget.disabled ? null : _toggleMenu,
          scaleDown: 1.0,
          builder: (BuildContext context, bool hovered, bool pressed) {
            final active = hovered || _portalCtrl.isShowing;
            return Opacity(
              opacity: widget.disabled ? 0.6 : 1,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: c.card,
                  borderRadius:
                      BorderRadius.circular(StoreShipTokens.radiusSm),
                  border: Border.all(
                    color: _portalCtrl.isShowing
                        ? c.primary.withValues(alpha: 0.45)
                        : (active
                            ? (isDark
                                ? Colors.white.withValues(alpha: 0.16)
                                : Colors.black.withValues(alpha: 0.14))
                            : c.border),
                    width: 0.75,
                  ),
                  boxShadow: isDark
                      ? null
                      : <BoxShadow>[
                          BoxShadow(
                            color: Colors.black
                                .withValues(alpha: active ? 0.045 : 0.02),
                            blurRadius: 6,
                            offset: const Offset(0, 1),
                          ),
                        ],
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        ProjectLogoAvatar(
                          avatarPath: avatarPath,
                          size: 18,
                          radius: 5,
                          fallbackIcon:
                              hasProject ? LucideIcons.box : LucideIcons.plus,
                          highlighted: hasProject,
                        ),
                        const SizedBox(width: 7),
                        Expanded(
                          child: Text(
                            hasProject
                                ? (current.name.isEmpty
                                    ? '未命名项目'
                                    : current.name)
                                : '创建第一个项目',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: c.foreground,
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        Icon(
                          LucideIcons.chevronsUpDown,
                          size: 13,
                          color: c.mutedForeground,
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      displayPkg,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 10.5,
                        color: c.mutedForeground,
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
          child: const SizedBox.shrink(),
        ),
      ),
    );

    if (displayPkg != fullPkg) {
      trigger = Tooltip(
        tooltip: TooltipContainer(
          child: Text(fullPkg, style: const TextStyle(fontSize: 12)),
        ).call,
        child: trigger,
      );
    }

    return trigger;
  }
}

class _SidebarItem extends StatelessWidget {
  const _SidebarItem({
    required this.item,
    required this.selected,
    required this.onTap,
  });

  final _NavItem item;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.ssColors;
    final isDark = context.ssIsDark;

    return StoreShipPressable(
      onTap: onTap,
      scaleDown: 1.0,
      builder: (BuildContext context, bool hovered, bool pressed) {
        final selectedBg =
            isDark ? Colors.white.withValues(alpha: 0.09) : c.card;
        final bg = selected
            ? selectedBg
            : (hovered ? context.ssHoverBg : Colors.transparent);

        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(9),
            boxShadow: selected && !isDark
                ? <BoxShadow>[
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.04),
                      blurRadius: 6,
                      offset: const Offset(0, 1),
                    ),
                  ]
                : null,
          ),
          child: Row(
            children: <Widget>[
              Icon(
                item.icon,
                size: 15.5,
                color: selected ? c.primary : c.mutedForeground,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  item.label,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    color: selected ? c.foreground : c.mutedForeground,
                  ),
                ),
              ),
              if (item.badgeCount > 0)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 1.5,
                  ),
                  decoration: BoxDecoration(
                    color: c.destructive.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '${item.badgeCount}',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: c.destructive,
                      fontFeatures: StoreShipTokens.tabularNums,
                    ),
                  ),
                )
              else if (item.showWarningDot)
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: context.ssAmber,
                    shape: BoxShape.circle,
                  ),
                ),
            ],
          ),
        );
      },
      child: const SizedBox.shrink(),
    );
  }
}
