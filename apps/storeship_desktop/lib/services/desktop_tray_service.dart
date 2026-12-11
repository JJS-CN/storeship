import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

/// Manages system tray / macOS menu bar residency so closing the main window
/// hides StoreShip to the tray while background status monitoring continues.
class DesktopTrayService with TrayListener {
  DesktopTrayService._();

  static final DesktopTrayService instance = DesktopTrayService._();

  bool _initialized = false;
  bool _quitting = false;
  ListenerId? _closeListenerId;

  Future<void> init() async {
    if (_initialized) return;
    if (!Platform.isMacOS && !Platform.isWindows) return;
    _initialized = true;

    try {
      final window = WindowManager.instance.getCurrent();
      if (window != null) {
        _closeListenerId = window.addListener((WindowEvent event) {
          if (event is WindowCloseRequestedEvent && !_quitting) {
            event.request.cancel();
            window.hide();
          }
        });
      }

      trayManager.addListener(this);
      if (Platform.isMacOS) {
        await trayManager.setIcon(
          'assets/tray_icon_mac.png',
          isTemplate: true,
        );
      } else if (Platform.isWindows) {
        await trayManager.setIcon('windows/runner/resources/app_icon.ico');
      }
      await trayManager.setToolTip('StoreShip');
      await trayManager.setContextMenu(
        Menu(
          items: <MenuItem>[
            MenuItem(key: 'show_window', label: '显示 StoreShip'),
            MenuItem.separator(),
            MenuItem(key: 'quit_app', label: '退出'),
          ],
        ),
      );
    } catch (e) {
      debugPrint('DesktopTrayService init skipped: $e');
    }
  }

  void showMainWindow() {
    try {
      final window = WindowManager.instance.getCurrent();
      if (window == null) return;
      if (window.isMinimized) {
        window.restore();
      }
      window.show();
      window.focus();
    } catch (_) {}
  }

  Future<void> quitApp() async {
    if (_quitting) return;
    _quitting = true;
    try {
      final window = WindowManager.instance.getCurrent();
      if (window != null && _closeListenerId != null) {
        window.removeListener(_closeListenerId!);
        _closeListenerId = null;
      }
      trayManager.removeListener(this);
      await trayManager.destroy();
      window?.close();
    } catch (_) {
      exit(0);
    }
  }

  @override
  void onTrayIconMouseDown() {
    if (Platform.isMacOS) {
      trayManager.popUpContextMenu();
    } else {
      showMainWindow();
    }
  }

  @override
  void onTrayIconRightMouseDown() {
    trayManager.popUpContextMenu();
  }

  @override
  void onTrayMenuItemClick(MenuItem menuItem) {
    switch (menuItem.key) {
      case 'show_window':
        showMainWindow();
      case 'quit_app':
        quitApp();
    }
  }
}
