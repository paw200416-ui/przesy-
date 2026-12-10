import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import '../core/node.dart';

/// Wspólny schowek tekstu.
///
/// Komputery: co sekundę sprawdzamy schowek; gdy pojawi się nowy tekst,
/// wysyłamy go do sparowanych urządzeń w sieci. Odebrany schowek wpisujemy
/// do systemowego schowka (i zapamiętujemy, żeby nie odesłać go z powrotem).
///
/// iPhone: system pokazuje pytanie o zgodę przy każdym odczycie schowka,
/// więc nie sprawdzamy go w tle. Odbieranie działa automatycznie (przy
/// otwartej aplikacji), a wysyłanie przyciskiem.
class ClipboardSync {
  ClipboardSync({
    required this.node,
    required this.targets,
    required this.onReceived,
  });

  final PrzesylNode node;

  /// Urządzenia, do których wysyłamy (sparowane i widoczne w sieci).
  final List<String> Function() targets;
  final void Function(String deviceId, String text) onReceived;

  Timer? _timer;
  StreamSubscription<({String deviceId, String text})>? _sub;
  String? _last;
  bool _busy = false;

  static bool get canWatch => Platform.isMacOS || Platform.isWindows || Platform.isLinux;

  bool get running => _sub != null;

  Future<void> start() async {
    if (running) return;
    _sub = node.clipboardReceived.listen((event) async {
      _last = event.text;
      await Clipboard.setData(ClipboardData(text: event.text));
      onReceived(event.deviceId, event.text);
    });
    if (canWatch) {
      // Zawartość schowka sprzed włączenia nie jest wysyłana.
      _last = await _read();
      _timer = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
    }
  }

  Future<void> stop() async {
    _timer?.cancel();
    _timer = null;
    await _sub?.cancel();
    _sub = null;
  }

  Future<String?> _read() async {
    try {
      return (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    } catch (_) {
      return null;
    }
  }

  Future<void> _tick() async {
    if (_busy) return;
    _busy = true;
    try {
      final text = await _read();
      if (text == null || text.isEmpty || text == _last) return;
      _last = text;
      await sendToAll(text);
    } finally {
      _busy = false;
    }
  }

  /// Wysyła tekst do wszystkich celów równolegle. Zwraca liczbę urządzeń,
  /// które go przyjęły.
  Future<int> sendToAll(String text) async {
    _last = text;
    final results = await Future.wait(targets().map((id) async {
      try {
        await node.sendClipboard(id, text);
        return true;
      } catch (_) {
        return false;
      }
    }));
    return results.where((ok) => ok).length;
  }
}
