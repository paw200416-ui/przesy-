import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:basic_utils/basic_utils.dart';
import 'package:path/path.dart' as p;

import 'protocol.dart';

/// Tożsamość tego urządzenia: id, nazwa i certyfikat TLS.
class DeviceIdentity {
  DeviceIdentity({
    required this.id,
    required this.alias,
    required this.certPem,
    required this.keyPem,
  }) : fingerprint = fingerprintOfDer(CryptoUtils.getBytesFromPEMString(certPem));

  final String id;
  String alias;
  final String certPem;
  final String keyPem;
  final String fingerprint;

  Map<String, dynamic> toJson() => {
        'id': id,
        'alias': alias,
        'certPem': certPem,
        'keyPem': keyPem,
      };

  factory DeviceIdentity.fromJson(Map<String, dynamic> json) => DeviceIdentity(
        id: json['id'] as String,
        alias: json['alias'] as String,
        certPem: json['certPem'] as String,
        keyPem: json['keyPem'] as String,
      );

  SecurityContext securityContext() => SecurityContext(withTrustedRoots: false)
    ..useCertificateChainBytes(utf8.encode(certPem))
    ..usePrivateKeyBytes(utf8.encode(keyPem));
}

/// Tworzy samopodpisany certyfikat RSA 2048 (ważny 10 lat).
({String certPem, String keyPem}) generateCertificate(String commonName) {
  final pair = CryptoUtils.generateRSAKeyPair(keySize: 2048);
  final privateKey = pair.privateKey as RSAPrivateKey;
  final publicKey = pair.publicKey as RSAPublicKey;
  final csr = X509Utils.generateRsaCsrPem(
    {'CN': commonName, 'O': 'Przesyl'},
    privateKey,
    publicKey,
  );
  final cert = X509Utils.generateSelfSignedCertificate(
    privateKey,
    csr,
    3650,
    serialNumber: DateTime.now().millisecondsSinceEpoch.toString(),
  );
  return (certPem: cert, keyPem: CryptoUtils.encodeRSAPrivateKeyToPemPkcs1(privateKey));
}

String defaultAlias() {
  // iOS zwraca jako nazwę hosta „localhost”.
  if (Platform.isIOS) return 'iPhone';
  if (Platform.isAndroid) return 'Telefon';
  var host = Platform.localHostname;
  host = host.replaceAll(RegExp(r'\.local$'), '');
  if (host.isEmpty) host = Platform.operatingSystem;
  return host.length > 40 ? host.substring(0, 40) : host;
}

/// Wczytuje tożsamość z [dir]/identity.json albo tworzy nową.
Future<DeviceIdentity> loadOrCreateIdentity(Directory dir, {String? alias}) async {
  final file = File(p.join(dir.path, 'identity.json'));
  if (await file.exists()) {
    try {
      final json = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      final identity = DeviceIdentity.fromJson(json);
      if (identity.alias == 'localhost') {
        identity.alias = defaultAlias();
        await saveIdentity(dir, identity);
      }
      return identity;
    } catch (_) {
      // Uszkodzony plik: tworzymy nową tożsamość (sparowane urządzenia
      // trzeba będzie sparować ponownie).
    }
  }
  final id = newDeviceId();
  final name = alias ?? defaultAlias();
  // Generowanie klucza RSA trwa chwilę, więc robimy to poza wątkiem UI.
  final generated = await Isolate.run(() => generateCertificate('przesyl-$id'));
  final identity = DeviceIdentity(
    id: id,
    alias: name,
    certPem: generated.certPem,
    keyPem: generated.keyPem,
  );
  await saveIdentity(dir, identity);
  return identity;
}

Future<void> saveIdentity(Directory dir, DeviceIdentity identity) async {
  await dir.create(recursive: true);
  final file = File(p.join(dir.path, 'identity.json'));
  final tmp = File('${file.path}.tmp');
  await tmp.writeAsString(jsonEncode(identity.toJson()), flush: true);
  await tmp.rename(file.path);
}
