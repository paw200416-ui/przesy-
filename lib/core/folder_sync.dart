import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'models.dart';
import 'node.dart';
import 'protocol.dart';

/// Folder synchronizowany z jednym sparowanym urządzeniem.
///
/// Synchronizację prowadzi zawsze strona, która ją założyła ([owner]):
/// porównuje oba foldery z zapamiętanym stanem z ostatniej synchronizacji
/// i kopiuje zmiany w obie strony. Druga strona tylko odpowiada na zapytania
/// i daje znać („poke”), gdy coś się u niej zmieniło.
class SyncFolder {
  SyncFolder({
    required this.id,
    required this.deviceId,
    required this.name,
    required this.path,
    required this.owner,
    this.lastSync,
    this.lastError,
    this.fileCount = 0,
  });

  final String id;
  final String deviceId;
  final String name;
  String path;
  final bool owner;
  DateTime? lastSync;
  String? lastError;
  int fileCount;

  /// Czy właśnie trwa synchronizacja (tylko w pamięci).
  bool running = false;

  Map<String, dynamic> toJson() => {
        'id': id,
        'deviceId': deviceId,
        'name': name,
        'path': path,
        'owner': owner,
        if (lastSync != null) 'lastSync': lastSync!.toIso8601String(),
        if (lastError != null) 'lastError': lastError,
        'fileCount': fileCount,
      };

  static SyncFolder fromJson(Map<String, dynamic> j) => SyncFolder(
        id: j['id'] as String,
        deviceId: j['deviceId'] as String,
        name: j['name'] as String,
        path: j['path'] as String,
        owner: j['owner'] as bool? ?? false,
        lastSync: DateTime.tryParse(j['lastSync'] as String? ?? ''),
        lastError: j['lastError'] as String?,
        fileCount: j['fileCount'] as int? ?? 0,
      );
}

/// Stan pliku: rozmiar, czas zmiany i skrót SHA-256 treści.
class FileState {
  FileState(this.size, this.mtime, this.hash);
  final int size;
  final int mtime;
  final String hash;

  Map<String, dynamic> toJson() => {'s': size, 'm': mtime, 'h': hash};
  static FileState fromJson(Map<String, dynamic> j) => FileState(j['s'] as int, j['m'] as int, j['h'] as String);
}

/// Pliki pomijane przy synchronizacji: ukryte, systemowe i tymczasowe.
bool isIgnoredName(String name) {
  final lower = name.toLowerCase();
  return name.startsWith('.') ||
      name.startsWith(r'~$') ||
      lower == 'thumbs.db' ||
      lower == 'desktop.ini' ||
      lower.endsWith('.przesyl-part') ||
      lower.endsWith('.tmp') ||
      lower.endsWith('.crdownload') ||
      lower.endsWith('.download');
}

/// Zamienia ścieżkę względną z drugiego urządzenia („a/b.txt”) na ścieżkę
/// w folderze [root]. Zwraca null, gdy ścieżka próbuje wyjść poza folder.
String? resolveInside(String root, String rel) {
  if (rel.isEmpty || rel.startsWith('/') || rel.contains('\\') || rel.contains('\u0000')) return null;
  final parts = rel.split('/');
  for (final part in parts) {
    if (part.isEmpty || part == '.' || part == '..' || part.contains(':')) return null;
    if (isIgnoredName(part)) return null;
  }
  final full = p.normalize(p.joinAll([root, ...parts]));
  return p.isWithin(root, full) ? full : null;
}

/// „raport.docx” → „raport (konflikt Mac).docx”.
String conflictName(String rel, String alias) {
  final dir = p.posix.dirname(rel);
  final base = p.posix.basenameWithoutExtension(rel);
  final ext = p.posix.extension(rel);
  final clean = alias.replaceAll(RegExp(r'[\\/:*?"<>|]'), '').trim();
  final name = '$base (konflikt ${clean.isEmpty ? 'drugie urządzenie' : clean})$ext';
  return dir == '.' ? name : '$dir/$name';
}

/// Plan jednej synchronizacji (osobno, żeby dało się go przetestować).
enum SyncAction { upload, download, deleteRemote, deleteLocal, conflict, none }

SyncAction planFor(FileState? local, FileState? remote, String? base) {
  final l = local?.hash;
  final r = remote?.hash;
  if (l == r) return SyncAction.none;
  final localChanged = l != base;
  final remoteChanged = r != base;
  if (!remoteChanged) return l == null ? SyncAction.deleteRemote : SyncAction.upload;
  if (!localChanged) return r == null ? SyncAction.deleteLocal : SyncAction.download;
  // Zmiany po obu stronach.
  if (l == null) return SyncAction.download; // usunięte tu, zmienione tam: zostaje zmiana
  if (r == null) return SyncAction.upload; // zmienione tu, usunięte tam
  return SyncAction.conflict;
}

class FolderSyncService {
  FolderSyncService({
    required this.node,
    required this.dataDir,
    required this.defaultLocation,
    required this.isOnline,
    this.watchFolders = true,
  });

  /// Obserwowanie zmian w folderach (w testach wyłączone).
  final bool watchFolders;

  final PrzesylNode node;
  final Directory dataDir;

  /// Gdzie utworzyć folder, gdy synchronizację zaproponowało drugie urządzenie.
  final String Function(String name) defaultLocation;

  /// Czy urządzenie jest teraz widoczne w sieci.
  final bool Function(String deviceId) isOnline;

  final List<SyncFolder> folders = [];
  final StreamController<void> _changes = StreamController<void>.broadcast();
  Stream<void> get changes => _changes.stream;

  final Map<String, StreamSubscription<FileSystemEvent>> _watchers = {};
  final Map<String, Timer> _debounce = {};
  Timer? _timer;
  StreamSubscription<String>? _unpairedSub;

  static const Duration interval = Duration(seconds: 30);

  File get _configFile => File(p.join(dataDir.path, 'sync-folders.json'));
  Directory get _stateDir => Directory(p.join(dataDir.path, 'sync-state'));
  Directory get trashDir => Directory(p.join(dataDir.path, 'sync-kosz'));

  Future<void> start() async {
    await _load();
    node.syncHandler = _handle;
    _unpairedSub = node.unpaired.listen((deviceId) async {
      for (final f in folders.where((f) => f.deviceId == deviceId).toList()) {
        await _forget(f);
      }
    });
    for (final f in folders) {
      _watch(f);
    }
    _timer = Timer.periodic(interval, (_) => syncAllOnline());
    unawaited(_cleanTrash());
    unawaited(syncAllOnline());
  }

  Future<void> stop() async {
    _timer?.cancel();
    await _unpairedSub?.cancel();
    for (final w in _watchers.values) {
      await w.cancel();
    }
    _watchers.clear();
    for (final t in _debounce.values) {
      t.cancel();
    }
    await _changes.close();
  }

  List<SyncFolder> foldersFor(String deviceId) => folders.where((f) => f.deviceId == deviceId).toList();

  // --------------------------------------------------------------- zarządzanie

  /// Zakłada synchronizację folderu [path] z urządzeniem (musi być w sieci).
  Future<SyncFolder> addFolder(String deviceId, String path) async {
    final dir = Directory(path);
    if (!await dir.exists()) throw PrzesylException('Folder nie istnieje.');
    if (folders.any((f) => f.deviceId == deviceId && p.equals(f.path, path))) {
      throw PrzesylException('Ten folder jest już synchronizowany z tym urządzeniem.');
    }
    final name = p.basename(p.normalize(path));
    final folder = SyncFolder(id: newToken(), deviceId: deviceId, name: name, path: path, owner: true);
    await node.deviceJson(deviceId, 'offer', body: {'id': folder.id, 'name': name});
    folders.add(folder);
    await _save();
    _watch(folder);
    _notify();
    unawaited(syncNow(folder));
    return folder;
  }

  /// Kończy synchronizację (pliki zostają na obu urządzeniach).
  Future<void> removeFolder(SyncFolder folder) async {
    try {
      await node.deviceJson(folder.deviceId, 'remove', query: {'id': folder.id}, timeout: const Duration(seconds: 5));
    } catch (_) {
      // Drugie urządzenie usunie wpis przy najbliższym kontakcie (404).
    }
    await _forget(folder);
  }

  /// Zmienia folder na tym urządzeniu. Zawartość obu folderów zostanie
  /// połączona od nowa (nic nie jest usuwane).
  Future<void> changePath(SyncFolder folder, String newPath) async {
    if (!await Directory(newPath).exists()) throw PrzesylException('Folder nie istnieje.');
    folder.path = newPath;
    await _deleteState(folder);
    if (!folder.owner) {
      try {
        await node.deviceJson(folder.deviceId, 'reset', query: {'id': folder.id});
      } catch (_) {}
    }
    await _save();
    await _watchers.remove(folder.id)?.cancel();
    _watch(folder);
    _notify();
    _requestSync(folder);
  }

  Future<void> _forget(SyncFolder folder) async {
    folders.remove(folder);
    await _watchers.remove(folder.id)?.cancel();
    _debounce.remove(folder.id)?.cancel();
    await _deleteState(folder);
    await _save();
    _notify();
  }

  /// Synchronizuje wszystkie foldery z urządzeniami, które są w sieci.
  Future<void> syncAllOnline() async {
    for (final f in List.of(folders)) {
      if (isOnline(f.deviceId)) _requestSync(f, immediate: true);
    }
  }

  /// Urządzenie pojawiło się w sieci.
  void deviceOnline(String deviceId) {
    for (final f in foldersFor(deviceId)) {
      _requestSync(f, immediate: true);
    }
  }

  void _requestSync(SyncFolder folder, {bool immediate = false}) {
    _debounce.remove(folder.id)?.cancel();
    void run() {
      if (folder.owner) {
        unawaited(syncNow(folder));
      } else {
        unawaited(node
            .deviceJson(folder.deviceId, 'poke', query: {'id': folder.id}, timeout: const Duration(seconds: 5))
            .then((_) {}, onError: (_) {}));
      }
    }

    if (immediate) {
      run();
    } else {
      _debounce[folder.id] = Timer(const Duration(seconds: 3), run);
    }
  }

  void _watch(SyncFolder folder) {
    if (!watchFolders || Platform.isIOS || Platform.isAndroid) return;
    try {
      _watchers[folder.id] = Directory(folder.path).watch(recursive: true).listen((event) {
        if (isIgnoredName(p.basename(event.path))) return;
        _requestSync(folder);
      }, onError: (_) {});
    } catch (_) {
      // Bez obserwowania folder i tak synchronizuje się co 30 s.
    }
  }

  // ------------------------------------------------------------ synchronizacja

  /// Jedna pełna synchronizacja (prowadzi ją właściciel).
  Future<void> syncNow(SyncFolder folder) async {
    if (!folder.owner || folder.running) return;
    folder.running = true;
    _notify();
    try {
      await _syncOnce(folder);
      folder.lastError = null;
      folder.lastSync = DateTime.now();
      try {
        await node.deviceJson(folder.deviceId, 'done',
            query: {'id': folder.id}, body: {'time': folder.lastSync!.toIso8601String(), 'count': folder.fileCount});
      } catch (_) {}
    } on _NotFoundOnRemote {
      // Drugie urządzenie zakończyło tę synchronizację.
      folder.running = false;
      await _forget(folder);
      return;
    } catch (e) {
      folder.lastError = e is PrzesylException ? e.message : e.toString();
    } finally {
      folder.running = false;
    }
    await _save();
    _notify();
  }

  Future<void> _syncOnce(SyncFolder folder) async {
    final root = Directory(folder.path);
    if (!await root.exists()) {
      throw PrzesylException('Nie ma folderu ${folder.path} (odłączony dysk albo zmieniona nazwa?).');
    }
    final Map<String, dynamic> remoteJson;
    try {
      remoteJson = await node.deviceJson(folder.deviceId, 'manifest',
          query: {'id': folder.id}, timeout: const Duration(minutes: 10));
    } on PrzesylException catch (e) {
      if (e.message.contains('404')) throw _NotFoundOnRemote();
      rethrow;
    }
    if (remoteJson['missing'] == true) {
      throw PrzesylException('Na drugim urządzeniu nie ma synchronizowanego folderu.');
    }
    final remote = {
      for (final e in (remoteJson['files'] as Map<String, dynamic>? ?? const {}).entries)
        e.key: FileState.fromJson(e.value as Map<String, dynamic>),
    };
    final local = await scan(folder);
    final base = await _loadBase(folder);

    final paths = {...local.keys, ...remote.keys, ...base.keys}.toList()..sort();
    final plan = <String, SyncAction>{
      for (final rel in paths) rel: planFor(local[rel], remote[rel], base[rel]),
    };

    // Bezpiecznik: nie kasujemy hurtem (np. ktoś wyczyścił folder przez pomyłkę).
    final deletions =
        plan.values.where((a) => a == SyncAction.deleteLocal || a == SyncAction.deleteRemote).length;
    if (deletions > 20 && deletions > base.length / 2) {
      throw PrzesylException(
          'Wstrzymano: synchronizacja usunęłaby $deletions plików. Sprawdź folder; jeśli to zamierzone, zakończ i załóż synchronizację od nowa.');
    }

    final alias = node.paired[folder.deviceId]?.alias ?? 'drugie urządzenie';
    var sinceSave = 0;
    for (final rel in paths) {
      final action = plan[rel]!;
      final l = local[rel];
      final r = remote[rel];
      switch (action) {
        case SyncAction.none:
          if (l == null) {
            base.remove(rel);
          } else {
            base[rel] = l.hash;
          }
          continue;
        case SyncAction.upload:
          await _upload(folder, rel);
          base[rel] = l!.hash;
        case SyncAction.download:
          await _download(folder, rel, r!);
          base[rel] = r.hash;
        case SyncAction.deleteRemote:
          await node.deviceJson(folder.deviceId, 'delete', query: {'id': folder.id, 'path': rel});
          base.remove(rel);
        case SyncAction.deleteLocal:
          await moveToTrash(folder, rel);
          base.remove(rel);
        case SyncAction.conflict:
          // Zachowujemy obie wersje: ich wersja obok, pod inną nazwą.
          final other = conflictName(rel, alias);
          await _download(folder, rel, r!, saveAs: other);
          await _upload(folder, rel);
          await _upload(folder, other);
          base[rel] = l!.hash;
          base[other] = r.hash;
      }
      if (++sinceSave >= 20) {
        sinceSave = 0;
        await _saveBase(folder, base);
      }
    }
    await _saveBase(folder, base);
    folder.fileCount = base.length;
  }

  Future<void> _upload(SyncFolder folder, String rel) async {
    final full = resolveInside(folder.path, rel);
    if (full == null) return;
    final file = File(full);
    if (!await file.exists()) return;
    final mtime = (await file.lastModified()).millisecondsSinceEpoch;
    await node.deviceUpload(folder.deviceId, 'put', {'id': folder.id, 'path': rel, 'mtime': '$mtime'}, file);
  }

  Future<void> _download(SyncFolder folder, String rel, FileState remote, {String? saveAs}) async {
    final target = resolveInside(folder.path, saveAs ?? rel);
    if (target == null) return;
    final file = File(target);
    await node.deviceDownload(folder.deviceId, 'get', {'id': folder.id, 'path': rel}, file);
    try {
      await file.setLastModified(DateTime.fromMillisecondsSinceEpoch(remote.mtime));
    } catch (_) {}
    await _rememberHash(folder, saveAs ?? rel, file, remote.hash);
  }

  /// Usunięte pliki nie znikają od razu: trafiają do kosza Przesyła
  /// (czyszczonego po 30 dniach).
  Future<void> moveToTrash(SyncFolder folder, String rel) async {
    final full = resolveInside(folder.path, rel);
    if (full == null) return;
    final file = File(full);
    if (!await file.exists()) return;
    final stamp = DateTime.now().toIso8601String().replaceAll(':', '-').split('.').first;
    final target = File(p.joinAll([trashDir.path, folder.name, stamp, ...rel.split('/')]));
    await target.parent.create(recursive: true);
    try {
      await file.rename(target.path);
    } on FileSystemException {
      // Inny dysk: kopiujemy i usuwamy.
      await file.copy(target.path);
      await file.delete();
    }
  }

  Future<void> _cleanTrash() async {
    try {
      if (!await trashDir.exists()) return;
      final limit = DateTime.now().subtract(const Duration(days: 30));
      await for (final folder in trashDir.list()) {
        if (folder is! Directory) continue;
        await for (final stampDir in folder.list()) {
          final stat = await stampDir.stat();
          if (stat.modified.isBefore(limit)) await stampDir.delete(recursive: true);
        }
      }
    } catch (_) {}
  }

  // ----------------------------------------------------------------- skan

  /// Stan wszystkich plików w folderze. Skróty liczymy tylko dla plików,
  /// które zmieniły rozmiar albo czas zmiany od ostatniego razu.
  Future<Map<String, FileState>> scan(SyncFolder folder) async {
    final root = Directory(folder.path);
    final cache = await _loadCache(folder);
    final result = <String, FileState>{};
    if (!await root.exists()) return result;
    await for (final entity in _walk(root)) {
      final rel = p.split(p.relative(entity.path, from: root.path)).join('/');
      try {
        final stat = await entity.stat();
        final mtime = stat.modified.millisecondsSinceEpoch;
        final cached = cache[rel];
        if (cached != null && cached.size == stat.size && cached.mtime == mtime) {
          result[rel] = cached;
        } else {
          result[rel] = FileState(stat.size, mtime, await _hashFile(entity));
        }
      } catch (_) {
        // Plik zniknął albo jest zablokowany: następnym razem.
      }
    }
    await _saveCache(folder, result);
    return result;
  }

  Stream<File> _walk(Directory dir) async* {
    List<FileSystemEntity> entries;
    try {
      entries = await dir.list(followLinks: false).toList();
    } catch (_) {
      return;
    }
    for (final e in entries) {
      if (isIgnoredName(p.basename(e.path))) continue;
      if (e is File) {
        yield e;
      } else if (e is Directory) {
        yield* _walk(e);
      }
    }
  }

  static Future<String> _hashFile(File file) async => (await sha256.bind(file.openRead()).first).toString();

  Future<void> _rememberHash(SyncFolder folder, String rel, File file, String hash) async {
    try {
      final cache = await _loadCache(folder);
      final stat = await file.stat();
      cache[rel] = FileState(stat.size, stat.modified.millisecondsSinceEpoch, hash);
      await _saveCache(folder, cache);
    } catch (_) {}
  }

  // ------------------------------------------------------- strona odbierająca

  Future<void> _handle(HttpRequest request, PairedDevice device, String action) async {
    final id = request.uri.queryParameters['id'];
    if (action == 'offer') {
      final body = await node.readBodyJson(request, maxBytes: 64 * 1024);
      final offerId = body['id'];
      final rawName = body['name'];
      if (offerId is! String || offerId.length < 8 || rawName is! String) {
        return node.sendJson(request, 400, {'error': 'bad_request'});
      }
      if (!folders.any((f) => f.id == offerId)) {
        final name = sanitizeFileName(rawName);
        final path = await _freeDirectory(defaultLocation(name));
        await Directory(path).create(recursive: true);
        final folder = SyncFolder(id: offerId, deviceId: device.id, name: name, path: path, owner: false);
        folders.add(folder);
        await _save();
        _watch(folder);
        _notify();
      }
      return node.sendJson(request, 200, {'ok': true});
    }

    final folder = folders.where((f) => f.id == id && f.deviceId == device.id).firstOrNull;
    if (folder == null) {
      await request.drain<void>().catchError((_) {});
      return node.sendJson(request, 404, {'error': 'unknown_folder'});
    }

    switch (action) {
      case 'manifest':
        await request.drain<void>().catchError((_) {});
        if (!await Directory(folder.path).exists()) {
          return node.sendJson(request, 200, {'missing': true});
        }
        final files = await scan(folder);
        return node.sendJson(request, 200, {
          'files': {for (final e in files.entries) e.key: e.value.toJson()},
        });
      case 'get':
        final full = resolveInside(folder.path, request.uri.queryParameters['path'] ?? '');
        final file = full == null ? null : File(full);
        if (file == null || !await file.exists()) {
          return node.sendJson(request, 404, {'error': 'no_file'});
        }
        request.response
          ..statusCode = 200
          ..headers.contentType = ContentType.binary
          ..contentLength = await file.length();
        await request.response.addStream(file.openRead());
        await request.response.close();
        return;
      case 'put':
        final rel = request.uri.queryParameters['path'] ?? '';
        final full = resolveInside(folder.path, rel);
        if (full == null) {
          await request.drain<void>().catchError((_) {});
          return node.sendJson(request, 400, {'error': 'bad_path'});
        }
        final target = File(full);
        final part = File('$full.przesyl-part');
        await target.parent.create(recursive: true);
        final sink = part.openWrite();
        try {
          await sink.addStream(request);
        } finally {
          await sink.close();
        }
        if (Platform.isWindows && await target.exists()) await target.delete();
        await part.rename(full);
        final mtime = int.tryParse(request.uri.queryParameters['mtime'] ?? '');
        if (mtime != null) {
          try {
            await target.setLastModified(DateTime.fromMillisecondsSinceEpoch(mtime));
          } catch (_) {}
        }
        await _rememberHash(folder, rel, target, await _hashFile(target));
        return node.sendJson(request, 200, {'ok': true});
      case 'delete':
        await request.drain<void>().catchError((_) {});
        await moveToTrash(folder, request.uri.queryParameters['path'] ?? '');
        return node.sendJson(request, 200, {'ok': true});
      case 'poke':
        await request.drain<void>().catchError((_) {});
        if (folder.owner) _requestSync(folder, immediate: true);
        return node.sendJson(request, 200, {'ok': true});
      case 'reset':
        await request.drain<void>().catchError((_) {});
        await _deleteState(folder);
        if (folder.owner) _requestSync(folder);
        return node.sendJson(request, 200, {'ok': true});
      case 'done':
        final body = await node.readBodyJson(request, maxBytes: 4096);
        folder.lastSync = DateTime.now();
        folder.lastError = null;
        folder.fileCount = body['count'] as int? ?? folder.fileCount;
        await _save();
        _notify();
        return node.sendJson(request, 200, {'ok': true});
      case 'remove':
        await request.drain<void>().catchError((_) {});
        await _forget(folder);
        return node.sendJson(request, 200, {'ok': true});
    }
    await request.drain<void>().catchError((_) {});
    return node.sendJson(request, 404, {'error': 'not_found'});
  }

  Future<String> _freeDirectory(String wanted) async {
    var candidate = wanted;
    var n = 1;
    while (await Directory(candidate).exists() || await File(candidate).exists()) {
      candidate = '$wanted ($n)';
      n++;
    }
    return candidate;
  }

  // -------------------------------------------------------------------- zapis

  Future<void> _load() async {
    try {
      if (!await _configFile.exists()) return;
      final list = jsonDecode(await _configFile.readAsString()) as List<dynamic>;
      folders
        ..clear()
        ..addAll(list.map((e) => SyncFolder.fromJson(e as Map<String, dynamic>)));
      // Foldery urządzeń, z którymi nie ma już parowania.
      folders.removeWhere((f) => !node.paired.containsKey(f.deviceId));
    } catch (_) {}
  }

  Future<void> _save() async {
    final tmp = File('${_configFile.path}.tmp');
    await tmp.writeAsString(jsonEncode(folders.map((f) => f.toJson()).toList()));
    await tmp.rename(_configFile.path);
  }

  File _baseFile(SyncFolder f) => File(p.join(_stateDir.path, '${f.id}-base.json'));
  File _cacheFile(SyncFolder f) => File(p.join(_stateDir.path, '${f.id}-cache.json'));

  Future<Map<String, String>> _loadBase(SyncFolder f) async {
    try {
      final file = _baseFile(f);
      if (!await file.exists()) return {};
      return (jsonDecode(await file.readAsString()) as Map<String, dynamic>).cast<String, String>();
    } catch (_) {
      return {};
    }
  }

  Future<void> _saveBase(SyncFolder f, Map<String, String> base) async {
    await _stateDir.create(recursive: true);
    final tmp = File('${_baseFile(f).path}.tmp');
    await tmp.writeAsString(jsonEncode(base));
    await tmp.rename(_baseFile(f).path);
  }

  Future<Map<String, FileState>> _loadCache(SyncFolder f) async {
    try {
      final file = _cacheFile(f);
      if (!await file.exists()) return {};
      final json = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      return {for (final e in json.entries) e.key: FileState.fromJson(e.value as Map<String, dynamic>)};
    } catch (_) {
      return {};
    }
  }

  Future<void> _saveCache(SyncFolder f, Map<String, FileState> cache) async {
    await _stateDir.create(recursive: true);
    final tmp = File('${_cacheFile(f).path}.${DateTime.now().microsecondsSinceEpoch}.tmp');
    await tmp.writeAsString(jsonEncode({for (final e in cache.entries) e.key: e.value.toJson()}));
    await tmp.rename(_cacheFile(f).path);
  }

  Future<void> _deleteState(SyncFolder f) async {
    for (final file in [_baseFile(f), _cacheFile(f)]) {
      try {
        if (await file.exists()) await file.delete();
      } catch (_) {}
    }
  }

  void _notify() {
    if (!_changes.isClosed) _changes.add(null);
  }
}

class _NotFoundOnRemote implements Exception {}
