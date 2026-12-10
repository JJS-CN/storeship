import 'dart:math' as math;

import 'package:nx_base/nx_base.dart';
import 'package:storeship_core/storeship_core.dart';

import '../pages/project_config_page.dart';
import '../pages/publish_workbench_page.dart';
import '../pages/releases_page.dart';
import '../pages/system_settings_page.dart';
import '../state/storeship_providers.dart';
import '../theme/storeship_theme.dart';
import '../widgets/project_manager_dialog.dart';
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
  Widget build(BuildContext context) {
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

/// Compact dropdown-like project selector styled with Cairn surface elevation.
class _ProjectSwitcherButton extends ConsumerWidget {
  const _ProjectSwitcherButton({
    required this.projects,
    required this.current,
    required this.disabled,
  });

  final List<ProjectConfig> projects;
  final ProjectConfig? current;
  final bool disabled;

  Future<void> _openPicker(BuildContext context, WidgetRef ref) async {
    if (disabled) return;
    final created = await showProjectManagerDialog(
      context,
      initialCreating: projects.isEmpty,
    );
    if (created != null && context.mounted) {
      context.go('/project');
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.ssColors;
    final isDark = context.ssIsDark;
    final hasProject = current != null;

    return StoreShipPressable(
      onTap: disabled ? null : () => _openPicker(context, ref),
      scaleDown: 0.99,
      builder: (BuildContext context, bool hovered, bool pressed) {
        return Opacity(
          opacity: disabled ? 0.6 : 1,
          child: AnimatedContainer(
            duration: StoreShipTokens.fast,
            curve: StoreShipTokens.easeOut,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
            decoration: BoxDecoration(
              color: c.card,
              borderRadius: BorderRadius.circular(StoreShipTokens.radiusSm),
              border: Border.all(
                color: hovered
                    ? (isDark
                        ? Colors.white.withValues(alpha: 0.16)
                        : Colors.black.withValues(alpha: 0.14))
                    : c.border,
                width: 0.75,
              ),
              boxShadow: isDark
                  ? null
                  : <BoxShadow>[
                      BoxShadow(
                        color: Colors.black
                            .withValues(alpha: hovered ? 0.045 : 0.02),
                        blurRadius: 6,
                        offset: const Offset(0, 1),
                      ),
                    ],
            ),
            child: Row(
              children: <Widget>[
                ProjectLogoAvatar(
                  avatarPath: current != null && current!.avatarFile.isNotEmpty
                      ? ref
                          .read(repositoryProvider)
                          .paths
                          .resolveProjectPath(current!.id, current!.avatarFile)
                      : null,
                  size: 26,
                  radius: 7,
                  fallbackIcon:
                      hasProject ? LucideIcons.box : LucideIcons.plus,
                  highlighted: hasProject,
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        hasProject
                            ? (current!.name.isEmpty
                                ? '未命名项目'
                                : current!.name)
                            : '创建第一个项目',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: c.foreground,
                        ),
                      ),
                      Text(
                        hasProject
                            ? (current!.packageName.isEmpty
                                ? '未配置包名'
                                : current!.packageName)
                            : '添加 Android 应用',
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
                const SizedBox(width: 4),
                Icon(
                  LucideIcons.chevronsUpDown,
                  size: 13.5,
                  color: c.mutedForeground,
                ),
              ],
            ),
          ),
        );
      },
      child: const SizedBox.shrink(),
    );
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
