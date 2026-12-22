/// Lightweight JSON-Schema subset validator for MCP tool arguments.
///
/// Supports: object/array/string/integer/number/boolean, required, properties,
/// additionalProperties=false, enum, items, minItems/maxItems, minimum,
/// maximum and minLength.
List<String> validateArguments(
  Map<String, dynamic> schema,
  Map<String, dynamic> arguments,
) {
  final errors = <String>[];
  _validateValue(arguments, schema, '', errors);
  return errors;
}

void _validateValue(
  Object? value,
  Map<String, dynamic> schema,
  String path,
  List<String> errors,
) {
  final type = schema['type'];
  if (type is String && !_matchesType(value, type)) {
    errors.add(
      path.isEmpty
          ? '参数必须是 $type'
          : '`$path` 必须是 $type（实际为 ${_describeType(value)}）',
    );
    return;
  }

  final allowed = schema['enum'];
  if (allowed is List && allowed.isNotEmpty) {
    final matches = allowed.any((item) {
      if (item == value) return true;
      if (item is num && value is num) return item == value;
      return false;
    });
    if (!matches) {
      final choices = allowed.map((e) => '$e').join('|');
      errors.add('`$path` 必须是 $choices 之一');
    }
  }

  if (value is String) {
    final minLength = schema['minLength'];
    if (minLength is int && value.trim().length < minLength) {
      errors.add('`$path` 不能为空');
    }
  }

  if (value is num) {
    final minimum = schema['minimum'];
    final maximum = schema['maximum'];
    if (minimum is num && value < minimum) {
      errors.add('`$path` 不能小于 $minimum');
    }
    if (maximum is num && value > maximum) {
      errors.add('`$path` 不能大于 $maximum');
    }
  }

  if (value is List) {
    final minItems = schema['minItems'];
    final maxItems = schema['maxItems'];
    if (minItems is int && value.length < minItems) {
      errors.add('`$path` 至少需要 $minItems 项');
    }
    if (maxItems is int && value.length > maxItems) {
      errors.add('`$path` 最多允许 $maxItems 项');
    }
    final items = schema['items'];
    if (items is Map) {
      final itemSchema = Map<String, dynamic>.from(items);
      for (var i = 0; i < value.length; i++) {
        final itemPath = path.isEmpty ? '$i' : '$path[$i]';
        _validateValue(value[i], itemSchema, itemPath, errors);
      }
    }
  }

  if (value is Map) {
    final required = schema['required'];
    if (required is List) {
      for (final rawKey in required) {
        final key = rawKey.toString();
        if (!value.containsKey(key) || value[key] == null) {
          errors.add('缺少必填参数 `$key`');
        }
      }
    }
    final properties = schema['properties'];
    final propSchemas = <String, Map<String, dynamic>>{};
    if (properties is Map) {
      properties.forEach((key, rawSchema) {
        if (rawSchema is Map) {
          propSchemas[key.toString()] = Map<String, dynamic>.from(rawSchema);
        }
      });
    }
    for (final entry in value.entries) {
      final key = entry.key.toString();
      final propSchema = propSchemas[key];
      if (propSchema == null) {
        if (schema['additionalProperties'] == false) {
          errors.add('不支持的参数 `$key`');
        }
        continue;
      }
      final childPath = path.isEmpty ? key : '$path.$key';
      if (entry.value == null &&
          !(schema['required'] as List? ?? const []).contains(key)) {
        continue;
      }
      _validateValue(entry.value, propSchema, childPath, errors);
    }
  }
}

bool _matchesType(Object? value, String type) {
  switch (type) {
    case 'object':
      return value is Map;
    case 'array':
      return value is List;
    case 'string':
      return value is String;
    case 'integer':
      return value is int;
    case 'number':
      return value is num;
    case 'boolean':
      return value is bool;
    case 'null':
      return value == null;
    default:
      return true;
  }
}

String _describeType(Object? value) {
  if (value == null) return 'null';
  if (value is String) return 'string';
  if (value is bool) return 'boolean';
  if (value is int) return 'integer';
  if (value is num) return 'number';
  if (value is List) return 'array';
  if (value is Map) return 'object';
  return value.runtimeType.toString();
}
