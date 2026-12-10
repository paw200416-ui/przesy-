import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'identity.dart';
import 'models.dart';
import 'protocol.dart';

/// Błąd zrozumiały dla użytkownika.
class PrzesylException implements Exception {
  PrzesylException(this.message, {this.retryable = false});
  final String message;

  /// Błąd chwilowy (urządzenie niedostępne): wiadomość czeka w skrzynce.
  final bool retryable;
  @override
  String toString() => message;
}

class ActivePairCode {
  ActivePairCode(this.code) : expires = DateTime.now().add(Protocol.pairCodeLifetime);
  final String code;
  final DateTime expires;
  int failedAttempts = 0;
  bool get isExpired => DateTime.now().isAfter(expires);
}

typedef AddressResolver = ({String host, int port})? Function(String deviceId);

/// Obsługa zapytań pod [Protocol.pathSyncPrefix] od sparowanego urządzenia.
typedef SyncRequestHandler = Future<void> Function(HttpRequest request, PairedDevice device, String action);

/// Serce aplikacji: serwer HTTPS, klient, parowanie i przesyłanie.
/// Czysty Dart (bez Fluttera), żeby dało się go testować.
class PrzesylNode {
  PrzesylNode({
    required this.identity,
    required this.dataDir,
    required this.downloadDir,
    this.platform = '',
    this.preferredPort = Protocol.defaultPort,
  });

  final DeviceIdentity identity;
  final Directory dataDir;
  Directory downloadDir;

  /// Gdzie zapisywać odebrane foldery (od razu na stałe, bo bywają ogromne).
  Directory? folderSaveDir;
  final String platform;
  final int preferredPort;

  /// Podpowiada aktualny adres urządzenia (np. z mDNS).
  AddressResolver? resolveAddress;

  /// Wywoływane, gdy uruchomiono drugą kopię aplikacji na tym komputerze.
  void Function()? onShowRequested;

  /// Synchronizacja folderów (ustawiana z zewnątrz).
  SyncRequestHandler? syncHandler;

  final Map<String, PairedDevice> paired = {};
  final List<TransferItem> history = [];
  ActivePairCode? _pairCode;
  HttpServer? _server;

  final StreamController<void> _changes = StreamController<void>.broadcast();
  Stream<void> get changes => _changes.stream;

  final StreamController<TransferItem> _incoming = StreamController<TransferItem>.broadcast();

  final StreamController<({String deviceId, String text})> _clipboard =
      StreamController<({String deviceId, String text})>.broadcast();

  /// Schowek odebrany od sparowanego urządzenia.
  Stream<({String deviceId, String text})> get clipboardReceived => _clipboard.stream;

  /// Zakończone odbiory (pliki i teksty).
  Stream<TransferItem> get received => _incoming.stream;

  final StreamController<String> _unpaired = StreamController<String>.broadcast();

  /// Id urządzenia, z którym właśnie usunięto parowanie.
  Stream<String> get unpaired => _unpaired.stream;

  int _boundPort = 0;
  int get port => _boundPort;

  ActivePairCode? get pairCode {
    final code = _pairCode;
    if (code != null && code.isExpired) _pairCode = null;
    return _pairCode;
  }

  void _notify() {
    if (!_changes.isClosed) _changes.add(null);
    if (_server != null) saveHistorySoon();
  }

  // ---------------------------------------------------------------- start/stop

  Future<void> start() async {
    await _loadPaired();
    await _loadHistory();
    final context = identity.securityContext();
    _server = await _bind(context, preferredPort) ?? await _bind(context, 0);
    if (_server == null) {
      throw PrzesylException('Nie udało się uruchomić serwera.');
    }
    _boundPort = _server!.port;
    _server!.listen(_handle, onError: (_) {});
    _outboxTimer = Timer.periodic(Protocol.outboxRetry, (_) => _flushAll());
  }

  Future<HttpServer?> _bind(SecurityContext context, int port) async {
    try {
      return await HttpServer.bindSecure(InternetAddress.anyIPv6, port, context, v6Only: false);
    } on SocketException {
      try {
        return await HttpServer.bindSecure(InternetAddress.anyIPv4, port, context);
      } on SocketException {
        return null;
      }
    }
  }

  /// Na telefonie system potrafi zamknąć gniazdo serwera, gdy aplikacja
  /// jest w tle. Po powrocie sprawdzamy je i w razie potrzeby uruchamiamy
  /// serwer ponownie. Zwraca true, jeśli serwer został uruchomiony od nowa.
  Future<bool> ensureServerAlive() async {
    final server = _server;
    if (server != null) {
      try {
        final socket = await Socket.connect(InternetAddress.loopbackIPv4, _boundPort,
            timeout: const Duration(seconds: 1));
        socket.destroy();
        return false;
      } catch (_) {
        await server.close(force: true);
      }
    }
    final context = identity.securityContext();
    final previousPort = server != null ? _boundPort : preferredPort;
    _server = await _bind(context, previousPort) ?? await _bind(context, 0);
    if (_server == null) throw PrzesylException('Nie udało się uruchomić serwera.');
    _boundPort = _server!.port;
    _server!.listen(_handle, onError: (_) {});
    _notify();
    return true;
  }

  /// Tylko do testów: symuluje zamknięcie gniazda przez system.
  Future<void> debugKillServerSocket() async => _server?.close(force: true);

  Future<void> stop() async {
    _outboxTimer?.cancel();
    await saveHistoryNow();
    await _server?.close(force: true);
    _server = null;
    await _changes.close();
    await _incoming.close();
    await _clipboard.close();
    await _unpaired.close();
  }

  // ------------------------------------------------------------------- zapis

  File get _pairedFile => File(p.join(dataDir.path, 'paired.json'));

  Future<void> _loadPaired() async {
    paired.clear();
    if (!await _pairedFile.exists()) return;
    try {
      final list = jsonDecode(await _pairedFile.readAsString()) as List<dynamic>;
      for (final entry in list) {
        final device = PairedDevice.fromJson(entry as Map<String, dynamic>);
        paired[device.id] = device;
      }
    } catch (_) {
      // Uszkodzony plik: zaczynamy od pustej listy.
    }
  }

  Future<void> _savePaired() async {
    await dataDir.create(recursive: true);
    final tmp = File('${_pairedFile.path}.tmp');
    await tmp.writeAsString(
      jsonEncode(paired.values.map((d) => d.toJson()).toList()),
      flush: true,
    );
    await tmp.rename(_pairedFile.path);
  }

  File get _historyFile => File(p.join(dataDir.path, 'history.json'));
  Timer? _historySaveTimer;

  Future<void> _loadHistory() async {
    history.clear();
    if (!await _historyFile.exists()) return;
    try {
      final list = jsonDecode(await _historyFile.readAsString()) as List<dynamic>;
      for (final entry in list) {
        final item = TransferItem.fromJson(entry as Map<String, dynamic>);
        if (item == null) continue;
        if (item.status == TransferStatus.inProgress) {
          if (item.direction == TransferDirection.outgoing && item.kind != TransferKind.clipboard) {
            item.status = TransferStatus.pending;
            item.transferred = 0;
          } else {
            item.status = TransferStatus.failed;
            item.error = 'Przerwano (aplikacja została zamknięta).';
          }
        }
        // Niezapisane pliki z poprzedniego uruchomienia już nie istnieją.
        if (item.kind == TransferKind.file &&
            item.direction == TransferDirection.incoming &&
            !item.saved &&
            (item.path == null || !File(item.path!).existsSync())) {
          item.discarded = true;
        }
        history.add(item);
      }
    } catch (_) {
      // Uszkodzona historia: zaczynamy od pustej.
    }
  }

  /// Zapisuje historię rozmów (z małym opóźnieniem, żeby nie pisać
  /// na dysk przy każdym kawałku pliku).
  void saveHistorySoon() {
    _historySaveTimer?.cancel();
    _historySaveTimer = Timer(const Duration(milliseconds: 500), saveHistoryNow);
  }

  Future<void> saveHistoryNow() async {
    _historySaveTimer?.cancel();
    try {
      await dataDir.create(recursive: true);
      final tmp = File('${_historyFile.path}.tmp');
      await tmp.writeAsString(jsonEncode(history.map((h) => h.toJson()).toList()), flush: true);
      await tmp.rename(_historyFile.path);
    } catch (_) {}
  }

  // ---------------------------------------------------------------- parowanie

  /// Pokazuje nowy kod parowania (unieważnia poprzedni).
  ActivePairCode startPairing() {
    _pairCode = ActivePairCode(newPairCode());
    _notify();
    return _pairCode!;
  }

  void cancelPairing() {
    _pairCode = null;
    _notify();
  }

  /// Paruje z urządzeniem pod [host]:[port], które pokazuje [code].
  Future<PairedDevice> pairWith({
    required String host,
    required int port,
    required String code,
  }) async {
    code = code.replaceAll(RegExp(r'\s'), '');
    if (!RegExp(r'^\d{6}$').hasMatch(code)) {
      throw PrzesylException('Kod musi mieć 6 cyfr.');
    }
    // 1. Pobieramy informacje i zapamiętujemy odcisk certyfikatu.
    String? serverFp;
    final info = await _jsonRequest(
      'GET',
      _uri(host, port, Protocol.pathInfo),
      onFingerprint: (fp) => serverFp = fp,
    );
    if (serverFp == null) throw PrzesylException('Brak certyfikatu drugiej strony.');
    final serverId = info['id'] as String;
    if (serverId == identity.id) {
      throw PrzesylException('To jest to samo urządzenie.');
    }

    // 2. Wysyłamy dowód znajomości kodu, przypięty do tego samego certyfikatu.
    final myToken = newToken();
    final Map<String, dynamic> response;
    try {
      response = await _jsonRequest(
        'POST',
        _uri(host, port, Protocol.pathPair),
        expectedFingerprint: serverFp,
        body: {
          'id': identity.id,
          'alias': identity.alias,
          'platform': platform,
          'fingerprint': identity.fingerprint,
          'port': this.port,
          'token': myToken,
          'proof': pairRequestProof(
            code: code,
            serverFingerprint: serverFp!,
            clientFingerprint: identity.fingerprint,
            clientId: identity.id,
          ),
        },
      );
    } on _HttpStatusException catch (e) {
      if (e.error == 'bad_code') throw PrzesylException('Nieprawidłowy kod.');
      if (e.error == 'no_code') {
        throw PrzesylException('Na drugim urządzeniu nie ma aktywnego kodu. Kliknij tam „Pokaż kod”.');
      }
      rethrow;
    }

    // 3. Sprawdzamy, że druga strona też zna kod.
    final expectedProof = pairResponseProof(
      code: code,
      serverFingerprint: serverFp!,
      clientFingerprint: identity.fingerprint,
      serverId: serverId,
    );
    if (response['id'] != serverId ||
        !constantTimeEquals(response['proof'] as String? ?? '', expectedProof)) {
      throw PrzesylException('Druga strona nie potwierdziła kodu. Parowanie przerwane.');
    }

    final device = PairedDevice(
      id: serverId,
      alias: response['alias'] as String? ?? 'Urządzenie',
      platform: response['platform'] as String? ?? '',
      fingerprint: serverFp!,
      outToken: response['token'] as String,
      inToken: myToken,
      lastHost: host,
      lastPort: port,
    );
    paired[device.id] = device;
    await _savePaired();
    _notify();
    return device;
  }

  /// Aktualizuje nazwę sparowanego urządzenia (np. gdy ją zmieniło).
  Future<void> updateAlias(String deviceId, String alias) async {
    final device = paired[deviceId];
    alias = alias.trim();
    if (device == null || alias.isEmpty || device.alias == alias) return;
    device.alias = alias.length > 60 ? alias.substring(0, 60) : alias;
    await _savePaired();
    _notify();
  }

  /// Usuwa parowanie (i próbuje powiadomić drugą stronę).
  Future<void> unpair(String deviceId) async {
    final device = paired[deviceId];
    if (device == null) return;
    try {
      final address = _addressOf(device);
      await _jsonRequest(
        'POST',
        _uri(address.host, address.port, Protocol.pathUnpair),
        expectedFingerprint: device.fingerprint,
        headers: _authHeaders(device),
        body: const {},
        timeout: const Duration(seconds: 3),
      );
    } catch (_) {
      // Druga strona niedostępna: usuwamy tylko u nas.
    }
    paired.remove(deviceId);
    _unpaired.add(deviceId);
    await _savePaired();
    _notify();
  }

  // ------------------------------------------------------------- wysyłanie

  /// Wysyła tekst. Gdy urządzenie jest niedostępne, wiadomość czeka
  /// w skrzynce nadawczej i dotrze sama, gdy urządzenie się pojawi.
  Future<void> sendText(String deviceId, String text) async {
    final device = _requirePaired(deviceId);
    final item = TransferItem(
      direction: TransferDirection.outgoing,
      kind: TransferKind.text,
      deviceId: device.id,
      deviceAlias: device.alias,
      title: _preview(text),
      text: text,
      size: utf8.encode(text).length,
    );
    _addHistory(item);
    if (item.size > Protocol.maxTextBytes) {
      item.status = TransferStatus.failed;
      item.error = 'Tekst jest za długi (maks. 10 MB). Wyślij go jako plik.';
      _notify();
      throw PrzesylException(item.error!);
    }
    await _deliver(item, rethrowPermanent: true);
  }

  /// Wysyła schowek (bez wpisu w historii). Krótki limit czasu, bo to
  /// dzieje się w tle i nie może blokować kolejnych kopiowań.
  Future<void> sendClipboard(String deviceId, String text) async {
    final device = _requirePaired(deviceId);
    if (utf8.encode(text).length > Protocol.maxClipboardBytes) return;
    final address = _addressOf(device);
    await _jsonRequest(
      'POST',
      _uri(address.host, address.port, Protocol.pathClipboard),
      expectedFingerprint: device.fingerprint,
      headers: _authHeaders(device),
      body: {'text': text},
      timeout: const Duration(seconds: 4),
    );
    // Do rozmowy trafia dopiero schowek, który dotarł.
    final item = TransferItem(
      direction: TransferDirection.outgoing,
      kind: TransferKind.clipboard,
      deviceId: device.id,
      deviceAlias: device.alias,
      title: _preview(text),
      text: text,
      size: utf8.encode(text).length,
    )..status = TransferStatus.done;
    _addHistory(item);
    _notify();
  }

  /// Wysyła plik (z tą samą skrzynką nadawczą co tekst).
  Future<void> sendFile(String deviceId, String path) async {
    final device = _requirePaired(deviceId);
    final size = await File(path).length();
    final item = TransferItem(
      direction: TransferDirection.outgoing,
      kind: TransferKind.file,
      deviceId: device.id,
      deviceAlias: device.alias,
      title: p.basename(path),
      size: size,
      path: path,
    );
    _addHistory(item);
    await _deliver(item, rethrowPermanent: true);
  }

  /// Wysyła cały folder z podfolderami, plik po pliku. Po przerwaniu
  /// (np. zniknęło Wi-Fi) wznawia od plików, których jeszcze nie ma.
  Future<void> sendFolder(String deviceId, String path) async {
    final device = _requirePaired(deviceId);
    final files = await _listFolder(Directory(path));
    final item = TransferItem(
      direction: TransferDirection.outgoing,
      kind: TransferKind.folder,
      deviceId: device.id,
      deviceAlias: device.alias,
      title: p.basename(p.normalize(path)),
      size: files.fold<int>(0, (sum, f) => sum + f.size),
      path: path,
      transferId: newToken(),
    );
    _addHistory(item);
    await _deliver(item, rethrowPermanent: true);
  }

  final Set<TransferItem> _cancelled = {};

  /// Anuluje wysyłanie (także czekające w skrzynce).
  void cancel(TransferItem item) {
    if (item.direction != TransferDirection.outgoing) return;
    if (item.status == TransferStatus.pending) {
      item.status = TransferStatus.failed;
      item.error = 'Anulowano.';
      _notify();
      saveHistorySoon();
    } else if (item.status == TransferStatus.inProgress) {
      _cancelled.add(item);
    }
  }

  /// Ponawia nieudane wysyłanie (folder wznawia od brakujących plików).
  Future<void> retry(TransferItem item) async {
    if (item.direction != TransferDirection.outgoing || item.status != TransferStatus.failed) return;
    await _deliver(item, rethrowPermanent: false);
    saveHistorySoon();
  }

  static Future<List<({String rel, int size, File file})>> _listFolder(Directory root) async {
    if (!await root.exists()) throw PrzesylException('Folder już nie istnieje na tym urządzeniu.');
    final result = <({String rel, int size, File file})>[];
    await for (final entity in root.list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      if (entity.path.endsWith('.przesyl-part')) continue;
      final rel = p.split(p.relative(entity.path, from: root.path)).join('/');
      try {
        result.add((rel: rel, size: await entity.length(), file: entity));
      } catch (_) {
        // Plik systemowy bez dostępu: pomijamy.
      }
    }
    return result;
  }

  void _checkCancelled(TransferItem item) {
    if (_cancelled.remove(item)) throw PrzesylException('Anulowano.');
  }

  Future<void> _uploadFolder(TransferItem item, PairedDevice device) async {
    final files = await _listFolder(Directory(item.path!));
    final address = _addressOf(device);
    final start = await _jsonRequest(
      'POST',
      _uri(address.host, address.port, Protocol.pathFolderStart),
      expectedFingerprint: device.fingerprint,
      headers: _authHeaders(device),
      body: {
        'id': item.transferId,
        'name': item.title,
        'files': [for (final f in files) {'p': f.rel, 's': f.size}],
      },
      timeout: const Duration(minutes: 2),
    );
    final have = (start['have'] as List<dynamic>? ?? const []).cast<String>().toSet();
    item.transferred = files.where((f) => have.contains(f.rel)).fold<int>(0, (sum, f) => sum + f.size);
    item.markProgressStart();
    _notify();
    var lastNotify = DateTime.now();
    for (final f in files) {
      if (have.contains(f.rel)) continue;
      _checkCancelled(item);
      final client = _client(expectedFingerprint: device.fingerprint);
      try {
        final HttpClientRequest request;
        try {
          request = await client.postUrl(_uri(address.host, address.port, Protocol.pathFolderFile));
        } on HandshakeException {
          throw PrzesylException('Certyfikat drugiego urządzenia się nie zgadza.');
        }
        _authHeaders(device).forEach(request.headers.set);
        request.headers.set(Protocol.headerTransferId, item.transferId!);
        request.headers.set(Protocol.headerRelPath, Uri.encodeComponent(f.rel));
        request.headers.set(Protocol.headerFileSize, f.size.toString());
        request.headers.contentType = ContentType.binary;
        request.contentLength = f.size;
        await request.addStream(f.file.openRead().map((chunk) {
          if (_cancelled.contains(item)) throw PrzesylException('Anulowano.');
          item.transferred += chunk.length;
          final now = DateTime.now();
          if (now.difference(lastNotify).inMilliseconds > 250) {
            lastNotify = now;
            _notify();
          }
          return chunk;
        }));
        await _readJson(await request.close());
      } finally {
        client.close(force: true);
      }
    }
    _checkCancelled(item);
    await _jsonRequest(
      'POST',
      _uri(address.host, address.port, Protocol.pathFolderDone),
      expectedFingerprint: device.fingerprint,
      headers: _authHeaders(device),
      body: {'id': item.transferId},
    );
  }

  // ------------------------------------------------------- skrzynka nadawcza

  final Set<String> _flushing = {};
  Timer? _outboxTimer;

  /// Liczba wiadomości czekających na dostarczenie do urządzenia.
  int pendingCount(String deviceId) => history
      .where((h) => h.deviceId == deviceId && h.status == TransferStatus.pending)
      .length;

  /// Próbuje dostarczyć zaległe wiadomości do urządzenia, od najstarszej.
  /// Przerywa przy pierwszej, która nadal nie dochodzi.
  Future<void> flushOutbox(String deviceId) async {
    if (_server == null || !_flushing.add(deviceId)) return;
    try {
      final pending = history.reversed
          .where((h) => h.deviceId == deviceId && h.status == TransferStatus.pending)
          .toList();
      for (final item in pending) {
        await _deliver(item, rethrowPermanent: false);
        if (item.status == TransferStatus.pending) break;
      }
    } finally {
      _flushing.remove(deviceId);
    }
  }

  void _flushAll() {
    final ids = {
      for (final h in history)
        if (h.status == TransferStatus.pending) h.deviceId,
    };
    for (final id in ids) {
      unawaited(flushOutbox(id));
    }
  }

  /// Daje znać sparowanym urządzeniom, że jesteśmy dostępni (np. po
  /// otwarciu aplikacji na iPhonie), żeby wysłały nam zaległe wiadomości.
  Future<void> sayHello() async {
    await Future.wait(paired.values.map((device) async {
      try {
        final address = _addressOf(device);
        await _jsonRequest(
          'POST',
          _uri(address.host, address.port, Protocol.pathHello),
          expectedFingerprint: device.fingerprint,
          headers: _authHeaders(device),
          body: const {},
          timeout: const Duration(seconds: 4),
        );
      } catch (_) {}
    }));
    _flushAll();
  }

  Future<void> _deliver(TransferItem item, {required bool rethrowPermanent}) async {
    final device = paired[item.deviceId];
    if (device == null) {
      item.status = TransferStatus.failed;
      item.error = 'Urządzenie nie jest już sparowane.';
      _notify();
      return;
    }
    item.status = TransferStatus.inProgress;
    item.transferred = 0;
    item.error = null;
    item.markProgressStart();
    _notify();
    try {
      if (item.kind == TransferKind.file) {
        await _uploadFile(item, device);
      } else if (item.kind == TransferKind.folder) {
        await _uploadFolder(item, device);
      } else {
        final address = _addressOf(device);
        await _jsonRequest(
          'POST',
          _uri(address.host, address.port, Protocol.pathText),
          expectedFingerprint: device.fingerprint,
          headers: _authHeaders(device),
          body: {'text': item.text ?? ''},
        );
      }
      item.transferred = item.size;
      item.status = TransferStatus.done;
    } catch (e) {
      _cancelled.remove(item);
      if (_isRetryable(e)) {
        item.status = TransferStatus.pending;
        item.transferred = 0;
        item.error = null;
      } else {
        item.status = TransferStatus.failed;
        item.error = _describe(e);
        if (rethrowPermanent) rethrow;
      }
    } finally {
      _notify();
    }
  }

  static bool _isRetryable(Object e) =>
      (e is PrzesylException && e.retryable) ||
      e is SocketException ||
      e is HttpException ||
      e is TimeoutException;

  Future<void> _uploadFile(TransferItem item, PairedDevice device) async {
    final file = File(item.path!);
    if (!await file.exists()) {
      throw PrzesylException('Plik już nie istnieje na tym urządzeniu.');
    }
    final size = await file.length();
    final address = _addressOf(device);
    final client = _client(expectedFingerprint: device.fingerprint);
    try {
      final HttpClientRequest request;
      try {
        request = await client.postUrl(_uri(address.host, address.port, Protocol.pathFile));
      } on HandshakeException {
        throw PrzesylException(
            'Certyfikat drugiego urządzenia się nie zgadza. Jeśli przeinstalowano aplikację, usuń parowanie i sparuj ponownie.');
      }
      _authHeaders(device).forEach(request.headers.set);
      request.headers.set(Protocol.headerFileName, Uri.encodeComponent(p.basename(item.path!)));
      request.headers.set(Protocol.headerFileSize, size.toString());
      request.headers.contentType = ContentType.binary;
      request.contentLength = size;
      var lastNotify = DateTime.now();
      await request.addStream(file.openRead().map((chunk) {
        item.transferred += chunk.length;
        final now = DateTime.now();
        if (now.difference(lastNotify).inMilliseconds > 150) {
          lastNotify = now;
          _notify();
        }
        return chunk;
      }));
      final response = await request.close();
      await _readJson(response);
    } finally {
      client.close(force: true);
    }
  }

  // ------------------------------------------------------------------ serwer

  Future<void> _handle(HttpRequest request) async {
    try {
      final path = request.uri.path;
      if (request.method == 'GET' && path == Protocol.pathInfo) {
        return _sendJson(request, 200, {
          'id': identity.id,
          'alias': identity.alias,
          'platform': platform,
          'fingerprint': identity.fingerprint,
          'version': Protocol.version,
        });
      }
      if (request.method == 'POST' && path == Protocol.pathShow) {
        await request.drain<void>().catchError((_) {});
        final remote = request.connectionInfo?.remoteAddress;
        // Na gnieździe IPv6 połączenie z 127.0.0.1 widać jako ::ffff:127.0.0.1.
        final local = remote != null &&
            (remote.isLoopback || remote.address.toLowerCase().startsWith('::ffff:127.'));
        if (!local) return _sendJson(request, 403, {'error': 'forbidden'});
        onShowRequested?.call();
        return _sendJson(request, 200, {'ok': true, 'id': identity.id});
      }
      if (request.method == 'POST' && path == Protocol.pathPair) {
        return await _handlePair(request);
      }
      if (request.method == 'POST' &&
          (path == Protocol.pathText ||
              path == Protocol.pathFile ||
              path == Protocol.pathUnpair ||
              path == Protocol.pathClipboard ||
              path == Protocol.pathHello ||
              path == Protocol.pathFolderStart ||
              path == Protocol.pathFolderFile ||
              path == Protocol.pathFolderDone)) {
        final device = _authenticate(request);
        if (device == null) {
          await request.drain<void>().catchError((_) {});
          return _sendJson(request, 401, {'error': 'unauthorized'});
        }
        await _rememberAddress(device, request);
        if (path == Protocol.pathText) return await _handleText(request, device);
        if (path == Protocol.pathClipboard) return await _handleClipboard(request, device);
        if (path == Protocol.pathHello) {
          await request.drain<void>().catchError((_) {});
          return _sendJson(request, 200, {'ok': true});
        }
        if (path == Protocol.pathFile) return await _handleFile(request, device);
        if (path == Protocol.pathFolderStart) return await _handleFolderStart(request, device);
        if (path == Protocol.pathFolderFile) return await _handleFolderFile(request, device);
        if (path == Protocol.pathFolderDone) return await _handleFolderDone(request, device);
        return await _handleUnpair(request, device);
      }
      if (path.startsWith(Protocol.pathSyncPrefix) && syncHandler != null) {
        final device = _authenticate(request);
        if (device == null) {
          await request.drain<void>().catchError((_) {});
          return _sendJson(request, 401, {'error': 'unauthorized'});
        }
        await _rememberAddress(device, request);
        return await syncHandler!(request, device, path.substring(Protocol.pathSyncPrefix.length));
      }
      await request.drain<void>().catchError((_) {});
      return _sendJson(request, 404, {'error': 'not_found'});
    } catch (e) {
      try {
        _sendJson(request, 500, {'error': 'internal'});
      } catch (_) {}
    }
  }

  Future<void> _handlePair(HttpRequest request) async {
    final body = await _readBodyJson(request, maxBytes: 64 * 1024);
    final code = pairCode;
    if (code == null) return _sendJson(request, 403, {'error': 'no_code'});

    final clientId = body['id'];
    final clientFp = body['fingerprint'];
    final token = body['token'];
    final proof = body['proof'];
    if (clientId is! String || clientFp is! String || token is! String || proof is! String ||
        clientId == identity.id || token.length < 32) {
      return _sendJson(request, 400, {'error': 'bad_request'});
    }
    final expected = pairRequestProof(
      code: code.code,
      serverFingerprint: identity.fingerprint,
      clientFingerprint: clientFp,
      clientId: clientId,
    );
    if (!constantTimeEquals(proof, expected)) {
      code.failedAttempts++;
      if (code.failedAttempts >= Protocol.maxPairAttempts) _pairCode = null;
      _notify();
      return _sendJson(request, 403, {'error': 'bad_code'});
    }

    final rawPort = body['port'];
    final device = PairedDevice(
      id: clientId,
      alias: _cleanAlias(body['alias']),
      platform: body['platform'] is String ? body['platform'] as String : '',
      fingerprint: clientFp,
      outToken: token,
      inToken: newToken(),
      lastHost: request.connectionInfo?.remoteAddress.address,
      lastPort: rawPort is int && rawPort > 0 && rawPort < 65536 ? rawPort : null,
    );
    paired[device.id] = device;
    _pairCode = null;
    await _savePaired();
    _notify();
    return _sendJson(request, 200, {
      'id': identity.id,
      'alias': identity.alias,
      'platform': platform,
      'token': device.inToken,
      'proof': pairResponseProof(
        code: code.code,
        serverFingerprint: identity.fingerprint,
        clientFingerprint: clientFp,
        serverId: identity.id,
      ),
    });
  }

  Future<void> _handleUnpair(HttpRequest request, PairedDevice device) async {
    await request.drain<void>().catchError((_) {});
    paired.remove(device.id);
    _unpaired.add(device.id);
    await _savePaired();
    _notify();
    return _sendJson(request, 200, {'ok': true});
  }

  Future<void> _handleClipboard(HttpRequest request, PairedDevice device) async {
    final body = await _readBodyJson(request, maxBytes: Protocol.maxClipboardBytes + 1024);
    final text = body['text'];
    if (text is! String) return _sendJson(request, 400, {'error': 'bad_request'});
    final item = TransferItem(
      direction: TransferDirection.incoming,
      kind: TransferKind.clipboard,
      deviceId: device.id,
      deviceAlias: device.alias,
      title: _preview(text),
      text: text,
      size: utf8.encode(text).length,
    )..status = TransferStatus.done;
    _addHistory(item);
    _notify();
    if (!_clipboard.isClosed) _clipboard.add((deviceId: device.id, text: text));
    return _sendJson(request, 200, {'ok': true});
  }

  Future<void> _handleText(HttpRequest request, PairedDevice device) async {
    final body = await _readBodyJson(request, maxBytes: Protocol.maxTextBytes + 1024);
    final text = body['text'];
    if (text is! String) return _sendJson(request, 400, {'error': 'bad_request'});
    final item = TransferItem(
      direction: TransferDirection.incoming,
      kind: TransferKind.text,
      deviceId: device.id,
      deviceAlias: device.alias,
      title: _preview(text),
      text: text,
      size: utf8.encode(text).length,
    )
      ..status = TransferStatus.done;
    item.transferred = item.size;
    _addHistory(item);
    _incoming.add(item);
    _notify();
    return _sendJson(request, 200, {'ok': true});
  }

  Future<void> _handleFile(HttpRequest request, PairedDevice device) async {
    final rawName = request.headers.value(Protocol.headerFileName);
    final size = int.tryParse(request.headers.value(Protocol.headerFileSize) ?? '');
    if (rawName == null || size == null || size < 0) {
      await request.drain<void>().catchError((_) {});
      return _sendJson(request, 400, {'error': 'bad_request'});
    }
    String decoded;
    try {
      decoded = Uri.decodeComponent(rawName);
    } catch (_) {
      decoded = rawName;
    }
    final dir = downloadDir;
    await dir.create(recursive: true);
    final name = uniqueName(
      sanitizeFileName(decoded),
      (candidate) =>
          File(p.join(dir.path, candidate)).existsSync() ||
          File(p.join(dir.path, '.$candidate.przesyl-part')).existsSync(),
    );
    final target = File(p.join(dir.path, name));
    final part = File(p.join(dir.path, '.$name.przesyl-part'));

    final item = TransferItem(
      direction: TransferDirection.incoming,
      kind: TransferKind.file,
      deviceId: device.id,
      deviceAlias: device.alias,
      title: name,
      size: size,
      path: target.path,
    )..markProgressStart();
    _addHistory(item);
    _notify();

    final sink = part.openWrite();
    var lastNotify = DateTime.now();
    try {
      await for (final chunk in request) {
        item.transferred += chunk.length;
        if (item.transferred > size) {
          throw PrzesylException('Otrzymano więcej danych niż zapowiedziano.');
        }
        sink.add(chunk);
        final now = DateTime.now();
        if (now.difference(lastNotify).inMilliseconds > 150) {
          lastNotify = now;
          _notify();
        }
      }
      await sink.flush();
      await sink.close();
      if (item.transferred != size) {
        throw PrzesylException('Przesyłanie przerwane (odebrano ${item.transferred} z $size B).');
      }
      await part.rename(target.path);
      item.status = TransferStatus.done;
      _incoming.add(item);
      _notify();
      return _sendJson(request, 200, {'ok': true});
    } catch (e) {
      try {
        await sink.close();
      } catch (_) {}
      try {
        if (await part.exists()) await part.delete();
      } catch (_) {}
      item.status = TransferStatus.failed;
      item.error = _describe(e);
      _notify();
      try {
        _sendJson(request, 400, {'error': 'transfer_failed'});
      } catch (_) {}
    }
  }

  // ------------------------------------------------- odbieranie folderów

  TransferItem? _incomingFolder(String? id, PairedDevice device) => id == null
      ? null
      : history
          .where((h) =>
              h.kind == TransferKind.folder &&
              h.direction == TransferDirection.incoming &&
              h.transferId == id &&
              h.deviceId == device.id)
          .firstOrNull;

  Future<void> _handleFolderStart(HttpRequest request, PairedDevice device) async {
    final body = await _readBodyJson(request, maxBytes: 64 * 1024 * 1024);
    final id = body['id'];
    final files = body['files'];
    if (id is! String || id.length < 8 || files is! List) return _sendJson(request, 400, {'error': 'bad_request'});
    var item = _incomingFolder(id, device);
    if (item == null || item.path == null) {
      final base = folderSaveDir ?? downloadDir;
      await base.create(recursive: true);
      var name = sanitizeFileName(_cleanAlias(body['name']));
      var target = Directory(p.join(base.path, name));
      var n = 1;
      while (await target.exists() || await File(target.path).exists()) {
        target = Directory(p.join(base.path, '$name ($n)'));
        n++;
      }
      await target.create(recursive: true);
      var total = 0;
      for (final f in files) {
        if (f is Map && f['s'] is int) total += f['s'] as int;
      }
      item = TransferItem(
        direction: TransferDirection.incoming,
        kind: TransferKind.folder,
        deviceId: device.id,
        deviceAlias: device.alias,
        title: p.basename(target.path),
        size: total,
        path: target.path,
        transferId: id,
      )..saved = true;
      _addHistory(item);
    }
    // Pliki, które już mamy w całości (wznawianie).
    final have = <String>[];
    var haveBytes = 0;
    for (final f in files) {
      if (f is! Map || f['p'] is! String || f['s'] is! int) continue;
      final full = safeJoin(item.path!, f['p'] as String);
      if (full == null) continue;
      final file = File(full);
      if (await file.exists() && await file.length() == f['s']) {
        have.add(f['p'] as String);
        haveBytes += f['s'] as int;
      }
    }
    item.status = TransferStatus.inProgress;
    item.error = null;
    item.transferred = haveBytes;
    item.markProgressStart();
    _notify();
    saveHistorySoon();
    return _sendJson(request, 200, {'have': have});
  }

  Future<void> _handleFolderFile(HttpRequest request, PairedDevice device) async {
    final item = _incomingFolder(request.headers.value(Protocol.headerTransferId), device);
    final rel = Uri.decodeComponent(request.headers.value(Protocol.headerRelPath) ?? '');
    final full = item?.path == null ? null : safeJoin(item!.path!, rel);
    if (item == null || full == null) {
      await request.drain<void>().catchError((_) {});
      return _sendJson(request, 400, {'error': 'bad_path'});
    }
    final target = File(full);
    final part = File('$full.przesyl-part');
    try {
      await target.parent.create(recursive: true);
      final sink = part.openWrite();
      var lastNotify = DateTime.now();
      try {
        await sink.addStream(request.map((chunk) {
          item.transferred += chunk.length;
          final now = DateTime.now();
          if (now.difference(lastNotify).inMilliseconds > 250) {
            lastNotify = now;
            _notify();
          }
          return chunk;
        }));
      } finally {
        await sink.close();
      }
      final expected = int.tryParse(request.headers.value(Protocol.headerFileSize) ?? '');
      if (expected != null && await part.length() != expected) {
        throw PrzesylException('Plik dotarł niekompletny.');
      }
      if (await target.exists()) await target.delete();
      await part.rename(full);
      return _sendJson(request, 200, {'ok': true});
    } catch (e) {
      try {
        if (await part.exists()) await part.delete();
      } catch (_) {}
      item.status = TransferStatus.failed;
      item.error = 'Przerwano. Przesyłanie wznowi się od miejsca, w którym stanęło.';
      _notify();
      saveHistorySoon();
      try {
        _sendJson(request, 400, {'error': 'transfer_failed'});
      } catch (_) {}
    }
  }

  Future<void> _handleFolderDone(HttpRequest request, PairedDevice device) async {
    final body = await _readBodyJson(request, maxBytes: 4096);
    final item = _incomingFolder(body['id'] as String?, device);
    if (item == null) return _sendJson(request, 404, {'error': 'unknown'});
    item.status = TransferStatus.done;
    item.transferred = item.size;
    item.error = null;
    _notify();
    _incoming.add(item);
    await saveHistoryNow();
    return _sendJson(request, 200, {'ok': true});
  }

  PairedDevice? _authenticate(HttpRequest request) {
    final id = request.headers.value(Protocol.headerId);
    final auth = request.headers.value(HttpHeaders.authorizationHeader);
    if (id == null || auth == null || !auth.startsWith('Bearer ')) return null;
    final device = paired[id];
    if (device == null) return null;
    return constantTimeEquals(auth.substring(7), device.inToken) ? device : null;
  }

  Future<void> _rememberAddress(PairedDevice device, HttpRequest request) async {
    final host = request.connectionInfo?.remoteAddress.address;
    final port = int.tryParse(request.headers.value(Protocol.headerPort) ?? '');
    var changed = false;
    if (host != null && host != device.lastHost) {
      device.lastHost = host;
      changed = true;
    }
    if (port != null && port > 0 && port < 65536 && port != device.lastPort) {
      device.lastPort = port;
      changed = true;
    }
    if (changed) await _savePaired();
    // Urządzenie właśnie się odezwało, więc jest dostępne: dostarczamy zaległe.
    if (pendingCount(device.id) > 0) unawaited(flushOutbox(device.id));
  }

  // ------------------------------------------- zapytania dla synchronizacji

  /// Zapytanie JSON do sparowanego urządzenia (z uwierzytelnieniem).
  Future<Map<String, dynamic>> deviceJson(
    String deviceId,
    String action, {
    Map<String, String>? query,
    Map<String, dynamic>? body,
    Duration timeout = const Duration(seconds: 30),
  }) {
    final device = _requirePaired(deviceId);
    final address = _addressOf(device);
    return _jsonRequest(
      'POST',
      _uri(address.host, address.port, Protocol.pathSyncPrefix + action, query),
      expectedFingerprint: device.fingerprint,
      headers: _authHeaders(device),
      body: body ?? const {},
      timeout: timeout,
    );
  }

  /// Pobiera plik z urządzenia do [target] (przez plik .part).
  Future<void> deviceDownload(String deviceId, String action, Map<String, String> query, File target) async {
    final device = _requirePaired(deviceId);
    final address = _addressOf(device);
    final client = _client(expectedFingerprint: device.fingerprint);
    final part = File('${target.path}.przesyl-part');
    try {
      final request = await client.getUrl(_uri(address.host, address.port, Protocol.pathSyncPrefix + action, query));
      _authHeaders(device).forEach(request.headers.set);
      final response = await request.close();
      if (response.statusCode != 200) {
        await _readJson(response);
        throw PrzesylException('Błąd pobierania (${response.statusCode}).');
      }
      await target.parent.create(recursive: true);
      final sink = part.openWrite();
      try {
        await sink.addStream(response);
      } finally {
        await sink.close();
      }
      if (Platform.isWindows && await target.exists()) await target.delete();
      await part.rename(target.path);
    } on HandshakeException {
      throw PrzesylException('Certyfikat drugiego urządzenia się nie zgadza.');
    } catch (_) {
      try {
        if (await part.exists()) await part.delete();
      } catch (_) {}
      rethrow;
    } finally {
      client.close(force: true);
    }
  }

  /// Wysyła plik [source] do urządzenia.
  Future<Map<String, dynamic>> deviceUpload(
      String deviceId, String action, Map<String, String> query, File source) async {
    final device = _requirePaired(deviceId);
    final address = _addressOf(device);
    final client = _client(expectedFingerprint: device.fingerprint);
    try {
      final request = await client.postUrl(_uri(address.host, address.port, Protocol.pathSyncPrefix + action, query));
      _authHeaders(device).forEach(request.headers.set);
      request.headers.contentType = ContentType.binary;
      request.contentLength = await source.length();
      await request.addStream(source.openRead());
      final response = await request.close();
      return await _readJson(response);
    } on HandshakeException {
      throw PrzesylException('Certyfikat drugiego urządzenia się nie zgadza.');
    } finally {
      client.close(force: true);
    }
  }

  /// Odpowiedź JSON na zapytanie synchronizacji.
  void sendJson(HttpRequest request, int status, Map<String, dynamic> body) => _sendJson(request, status, body);

  /// Odczyt JSON z zapytania synchronizacji.
  Future<Map<String, dynamic>> readBodyJson(HttpRequest request, {int maxBytes = 8 * 1024 * 1024}) =>
      _readBodyJson(request, maxBytes: maxBytes);

  // ----------------------------------------------------------- pomocnicze

  PairedDevice _requirePaired(String deviceId) {
    final device = paired[deviceId];
    if (device == null) throw PrzesylException('To urządzenie nie jest sparowane.');
    return device;
  }

  ({String host, int port}) _addressOf(PairedDevice device) {
    final resolved = resolveAddress?.call(device.id);
    if (resolved != null) return resolved;
    if (device.lastHost != null && device.lastPort != null) {
      return (host: device.lastHost!, port: device.lastPort!);
    }
    throw PrzesylException('Nie wiem, gdzie jest „${device.alias}”. Czy jest włączone i w tej samej sieci?',
        retryable: true);
  }

  Map<String, String> _authHeaders(PairedDevice device) => {
        Protocol.headerId: identity.id,
        Protocol.headerPort: port.toString(),
        HttpHeaders.authorizationHeader: 'Bearer ${device.outToken}',
      };

  Uri _uri(String host, int port, String path, [Map<String, String>? query]) {
    // Adres IPv6 z identyfikatorem strefy (fe80::1%en0) nie mieści się w URI.
    final cleanHost = host.contains('%') ? host.substring(0, host.indexOf('%')) : host;
    return Uri(
        scheme: 'https', host: cleanHost, port: port, path: path, queryParameters: query?.isEmpty ?? true ? null : query);
  }

  HttpClient _client({String? expectedFingerprint, void Function(String fp)? onFingerprint}) {
    final client = HttpClient(context: SecurityContext(withTrustedRoots: false))
      ..connectionTimeout = const Duration(seconds: 5)
      ..idleTimeout = const Duration(seconds: 15);
    client.badCertificateCallback = (cert, host, port) {
      final fp = fingerprintOfDer(cert.der);
      onFingerprint?.call(fp);
      return expectedFingerprint == null || constantTimeEquals(fp, expectedFingerprint);
    };
    return client;
  }

  Future<Map<String, dynamic>> _jsonRequest(
    String method,
    Uri uri, {
    String? expectedFingerprint,
    void Function(String fp)? onFingerprint,
    Map<String, String> headers = const {},
    Map<String, dynamic>? body,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final client = _client(expectedFingerprint: expectedFingerprint, onFingerprint: onFingerprint);
    try {
      return await () async {
        final request = await client.openUrl(method, uri);
        headers.forEach(request.headers.set);
        if (body != null) {
          final bytes = utf8.encode(jsonEncode(body));
          request.headers.contentType = ContentType.json;
          request.contentLength = bytes.length;
          request.add(bytes);
        }
        final response = await request.close();
        return _readJson(response);
      }()
          .timeout(timeout);
    } on HandshakeException {
      throw PrzesylException(
          'Certyfikat drugiego urządzenia się nie zgadza. Jeśli przeinstalowano aplikację, usuń parowanie i sparuj ponownie.');
    } on SocketException {
      throw PrzesylException('Nie można połączyć się z urządzeniem. Czy jest włączone i w tej samej sieci?',
          retryable: true);
    } on TimeoutException {
      throw PrzesylException('Urządzenie nie odpowiada.', retryable: true);
    } finally {
      client.close(force: true);
    }
  }

  Future<Map<String, dynamic>> _readJson(HttpClientResponse response) async {
    final text = await utf8.decodeStream(response);
    Map<String, dynamic> json;
    try {
      json = text.isEmpty ? <String, dynamic>{} : jsonDecode(text) as Map<String, dynamic>;
    } catch (_) {
      json = <String, dynamic>{};
    }
    if (response.statusCode == 401) {
      throw PrzesylException('Drugie urządzenie nas nie rozpoznaje. Usuń parowanie i sparuj ponownie.');
    }
    if (response.statusCode != 200) {
      throw _HttpStatusException(response.statusCode, json['error'] as String?);
    }
    return json;
  }

  Future<Map<String, dynamic>> _readBodyJson(HttpRequest request, {required int maxBytes}) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in request) {
      builder.add(chunk);
      if (builder.length > maxBytes) throw PrzesylException('Za duże zapytanie.');
    }
    final decoded = jsonDecode(utf8.decode(builder.takeBytes()));
    if (decoded is! Map<String, dynamic>) throw PrzesylException('Złe zapytanie.');
    return decoded;
  }

  void _sendJson(HttpRequest request, int status, Map<String, dynamic> body) {
    final bytes = utf8.encode(jsonEncode(body));
    request.response
      ..statusCode = status
      ..headers.contentType = ContentType.json
      ..contentLength = bytes.length
      ..add(bytes);
    request.response.close().catchError((_) {});
  }

  void _addHistory(TransferItem item) {
    history.insert(0, item);
    if (history.length > 1000) history.removeRange(1000, history.length);
  }

  String _cleanAlias(Object? raw) {
    if (raw is! String || raw.trim().isEmpty) return 'Urządzenie';
    final alias = raw.trim();
    return alias.length > 60 ? alias.substring(0, 60) : alias;
  }

  static String _preview(String text) {
    final oneLine = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    return oneLine.length > 80 ? '${oneLine.substring(0, 80)}…' : oneLine;
  }

  static String _describe(Object e) {
    if (e is PrzesylException) return e.message;
    if (e is SocketException || e is HttpException) {
      return 'Połączenie przerwane.';
    }
    if (e is HandshakeException) return 'Certyfikat drugiego urządzenia się nie zgadza.';
    if (e is FileSystemException) return 'Błąd zapisu/odczytu pliku: ${e.message}';
    return e.toString();
  }
}

class _HttpStatusException extends PrzesylException {
  _HttpStatusException(this.status, this.error) : super('Błąd drugiego urządzenia ($status${error != null ? ', $error' : ''}).');
  final int status;
  final String? error;
}
