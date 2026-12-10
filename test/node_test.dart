import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:przesyl/core/identity.dart';
import 'package:przesyl/core/models.dart';
import 'package:przesyl/core/node.dart';
import 'package:przesyl/core/protocol.dart';

Future<PrzesylNode> makeNode(Directory root, String name) async {
  final dataDir = Directory(p.join(root.path, name, 'data'));
  await dataDir.create(recursive: true);
  final identity = await loadOrCreateIdentity(dataDir, alias: name);
  final node = PrzesylNode(
    identity: identity,
    dataDir: dataDir,
    downloadDir: Directory(p.join(root.path, name, 'downloads')),
    platform: 'test',
    preferredPort: 0,
  );
  await node.start();
  return node;
}

void main() {
  late Directory root;
  late PrzesylNode mac;
  late PrzesylNode pc;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('przesyl_test');
    mac = await makeNode(root, 'mac');
    pc = await makeNode(root, 'pc');
  });

  tearDown(() async {
    await mac.stop();
    await pc.stop();
    await root.delete(recursive: true);
  });

  Future<void> pair() async {
    final code = pc.startPairing().code;
    await mac.pairWith(host: '127.0.0.1', port: pc.port, code: code);
  }

  test('parowanie poprawnym kodem zapisuje urządzenie po obu stronach', () async {
    await pair();
    expect(mac.paired.keys, [pc.identity.id]);
    expect(pc.paired.keys, [mac.identity.id]);
    expect(mac.paired[pc.identity.id]!.fingerprint, pc.identity.fingerprint);
    expect(pc.paired[mac.identity.id]!.fingerprint, mac.identity.fingerprint);
    expect(pc.pairCode, isNull, reason: 'kod jest jednorazowy');
  });

  test('zły kod jest odrzucany, a po 5 próbach kod wygasa', () async {
    final code = pc.startPairing().code;
    final wrong = code == '000000' ? '111111' : '000000';
    for (var i = 0; i < Protocol.maxPairAttempts; i++) {
      await expectLater(
        mac.pairWith(host: '127.0.0.1', port: pc.port, code: wrong),
        throwsA(isA<PrzesylException>().having((e) => e.message, 'message', 'Nieprawidłowy kod.')),
      );
    }
    expect(pc.pairCode, isNull);
    await expectLater(
      mac.pairWith(host: '127.0.0.1', port: pc.port, code: code),
      throwsA(isA<PrzesylException>()),
    );
    expect(mac.paired, isEmpty);
    expect(pc.paired, isEmpty);
  });

  test('parowanie bez aktywnego kodu się nie udaje', () async {
    await expectLater(
      mac.pairWith(host: '127.0.0.1', port: pc.port, code: '123456'),
      throwsA(isA<PrzesylException>()),
    );
  });

  test('tekst w obie strony (z polskimi znakami)', () async {
    await pair();
    final onPc = pc.received.first;
    await mac.sendText(pc.identity.id, 'Zażółć gęślą jaźń');
    expect((await onPc).text, 'Zażółć gęślą jaźń');

    final onMac = mac.received.first;
    await pc.sendText(mac.identity.id, 'odpowiedź z PC');
    expect((await onMac).text, 'odpowiedź z PC');
  });

  test('plik 5 MB dociera bez zmian, kolizja nazw dostaje (1)', () async {
    await pair();
    final rnd = Random(42);
    final bytes = List<int>.generate(5 * 1024 * 1024, (_) => rnd.nextInt(256));
    final src = File(p.join(root.path, 'Raport końcowy.pdf'));
    await src.writeAsBytes(bytes);

    await mac.sendFile(pc.identity.id, src.path);
    await mac.sendFile(pc.identity.id, src.path);

    final first = File(p.join(pc.downloadDir.path, 'Raport końcowy.pdf'));
    final second = File(p.join(pc.downloadDir.path, 'Raport końcowy (1).pdf'));
    expect(await first.readAsBytes(), bytes);
    expect(await second.readAsBytes(), bytes);
    final leftovers = pc.downloadDir.listSync().where((e) => e.path.endsWith('.przesyl-part'));
    expect(leftovers, isEmpty);
    expect(mac.history.first.status, TransferStatus.done);
  });

  test('pusty plik też działa', () async {
    await pair();
    final src = File(p.join(root.path, 'pusty.txt'));
    await src.writeAsBytes([]);
    await pc.sendFile(mac.identity.id, src.path);
    expect(await File(p.join(mac.downloadDir.path, 'pusty.txt')).length(), 0);
  });

  test('niesparowane urządzenie z cudzym tokenem jest odrzucane', () async {
    await pair();
    final intruder = await makeNode(root, 'intruz');
    try {
      // Intruz kopiuje wpis z poprawnym id Maca, ale bez prawdziwego tokenu.
      final real = mac.paired[pc.identity.id]!;
      intruder.paired[pc.identity.id] = PairedDevice(
        id: real.id,
        alias: real.alias,
        platform: real.platform,
        fingerprint: real.fingerprint,
        outToken: newToken(),
        inToken: newToken(),
        lastHost: '127.0.0.1',
        lastPort: pc.port,
      );
      await expectLater(
        intruder.sendText(pc.identity.id, 'atak'),
        throwsA(isA<PrzesylException>().having((e) => e.message, 'message', contains('nie rozpoznaje'))),
      );
    } finally {
      await intruder.stop();
    }
  });

  test('podmieniony certyfikat po drugiej stronie jest wykrywany', () async {
    await pair();
    final impostor = await makeNode(root, 'podszywacz');
    try {
      final device = mac.paired[pc.identity.id]!;
      device.lastPort = impostor.port; // ruch trafia do kogoś innego
      await expectLater(
        mac.sendText(pc.identity.id, 'tajne'),
        throwsA(isA<PrzesylException>().having((e) => e.message, 'message', contains('Certyfikat'))),
      );
    } finally {
      await impostor.stop();
    }
  });

  test('usunięcie parowania działa po obu stronach', () async {
    await pair();
    await mac.unpair(pc.identity.id);
    expect(mac.paired, isEmpty);
    expect(pc.paired, isEmpty);
  });

  test('parowanie przetrwa ponowne uruchomienie', () async {
    await pair();
    await pc.stop();
    pc = await makeNode(root, 'pc');
    mac.paired[pc.identity.id]!.lastPort = pc.port;
    final onPc = pc.received.first;
    await mac.sendText(pc.identity.id, 'po restarcie');
    expect((await onPc).text, 'po restarcie');
  });

  test('serwer wraca po zamknięciu gniazda (jak na iPhonie w tle)', () async {
    await pair();
    expect(await pc.ensureServerAlive(), isFalse, reason: 'działający serwer zostaje');
    await pc.debugKillServerSocket();
    expect(await pc.ensureServerAlive(), isTrue);
    mac.paired[pc.identity.id]!.lastPort = pc.port;
    final onPc = pc.received.first;
    await mac.sendText(pc.identity.id, 'po powrocie');
    expect((await onPc).text, 'po powrocie');
  });

  test('schowek dociera i trafia do rozmowy po obu stronach', () async {
    await pair();
    final onPc = pc.clipboardReceived.first;
    await mac.sendClipboard(pc.identity.id, 'skopiowane na Macu ✂');
    final got = await onPc;
    expect(got.text, 'skopiowane na Macu ✂');
    expect(got.deviceId, mac.identity.id);
    expect(pc.history.single.kind, TransferKind.clipboard);
    expect(mac.history.single.kind, TransferKind.clipboard);
  });

  test('schowek od niesparowanego jest odrzucany', () async {
    await pair();
    final intruder = await makeNode(root, 'intruz2');
    try {
      final real = mac.paired[pc.identity.id]!;
      intruder.paired[pc.identity.id] = PairedDevice(
        id: real.id,
        alias: real.alias,
        platform: real.platform,
        fingerprint: real.fingerprint,
        outToken: newToken(),
        inToken: newToken(),
        lastHost: '127.0.0.1',
        lastPort: pc.port,
      );
      await expectLater(intruder.sendClipboard(pc.identity.id, 'x'), throwsA(isA<PrzesylException>()));
    } finally {
      await intruder.stop();
    }
  });

  test('rozmowa zostaje po ponownym uruchomieniu', () async {
    await pair();
    await mac.sendText(pc.identity.id, 'pierwsza wiadomość');
    await pc.stop();
    pc = await makeNode(root, 'pc');
    expect(pc.history.single.text, 'pierwsza wiadomość');
    expect(pc.history.single.direction, TransferDirection.incoming);
  });

  test('wiadomość do wyłączonego urządzenia czeka i dochodzi po jego powrocie', () async {
    await pair();
    await pc.stop();
    // Nie rzuca błędu: wiadomość czeka w skrzynce.
    await mac.sendText(pc.identity.id, 'czekam na Ciebie');
    final src = File(p.join(root.path, 'zdjecie.jpg'))..writeAsBytesSync(List.filled(1000, 7));
    await mac.sendFile(pc.identity.id, src.path);
    expect(mac.history.map((h) => h.status), everyElement(TransferStatus.pending));
    expect(mac.pendingCount(pc.identity.id), 2);

    // PC wraca (na innym porcie) i daje znać, że jest.
    pc = await makeNode(root, 'pc');
    final received = pc.received.take(2).toList();
    await pc.sayHello();
    final items = await received.timeout(const Duration(seconds: 10));
    expect(items.first.text, 'czekam na Ciebie', reason: 'kolejność zachowana');
    expect(items.last.title, 'zdjecie.jpg');
    // Odbiorca zgłasza odbiór chwilę przed odpowiedzią do nadawcy.
    for (var i = 0; i < 50 && mac.history.any((h) => h.status != TransferStatus.done); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(mac.pendingCount(pc.identity.id), 0);
    expect(mac.history.map((h) => h.status), everyElement(TransferStatus.done));
  });

  test('skrzynka przetrwa ponowne uruchomienie nadawcy', () async {
    await pair();
    await pc.stop();
    await mac.sendText(pc.identity.id, 'zaległa');
    await mac.stop();
    mac = await makeNode(root, 'mac');
    expect(mac.pendingCount(pc.identity.id), 1);
    pc = await makeNode(root, 'pc');
    final got = pc.received.first;
    mac.paired[pc.identity.id]!.lastPort = pc.port;
    await mac.flushOutbox(pc.identity.id);
    expect((await got).text, 'zaległa');
  });

  group('sanitizeFileName', () {
    test('usuwa ścieżki i niedozwolone znaki', () {
      expect(sanitizeFileName('../../etc/passwd'), 'passwd');
      expect(sanitizeFileName(r'C:\Users\x\a.txt'), 'a.txt');
      expect(sanitizeFileName('a<b>c:d?.txt'), 'a_b_c_d_.txt');
      expect(sanitizeFileName('CON.txt'), '_CON.txt');
      expect(sanitizeFileName('plik. '), 'plik');
      expect(sanitizeFileName('..'), 'plik');
      expect(sanitizeFileName('zdjęcie ąę.jpg'), 'zdjęcie ąę.jpg');
    });
  });

  test('druga kopia na tym komputerze może poprosić o pokazanie okna', () async {
    var shown = 0;
    mac.onShowRequested = () => shown++;
    final client = HttpClient()..badCertificateCallback = (_, _, _) => true;
    final request = await client.postUrl(Uri.parse('https://127.0.0.1:${mac.port}${Protocol.pathShow}'));
    final response = await request.close();
    await response.drain<void>();
    client.close(force: true);
    expect(response.statusCode, 200);
    expect(shown, 1);
  });

  group('wysyłanie folderu', () {
    Future<Directory> makeFolder() async {
      final dir = Directory(p.join(root.path, 'mac', 'Gra'));
      await Directory(p.join(dir.path, 'dane', 'mapy')).create(recursive: true);
      await File(p.join(dir.path, 'start.exe')).writeAsBytes(List.generate(200000, (i) => i % 256));
      await File(p.join(dir.path, 'dane', 'mapy', 'a.bin')).writeAsString('mapa');
      await File(p.join(dir.path, 'dane', 'pusty.txt')).writeAsString('');
      return dir;
    }

    test('cały folder z podfolderami trafia na drugie urządzenie', () async {
      await pair();
      pc.folderSaveDir = Directory(p.join(root.path, 'pc', 'zapisane'));
      final dir = await makeFolder();
      await mac.sendFolder(pc.identity.id, dir.path);
      final sent = mac.history.first;
      expect(sent.kind, TransferKind.folder);
      expect(sent.status, TransferStatus.done);
      final got = pc.history.first;
      expect(got.kind, TransferKind.folder);
      expect(got.status, TransferStatus.done);
      expect(got.path, p.join(root.path, 'pc', 'zapisane', 'Gra'));
      expect((await File(p.join(got.path!, 'start.exe')).readAsBytes()).length, 200000);
      expect(await File(p.join(got.path!, 'dane', 'mapy', 'a.bin')).readAsString(), 'mapa');
      expect(File(p.join(got.path!, 'dane', 'pusty.txt')).existsSync(), isTrue);
      expect(got.transferred, got.size);
    });

    test('ponowne wysłanie wznawia: pliki, które już są, nie idą drugi raz', () async {
      await pair();
      pc.folderSaveDir = Directory(p.join(root.path, 'pc', 'zapisane'));
      final dir = await makeFolder();
      await mac.sendFolder(pc.identity.id, dir.path);
      final sent = mac.history.first;
      final got = pc.history.first;
      // Udajemy przerwanie: jeden plik zniknął u odbiorcy.
      await File(p.join(got.path!, 'dane', 'mapy', 'a.bin')).delete();
      sent.status = TransferStatus.failed;
      await mac.retry(sent);
      expect(sent.status, TransferStatus.done);
      expect(pc.history.where((h) => h.kind == TransferKind.folder).length, 1, reason: 'ten sam wpis');
      expect(await File(p.join(got.path!, 'dane', 'mapy', 'a.bin')).readAsString(), 'mapa');
    });

    test('ścieżki spoza folderu są odrzucane', () {
      expect(safeJoin('/x', 'a/b'), p.join('/x', 'a', 'b'));
      for (final bad in ['../a', '/etc', 'a/../../b', r'a\b', '']) {
        expect(safeJoin('/x', bad), isNull, reason: bad);
      }
    });
  });
}
