import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

/// Pliki udostępnione do Przesyła z innych aplikacji na iPhonie
/// („Udostępnij” → Przesył albo „Otwórz w…”).
class IncomingFiles {
  IncomingFiles({required this.onFiles});

  /// Wywoływane z listą ścieżek do wysłania.
  final void Function(List<String> paths) onFiles;

  static const _channel = MethodChannel('przesyl/incoming');

  static bool get supported => Platform.isIOS;

  void start() {
    if (!supported) return;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'filesShared') await check();
    });
    unawaited(check());
  }

  /// Odbiera pliki czekające po stronie iOS (np. gdy aplikację otworzono
  /// udostępnieniem, zanim interfejs był gotowy).
  Future<void> check() async {
    if (!supported) return;
    try {
      final paths = await _channel.invokeListMethod<String>('takePending') ?? const [];
      if (paths.isNotEmpty) onFiles(paths);
    } catch (_) {}
  }

  /// Usuwa stare kopie udostępnionych plików (starsze niż 14 dni,
  /// czyli dawno wysłane albo porzucone).
  static Future<void> cleanUp(Directory supportDir) async {
    final dir = Directory(p.join(supportDir.path, 'przesyl-udostepnione'));
    if (!await dir.exists()) return;
    final limit = DateTime.now().subtract(const Duration(days: 14));
    await for (final entry in dir.list()) {
      try {
        final stat = await entry.stat();
        if (stat.modified.isBefore(limit)) await entry.delete(recursive: true);
      } catch (_) {}
    }
  }
}
