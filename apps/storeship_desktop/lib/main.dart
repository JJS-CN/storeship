import 'package:nx_base/nx_base.dart';

import 'shell/storeship_shell.dart';

Future<void> main() async {
  await NxBootstrap.run(
    config: const NxAppConfig(
      appName: 'StoreShip',
      env: NxEnv.prod,
      apiBaseUrl: '',
    ),
    onInit: (NxAppConfig config) async {
      await NxWindow.init(
        options: NxWindowOptions(title: config.appName),
      );
      return const <Override>[];
    },
    appBuilder: () => const StoreShipApp(),
  );
}
