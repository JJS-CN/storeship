import 'dart:io';

import 'package:storeship_core/storeship_core.dart';

/// Delivers [ProjectStatusChangeReport] via native OS desktop notifications
/// (macOS Notification Center / Windows toast) with zero extra native plugins.
///
/// Additional notifiers (e.g. DingTalk Interactive Cards) can implement the
/// same [StatusChangeNotifier] interface and be registered alongside this one.
class OsDesktopStatusNotifier implements StatusChangeNotifier {
  const OsDesktopStatusNotifier();

  @override
  Future<void> notify(ProjectStatusChangeReport report) async {
    await sendRaw(title: report.title, body: report.summaryBody);
  }

  Future<void> sendRaw({
    required String title,
    required String body,
  }) async {
    if (Platform.isMacOS) {
      final safeTitle = _escapeAppleScript(title);
      final safeBody = _escapeAppleScript(body.replaceAll('\n', ' · '));
      await Process.run(
        'osascript',
        <String>[
          '-e',
          'display notification "$safeBody" with title "StoreShip" subtitle "$safeTitle"',
        ],
      );
      return;
    }

    if (Platform.isWindows) {
      final safeTitle = _escapePowerShell(title);
      final safeBody = _escapePowerShell(body.replaceAll('\n', ' · '));
      final script = '''
[Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
\$template = [Windows.UI.Notifications.ToastNotificationManager]::GetTemplateContent([Windows.UI.Notifications.ToastTemplateType]::ToastText02)
\$nodes = \$template.GetElementsByTagName("text")
\$nodes.Item(0).AppendChild(\$template.CreateTextNode("StoreShip - $safeTitle")) | Out-Null
\$nodes.Item(1).AppendChild(\$template.CreateTextNode("$safeBody")) | Out-Null
\$toast = [Windows.UI.Notifications.ToastNotification]::new(\$template)
[Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier("StoreShip").Show(\$toast)
''';
      await Process.run(
        'powershell',
        <String>['-NoProfile', '-NonInteractive', '-Command', script],
      );
    }
  }

  String _escapeAppleScript(String input) =>
      input.replaceAll(r'\', r'\\').replaceAll('"', r'\"');

  String _escapePowerShell(String input) =>
      input.replaceAll('`', '``').replaceAll('"', '`"').replaceAll(r'$', r'`$');
}
