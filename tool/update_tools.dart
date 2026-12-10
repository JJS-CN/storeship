import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;

/// Maintainer script to update StoreShip's bundled Android Build-Tools,
/// VasDolly.jar, and full Adoptium Temurin JRE before packaging a release.
///
/// Usage:
///   dart run tool/update_tools.dart                 # current platform + common
///   dart run tool/update_tools.dart --platform=all  # macOS + Windows + common
///   dart run tool/update_tools.dart --only-jre      # only update full JRE
///   dart run tool/update_tools.dart --skip-jre      # only update Build-Tools & VasDolly
///   dart run tool/update_tools.dart --java-major=21
Future<void> main(List<String> args) async {
  var platformArg = Platform.isWindows ? 'windows' : 'macos';
  var skipJre = false;
  var onlyJre = false;
  var force = false;
  var javaMajor = 21;

  for (final arg in args) {
    if (arg.startsWith('--platform=')) {
      platformArg = arg.substring('--platform='.length).trim().toLowerCase();
    } else if (arg == '--skip-jre') {
      skipJre = true;
    } else if (arg == '--only-jre') {
      onlyJre = true;
    } else if (arg == '--force') {
      force = true;
    } else if (arg.startsWith('--java-major=')) {
      javaMajor = int.tryParse(arg.substring('--java-major='.length)) ?? 21;
    } else if (arg == '-h' || arg == '--help') {
      stdout.writeln('''
StoreShip Toolchain Updater

Options:
  --platform=macos|windows|all   Target platform(s) (default: current OS)
  --java-major=<int>             Adoptium Temurin LTS major version (default: 21)
  --only-jre                     Only download/update full JRE
  --skip-jre                     Skip JRE download
  --force                        Re-download even when version matches manifest
''');
      return;
    }
  }

  final targets = switch (platformArg) {
    'all' => const <String>['macos', 'windows'],
    'macos' => const <String>['macos'],
    'windows' => const <String>['windows'],
    _ => throw ArgumentError('Unsupported --platform=$platformArg'),
  };

  final repoRoot = Directory.current.path;
  final toolsDir = p.join(repoRoot, 'tools');
  final commonDir = p.join(toolsDir, 'common');
  await Directory(commonDir).create(recursive: true);

  final manifestFile = File(p.join(toolsDir, 'manifest.json'));
  final manifest = <String, dynamic>{};
  if (manifestFile.existsSync()) {
    try {
      final existing = jsonDecode(manifestFile.readAsStringSync());
      if (existing is Map<String, dynamic>) manifest.addAll(existing);
    } catch (_) {}
  }

  final client = HttpClient()..userAgent = 'StoreShip-ToolUpdater/1.0';
  final tempDir = await Directory.systemTemp.createTemp('storeship_tools_');

  try {
    if (!onlyJre) {
      _emitEvent('tool', <String, dynamic>{
        'step': 'buildTools',
        'status': 'checking',
      });
      stdout.writeln('==> Fetching latest Android Build-Tools metadata...');
      final btVer = await _updateAndroidBuildTools(
        client: client,
        targets: targets,
        toolsDir: toolsDir,
        commonDir: commonDir,
        tempDir: tempDir,
        currentVersion: manifest['buildTools']?.toString() ?? '',
        force: force,
      );
      if (btVer != null) {
        manifest['buildTools'] = btVer;
      }

      _emitEvent('tool', <String, dynamic>{
        'step': 'vasDolly',
        'status': 'checking',
      });
      stdout.writeln('==> Fetching latest VasDolly.jar...');
      final vasVer = await _updateVasDolly(
        client: client,
        commonDir: commonDir,
        currentVersion: manifest['vasDolly']?.toString() ?? '',
        force: force,
      );
      if (vasVer != null) {
        manifest['vasDolly'] = vasVer;
      }
    }

    if (!skipJre) {
      for (final target in targets) {
        _emitEvent('tool', <String, dynamic>{
          'step': 'java',
          'status': 'checking',
        });
        stdout.writeln('==> Fetching full Temurin JRE $javaMajor ($target)...');
        final jreVer = await _updateTemurinJre(
          client: client,
          targetPlatform: target,
          javaMajor: javaMajor,
          toolsDir: toolsDir,
          tempDir: tempDir,
          currentVersion: manifest['java']?.toString() ?? '',
          force: force,
        );
        if (jreVer != null) {
          manifest['java'] = jreVer;
        }
      }
    }

    manifest['updatedAt'] = DateTime.now().toUtc().toIso8601String();
    const encoder = JsonEncoder.withIndent('  ');
    await manifestFile.writeAsString('${encoder.convert(manifest)}\n');
    _emitEvent('done', manifest);
    stdout.writeln('==> Updated ${manifestFile.path}');
    stdout.writeln(encoder.convert(manifest));
  } finally {
    client.close(force: true);
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  }
}

Future<String?> _updateAndroidBuildTools({
  required HttpClient client,
  required List<String> targets,
  required String toolsDir,
  required String commonDir,
  required Directory tempDir,
  required String currentVersion,
  required bool force,
}) async {
  const repoUrl = 'https://dl.google.com/android/repository/repository2-3.xml';
  final xml = await _getString(client, Uri.parse(repoUrl));

  // Parse stable <remotePackage path="build-tools;X.Y.Z"> blocks (skip rc/preview)
  final pkgRegex = RegExp(
    r'<remotePackage path="build-tools;(\d+\.\d+\.\d+)">([\s\S]*?)</remotePackage>',
  );
  String? bestVersion;
  List<int> bestParsed = const <int>[0, 0, 0];
  String? bestBlock;

  for (final match in pkgRegex.allMatches(xml)) {
    final ver = match.group(1)!;
    final parsed = ver.split('.').map(int.parse).toList();
    if (_compareSemver(parsed, bestParsed) > 0) {
      bestVersion = ver;
      bestParsed = parsed;
      bestBlock = match.group(2)!;
    }
  }

  if (bestVersion == null || bestBlock == null) {
    stderr.writeln('Warning: Could not find stable build-tools in Google repo.');
    return null;
  }
  stdout.writeln('    Latest stable Android Build-Tools: $bestVersion');

  // Skip download if version matches and all target binaries + apksigner exist
  final apksignerExists = File(p.join(commonDir, 'apksigner.jar')).existsSync();
  final allTargetsPresent = targets.every((t) {
    final ext = t == 'windows' ? '.exe' : '';
    return File(p.join(toolsDir, t, 'aapt2$ext')).existsSync() &&
        File(p.join(toolsDir, t, 'zipalign$ext')).existsSync();
  });
  if (!force &&
      currentVersion == bestVersion &&
      apksignerExists &&
      allTargetsPresent) {
    stdout.writeln('    Already up to date ($bestVersion), skipping.');
    _emitEvent('tool', <String, dynamic>{
      'step': 'buildTools',
      'status': 'upToDate',
      'version': bestVersion,
    });
    return bestVersion;
  }

  var extractedApksigner = false;
  final archiveBlockRegex = RegExp(r'<archive>([\s\S]*?)</archive>');
  for (final target in targets) {
    final hostOs = target == 'macos' ? 'macosx' : 'windows';
    String? zipName;
    for (final blockMatch in archiveBlockRegex.allMatches(bestBlock)) {
      final block = blockMatch.group(1)!;
      if (!block.contains('<host-os>$hostOs</host-os>')) continue;
      final urlMatch = RegExp(r'<url>([^<]+)</url>').firstMatch(block);
      if (urlMatch != null) {
        zipName = urlMatch.group(1)!.trim();
        break;
      }
    }
    if (zipName == null) {
      stderr.writeln('    Warning: No archive URL found for $hostOs');
      continue;
    }
    final zipUrl = Uri.parse(
      'https://dl.google.com/android/repository/$zipName',
    );
    final zipFile = File(p.join(tempDir.path, zipName));
    stdout.writeln('    Downloading $zipName...');
    await _downloadFile(
      client,
      zipUrl,
      zipFile,
      step: 'buildTools',
      label: 'Android Build-Tools $bestVersion ($target)',
      version: bestVersion,
    );
    _emitEvent('tool', <String, dynamic>{
      'step': 'buildTools',
      'status': 'extracting',
      'version': bestVersion,
    });

    final outDir = Directory(p.join(toolsDir, target));
    await outDir.create(recursive: true);

    final archive = ZipDecoder().decodeBytes(await zipFile.readAsBytes());
    final exeExt = target == 'windows' ? '.exe' : '';

    for (final entry in archive.files) {
      if (!entry.isFile) continue;
      final normalized = entry.name.replaceAll('\\', '/');
      final base = p.posix.basename(normalized);
      if (base == 'aapt2$exeExt' || base == 'zipalign$exeExt') {
        final dst = File(p.join(outDir.path, base));
        await dst.writeAsBytes(entry.content as List<int>);
        if (target == 'macos') {
          await Process.run('chmod', <String>['755', dst.path]);
        }
        stdout.writeln('    Extracted $target/$base');
      } else if (!extractedApksigner && normalized.endsWith('/lib/apksigner.jar')) {
        final dst = File(p.join(commonDir, 'apksigner.jar'));
        await dst.writeAsBytes(entry.content as List<int>);
        extractedApksigner = true;
        stdout.writeln('    Extracted common/apksigner.jar');
      }
    }
  }
  _emitEvent('tool', <String, dynamic>{
    'step': 'buildTools',
    'status': 'updated',
    'version': bestVersion,
  });
  return bestVersion;
}

Future<String?> _updateVasDolly({
  required HttpClient client,
  required String commonDir,
  required String currentVersion,
  required bool force,
}) async {
  final raw = await _getString(
    client,
    Uri.parse('https://api.github.com/repos/Tencent/VasDolly/releases/latest'),
  );
  final json = jsonDecode(raw) as Map<String, dynamic>;
  final rawTag = json['tag_name']?.toString() ?? '';
  final tag = rawTag.replaceFirst(RegExp('^[vV]'), '');

  final dst = File(p.join(commonDir, 'VasDolly.jar'));
  if (!force && currentVersion == tag && dst.existsSync()) {
    stdout.writeln('    VasDolly already up to date ($tag), skipping.');
    _emitEvent('tool', <String, dynamic>{
      'step': 'vasDolly',
      'status': 'upToDate',
      'version': tag,
    });
    return tag;
  }

  final assets = (json['assets'] as List<dynamic>? ?? const <dynamic>[])
      .cast<Map<String, dynamic>>();

  Uri? downloadUrl;
  for (final asset in assets) {
    final name = asset['name']?.toString() ?? '';
    if (name.toLowerCase().endsWith('.jar') &&
        name.toLowerCase().contains('vasdolly')) {
      downloadUrl = Uri.parse(asset['browser_download_url'].toString());
      break;
    }
  }
  // Tencent/VasDolly publishes command/jar/VasDolly.jar directly in the repo tree.
  downloadUrl ??= Uri.parse(
    'https://raw.githubusercontent.com/Tencent/VasDolly/$rawTag/command/jar/VasDolly.jar',
  );

  stdout.writeln('    Downloading VasDolly $tag ($downloadUrl)...');
  await _downloadFile(
    client,
    downloadUrl,
    dst,
    step: 'vasDolly',
    label: 'VasDolly $tag',
    version: tag,
  );
  _emitEvent('tool', <String, dynamic>{
    'step': 'vasDolly',
    'status': 'updated',
    'version': tag,
  });
  return tag;
}

Future<String?> _updateTemurinJre({
  required HttpClient client,
  required String targetPlatform,
  required int javaMajor,
  required String toolsDir,
  required Directory tempDir,
  required String currentVersion,
  required bool force,
}) async {
  final osName = targetPlatform == 'macos' ? 'mac' : 'windows';
  final arch = targetPlatform == 'macos' ? 'aarch64' : 'x64';
  final apiUrl = Uri.parse(
    'https://api.adoptium.net/v3/assets/latest/$javaMajor/hotspot'
    '?image_type=jre&os=$osName&architecture=$arch',
  );
  final raw = await _getString(client, apiUrl);
  final list = jsonDecode(raw) as List<dynamic>;
  if (list.isEmpty) {
    stderr.writeln('    Warning: No Temurin JRE found for $osName/$arch');
    return null;
  }
  final first = list.first as Map<String, dynamic>;
  final versionData = first['version'] as Map<String, dynamic>?;
  final semver = versionData?['semver']?.toString() ?? '$javaMajor';
  final shortVer = semver.split('+').first;

  final destJre = Directory(p.join(toolsDir, targetPlatform, 'jre'));
  if (!force && currentVersion == shortVer && destJre.existsSync()) {
    stdout.writeln('    Temurin JRE already up to date ($shortVer), skipping.');
    _emitEvent('tool', <String, dynamic>{
      'step': 'java',
      'status': 'upToDate',
      'version': shortVer,
    });
    return shortVer;
  }

  final binary = first['binary'] as Map<String, dynamic>;
  final pkg = binary['package'] as Map<String, dynamic>;
  final downloadUrl = Uri.parse(pkg['link'].toString());
  final fileName = pkg['name'].toString();

  final archiveFile = File(p.join(tempDir.path, fileName));
  stdout.writeln('    Downloading Temurin JRE $shortVer ($fileName)...');
  await _downloadFile(
    client,
    downloadUrl,
    archiveFile,
    step: 'java',
    label: 'Temurin JRE $shortVer ($targetPlatform)',
    version: shortVer,
  );
  _emitEvent('tool', <String, dynamic>{
    'step': 'java',
    'status': 'extracting',
    'version': shortVer,
  });

  final extractDir = Directory(p.join(tempDir.path, 'jre_$targetPlatform'));
  await extractDir.create(recursive: true);

  if (fileName.endsWith('.tar.gz')) {
    final res = await Process.run(
      'tar',
      <String>['-xzf', archiveFile.path, '-C', extractDir.path],
    );
    if (res.exitCode != 0) {
      throw StateError('Failed to extract $fileName: ${res.stderr}');
    }
  } else if (fileName.endsWith('.zip')) {
    await extractFileToDisk(archiveFile.path, extractDir.path);
  } else {
    throw StateError('Unsupported JRE archive format: $fileName');
  }

  final topEntries = extractDir.listSync().whereType<Directory>().toList();
  final extractedRoot = topEntries.length == 1 ? topEntries.first : extractDir;

  if (destJre.existsSync()) {
    await destJre.delete(recursive: true);
  }
  await destJre.parent.create(recursive: true);

  try {
    await extractedRoot.rename(destJre.path);
  } catch (_) {
    await _copyDir(extractedRoot, destJre);
  }

  stdout.writeln('    Installed JRE $shortVer -> ${destJre.path}');
  _emitEvent('tool', <String, dynamic>{
    'step': 'java',
    'status': 'updated',
    'version': shortVer,
  });
  return shortVer;
}

int _compareSemver(List<int> a, List<int> b) {
  for (var i = 0; i < 3; i++) {
    final diff = a[i].compareTo(b[i]);
    if (diff != 0) return diff;
  }
  return 0;
}

Future<String> _getString(HttpClient client, Uri uri) async {
  final req = await client.getUrl(uri);
  final res = await req.close();
  if (res.statusCode < 200 || res.statusCode >= 300) {
    throw HttpException('HTTP ${res.statusCode} for $uri', uri: uri);
  }
  return utf8.decodeStream(res);
}

void _emitEvent(String type, Map<String, dynamic> payload) {
  stdout.writeln('@@EVENT ${jsonEncode(<String, dynamic>{'type': type, ...payload})}');
}

String _formatMb(int bytes) => (bytes / (1024 * 1024)).toStringAsFixed(1);

Future<void> _downloadFile(
  HttpClient client,
  Uri uri,
  File dest, {
  required String step,
  required String label,
  required String version,
}) async {
  final req = await client.getUrl(uri);
  final res = await req.close();
  if (res.statusCode < 200 || res.statusCode >= 300) {
    throw HttpException('HTTP ${res.statusCode} for $uri', uri: uri);
  }
  final total = res.contentLength;
  var received = 0;
  var lastEmitMs = 0;
  final sink = dest.openWrite();
  try {
    await for (final chunk in res) {
      sink.add(chunk);
      received += chunk.length;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      if (nowMs - lastEmitMs >= 150) {
        lastEmitMs = nowMs;
        final percent = total > 0 ? (received / total).clamp(0.0, 1.0) : null;
        final detail = total > 0
            ? '${_formatMb(received)} / ${_formatMb(total)} MB'
            : '${_formatMb(received)} MB';
        _emitEvent('tool', <String, dynamic>{
          'step': step,
          'status': 'downloading',
          'version': version,
          if (percent != null) 'percent': percent,
          'detail': detail,
        });
      }
    }
    await sink.flush();
    _emitEvent('tool', <String, dynamic>{
      'step': step,
      'status': 'downloading',
      'version': version,
      'percent': 1.0,
      'detail': total > 0
          ? '${_formatMb(total)} / ${_formatMb(total)} MB'
          : '${_formatMb(received)} MB',
    });
  } finally {
    await sink.close();
  }
}

Future<void> _copyDir(Directory src, Directory dst) async {
  await dst.create(recursive: true);
  await for (final entity in src.list(followLinks: false)) {
    final target = p.join(dst.path, p.basename(entity.path));
    if (entity is File) {
      await entity.copy(target);
    } else if (entity is Directory) {
      await _copyDir(entity, Directory(target));
    } else if (entity is Link) {
      await Link(target).create(await entity.target());
    }
  }
}
