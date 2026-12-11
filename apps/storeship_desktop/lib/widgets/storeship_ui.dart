import 'dart:io';

import 'package:flutter/services.dart';
import 'package:nx_base/nx_base.dart';

import '../theme/storeship_theme.dart';

/// Opens a local directory or file in macOS Finder / Windows Explorer / Linux.
Future<void> revealInFileManager(String path) async {
  if (path.isEmpty) return;
  try {
    if (Platform.isMacOS) {
      await Process.run('open', <String>[path]);
    } else if (Platform.isWindows) {
      await Process.run('explorer', <String>[path]);
    } else {
      await Process.run('xdg-open', <String>[path]);
    }
  } catch (e) {
    NxToast.error('无法打开目录: $e');
  }
}

/// Tactile press & hover wrapper matching Cairn's `CairnPressable`.
class StoreShipPressable extends StatefulWidget {
  const StoreShipPressable({
    super.key,
    required this.child,
    this.onTap,
    this.scaleDown = 0.985,
    this.haptic = false,
    this.builder,
  });

  final Widget child;
  final VoidCallback? onTap;
  final double scaleDown;
  final bool haptic;
  final Widget Function(BuildContext context, bool hovered, bool pressed)?
      builder;

  @override
  State<StoreShipPressable> createState() => _StoreShipPressableState();
}

class _StoreShipPressableState extends State<StoreShipPressable> {
  bool _pressed = false;
  bool _hovered = false;

  void _setPressed(bool v) {
    if (_pressed == v) return;
    setState(() => _pressed = v);
  }

  void _setHovered(bool v) {
    if (_hovered == v) return;
    setState(() => _hovered = v);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    final content = widget.builder != null
        ? widget.builder!(context, _hovered && enabled, _pressed && enabled)
        : widget.child;

    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: enabled ? (_) => _setHovered(true) : null,
      onExit: enabled ? (_) => _setHovered(false) : null,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: enabled ? (_) => _setPressed(true) : null,
        onTapUp: enabled ? (_) => _setPressed(false) : null,
        onTapCancel: () => _setPressed(false),
        onTap: !enabled
            ? null
            : () {
                if (widget.haptic) {
                  HapticFeedback.selectionClick();
                }
                widget.onTap!();
              },
        child: AnimatedScale(
          scale: _pressed ? widget.scaleDown : 1.0,
          duration: StoreShipTokens.fast,
          curve: StoreShipTokens.easeOut,
          child: content,
        ),
      ),
    );
  }
}

/// Layered neutral surface card matching Cairn's `CairnSurface`.
class StoreShipSurface extends StatelessWidget {
  const StoreShipSurface({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(18),
    this.radius = StoreShipTokens.radiusMd,
    this.color,
    this.borderColor,
    this.showShadow = true,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;
  final Color? color;
  final Color? borderColor;
  final bool showShadow;

  @override
  Widget build(BuildContext context) {
    final c = context.ssColors;
    final isDark = context.ssIsDark;
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: color ?? c.card,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(
          color: borderColor ?? c.border,
          width: 0.75,
        ),
        boxShadow: isDark || !showShadow
            ? null
            : <BoxShadow>[
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.025),
                  blurRadius: 10,
                  offset: const Offset(0, 2),
                ),
              ],
      ),
      child: child,
    );
  }
}

/// Interactive surface with Cairn hover border emphasis & spring press feel.
class StoreShipInteractiveSurface extends StatelessWidget {
  const StoreShipInteractiveSurface({
    super.key,
    required this.child,
    required this.onTap,
    this.padding = const EdgeInsets.all(16),
    this.radius = StoreShipTokens.radiusMd,
    this.color,
    this.borderColor,
  });

  final Widget child;
  final VoidCallback? onTap;
  final EdgeInsetsGeometry padding;
  final double radius;
  final Color? color;
  final Color? borderColor;

  @override
  Widget build(BuildContext context) {
    final c = context.ssColors;
    final isDark = context.ssIsDark;

    return StoreShipPressable(
      onTap: onTap,
      builder: (BuildContext context, bool hovered, bool pressed) {
        final effectiveBorder = borderColor ??
            (hovered
                ? (isDark
                    ? Colors.white.withValues(alpha: 0.16)
                    : Colors.black.withValues(alpha: 0.14))
                : c.border);

        return AnimatedContainer(
          duration: StoreShipTokens.fast,
          curve: StoreShipTokens.easeOut,
          padding: padding,
          decoration: BoxDecoration(
            color: color ?? c.card,
            borderRadius: BorderRadius.circular(radius),
            border: Border.all(
              color: effectiveBorder,
              width: 0.75,
            ),
            boxShadow: isDark
                ? null
                : <BoxShadow>[
                    BoxShadow(
                      color: Colors.black
                          .withValues(alpha: hovered ? 0.045 : 0.022),
                      blurRadius: hovered ? 16 : 10,
                      offset: Offset(0, hovered ? 4 : 2),
                    ),
                  ],
          ),
          child: child,
        );
      },
      child: child,
    );
  }
}

/// Compact section header matching Cairn's `CairnSectionHeader`.
class StoreShipSectionHeader extends StatelessWidget {
  const StoreShipSectionHeader({
    super.key,
    required this.title,
    this.trailing,
  });

  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final c = context.ssColors;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10, left: 2, right: 2),
      child: Row(
        children: <Widget>[
          Text(
            title,
            style: StoreShipTokens.sectionTitle(c.mutedForeground),
          ),
          const Spacer(),
          if (trailing != null) trailing!,
        ],
      ),
    );
  }
}

/// Semantic tone for status badges and pills.
enum BadgeTone {
  neutral,
  primary,
  success,
  warning,
  danger,
}

/// Compact pill badge used across StoreShip pages.
class StatusPill extends StatelessWidget {
  const StatusPill({
    super.key,
    required this.label,
    this.tone = BadgeTone.neutral,
    this.icon,
  });

  final String label;
  final BadgeTone tone;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final cs = context.ssColors;
    final (Color fg, Color bg) = switch (tone) {
      BadgeTone.neutral => (cs.mutedForeground, cs.muted),
      BadgeTone.primary => (cs.primary, cs.primary.withValues(alpha: 0.12)),
      BadgeTone.success => (
          context.ssEmerald,
          context.ssEmerald.withValues(alpha: 0.12),
        ),
      BadgeTone.warning => (
          context.ssAmber,
          context.ssAmber.withValues(alpha: 0.14),
        ),
      BadgeTone.danger => (
          cs.destructive,
          cs.destructive.withValues(alpha: 0.12),
        ),
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (icon != null) ...<Widget>[
            Icon(icon, size: 12, color: fg),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: fg,
              fontFeatures: StoreShipTokens.tabularNums,
            ),
          ),
        ],
      ),
    );
  }
}

/// Smooth vertical collapse/expand container using `AnimatedSize` + fade.
class SmoothCollapsible extends StatelessWidget {
  const SmoothCollapsible({
    super.key,
    required this.expanded,
    required this.child,
    this.duration = const Duration(milliseconds: 200),
  });

  final bool expanded;
  final Widget child;
  final Duration duration;

  @override
  Widget build(BuildContext context) {
    return ClipRect(
      child: AnimatedSize(
        duration: duration,
        curve: StoreShipTokens.easeOut,
        alignment: Alignment.topCenter,
        child: expanded
            ? child
            : const SizedBox(width: double.infinity, height: 0),
      ),
    );
  }
}

/// macOS-style sliding segmented control with a single animated highlight pill
/// (crisp contrast in both light and dark themes, zero cross-fade flicker).
class SegmentedTabBar<T> extends StatelessWidget {
  const SegmentedTabBar({
    super.key,
    required this.value,
    required this.items,
    required this.onChanged,
  });

  final T value;
  final List<SegmentedTabItem<T>> items;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final cs = context.ssColors;
    final isDark = context.ssIsDark;
    final activeIndex =
        items.indexWhere((SegmentedTabItem<T> i) => i.value == value);
    final safeIndex = activeIndex < 0 ? 0 : activeIndex;
    final count = items.length;
    if (count == 0) return const SizedBox.shrink();

    final alignX = count == 1 ? 0.0 : -1.0 + (2.0 * safeIndex / (count - 1));
    final trackColor = isDark ? const Color(0xFF14171C) : const Color(0xFFE7E7E1);
    final thumbColor = isDark ? const Color(0xFF282D36) : cs.card;

    return Container(
      height: 34,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: trackColor,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.08)
              : Colors.black.withValues(alpha: 0.06),
          width: 0.75,
        ),
      ),
      child: IntrinsicWidth(
        child: Stack(
          children: <Widget>[
            Positioned.fill(
              child: AnimatedAlign(
                duration: const Duration(milliseconds: 200),
                curve: StoreShipTokens.easeOut,
                alignment: Alignment(alignX, 0),
                child: FractionallySizedBox(
                  widthFactor: 1 / count,
                  heightFactor: 1,
                  child: Container(
                    decoration: BoxDecoration(
                      color: thumbColor,
                      borderRadius: BorderRadius.circular(7),
                      border: Border.all(
                        color: isDark
                            ? Colors.white.withValues(alpha: 0.14)
                            : Colors.black.withValues(alpha: 0.06),
                        width: 0.75,
                      ),
                      boxShadow: <BoxShadow>[
                        BoxShadow(
                          color: Colors.black.withValues(
                            alpha: isDark ? 0.35 : 0.08,
                          ),
                          blurRadius: 6,
                          offset: const Offset(0, 1.5),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                for (final item in items)
                  Expanded(
                    child: MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () {
                          if (item.value != value) {
                            onChanged(item.value);
                          }
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          alignment: Alignment.center,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: <Widget>[
                              if (item.icon != null) ...<Widget>[
                                Icon(
                                  item.icon,
                                  size: 13.5,
                                  color: item.value == value
                                      ? cs.primary
                                      : cs.mutedForeground,
                                ),
                                const SizedBox(width: 5),
                              ],
                              Text(
                                item.label,
                                maxLines: 1,
                                softWrap: false,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: item.value == value
                                      ? FontWeight.w600
                                      : FontWeight.w500,
                                  color: item.value == value
                                      ? cs.foreground
                                      : cs.mutedForeground,
                                ),
                              ),
                              if (item.badge != null) ...<Widget>[
                                const SizedBox(width: 5),
                                item.badge!,
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class SegmentedTabItem<T> {
  const SegmentedTabItem({
    required this.value,
    required this.label,
    this.icon,
    this.badge,
  });

  final T value;
  final String label;
  final IconData? icon;
  final Widget? badge;
}

/// Consistent labeled field wrapper for forms.
class LabeledField extends StatelessWidget {
  const LabeledField({
    super.key,
    required this.label,
    this.hint,
    required this.child,
  });

  final String label;
  final String? hint;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final cs = context.ssColors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
                color: cs.foreground,
              ),
            ),
            if (hint != null) ...<Widget>[
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  hint!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, color: cs.mutedForeground),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 6),
        child,
      ],
    );
  }
}

/// Rounded project logo avatar; falls back to a calm icon tile when no logo
/// has been saved yet.
class ProjectLogoAvatar extends StatelessWidget {
  const ProjectLogoAvatar({
    super.key,
    this.avatarPath,
    this.size = 28,
    this.radius = 7,
    this.fallbackIcon = LucideIcons.box,
    this.highlighted = true,
  });

  final String? avatarPath;
  final double size;
  final double radius;
  final IconData fallbackIcon;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final c = context.ssColors;
    final path = avatarPath?.trim() ?? '';
    final hasFile = path.isNotEmpty && File(path).existsSync();

    if (hasFile) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: Image.file(
          File(path),
          width: size,
          height: size,
          fit: BoxFit.cover,
          errorBuilder: (_, __, ___) => _fallback(c),
        ),
      );
    }
    return _fallback(c);
  }

  Widget _fallback(ColorScheme c) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: highlighted ? c.primary.withValues(alpha: 0.12) : c.muted,
        borderRadius: BorderRadius.circular(radius),
      ),
      alignment: Alignment.center,
      child: Icon(
        fallbackIcon,
        size: size * 0.5,
        color: highlighted ? c.primary : c.mutedForeground,
      ),
    );
  }
}

/// Empty state card when no project is created yet.
class EmptyProjectView extends StatelessWidget {
  const EmptyProjectView({
    super.key,
    required this.onCreate,
  });

  final VoidCallback onCreate;

  @override
  Widget build(BuildContext context) {
    final cs = context.ssColors;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: StoreShipSurface(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: cs.primary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                alignment: Alignment.center,
                child: Icon(
                  LucideIcons.packageCheck,
                  color: cs.primary,
                  size: 24,
                ),
              ),
              const SizedBox(height: 16),
              Text(
                '欢迎使用 StoreShip',
                style: StoreShipTokens.cardTitle(cs.foreground).copyWith(
                  fontSize: 18,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '创建一个 Android 应用项目，配置签名与渠道凭据后，即可一键打渠道包或同步发布至各大应用市场。',
                textAlign: TextAlign.center,
                style: StoreShipTokens.body(cs.mutedForeground),
              ),
              const SizedBox(height: 20),
              PrimaryButton(
                onPressed: onCreate,
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(LucideIcons.plus, size: 15),
                    SizedBox(width: 6),
                    Text('创建第一个项目'),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
