import 'dart:convert';

import 'errors.dart';
import 'service.dart';

typedef JsonLineWriter = void Function(String line);

class _RpcException implements Exception {
  _RpcException(this.code, this.message);

  final int code;
  final String message;
}

/// Minimal MCP stdio server implemented with newline-delimited JSON-RPC 2.0.
class StoreshipMcpServer {
  StoreshipMcpServer(this.service);

  final StoreshipMcpService service;

  Future<void> handleLine(String line, JsonLineWriter write) async {
    final trimmed = line.trim();
    if (trimmed.isEmpty) return;

    dynamic decoded;
    try {
      decoded = jsonDecode(trimmed);
    } on FormatException catch (e) {
      _writeError(write, null, -32700, 'Parse error: ${e.message}');
      return;
    }
    if (decoded is! Map) {
      _writeError(write, null, -32600, 'Invalid Request: expected object');
      return;
    }
    final message = Map<String, dynamic>.from(decoded);
    final hasId = message.containsKey('id');
    final id = message['id'];
    if (message['jsonrpc'] != '2.0' || message['method'] is! String) {
      _writeError(write, id, -32600, 'Invalid Request');
      return;
    }
    final method = message['method'] as String;
    final params = message['params'];

    // Notifications never receive a response.
    if (!hasId) {
      return;
    }

    try {
      final result = await _dispatch(method, params, write);
      _write(write, <String, dynamic>{
        'jsonrpc': '2.0',
        'id': id,
        'result': result,
      });
    } on _RpcException catch (e) {
      _writeError(write, id, e.code, e.message);
    } catch (e) {
      _writeError(write, id, -32603, 'Internal error');
    }
  }

  Future<Object?> _dispatch(
    String method,
    Object? params,
    JsonLineWriter write,
  ) async {
    switch (method) {
      case 'initialize':
        return _initialize(params);
      case 'ping':
        return <String, dynamic>{};
      case 'tools/list':
        return <String, dynamic>{'tools': service.toolDefinitions};
      case 'tools/call':
        return _callTool(params, write);
      default:
        throw _RpcException(-32601, 'Method not found: $method');
    }
  }

  Map<String, dynamic> _initialize(Object? params) {
    final map = params is Map ? Map<String, dynamic>.from(params) : null;
    final requested = map?['protocolVersion'];
    final protocolVersion =
        requested is String && requested.isNotEmpty ? requested : '2025-06-18';
    return <String, dynamic>{
      'protocolVersion': protocolVersion,
      'capabilities': <String, dynamic>{
        'tools': <String, dynamic>{'listChanged': false},
      },
      'serverInfo': <String, dynamic>{
        'name': 'storeship-mcp',
        'version': '0.1.0',
      },
      'instructions':
          'StoreShip MCP server. Tools operate on the local StoreShip data directory and never return credentials. publish defaults to dryRun=true; real publishing requires dryRun=false and confirm=true. Use job_status / job_cancel for async publish jobs.',
    };
  }

  Future<Map<String, dynamic>> _callTool(
    Object? params,
    JsonLineWriter write,
  ) async {
    if (params is! Map) {
      throw _RpcException(-32602, 'Invalid params: expected object');
    }
    final map = Map<String, dynamic>.from(params);
    final name = map['name'];
    if (name is! String || name.isEmpty) {
      throw _RpcException(-32602, 'Invalid params: missing tool name');
    }
    final definition = service.definitionFor(name);
    if (definition == null) {
      throw _RpcException(-32602, 'Unknown tool: $name');
    }
    final rawArguments = map['arguments'];
    Map<String, dynamic> arguments;
    if (rawArguments == null) {
      arguments = <String, dynamic>{};
    } else if (rawArguments is Map) {
      arguments = Map<String, dynamic>.from(rawArguments);
    } else {
      throw _RpcException(
        -32602,
        'Invalid params: arguments must be an object',
      );
    }

    Object? progressToken;
    final meta = map['_meta'];
    if (meta is Map) {
      progressToken = meta['progressToken'];
    }
    final context = ToolCallContext(
      progressToken: progressToken,
      emitProgress: progressToken == null
          ? null
          : (message, progress) {
              _write(write, <String, dynamic>{
                'jsonrpc': '2.0',
                'method': 'notifications/progress',
                'params': <String, dynamic>{
                  'progressToken': progressToken,
                  'progress': progress,
                  'message': message,
                },
              });
            },
    );

    try {
      final result = await service.callTool(name, arguments, context);
      return <String, dynamic>{
        'content': <Map<String, dynamic>>[
          <String, dynamic>{
            'type': 'text',
            'text': jsonEncode(result),
          },
        ],
        'structuredContent': result,
        'isError': false,
      };
    } on ToolException catch (e) {
      final error = <String, dynamic>{'error': e.toJson()};
      return <String, dynamic>{
        'content': <Map<String, dynamic>>[
          <String, dynamic>{
            'type': 'text',
            'text': jsonEncode(error),
          },
        ],
        'structuredContent': error,
        'isError': true,
      };
    }
  }

  void _write(JsonLineWriter write, Map<String, dynamic> message) {
    write(jsonEncode(message));
  }

  void _writeError(
    JsonLineWriter write,
    Object? id,
    int code,
    String message,
  ) {
    _write(write, <String, dynamic>{
      'jsonrpc': '2.0',
      'id': id,
      'error': <String, dynamic>{
        'code': code,
        'message': message,
      },
    });
  }
}
