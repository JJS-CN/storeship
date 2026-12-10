import 'dart:io';

import 'package:path/path.dart' as p;

/// Cross-platform directory layout for StoreShip data shared by both Desktop
/// GUI and CLI.
///
/// Honors `STORESHIP_HOME` env variable when set; otherwise defaults to OS
/// standard application data directories:
/// - macOS: `~/Library/Application Support/StoreShip`
/// - Windows: `%APPDATA%\StoreShip`
/// - Linux: `${XDG_DATA_HOME:-~/.local/share}/storeship`
class StoreShipPaths {
  StoreShipPaths({String? rootDir})
      : _usesDefaultRoot = rootDir == null &&
            (Platform.environment['STORESHIP_HOME']?.trim().isEmpty ?? true),
        rootDir = rootDir ?? defaultRootDir();

  final bool _usesDefaultRoot;
  final String rootDir;

  static String defaultRootDir() {
    final envHome = Platform.environment['STORESHIP_HOME'];
    if (envHome != null && envHome.trim().isNotEmpty) {
      return envHome.trim();
    }
    if (Platform.isMacOS) {
      final home = Platform.environment['HOME'] ?? Directory.current.path;
      return p.join(home, 'Library', 'Application Support', 'StoreShip');
    }
    if (Platform.isWindows) {
      final appData = Platform.environment['APPDATA'] ??
          Platform.environment['USERPROFILE'] ??
          Directory.current.path;
      return p.join(appData, 'StoreShip');
    }
    final xdg = Platform.environment['XDG_DATA_HOME'];
    if (xdg != null && xdg.trim().isNotEmpty) {
      return p.join(xdg.trim(), 'storeship');
    }
    final home = Platform.environment['HOME'] ?? Directory.current.path;
    return p.join(home, '.local', 'share', 'storeship');
  }

  /// Legacy `~/.storeship` directory used before moving to OS standard paths.
  static String legacyRootDir() {
    final userHome = Platform.isWindows
        ? (Platform.environment['USERPROFILE'] ??
            Platform.environment['APPDATA'] ??
            Directory.current.path)
        : (Platform.environment['HOME'] ?? Directory.current.path);
    return p.join(userHome, '.storeship');
  }

  /// Migrates existing data from legacy `~/.storeship` to the standard app
  /// data directory once when using the default root and target does not exist.
  void migrateLegacyRootIfNeeded() {
    if (!_usesDefaultRoot) return;
    final legacyPath = legacyRootDir();
    if (p.equals(legacyPath, rootDir)) return;
    final legacyDir = Directory(legacyPath);
    final targetDir = Directory(rootDir);
    if (!legacyDir.existsSync() || targetDir.existsSync()) return;
    try {
      targetDir.parent.createSync(recursive: true);
      legacyDir.renameSync(rootDir);
    } catch (_) {
      // Cross-device fallback: copy recursively then remove legacy dir.
      try {
        _copyDirectorySync(legacyDir, targetDir);
        legacyDir.deleteSync(recursive: true);
      } catch (_) {
        // Non-fatal: keep legacy dir untouched if migration fails.
      }
    }
  }

  static void _copyDirectorySync(Directory src, Directory dst) {
    dst.createSync(recursive: true);
    for (final entity in src.listSync(followLinks: false)) {
      final name = p.basename(entity.path);
      final targetPath = p.join(dst.path, name);
      if (entity is File) {
        entity.copySync(targetPath);
      } else if (entity is Directory) {
        _copyDirectorySync(entity, Directory(targetPath));
      }
    }
  }

  String get settingsFile => p.join(rootDir, 'settings.yaml');
  String get projectsDir => p.join(rootDir, 'projects');

  String projectDir(String projectId) => p.join(projectsDir, projectId);
  String projectConfigFile(String projectId) =>
      p.join(projectDir(projectId), 'project.yaml');
  String projectAssetsDir(String projectId) =>
      p.join(projectDir(projectId), 'assets');
  String runtimeCacheFile(String projectId) =>
      p.join(projectDir(projectId), 'runtime_cache.json');

  String releasesDir(String projectId) =>
      p.join(projectDir(projectId), 'releases');
  String releaseDir(String projectId, int versionCode) =>
      p.join(releasesDir(projectId), versionCode.toString());
  String releaseFile(String projectId, int versionCode) =>
      p.join(releaseDir(projectId, versionCode), 'release.yaml');
  String releaseScreenshotsDir(String projectId, int versionCode) =>
      p.join(releaseDir(projectId, versionCode), 'screenshots');
  String releaseArtifactsDir(String projectId, int versionCode) =>
      p.join(releaseDir(projectId, versionCode), 'artifacts');
  String releaseExportsDir(String projectId, int versionCode) =>
      p.join(releaseDir(projectId, versionCode), 'exports');
  String releaseChannelsDir(String projectId, int versionCode) =>
      p.join(releaseArtifactsDir(projectId, versionCode), 'channels');
  String releaseLogosDir(String projectId, int versionCode) =>
      p.join(releaseArtifactsDir(projectId, versionCode), 'logos');

  /// Resolves a relative path stored in `project.yaml` against the project dir.
  /// If [storedPath] is already absolute, returns it unchanged.
  String resolveProjectPath(String projectId, String storedPath) {
    if (storedPath.isEmpty) return '';
    if (p.isAbsolute(storedPath)) return storedPath;
    return p.normalize(p.join(projectDir(projectId), storedPath));
  }

  /// Resolves a relative path stored in `release.yaml` against the release dir.
  /// If [storedPath] is already absolute, returns it unchanged.
  String resolveReleasePath(
    String projectId,
    int versionCode,
    String storedPath,
  ) {
    if (storedPath.isEmpty) return '';
    if (p.isAbsolute(storedPath)) return storedPath;
    return p.normalize(p.join(releaseDir(projectId, versionCode), storedPath));
  }
}
