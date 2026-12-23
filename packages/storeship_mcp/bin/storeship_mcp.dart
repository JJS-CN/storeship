import 'dart:convert';
import 'dart:io';

import 'package:storeship_core/storeship_core.dart';
import 'package:storeship_mcp/storeship_mcp.dart';

Future<void> main(List<String> args) async {
  if (args.contains('--version')) {
    stderr.writeln('storeship-mcp 0.1.0');
    return;
  }
  if (args.contains('--help') || args.contains('-h')) {
    stderr.writeln(
      'StoreShip MCP server (stdio, newline-delimited JSON-RPC 2.0).\n'
      'Usage: dart run packages/storeship_mcp/bin/storeship_mcp.dart\n'
      'Data directory honors STORESHIP_HOME; stdout is reserved for MCP.',
    );
    return;
  }

  final service = StoreshipMcpService(
    repository: ProjectRepository(),
    registry: ChannelRegistry(),
  );
  final server = StoreshipMcpServer(service);

  try {
    await for (final line
        in stdin.transform(utf8.decoder).transform(const LineSplitter())) {
      await server.handleLine(line, (outLine) {
        stdout.writeln(outLine);
        stdout.flush();
      });
    }
  } on StdoutException catch (_) {
    // Client closed the pipe.
  }
}
