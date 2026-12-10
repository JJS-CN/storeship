import 'dart:io';

import 'package:path/path.dart' as p;

import '../domain/online_status.dart';
import '../domain/project_config.dart';
import '../domain/release_record.dart';
import 'storeship_paths.dart';
import 'yaml_io.dart';

/// Persists global settings, projects, releases, and ephemeral runtime caches.
class ProjectRepository {
  ProjectRepository({StoreShipPaths? paths})
      : paths = paths ?? StoreShipPaths() {
    this.paths.migrateLegacyRootIfNeeded();
  }

  final StoreShipPaths paths;

  // ---------------------------------------------------------------------------
  // Global settings
  // ---------------------------------------------------------------------------

  AppSettings loadSettings() {
    final map = readYamlMapSync(paths.settingsFile);
    if (map == null) return const AppSettings();
    return AppSettings.fromJson(map);
  }

  Future<void> saveSettings(AppSettings settings) async {
    await writeYamlMapAtomic(paths.settingsFile, settings.toJson());
  }

  // ---------------------------------------------------------------------------
  // Projects
  // ---------------------------------------------------------------------------

  List<ProjectConfig> listProjects() {
    final root = Directory(paths.projectsDir);
    if (!root.existsSync()) return const <ProjectConfig>[];
    final result = <ProjectConfig>[];
    for (final entity in root.listSync().whereType<Directory>()) {
      final configFile = p.join(entity.path, 'project.yaml');
      try {
        final map = readYamlMapSync(configFile);
        if (map != null) {
          result.add(ProjectConfig.fromJson(map));
        }
      } catch (_) {
        // Skip corrupted project directories without crashing the whole app.
      }
    }
    result.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return result;
  }

  ProjectConfig? getProject(String projectId) {
    final map = readYamlMapSync(paths.projectConfigFile(projectId));
    if (map == null) return null;
    return ProjectConfig.fromJson(map);
  }

  /// Finds a project by exact id, exact packageName, or case-insensitive name.
  ProjectConfig? findProject(String query) {
    final all = listProjects();
    for (final proj in all) {
      if (proj.id == query) return proj;
    }
    for (final proj in all) {
      if (proj.packageName == query) return proj;
    }
    final lower = query.toLowerCase();
    for (final proj in all) {
      if (proj.name.toLowerCase() == lower) return proj;
    }
    return null;
  }

  Future<void> saveProject(ProjectConfig project) async {
    await writeYamlMapAtomic(
      paths.projectConfigFile(project.id),
      project.toJson(),
    );
  }

  Future<void> deleteProject(String projectId) async {
    final dir = Directory(paths.projectDir(projectId));
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  }

  /// Copies an external file into `projects/<id>/assets/` and returns its
  /// project-relative POSIX path (e.g. `assets/release.jks`).
  Future<String> importProjectAsset(
    String projectId,
    String sourceFilePath, {
    String? targetBaseName,
  }) async {
    final src = File(sourceFilePath);
    if (!await src.exists()) {
      throw FileSystemException('Asset source file not found', sourceFilePath);
    }
    final assetsDir = Directory(paths.projectAssetsDir(projectId));
    await assetsDir.create(recursive: true);
    final ext = p.extension(sourceFilePath);
    final fileName = (targetBaseName != null && targetBaseName.isNotEmpty)
        ? '$targetBaseName$ext'
        : p.basename(sourceFilePath);
    final dst = File(p.join(assetsDir.path, fileName));
    if (p.normalize(src.path) != p.normalize(dst.path)) {
      await src.copy(dst.path);
    }
    return p.posix.join('assets', fileName);
  }

  /// Copies [sourceImagePath] into `projects/<id>/assets/avatar<ext>`,
  /// updates `avatarFile` on [project], and persists `project.yaml`.
  Future<ProjectConfig> saveProjectAvatar(
    ProjectConfig project,
    String sourceImagePath,
  ) async {
    final rel = await importProjectAsset(
      project.id,
      sourceImagePath,
      targetBaseName: 'avatar',
    );
    final updated = project.copyWith(avatarFile: rel);
    await saveProject(updated);
    return updated;
  }

  /// Returns `true` if [project] already has an existing local avatar file.
  bool hasValidAvatar(ProjectConfig project) {
    if (project.avatarFile.isEmpty) return false;
    final abs = paths.resolveProjectPath(project.id, project.avatarFile);
    return File(abs).existsSync();
  }

  /// Backfills `avatarFile` from the latest release's extracted APK icon for
  /// existing projects that do not yet have a saved avatar.
  /// Returns `true` if at least one project was updated.
  Future<bool> backfillMissingAvatars() async {
    var updatedAny = false;
    for (final project in listProjects()) {
      if (hasValidAvatar(project)) continue;
      final releases = listReleases(project.id);
      for (final r in releases) {
        if (r.apk.iconFile.isEmpty) continue;
        final iconAbs =
            paths.resolveReleasePath(project.id, r.versionCode, r.apk.iconFile);
        if (await File(iconAbs).exists()) {
          await saveProjectAvatar(project, iconAbs);
          updatedAny = true;
          break;
        }
      }
    }
    return updatedAny;
  }

  // ---------------------------------------------------------------------------
  // Releases
  // ---------------------------------------------------------------------------

  List<ReleaseRecord> listReleases(String projectId) {
    final root = Directory(paths.releasesDir(projectId));
    if (!root.existsSync()) return const <ReleaseRecord>[];
    final releases = <ReleaseRecord>[];
    for (final entity in root.listSync().whereType<Directory>()) {
      final filePath = p.join(entity.path, 'release.yaml');
      try {
        final map = readYamlMapSync(filePath);
        if (map != null) {
          releases.add(ReleaseRecord.fromJson(map));
        }
      } catch (_) {
        // Ignore broken release records.
      }
    }
    releases.sort((a, b) => b.versionCode.compareTo(a.versionCode));
    return releases;
  }

  ReleaseRecord? getRelease(String projectId, int versionCode) {
    final map = readYamlMapSync(paths.releaseFile(projectId, versionCode));
    if (map == null) return null;
    return ReleaseRecord.fromJson(map);
  }

  Future<void> saveRelease(String projectId, ReleaseRecord release) async {
    await writeYamlMapAtomic(
      paths.releaseFile(projectId, release.versionCode),
      release.toJson(),
    );
  }

  /// Imports screenshot files into `releases/<versionCode>/screenshots/` and
  /// returns their release-relative POSIX paths.
  Future<List<String>> importScreenshots(
    String projectId,
    int versionCode,
    List<String> sourcePaths,
  ) async {
    final dir = Directory(paths.releaseScreenshotsDir(projectId, versionCode));
    await dir.create(recursive: true);
    final relativePaths = <String>[];
    for (var i = 0; i < sourcePaths.length; i++) {
      final src = File(sourcePaths[i]);
      if (!await src.exists()) continue;
      final ext = p.extension(src.path).isEmpty ? '.png' : p.extension(src.path);
      final name =
          'shot_${(i + 1).toString().padLeft(2, '0')}_${DateTime.now().millisecondsSinceEpoch}$ext';
      final dst = File(p.join(dir.path, name));
      await src.copy(dst.path);
      relativePaths.add(p.posix.join('screenshots', name));
    }
    return relativePaths;
  }

  /// Removes heavy APK artifacts and default exports for a specific release
  /// while preserving release metadata, notes, and screenshots.
  Future<void> cleanReleaseArtifacts(String projectId, int versionCode) async {
    for (final dirPath in <String>[
      paths.releaseArtifactsDir(projectId, versionCode),
      paths.releaseExportsDir(projectId, versionCode),
    ]) {
      final dir = Directory(dirPath);
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    }
  }

  /// Calculates total bytes occupied by APK artifacts (`artifacts/` and
  /// release-local `exports/`) across all projects and releases.
  Future<int> calculateApkCacheBytes() async {
    var total = 0;
    for (final dir in _allApkCacheDirs()) {
      total += await _directorySizeBytes(dir);
    }
    return total;
  }

  /// Cleans all heavy APK artifacts (`artifacts/` and release-local `exports/`)
  /// across every project while keeping all configs, keystores, and release
  /// history intact. Returns total bytes freed.
  Future<int> cleanAllApkCaches() async {
    var freed = 0;
    for (final dir in _allApkCacheDirs()) {
      freed += await _directorySizeBytes(dir);
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    }
    return freed;
  }

  List<Directory> _allApkCacheDirs() {
    final projectsRoot = Directory(paths.projectsDir);
    if (!projectsRoot.existsSync()) return const <Directory>[];
    final dirs = <Directory>[];
    for (final projDir in projectsRoot.listSync().whereType<Directory>()) {
      final releasesDir = Directory(p.join(projDir.path, 'releases'));
      if (!releasesDir.existsSync()) continue;
      for (final relDir in releasesDir.listSync().whereType<Directory>()) {
        for (final sub in const <String>['artifacts', 'exports']) {
          final candidate = Directory(p.join(relDir.path, sub));
          if (candidate.existsSync()) {
            dirs.add(candidate);
          }
        }
      }
    }
    return dirs;
  }

  Future<int> _directorySizeBytes(Directory dir) async {
    if (!await dir.exists()) return 0;
    var sum = 0;
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is File) {
        try {
          sum += await entity.length();
        } catch (_) {
          // ignore unreadable/vanished file
        }
      }
    }
    return sum;
  }

  // ---------------------------------------------------------------------------
  // Runtime cache (tokens + online status snapshots)
  // ---------------------------------------------------------------------------

  RuntimeCache loadRuntimeCache(String projectId) {
    final map = readJsonMapSync(paths.runtimeCacheFile(projectId));
    if (map == null) return const RuntimeCache();
    return RuntimeCache.fromJson(map);
  }

  Future<void> saveRuntimeCache(String projectId, RuntimeCache cache) async {
    await writeJsonMapAtomic(paths.runtimeCacheFile(projectId), cache.toJson());
  }

  Future<void> saveChannelToken(
    String projectId,
    String channelId,
    ChannelTokenCache token,
  ) async {
    final current = loadRuntimeCache(projectId);
    await saveRuntimeCache(projectId, current.withToken(channelId, token));
  }

  Future<void> saveOnlineStatus(
    String projectId,
    OnlineStatusSnapshot snapshot,
  ) async {
    final current = loadRuntimeCache(projectId);
    await saveRuntimeCache(projectId, current.withOnlineStatus(snapshot));
  }
}
