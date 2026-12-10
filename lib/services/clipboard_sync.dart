import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/services.dart';

import '../core/node.dart';
import 'native_paste.dart';

typedef _SeqNative = Uint32 Function();
typedef _SeqDart = int Function();

/// Numer zmiany schowka Windows: odczyt bez otwierania schowka, więc nie
/// blokujemy go innym programom (Ctrl+V w Excelu itp.).
int Function()? _windowsClipboardSequence() {
  if (!Platform.isWindows) return null;
  try {
    return DynamicLibrary.open('user32.dll').lookupFunction<_SeqNative, _SeqDart>('GetClipboardSequenceNumber');
  } catch (_) {
    return null;
  }
}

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
  final int Function()? _winSeq = _windowsClipboardSequence();
  int? _lastStamp;

  /// Tani znacznik zmiany schowka (Windows, macOS); null, gdy niedostępny.
  Future<int?> _stamp() async => _winSeq?.call() ?? await NativePaste.macChangeCount();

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
      _lastStamp = await _stamp();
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
      // Schowek czytamy tylko, gdy się zmienił.
      final stamp = await _stamp();
      if (stamp != null && stamp == _lastStamp) return;
      _lastStamp = stamp;
      // Skopiowany plik (nie tekst) nie trafia do wspólnego schowka.
      if ((await NativePaste.macFiles()).isNotEmpty) return;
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
