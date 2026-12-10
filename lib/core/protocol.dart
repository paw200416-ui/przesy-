import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

/// Stałe i pomocnicze funkcje protokołu Przesył (wersja 1).
///
/// Protokół w skrócie:
/// * każde urządzenie ma własny certyfikat TLS (samopodpisany),
/// * urządzenia znajdują się przez mDNS/Bonjour (typ [serviceType]),
/// * parowanie: urządzenie A pokazuje 6-cyfrowy kod, użytkownik wpisuje go
///   na B. B wysyła dowód HMAC(kod, odciski certyfikatów obu stron), więc kod
///   nigdy nie idzie otwartym tekstem, a dowód wiąże parowanie z konkretnymi
///   certyfikatami. Po parowaniu obie strony zapamiętują odcisk certyfikatu
///   drugiej strony (pinning) i token dostępu.
class Protocol {
  static const String version = '1';
  static const String serviceType = '_przesyl._tcp';
  static const int defaultPort = 53318;

  static const String headerId = 'x-przesyl-id';
  static const String headerPort = 'x-przesyl-port';
  static const String headerFileName = 'x-przesyl-name';
  static const String headerFileSize = 'x-przesyl-size';

  static const String pathInfo = '/api/v1/info';
  static const String pathPair = '/api/v1/pair';
  static const String pathUnpair = '/api/v1/unpair';
  static const String pathText = '/api/v1/text';
  static const String pathFile = '/api/v1/file';
  static const String pathClipboard = '/api/v1/clipboard';
  static const String pathHello = '/api/v1/hello';

  /// Wysyłanie folderu: start (lista plików), kolejne pliki, koniec.
  static const String pathFolderStart = '/api/v1/folder/start';
  static const String pathFolderFile = '/api/v1/folder/file';
  static const String pathFolderDone = '/api/v1/folder/done';
  static const String headerTransferId = 'x-przesyl-transfer';
  static const String headerRelPath = 'x-przesyl-path';

  /// Druga kopia aplikacji na tym samym komputerze prosi o pokazanie okna.
  static const String pathShow = '/api/v1/show';

  /// Wszystko pod tym prefiksem obsługuje synchronizacja folderów.
  static const String pathSyncPrefix = '/api/v1/sync/';

  /// Co ile próbujemy dostarczyć zaległe wiadomości.
  static const Duration outboxRetry = Duration(seconds: 20);

  /// Maksymalny rozmiar schowka (bajty UTF-8).
  static const int maxClipboardBytes = 1024 * 1024;

  /// Maksymalny rozmiar wiadomości tekstowej (bajty UTF-8).
  static const int maxTextBytes = 10 * 1024 * 1024;

  /// Ile razy można pomylić kod, zanim zostanie unieważniony.
  static const int maxPairAttempts = 5;
  static const Duration pairCodeLifetime = Duration(minutes: 5);
}

final Random _random = Random.secure();

Uint8List randomBytes(int length) {
  final bytes = Uint8List(length);
  for (var i = 0; i < length; i++) {
    bytes[i] = _random.nextInt(256);
  }
  return bytes;
}

/// Losowy token dostępu (256 bitów) w formacie base64url.
String newToken() => base64Url.encode(randomBytes(32)).replaceAll('=', '');

/// Losowy identyfikator urządzenia.
String newDeviceId() => base64Url.encode(randomBytes(12)).replaceAll('=', '');

/// Losowy 6-cyfrowy kod parowania (z wiodącymi zerami).
String newPairCode() => _random.nextInt(1000000).toString().padLeft(6, '0');

/// Odcisk certyfikatu: SHA-256 z bajtów DER, zapisany szesnastkowo.
String fingerprintOfDer(List<int> der) => sha256.convert(der).toString();

String _hmac(String code, String message) =>
    Hmac(sha256, utf8.encode(code)).convert(utf8.encode(message)).toString();

/// Dowód wysyłany przez urządzenie, które wpisało kod.
String pairRequestProof({
  required String code,
  required String serverFingerprint,
  required String clientFingerprint,
  required String clientId,
}) =>
    _hmac(code, 'przesyl-pair-req-v1|$serverFingerprint|$clientFingerprint|$clientId');

/// Dowód odsyłany przez urządzenie, które pokazało kod.
String pairResponseProof({
  required String code,
  required String serverFingerprint,
  required String clientFingerprint,
  required String serverId,
}) =>
    _hmac(code, 'przesyl-pair-resp-v1|$serverFingerprint|$clientFingerprint|$serverId');

/// Porównanie w stałym czasie (żeby nie zdradzać, ile znaków się zgadza).
bool constantTimeEquals(String a, String b) {
  final x = utf8.encode(a);
  final y = utf8.encode(b);
  if (x.length != y.length) return false;
  var diff = 0;
  for (var i = 0; i < x.length; i++) {
    diff |= x[i] ^ y[i];
  }
  return diff == 0;
}

const Set<String> _windowsReserved = {
  'CON', 'PRN', 'AUX', 'NUL',
  'COM1', 'COM2', 'COM3', 'COM4', 'COM5', 'COM6', 'COM7', 'COM8', 'COM9',
  'LPT1', 'LPT2', 'LPT3', 'LPT4', 'LPT5', 'LPT6', 'LPT7', 'LPT8', 'LPT9',
};

/// Zamienia nazwę pliku od drugiego urządzenia na bezpieczną nazwę
/// (bez ścieżek, bez znaków niedozwolonych na Windows/macOS).
String sanitizeFileName(String raw) {
  var name = raw.replaceAll('\\', '/');
  name = name.split('/').last;
  name = name.replaceAll(RegExp(r'[<>:"|?*\x00-\x1F\x7F]'), '_');
  name = name.trim();
  // Windows nie pozwala na kropki i spacje na końcu nazwy.
  name = name.replaceAll(RegExp(r'[. ]+$'), '');
  if (name.isEmpty || name == '.' || name == '..') name = 'plik';
  final stem = name.split('.').first.toUpperCase();
  if (_windowsReserved.contains(stem)) name = '_$name';
  if (name.length > 200) {
    final ext = p.extension(name);
    final keepExt = ext.length <= 20 ? ext : '';
    name = name.substring(0, 200 - keepExt.length) + keepExt;
  }
  return name;
}

/// Zwraca wolną nazwę w katalogu: "plik.pdf", "plik (1).pdf", "plik (2).pdf"...
String uniqueName(String name, bool Function(String candidate) exists) {
  if (!exists(name)) return name;
  final ext = p.extension(name);
  final stem = name.substring(0, name.length - ext.length);
  for (var i = 1;; i++) {
    final candidate = '$stem ($i)$ext';
    if (!exists(candidate)) return candidate;
  }
}

/// Ścieżka względna z drugiego urządzenia („a/b.txt”) zamieniona na ścieżkę
/// w folderze [root]. Null, gdy próbuje wyjść poza folder.
String? safeJoin(String root, String rel) {
  if (rel.isEmpty || rel.startsWith('/') || rel.contains('\\') || rel.contains('\u0000')) return null;
  final parts = rel.split('/');
  for (final part in parts) {
    if (part.isEmpty || part == '.' || part == '..' || part.contains(':')) return null;
  }
  final full = p.normalize(p.joinAll([root, ...parts]));
  return p.isWithin(root, full) ? full : null;
}
