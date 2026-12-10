import 'dart:io';

import 'package:storeship_cli/src/cli_runner.dart';

Future<void> main(List<String> args) async {
  final code = await runStoreShipCli(args);
  exit(code);
}
