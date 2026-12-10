import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../domain/project_config.dart';

/// Resolves platform-specific Android build tools and bundled/system Java
/// across macOS and Windows.
class ToolLocator {
  ToolLocator({
    this.settings = const AppSettings(),
    this.extraSearchRoots = const <String>[],
  });

  final AppSettings settings;
  final List<String> extraSearchRoots;

  String get _platformFolder => Platform.isWindows ? 'windows' : 'macos';

  String _exeName(String base) => Platform.isWindows ? '$base.exe' : base;

  /// Resolves the `java` executable path.
  ///
  /// Lookup order:
  /// 1. Explicit `settings.javaPath`
  /// 2. App-bundled full JRE inside `tools/<platform>/jre/`
  /// 3. `JAVA_HOME`
  /// 4. System `PATH`
  String? findJava() {
    if (settings.javaPath.isNotEmpty && File(settings.javaPath).existsSync()) {
      return settings.javaPath;
    }
    final bundled = _findBundledJava();
    if (bundled != null) return bundled;

    final javaHome = Platform.environment['JAVA_HOME'];
    if (javaHome != null && javaHome.isNotEmpty) {
      final candidate = p.join(javaHome, 'bin', _exeName('java'));
      if (File(candidate).existsSync()) return candidate;
    }
    return _findOnPath(_exeName('java'));
  }

  String? _findBundledJava() {
    final exe = _exeName('java');
    for (final root in _candidateToolRoots()) {
      final candidates = <String>[
        p.join(root, _platformFolder, 'jre', 'Contents', 'Home', 'bin', exe),
        p.join(root, _platformFolder, 'jre', 'bin', exe),
        p.join(root, 'jre', 'Contents', 'Home', 'bin', exe),
        p.join(root, 'jre', 'bin', exe),
      ];
      for (final candidate in candidates) {
        if (File(candidate).existsSync()) return candidate;
      }
    }
    return null;
  }

  /// Loads `tools/manifest.json` if present, returning recorded version strings.
  Map<String, String> loadManifest() {
    for (final root in _candidateToolRoots()) {
      final file = File(p.join(root, 'manifest.json'));
      if (!file.existsSync()) continue;
      try {
        final decoded = jsonDecode(file.readAsStringSync());
        if (decoded is Map) {
          return decoded.map(
            (Object? k, Object? v) => MapEntry(k.toString(), v?.toString() ?? ''),
          );
        }
      } catch (_) {
        // ignore corrupt manifest
      }
    }
    return const <String, String>{};
  }

  /// Resolves `aapt2` (macOS Mach-O or Windows `.exe`).
  String? findAapt2() => _findNativeBinary('aapt2');

  /// Resolves `zipalign` (macOS Mach-O or Windows `.exe`).
  String? findZipalign() => _findNativeBinary('zipalign');

  /// Resolves `apksigner.jar` (cross-platform via Java).
  String? findApkSignerJar() => _findJar('apksigner.jar', sdkSubPath: 'lib');

  /// Resolves `VasDolly.jar` (cross-platform via Java).
  String? findVasDollyJar() => _findJar('VasDolly.jar');

  String? _findNativeBinary(String baseName) {
    final exe = _exeName(baseName);
    for (final root in _candidateToolRoots()) {
      final platformPath = p.join(root, _platformFolder, exe);
      if (File(platformPath).existsSync()) return platformPath;
      final flatPath = p.join(root, exe);
      if (File(flatPath).existsSync()) return flatPath;
    }
    final sdkTool = _findInAndroidSdkBuildTools(exe);
    if (sdkTool != null) return sdkTool;
    return _findOnPath(exe);
  }

  String? _findJar(String jarName, {String? sdkSubPath}) {
    for (final root in _candidateToolRoots()) {
      final commonPath = p.join(root, 'common', jarName);
      if (File(commonPath).existsSync()) return commonPath;
      final flatPath = p.join(root, jarName);
      if (File(flatPath).existsSync()) return flatPath;
      if (sdkSubPath != null) {
        final subPath = p.join(root, sdkSubPath, jarName);
        if (File(subPath).existsSync()) return subPath;
      }
    }
    if (sdkSubPath != null) {
      final sdkTool =
          _findInAndroidSdkBuildTools(p.join(sdkSubPath, jarName));
      if (sdkTool != null) return sdkTool;
    }
    return null;
  }

  List<String> _candidateToolRoots() {
    final roots = <String>[];
    if (settings.toolsDir.isNotEmpty) {
      roots.add(settings.toolsDir);
    }
    final envDir = Platform.environment['STORESHIP_TOOLS_DIR'];
    if (envDir != null && envDir.trim().isNotEmpty) {
      roots.add(envDir.trim());
    }
    roots.addAll(extraSearchRoots);

    // Prefer bundled app resources first, then workspace/dev folders.
    final exeDir = p.dirname(Platform.resolvedExecutable);
    final starts = <String>[
      exeDir,
      Directory.current.path,
    ];
    for (final start in starts) {
      var dir = Directory(start);
      for (var depth = 0; depth < 6; depth++) {
        // macOS .app bundle: Contents/Resources/tools
        roots.add(p.join(dir.path, 'Resources', 'tools'));
        // Windows bundle: data/tools or tools
        roots.add(p.join(dir.path, 'data', 'tools'));
        roots.add(p.join(dir.path, 'tools'));
        roots.add(p.join(dir.path, 'assets', 'tools'));
        final parent = dir.parent;
        if (parent.path == dir.path) break;
        dir = parent;
      }
    }

    return roots.toSet().toList(growable: false);
  }

  String? _findInAndroidSdkBuildTools(String relativeToolPath) {
    final sdkRoot = Platform.environment['ANDROID_HOME'] ??
        Platform.environment['ANDROID_SDK_ROOT'];
    if (sdkRoot == null || sdkRoot.isEmpty) return null;
    final buildToolsDir = Directory(p.join(sdkRoot, 'build-tools'));
    if (!buildToolsDir.existsSync()) return null;
    final versions = buildToolsDir.listSync().whereType<Directory>().toList()
      ..sort((a, b) => p.basename(b.path).compareTo(p.basename(a.path)));
    for (final verDir in versions) {
      final candidate = p.join(verDir.path, relativeToolPath);
      if (File(candidate).existsSync()) return candidate;
    }
    return null;
  }

  String? _findOnPath(String executableName) {
    final pathEnv = Platform.environment['PATH'];
    if (pathEnv == null || pathEnv.isEmpty) return null;
    final sep = Platform.isWindows ? ';' : ':';
    for (final entry in pathEnv.split(sep)) {
      if (entry.trim().isEmpty) continue;
      final candidate = p.join(entry.trim(), executableName);
      if (File(candidate).existsSync()) return candidate;
    }
    return null;
  }

  /// Ensures execute permission on POSIX systems; no-op on Windows.
  Future<void> ensureExecutable(String filePath) async {
    if (Platform.isWindows) return;
    final stat = await FileStat.stat(filePath);
    if (stat.type == FileSystemEntityType.file && (stat.mode & 0x49) == 0) {
      await Process.run('chmod', <String>['755', filePath]);
    }
  }
}
