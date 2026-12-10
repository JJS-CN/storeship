import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../domain/project_config.dart';
import '../domain/release_record.dart';
import 'tool_locator.dart';

/// Non-destructive Android APK inspection, zipalign, signing, and channel packaging.
class ApkToolchain {
  ApkToolchain(this.locator);

  final ToolLocator locator;

  /// Inspects an APK using `aapt2 dump badging`, computes SHA-256 & file size,
  /// and extracts its launcher icon directly from the APK ZIP archive.
  Future<ApkMetadata> inspectApk(
    String apkPath, {
    String? iconOutputPath,
  }) async {
    final file = File(apkPath);
    if (!await file.exists()) {
      throw FileSystemException('APK file not found', apkPath);
    }

    final aapt2 = locator.findAapt2();
    if (aapt2 == null) {
      throw StateError('aapt2 未找到，请先运行 doctor 检查工具链');
    }
    await locator.ensureExecutable(aapt2);

    final output = await _runProcess(aapt2, <String>['dump', 'badging', apkPath]);

    var packageName = '';
    var versionName = '';
    var versionCode = 0;
    var label = '';
    var iconEntryPath = '';
    final abis = <String>[];

    for (final line in LineSplitter.split(output)) {
      if (line.startsWith('package:')) {
        final kv = _parseKeyValueLine(line);
        packageName = kv['name'] ?? '';
        versionName = kv['versionName'] ?? '';
        versionCode = int.tryParse(kv['versionCode'] ?? '') ?? 0;
      } else if (line.startsWith('native-code:')) {
        for (final match in RegExp(r"'([^']*)'").allMatches(line)) {
          final abi = match.group(1);
          if (abi != null && abi.isNotEmpty) abis.add(abi);
        }
      } else if (line.startsWith('application:')) {
        final kv = _parseKeyValueLine(line);
        label = kv['label'] ?? label;
        iconEntryPath = kv['icon'] ?? iconEntryPath;
      } else if (line.startsWith('application-icon-') && iconEntryPath.isEmpty) {
        final match = RegExp(r"'([^']+\.png)'").firstMatch(line);
        if (match != null) {
          iconEntryPath = match.group(1)!;
        }
      }
    }

    final bytes = await file.readAsBytes();
    final digest = sha256.convert(bytes).toString();
    final fileSize = bytes.length;

    var extractedIconPath = '';
    var iconMd5 = '';
    if (iconOutputPath != null && iconOutputPath.isNotEmpty) {
      final iconBytes = _extractBestPngIcon(bytes, preferredEntry: iconEntryPath);
      if (iconBytes != null && iconBytes.isNotEmpty) {
        final iconFile = File(iconOutputPath);
        await iconFile.parent.create(recursive: true);
        await iconFile.writeAsBytes(iconBytes, flush: true);
        extractedIconPath = iconFile.path;
        iconMd5 = md5.convert(iconBytes).toString();
      }
    }

    return ApkMetadata(
      sourcePath: apkPath,
      packageName: packageName,
      label: label,
      versionName: versionName,
      versionCode: versionCode,
      abis: List<String>.unmodifiable(abis),
      sha256: digest,
      fileSize: fileSize,
      iconFile: extractedIconPath,
      iconMd5: iconMd5,
    );
  }

  /// Checks whether [apkPath] is 4-byte zipaligned.
  Future<bool> isZipAligned(String apkPath) async {
    final zipalign = locator.findZipalign();
    if (zipalign == null) {
      throw StateError('zipalign 未找到，请先运行 doctor 检查工具链');
    }
    await locator.ensureExecutable(zipalign);
    final res = await Process.run(zipalign, <String>['-c', '-v', '4', apkPath]);
    return res.exitCode == 0;
  }

  /// Writes a 4-byte aligned copy of [inputApkPath] to [outputApkPath].
  /// Never modifies or deletes [inputApkPath].
  Future<String> zipAlign(String inputApkPath, String outputApkPath) async {
    final zipalign = locator.findZipalign();
    if (zipalign == null) {
      throw StateError('zipalign 未找到，请先运行 doctor 检查工具链');
    }
    await locator.ensureExecutable(zipalign);
    await File(outputApkPath).parent.create(recursive: true);
    await _runProcess(
      zipalign,
      <String>['-f', '-v', '-p', '4', inputApkPath, outputApkPath],
    );
    return outputApkPath;
  }

  /// Checks whether [apkPath] has a valid APK signature.
  Future<bool> isApkSigned(String apkPath) async {
    final java = locator.findJava();
    final jar = locator.findApkSignerJar();
    if (java == null || jar == null) {
      throw StateError('Java 或 apksigner.jar 未找到，请先运行 doctor 检查工具链');
    }
    final res = await Process.run(
      java,
      <String>['-jar', jar, 'verify', '-v', apkPath],
    );
    return res.exitCode == 0;
  }

  /// Signs [inputApkPath] into [outputApkPath] using `java -jar apksigner.jar`.
  /// Never modifies or deletes [inputApkPath].
  Future<String> signApk({
    required String inputApkPath,
    required String outputApkPath,
    required String keystorePath,
    required SigningConfig signing,
  }) async {
    final java = locator.findJava();
    final jar = locator.findApkSignerJar();
    if (java == null || jar == null) {
      throw StateError('Java 或 apksigner.jar 未找到，请先运行 doctor 检查工具链');
    }
    if (!await File(keystorePath).exists()) {
      throw FileSystemException('Keystore file not found', keystorePath);
    }
    await File(outputApkPath).parent.create(recursive: true);
    await _runProcess(java, <String>[
      '-jar',
      jar,
      'sign',
      '--ks',
      keystorePath,
      '--ks-pass',
      'pass:${signing.resolvedStorePassword()}',
      '--ks-key-alias',
      signing.keyAlias,
      '--key-pass',
      'pass:${signing.resolvedKeyPassword()}',
      '--out',
      outputApkPath,
      inputApkPath,
    ]);
    return outputApkPath;
  }

  /// Generates VasDolly channel APKs into [outDir] and returns a map of
  /// `channelName -> generatedApkPath`.
  Future<Map<String, String>> generateChannelApks({
    required String inputApkPath,
    required List<String> channels,
    required String outDir,
  }) async {
    if (channels.isEmpty) return const <String, String>{};
    final java = locator.findJava();
    final jar = locator.findVasDollyJar();
    if (java == null || jar == null) {
      throw StateError('Java 或 VasDolly.jar 未找到，请先运行 doctor 检查工具链');
    }

    final dir = Directory(outDir);
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
    await dir.create(recursive: true);

    final baseCopy = p.join(outDir, 'base.apk');
    await File(inputApkPath).copy(baseCopy);

    await _runProcess(java, <String>[
      '-jar',
      jar,
      'put',
      '-c',
      channels.join(','),
      baseCopy,
      outDir,
    ]);

    // Remove temporary base copy so only channel APKs remain.
    if (await File(baseCopy).exists()) {
      await File(baseCopy).delete();
    }

    final result = <String, String>{};
    for (final entity in dir.listSync().whereType<File>()) {
      if (!entity.path.toLowerCase().endsWith('.apk')) continue;
      final ch = await getChannel(entity.path);
      if (ch != null && ch.isNotEmpty) {
        result[ch] = entity.path;
      }
    }
    return result;
  }

  /// Reads the VasDolly channel identifier embedded in [apkPath].
  Future<String?> getChannel(String apkPath) async {
    final java = locator.findJava();
    final jar = locator.findVasDollyJar();
    if (java == null || jar == null) {
      throw StateError('Java 或 VasDolly.jar 未找到');
    }
    final res = await Process.run(
      java,
      <String>['-jar', jar, 'get', '-c', apkPath],
    );
    if (res.exitCode != 0) return null;
    final output = '${res.stdout}\n${res.stderr}';
    for (final line in LineSplitter.split(output)) {
      if (line.startsWith('Channel: ')) {
        return line.substring(9).split(',').first.trim();
      }
    }
    return null;
  }

  Future<String> _runProcess(String executable, List<String> args) async {
    final res = await Process.run(executable, args);
    final stdout = res.stdout.toString();
    final stderr = res.stderr.toString();
    if (res.exitCode != 0) {
      final msg = stderr.trim().isNotEmpty ? stderr.trim() : stdout.trim();
      throw ProcessException(executable, args, msg, res.exitCode);
    }
    return stdout.isNotEmpty ? stdout : stderr;
  }

  Map<String, String> _parseKeyValueLine(String line) {
    final result = <String, String>{};
    for (final match in RegExp(r"(\w+)='([^']*)'").allMatches(line)) {
      result[match.group(1)!] = match.group(2)!;
    }
    return result;
  }

  List<int>? _extractBestPngIcon(
    List<int> apkBytes, {
    required String preferredEntry,
  }) {
    try {
      final archive = ZipDecoder().decodeBytes(apkBytes);
      if (preferredEntry.isNotEmpty &&
          preferredEntry.toLowerCase().endsWith('.png')) {
        final exact = archive.findFile(preferredEntry) ??
            archive.findFile(preferredEntry.replaceAll('-v4', ''));
        if (exact != null && exact.isFile) {
          return exact.content as List<int>;
        }
      }

      // Fallback: pick largest PNG icon in res/mipmap* or res/drawable*.
      ArchiveFile? best;
      var bestSize = -1;
      for (final file in archive) {
        if (!file.isFile) continue;
        final lower = file.name.toLowerCase();
        if (!lower.endsWith('.png')) continue;
        final looksLikeIcon = lower.contains('ic_launcher') ||
            lower.contains('app_icon') ||
            lower.contains('logo');
        if (!looksLikeIcon) continue;
        if (file.size > bestSize) {
          best = file;
          bestSize = file.size;
        }
      }
      return best?.content as List<int>?;
    } catch (_) {
      return null;
    }
  }
}
