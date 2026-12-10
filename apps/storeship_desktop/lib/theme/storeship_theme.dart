import 'package:nx_base/nx_base.dart';

/// Refined neutral + precision accent theme over `shadcn_flutter`, directly
/// adopting Cairn's calm desktop aesthetic:
/// - Light mode: warm alabaster (`#F6F6F3`) canvas, inset sidebar (`#F0F0EC`),
///   crisp white cards (`#FFFFFF`) with hairline borders (`#E6E6E0`).
/// - Dark mode: deep obsidian (`#0B0C0E`) canvas, inset sidebar (`#0F1013`),
///   elevated charcoal cards (`#14161A`) with delicate luminous borders.
final class StoreShipTheme {
  StoreShipTheme._();

  static const ColorScheme lightScheme = ColorScheme(
    brightness: Brightness.light,
    background: Color(0xFFF6F6F3),
    foreground: Color(0xFF141518),
    card: Color(0xFFFFFFFF),
    cardForeground: Color(0xFF141518),
    popover: Color(0xFFFFFFFF),
    popoverForeground: Color(0xFF141518),
    primary: Color(0xFF0F766E),
    primaryForeground: Color(0xFFFFFFFF),
    secondary: Color(0xFFEFEFEB),
    secondaryForeground: Color(0xFF141518),
    muted: Color(0xFFEFEFEB),
    mutedForeground: Color(0xFF6B707A),
    accent: Color(0xFFE9E9E4),
    accentForeground: Color(0xFF141518),
    destructive: Color(0xFFDC2626),
    destructiveForeground: Color(0xFFFFFFFF),
    border: Color(0xFFE6E6E0),
    input: Color(0xFFDDDDD6),
    ring: Color(0xFF0F766E),
    chart1: Color(0xFF2563EB),
    chart2: Color(0xFF0D9488),
    chart3: Color(0xFFD97706),
    chart4: Color(0xFF4F46E5),
    chart5: Color(0xFFE11D48),
  );

  static const ColorScheme darkScheme = ColorScheme(
    brightness: Brightness.dark,
    background: Color(0xFF0B0C0E),
    foreground: Color(0xFFF2F3F5),
    card: Color(0xFF14161A),
    cardForeground: Color(0xFFF2F3F5),
    popover: Color(0xFF181A1F),
    popoverForeground: Color(0xFFF2F3F5),
    primary: Color(0xFF2DD4BF),
    primaryForeground: Color(0xFF0B0C0E),
    secondary: Color(0xFF1C1F24),
    secondaryForeground: Color(0xFFF2F3F5),
    muted: Color(0xFF1A1D22),
    mutedForeground: Color(0xFF8C929D),
    accent: Color(0xFF22262D),
    accentForeground: Color(0xFFF2F3F5),
    destructive: Color(0xFFF87171),
    destructiveForeground: Color(0xFF0B0C0E),
    border: Color(0x16FFFFFF),
    input: Color(0x22FFFFFF),
    ring: Color(0xFF2DD4BF),
    chart1: Color(0xFF60A5FA),
    chart2: Color(0xFF34D399),
    chart3: Color(0xFFFBBF24),
    chart4: Color(0xFF818CF8),
    chart5: Color(0xFFFB7185),
  );

  static ThemeData light() => NxTheme.light(
        colorScheme: lightScheme,
        radius: 0.75,
      );

  static ThemeData dark() => NxTheme.dark(
        colorScheme: darkScheme,
        radius: 0.75,
      );
}

/// Convenience semantic accessors matching Cairn's palette helpers.
extension StoreShipThemeX on BuildContext {
  ColorScheme get ssColors => Theme.of(this).colorScheme;
  bool get ssIsDark => Theme.of(this).brightness == Brightness.dark;

  Color get ssSidebarBg =>
      ssIsDark ? const Color(0xFF0F1013) : const Color(0xFFF0F0EC);

  Color get ssHoverBg => ssIsDark
      ? Colors.white.withValues(alpha: 0.045)
      : Colors.black.withValues(alpha: 0.032);

  Color get ssDivider => ssIsDark
      ? Colors.white.withValues(alpha: 0.07)
      : Colors.black.withValues(alpha: 0.06);

  Color get ssEmerald =>
      ssIsDark ? const Color(0xFF34D399) : const Color(0xFF0D9488);

  Color get ssAmber =>
      ssIsDark ? const Color(0xFFFBBF24) : const Color(0xFFD97706);

  Color get ssBlue =>
      ssIsDark ? const Color(0xFF60A5FA) : const Color(0xFF2563EB);
}

/// Shared geometry, motion, and typography tokens matching Cairn.
final class StoreShipTokens {
  StoreShipTokens._();

  static const double radiusSm = 10;
  static const double radiusMd = 14;
  static const double radiusLg = 20;

  static const double spaceXs = 6;
  static const double spaceSm = 10;
  static const double spaceMd = 16;
  static const double spaceLg = 24;
  static const double spaceXl = 32;

  static const Duration fast = Duration(milliseconds: 140);
  static const Duration medium = Duration(milliseconds: 220);
  static const Curve easeOut = Curves.easeOutCubic;

  static const List<FontFeature> tabularNums = <FontFeature>[
    FontFeature.tabularFigures(),
  ];

  static TextStyle pageTitle(Color color) => TextStyle(
        fontSize: 26,
        height: 1.2,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.7,
        color: color,
      );

  static TextStyle sectionTitle(Color color) => TextStyle(
        fontSize: 12.5,
        height: 1.3,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.1,
        color: color,
      );

  static TextStyle cardTitle(Color color) => TextStyle(
        fontSize: 15,
        height: 1.3,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.2,
        color: color,
      );

  static TextStyle body(Color color) => TextStyle(
        fontSize: 13.5,
        height: 1.45,
        fontWeight: FontWeight.w400,
        color: color,
      );

  static TextStyle meta(Color color) => TextStyle(
        fontSize: 12,
        height: 1.35,
        fontWeight: FontWeight.w500,
        color: color,
        fontFeatures: tabularNums,
      );
}
