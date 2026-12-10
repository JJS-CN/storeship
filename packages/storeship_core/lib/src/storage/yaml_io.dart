import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';
import 'package:yaml_writer/yaml_writer.dart';

/// Reads a YAML file and recursively converts it into plain Dart Maps/Lists.
Map<String, dynamic>? readYamlMapSync(String filePath) {
  final file = File(filePath);
  if (!file.existsSync()) return null;
  final content = file.readAsStringSync();
  if (content.trim().isEmpty) return <String, dynamic>{};
  final parsed = loadYaml(content);
  final plain = _toPlain(parsed);
  if (plain is Map<String, dynamic>) return plain;
  return null;
}

/// Atomically writes [data] as YAML to [filePath] via a temp file + rename.
Future<void> writeYamlMapAtomic(
  String filePath,
  Map<String, dynamic> data,
) async {
  final target = File(filePath);
  await target.parent.create(recursive: true);
  final yamlString = YamlWriter().write(data);
  final temp = File(
    p.join(
      target.parent.path,
      '.${p.basename(filePath)}.${DateTime.now().microsecondsSinceEpoch}.tmp',
    ),
  );
  await temp.writeAsString(yamlString, flush: true);
  if (Platform.isWindows && await target.exists()) {
    await target.delete();
  }
  await temp.rename(target.path);
}

/// Reads a JSON map file safely.
Map<String, dynamic>? readJsonMapSync(String filePath) {
  final file = File(filePath);
  if (!file.existsSync()) return null;
  final content = file.readAsStringSync();
  if (content.trim().isEmpty) return <String, dynamic>{};
  final decoded = jsonDecode(content);
  if (decoded is Map) {
    return Map<String, dynamic>.from(decoded);
  }
  return null;
}

/// Atomically writes [data] as pretty-printed JSON to [filePath].
Future<void> writeJsonMapAtomic(
  String filePath,
  Map<String, dynamic> data,
) async {
  final target = File(filePath);
  await target.parent.create(recursive: true);
  const encoder = JsonEncoder.withIndent('  ');
  final temp = File(
    p.join(
      target.parent.path,
      '.${p.basename(filePath)}.${DateTime.now().microsecondsSinceEpoch}.tmp',
    ),
  );
  await temp.writeAsString(encoder.convert(data), flush: true);
  if (Platform.isWindows && await target.exists()) {
    await target.delete();
  }
  await temp.rename(target.path);
}

Object? _toPlain(Object? value) {
  if (value is YamlMap) {
    return <String, dynamic>{
      for (final entry in value.entries)
        entry.key.toString(): _toPlain(entry.value),
    };
  }
  if (value is YamlList) {
    return value.map(_toPlain).toList(growable: false);
  }
  if (value is Map) {
    return <String, dynamic>{
      for (final entry in value.entries)
        entry.key.toString(): _toPlain(entry.value),
    };
  }
  if (value is List) {
    return value.map(_toPlain).toList(growable: false);
  }
  return value;
}
