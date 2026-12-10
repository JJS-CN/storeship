import 'dart:io';

import 'tool_locator.dart';

class DoctorCheckItem {
  const DoctorCheckItem({
    required this.name,
    required this.ok,
    required this.required,
    this.version = '',
    this.resolvedPath = '',
    this.detail = '',
  });

  final String name;
  final bool ok;
  final bool required;
  final String version;
  final String resolvedPath;
  final String detail;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'name': name,
        'ok': ok,
        'required': required,
        'version': version,
        'resolvedPath': resolvedPath,
        'detail': detail,
      };
}

class DoctorReport {
  const DoctorReport({
    required this.platform,
    required this.items,
  });

  final String platform;
  final List<DoctorCheckItem> items;

  bool get isHealthy =>
      items.where((i) => i.required).every((i) => i.ok);

  Map<String, dynamic> toJson() => <String, dynamic>{
        'platform': platform,
        'healthy': isHealthy,
        'items': items.map((e) => e.toJson()).toList(growable: false),
      };
}

/// Inspects bundled/local Java and Android packaging toolchain availability
/// and resolves concise version numbers for UI & CLI display.
class DoctorService {
  DoctorService(this.locator);

  final ToolLocator locator;

  Future<DoctorReport> run() async {
    final items = <DoctorCheckItem>[];
    final manifest = locator.loadManifest();
    final buildToolsVer = manifest['buildTools'] ?? '';

    // 1. Java
    final javaPath = locator.findJava();
    if (javaPath != null) {
      final rawLine = await _probeFirstLine(javaPath, <String>['-version']);
      final shortVer = _extractJavaVersion(rawLine) ?? manifest['java'] ?? '';
      items.add(
        DoctorCheckItem(
          name: 'Java',
          ok: rawLine != null,
          required: true,
          version: shortVer,
          resolvedPath: javaPath,
          detail: rawLine ?? 'Java 已找到但无法执行',
        ),
      );
    } else {
      items.add(
        const DoctorCheckItem(
          name: 'Java',
          ok: false,
          required: true,
          detail: '未检测到内置或系统 Java，请运行 tool/update_tools.dart 下载 JRE',
        ),
      );
    }

    // 2. aapt2
    final aapt2 = locator.findAapt2();
    var aapt2Ver = buildToolsVer;
    String? aapt2Line;
    if (aapt2 != null) {
      aapt2Line = await _probeFirstLine(aapt2, <String>['version']);
      if (aapt2Ver.isEmpty) {
        aapt2Ver = _extractAapt2Version(aapt2Line) ?? '';
      }
    }
    items.add(
      DoctorCheckItem(
        name: 'aapt2',
        ok: aapt2 != null,
        required: true,
        version: aapt2Ver,
        resolvedPath: aapt2 ?? '',
        detail: aapt2 != null
            ? (aapt2Line ?? '可用')
            : '未找到 aapt2（请运行 tool/update_tools.dart 更新工具链）',
      ),
    );

    // 3. zipalign
    final zipalign = locator.findZipalign();
    items.add(
      DoctorCheckItem(
        name: 'zipalign',
        ok: zipalign != null,
        required: true,
        version: buildToolsVer,
        resolvedPath: zipalign ?? '',
        detail: zipalign != null
            ? (buildToolsVer.isNotEmpty
                ? 'Android Build-Tools $buildToolsVer'
                : '可用')
            : '未找到 zipalign（请运行 tool/update_tools.dart 更新工具链）',
      ),
    );

    // 4. apksigner
    final apksigner = locator.findApkSignerJar();
    var apksignerVer = buildToolsVer;
    if (apksigner != null && javaPath != null && apksignerVer.isEmpty) {
      final line = await _probeFirstLine(
        javaPath,
        <String>['-jar', apksigner, '--version'],
      );
      if (line != null && line.isNotEmpty) {
        apksignerVer = line.trim();
      }
    }
    items.add(
      DoctorCheckItem(
        name: 'apksigner',
        ok: apksigner != null,
        required: true,
        version: apksignerVer,
        resolvedPath: apksigner ?? '',
        detail: apksigner != null
            ? (apksignerVer.isNotEmpty ? 'apksigner $apksignerVer' : '可用')
            : '未找到 tools/common/apksigner.jar',
      ),
    );

    // 5. VasDolly
    final vasDolly = locator.findVasDollyJar();
    final vasDollyVer = manifest['vasDolly'] ?? '';
    items.add(
      DoctorCheckItem(
        name: 'VasDolly',
        ok: vasDolly != null,
        required: true,
        version: vasDollyVer,
        resolvedPath: vasDolly ?? '',
        detail: vasDolly != null
            ? (vasDollyVer.isNotEmpty ? 'VasDolly $vasDollyVer' : '可用')
            : '未找到 tools/common/VasDolly.jar',
      ),
    );

    return DoctorReport(
      platform: '${Platform.operatingSystem} (${Platform.operatingSystemVersion})',
      items: items,
    );
  }

  Future<String?> _probeFirstLine(String executable, List<String> args) async {
    try {
      final result = await Process.run(executable, args);
      if (result.exitCode != 0) return null;
      final combined = '${result.stdout}\n${result.stderr}'.trim();
      if (combined.isEmpty) return null;
      return combined.split('\n').first.trim();
    } catch (_) {
      return null;
    }
  }

  String? _extractJavaVersion(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    final quoted = RegExp(r'"([^"]+)"').firstMatch(raw);
    if (quoted != null) return quoted.group(1);
    final numMatch = RegExp(r'\b(\d+(?:\.\d+){1,3})\b').firstMatch(raw);
    return numMatch?.group(1);
  }

  String? _extractAapt2Version(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    final m = RegExp(r'2\.19-[0-9]+|(\d+\.\d+(?:\.\d+)?)').firstMatch(raw);
    return m?.group(0);
  }
}
