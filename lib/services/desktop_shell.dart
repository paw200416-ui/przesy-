import 'dart:async';
import 'dart:io';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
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
  final FlutterLocalNotificationsPlugin _notifications = FlutterLocalNotificationsPlugin();
  bool _notificationsReady = false;
  int _nextNotificationId = 1;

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

      _ready = true;
      // Nie czekamy: na Macu pierwsze uruchomienie pyta o zgodę na
      // powiadomienia i nie może to wstrzymywać startu aplikacji.
      unawaited(_initNotifications());

      if (startHidden) {
        _toldAboutTray = true;
        await windowManager.hide();
      }
    } catch (_) {
      // Bez paska/zasobnika aplikacja nadal działa jak zwykłe okno.
    }
  }

  Future<void> _initNotifications() async {
    try {
      await _notifications.initialize(
        settings: const InitializationSettings(
          macOS: DarwinInitializationSettings(),
          windows: WindowsInitializationSettings(
            appName: 'Przesył',
            appUserModelId: 'pl.mrowka.przesyl',
            guid: '6f1c2a4e-8b3d-4f6a-9c2e-1d7b5e3a9f40',
          ),
        ),
        onDidReceiveNotificationResponse: (_) => showWindow(),
      );
      _notificationsReady = true;
    } catch (_) {
      // Bez powiadomień aplikacja działa normalnie.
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
    if (!_notificationsReady) return;
    try {
      await _notifications.show(
        id: _nextNotificationId++,
        title: title,
        body: body,
        notificationDetails: const NotificationDetails(
          macOS: DarwinNotificationDetails(),
          windows: WindowsNotificationDetails(),
        ),
      );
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
