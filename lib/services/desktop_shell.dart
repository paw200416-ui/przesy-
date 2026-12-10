import 'dart:async';
import 'dart:io';

import 'package:local_notifier/local_notifier.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

/// Praca w tle na komputerze: zamknięcie okna chowa Przesył do paska menu
/// (macOS) albo zasobnika obok zegara (Windows), a powiadomienia systemowe
/// informują o odebranych wiadomościach.
class DesktopShell with WindowListener, TrayListener {
  DesktopShell._();
  static final DesktopShell instance = DesktopShell._();

  /// Wywoływane przed zakończeniem aplikacji (np. zapis historii).
  Future<void> Function()? onQuit;
  bool _toldAboutTray = false;
  bool _ready = false;

  Future<void> init({required bool startHidden}) async {
    try {
      await windowManager.ensureInitialized();
      await windowManager.setPreventClose(true);
      windowManager.addListener(this);

      await trayManager.setIcon(
        Platform.isWindows ? 'assets/tray_icon.ico' : 'assets/tray_icon.png',
        isTemplate: true,
      );
      await trayManager.setToolTip('Przesył');
      await trayManager.setContextMenu(Menu(items: [
        MenuItem(key: 'show', label: 'Pokaż Przesył'),
        MenuItem.separator(),
        MenuItem(key: 'quit', label: 'Zakończ Przesył'),
      ]));
      trayManager.addListener(this);

      await localNotifier.setup(appName: 'Przesył', shortcutPolicy: ShortcutPolicy.requireCreate);
      _ready = true;

      if (startHidden) {
        _toldAboutTray = true;
        await windowManager.hide();
      }
    } catch (_) {
      // Bez paska/zasobnika aplikacja nadal działa jak zwykłe okno.
    }
  }

  Future<void> showWindow() async {
    if (!_ready) return;
    await windowManager.show();
    await windowManager.focus();
  }

  /// Czy użytkownik właśnie patrzy na okno Przesyła.
  Future<bool> isActive() async {
    if (!_ready) return true;
    try {
      return await windowManager.isVisible() && await windowManager.isFocused();
    } catch (_) {
      return true;
    }
  }

  Future<void> notify(String title, String body) async {
    if (!_ready) return;
    try {
      final notification = LocalNotification(title: title, body: body);
      notification.onClick = showWindow;
      await notification.show();
    } catch (_) {}
  }

  Future<void> quit() async {
    try {
      await onQuit?.call();
    } catch (_) {}
    await trayManager.destroy();
    exit(0);
  }

  @override
  void onWindowClose() async {
    await windowManager.hide();
    if (!_toldAboutTray) {
      _toldAboutTray = true;
      await notify(
        'Przesył działa dalej w tle',
        Platform.isMacOS
            ? 'Wiadomości nadal dochodzą. Ikona Przesyła jest na pasku menu u góry.'
            : 'Wiadomości nadal dochodzą. Ikona Przesyła jest obok zegara.',
      );
    }
  }

  @override
  void onTrayIconMouseDown() {
    if (Platform.isMacOS) {
      trayManager.popUpContextMenu();
    } else {
      showWindow();
    }
  }

  @override
  void onTrayIconRightMouseDown() {
    trayManager.popUpContextMenu();
  }

  @override
  void onTrayMenuItemClick(MenuItem menuItem) {
    switch (menuItem.key) {
      case 'show':
        showWindow();
      case 'quit':
        quit();
    }
  }
}
