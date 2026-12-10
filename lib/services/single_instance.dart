import 'dart:async';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../core/identity.dart';
import '../core/protocol.dart';

/// Pilnuje, żeby na komputerze działała jedna kopia Przesyła. Gdy druga
/// kopia zostanie uruchomiona (np. kliknięcie skrótu, gdy Przesył już działa
/// w tle), prosi pierwszą o pokazanie okna i sama się zamyka.
class SingleInstance {
  /// Zwraca true, gdy inna kopia już działa i pokazała swoje okno.
  static Future<bool> handOffToRunning() async {
    try {
      final dataDir = await getApplicationSupportDirectory();
      final identity = await loadOrCreateIdentity(dataDir);
      final client = HttpClient(context: SecurityContext(withTrustedRoots: false))
        ..connectionTimeout = const Duration(milliseconds: 700);
      // To my, jeśli serwer przedstawia się naszym własnym certyfikatem.
      client.badCertificateCallback =
          (cert, host, port) => constantTimeEquals(fingerprintOfDer(cert.der), identity.fingerprint);
      try {
        final request = await client
            .postUrl(Uri(scheme: 'https', host: '127.0.0.1', port: Protocol.defaultPort, path: Protocol.pathShow))
            .timeout(const Duration(seconds: 2));
        request.contentLength = 0;
        final response = await request.close().timeout(const Duration(seconds: 2));
        await response.drain<void>();
        return response.statusCode == 200;
      } finally {
        client.close(force: true);
      }
    } catch (_) {
      return false;
    }
  }
}
