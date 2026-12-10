import 'dart:async';
import 'dart:io';

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:gal/gal.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'core/folder_sync.dart';
import 'core/identity.dart';
import 'core/models.dart';
import 'core/node.dart';
import 'core/protocol.dart';
import 'services/autostart.dart';
import 'services/clipboard_sync.dart';
import 'services/desktop_shell.dart';
import 'services/discovery.dart';
import 'services/incoming_files.dart';

/// Stan całej aplikacji dla interfejsu.
class AppState extends ChangeNotifier {
  PrzesylNode? node;
  DiscoveryService? discovery;
  Directory? _dataDir;
  String? startupError;

  /// Błąd wykrywania urządzeń w sieci (aplikacja działa dalej, parowanie przez IP).
  String? discoveryError;
  bool get ready => node != null;

  String? selectedDeviceId;
  List<String> localAddresses = [];

  final StreamController<TransferItem> _received = StreamController<TransferItem>.broadcast();
  Stream<TransferItem> get received => _received.stream;

  /// Pliki udostępnione z innych aplikacji (iPhone), do wysłania.
  final StreamController<List<String>> _shared = StreamController<List<String>>.broadcast();
  Stream<List<String>> get sharedFiles => _shared.stream;
  IncomingFiles? _incoming;

  /// Synchronizacja folderów.
  FolderSyncService? folderSync;
  StreamSubscription<void>? _syncChanges;
  Set<String> _onlineBefore = {};

  StreamSubscription<void>? _nodeChanges;
  StreamSubscription<TransferItem>? _nodeReceived;

  Future<void> init() async {
    try {
      final dataDir = await getApplicationSupportDirectory();
      _dataDir = dataDir;
      final identity = await loadOrCreateIdentity(dataDir);
      _saveDir = await _receiveDir();
      await _loadSettings(dataDir);
      final node = PrzesylNode(
        identity: identity,
        dataDir: dataDir,
        downloadDir: await _prepareInbox(),
        platform: Platform.operatingSystem,
      );
      node.folderSaveDir = _saveDir;
      await node.start();
      late final DiscoveryService discovery;
      discovery = DiscoveryService(
        selfId: identity.id,
        onChanged: () {
          // Sparowane urządzenie pojawiło się w sieci: dostarczamy zaległe.
          for (final nearby in discovery.devices.values) {
            if (!node.paired.containsKey(nearby.id)) continue;
            if (node.pendingCount(nearby.id) > 0) unawaited(node.flushOutbox(nearby.id));
            // Druga strona zmieniła nazwę (albo była to stara nazwa „localhost”).
            unawaited(node.updateAlias(nearby.id, nearby.alias));
          }
          // Urządzenie, które właśnie pojawiło się w sieci: synchronizujemy foldery.
          final online = discovery.devices.keys.toSet();
          for (final id in online.difference(_onlineBefore)) {
            folderSync?.deviceOnline(id);
          }
          _onlineBefore = online;
          notifyListeners();
        },
      );
      node.resolveAddress = (id) {
        final nearby = discovery.devices[id];
        return nearby == null ? null : (host: nearby.host, port: nearby.port);
      };
      _nodeChanges = node.changes.listen((_) => notifyListeners());
      _nodeReceived = node.received.listen((item) async {
        if (autoSave && item.kind == TransferKind.file) {
          try {
            await saveItem(item);
          } catch (_) {}
        }
        _received.add(item);
        await _notifyIfInBackground(
          'Przesył: ${item.deviceAlias}',
          item.kind == TransferKind.file
              ? '📎 ${item.title}'
              : item.kind == TransferKind.folder
                  ? '📁 ${item.title}'
                  : (item.text ?? ''),
        );
      });
      if (isDesktopPlatform) node.onShowRequested = DesktopShell.instance.showWindow;
      this.node = node;
      this.discovery = discovery;
      notifyListeners();
      // Najpierw to, co działa bez sieci lokalnej; wykrywanie urządzeń na
      // końcu i bez czekania (na Windowsie potrafi chwilę trwać), a jego
      // błąd nie blokuje reszty aplikacji.
      await _applyClipboardSetting();
      final sync = FolderSyncService(
        node: node,
        dataDir: dataDir,
        defaultLocation: (name) => p.join(syncRootPath, name),
        isOnline: isOnline,
      );
      folderSync = sync;
      _syncChanges = sync.changes.listen((_) => notifyListeners());
      await sync.start();
      if (IncomingFiles.supported) {
        unawaited(IncomingFiles.cleanUp(dataDir));
        _incoming = IncomingFiles(onFiles: _shared.add)..start();
      }
      unawaited(node.sayHello());
      unawaited(discovery
          .start(alias: identity.alias, port: node.port, platform: node.platform)
          .catchError((Object e) => discoveryError = e.toString()));
      // Odświeżamy wpis autostartu (ścieżka do aplikacji mogła się zmienić).
      if (Autostart.supported) unawaited(Autostart.setEnabled(autoStart).catchError((_) {}));
      unawaited(refreshLocalAddresses());
    } catch (e) {
      startupError = e.toString();
      notifyListeners();
    }
  }

  // ------------------------------------------------- podgląd i zapisywanie

  Directory? _saveDir;

  /// Gdzie trafiają foldery synchronizowane zaproponowane przez drugie
  /// urządzenie (na iPhonie widoczne w aplikacji Pliki).
  String get syncRootPath => (Platform.isIOS || Platform.isAndroid)
      ? p.join(p.dirname(saveDirPath), 'Synchronizacja')
      : p.join(saveDirPath, 'Synchronizacja');

  List<SyncFolder> syncFoldersFor(String deviceId) => folderSync?.foldersFor(deviceId) ?? const [];

  Future<void> addSyncFolder(String deviceId, String path) async {
    await folderSync!.addFolder(deviceId, path);
  }

  /// iPhone: nowy folder w Plikach (Przesył › Synchronizacja › nazwa).
  Future<void> addSyncFolderNamed(String deviceId, String name) async {
    final dir = Directory(p.join(syncRootPath, sanitizeFileName(name)));
    await dir.create(recursive: true);
    await folderSync!.addFolder(deviceId, dir.path);
  }

  Future<void> removeSyncFolder(SyncFolder folder) => folderSync!.removeFolder(folder);
  Future<void> changeSyncFolderPath(SyncFolder folder, String path) => folderSync!.changePath(folder, path);
  Future<void> syncFolderNow(SyncFolder folder) async {
    if (folder.owner) {
      await folderSync!.syncNow(folder);
    } else {
      await folderSync!.syncAllOnline();
    }
  }

  /// Folder, do którego trafiają zapisane pliki.
  String get saveDirPath => _saveDir?.path ?? '';

  /// Czy zapisywać odebrane pliki od razu (bez podglądu).
  bool autoSave = false;

  /// Odebrane pliki najpierw trafiają do folderu tymczasowego. Przy starcie
  /// aplikacji czyścimy go, więc niezapisane pliki nie zajmują miejsca.
  static Future<Directory> _prepareInbox() async {
    final temp = await getTemporaryDirectory();
    final inbox = Directory(p.join(temp.path, 'przesyl-podglad'));
    try {
      if (await inbox.exists()) await inbox.delete(recursive: true);
    } catch (_) {}
    await inbox.create(recursive: true);
    return inbox;
  }

  Future<void> _loadSettings(Directory dir) async {
    try {
      final file = File(p.join(dir.path, 'settings.json'));
      if (await file.exists()) {
        final json = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
        autoSave = json['autoSave'] == true;
        clipboardSync = json['clipboardSync'] != false;
        autoStart = json['autoStart'] != false;
      }
    } catch (_) {}
  }

  Future<void> _saveSettings() async {
    final dir = _dataDir;
    if (dir == null) return;
    await File(p.join(dir.path, 'settings.json'))
        .writeAsString(jsonEncode({'autoSave': autoSave, 'clipboardSync': clipboardSync, 'autoStart': autoStart}));
  }

  Future<void> setAutoSave(bool value) async {
    autoSave = value;
    notifyListeners();
    await _saveSettings();
  }

  // ------------------------------------------------- praca w tle (komputer)

  /// Czy uruchamiać Przesył razem z komputerem (domyślnie tak).
  bool autoStart = true;

  Future<void> setAutoStart(bool value) async {
    autoStart = value;
    notifyListeners();
    await _saveSettings();
    await Autostart.setEnabled(value);
  }

  Future<void> _notifyIfInBackground(String title, String body) async {
    if (!isDesktopPlatform) return;
    if (await DesktopShell.instance.isActive()) return;
    final short = body.length > 120 ? '${body.substring(0, 120)}…' : body;
    await DesktopShell.instance.notify(title, short);
  }

  static bool get isDesktopPlatform => Platform.isMacOS || Platform.isWindows || Platform.isLinux;

  /// Porządne zamknięcie (zapis historii) przed wyjściem z aplikacji.
  Future<void> shutdown() async {
    await folderSync?.stop();
    await _clipboard?.stop();
    await discovery?.stop();
    await node?.stop();
  }

  // ------------------------------------------------------ wspólny schowek

  /// Czy wspólny schowek jest włączony (domyślnie tak).
  bool clipboardSync = true;
  ClipboardSync? _clipboard;

  final StreamController<({String deviceAlias, String text})> _clipboardReceived =
      StreamController<({String deviceAlias, String text})>.broadcast();

  /// Schowek odebrany z innego urządzenia (do krótkiego powiadomienia).
  Stream<({String deviceAlias, String text})> get clipboardReceived => _clipboardReceived.stream;

  List<String> _clipboardTargets() {
    final n = node;
    if (n == null) return [];
    // Wysyłamy do wszystkich sparowanych: urządzenie niewidoczne przez
    // Bonjour (np. na hotspocie) często i tak odpowiada pod ostatnim adresem.
    return n.paired.keys.toList();
  }

  Future<void> _applyClipboardSetting() async {
    final n = node;
    if (n == null) return;
    if (clipboardSync) {
      _clipboard ??= ClipboardSync(
        node: n,
        targets: _clipboardTargets,
        onReceived: (id, text) {
          final alias = n.paired[id]?.alias ?? 'urządzenia';
          if (!_clipboardReceived.isClosed) _clipboardReceived.add((deviceAlias: alias, text: text));
          unawaited(_notifyIfInBackground('Schowek z: $alias', text));
        },
      );
      await _clipboard!.start();
    } else {
      await _clipboard?.stop();
    }
  }

  Future<void> setClipboardSync(bool value) async {
    clipboardSync = value;
    notifyListeners();
    await _saveSettings();
    await _applyClipboardSetting();
  }

  /// Ręczne wysłanie schowka do wszystkich (przycisk, głównie na iPhonie).
  /// Zwraca liczbę urządzeń, które go przyjęły, albo null, gdy schowek pusty.
  Future<int?> pushClipboardNow() async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    if (text == null || text.isEmpty) return null;
    final n = node;
    if (n == null) return 0;
    final sync = _clipboard ??
        ClipboardSync(node: n, targets: _clipboardTargets, onReceived: (_, _) {});
    return sync.sendToAll(text);
  }

  static const _imageExtensions = {'.jpg', '.jpeg', '.png', '.gif', '.webp', '.bmp', '.heic', '.heif'};
  static const _textExtensions = {'.txt', '.csv', '.md', '.json', '.log', '.xml', '.yaml', '.yml', '.ini'};

  static bool isImage(String path) => _imageExtensions.contains(p.extension(path).toLowerCase());
  static bool isText(String path) => _textExtensions.contains(p.extension(path).toLowerCase());

  /// Zapisuje odebrany plik na stałe. Na iPhonie zdjęcia trafiają do
  /// aplikacji Zdjęcia, a pozostałe pliki do Pliki → Przesyl → Odebrane.
  Future<void> saveItem(TransferItem item) async {
    final source = item.path;
    final saveDir = _saveDir;
    if (source == null || saveDir == null || item.saved || item.discarded) return;
    if (Platform.isIOS && isImage(source)) {
      if (!await Gal.hasPermission() && !await Gal.requestPermission()) {
        throw Exception('Brak zgody na dodawanie do Zdjęć (Ustawienia → Przesyl → Zdjęcia).');
      }
      await Gal.putImage(source);
      item.saved = true;
      node?.saveHistorySoon();
      notifyListeners();
      return;
    }
    await saveDir.create(recursive: true);
    final name = uniqueName(p.basename(source), (c) => File(p.join(saveDir.path, c)).existsSync());
    final target = p.join(saveDir.path, name);
    try {
      await File(source).rename(target);
    } on FileSystemException {
      // Inny dysk: kopiujemy i usuwamy oryginał z folderu tymczasowego.
      await File(source).copy(target);
      await File(source).delete();
    }
    item.path = target;
    item.saved = true;
    node?.saveHistorySoon();
    notifyListeners();
  }

  /// Usuwa odebrany plik bez zapisywania.
  Future<void> discardItem(TransferItem item) async {
    final path = item.path;
    if (path == null || item.saved) return;
    try {
      await File(path).delete();
    } catch (_) {}
    item.discarded = true;
    node?.saveHistorySoon();
    notifyListeners();
  }

  /// Folder na zapisane pliki: Pobrane/Przesyl na komputerze,
  /// Dokumenty aplikacji na telefonie (widoczne w aplikacji Pliki).
  static Future<Directory> _receiveDir() async {
    if (Platform.isIOS || Platform.isAndroid) {
      final docs = await getApplicationDocumentsDirectory();
      return Directory(p.join(docs.path, 'Odebrane'));
    }
    final downloads = await getDownloadsDirectory();
    final base = downloads ?? await getApplicationDocumentsDirectory();
    return Directory(p.join(base.path, 'Przesyl'));
  }

  /// Wywoływane po powrocie aplikacji na ekran (ważne na iPhonie).
  Future<void> onResumed() async {
    final n = node;
    final d = discovery;
    if (n == null || d == null) return;
    try {
      await n.ensureServerAlive();
      await d.startBroadcast(alias: n.identity.alias, port: n.port, platform: n.platform);
      await d.refresh();
      await refreshLocalAddresses();
      unawaited(n.sayHello());
      unawaited(_incoming?.check());
      unawaited(folderSync?.syncAllOnline());
    } catch (e) {
      startupError = e.toString();
      notifyListeners();
    }
  }

  Future<void> refreshLocalAddresses() async {
    try {
      final interfaces = await NetworkInterface.list(type: InternetAddressType.IPv4);
      localAddresses = [
        for (final i in interfaces)
          for (final a in i.addresses)
            if (!a.isLoopback && !a.isLinkLocal) a.address,
      ];
      notifyListeners();
    } catch (_) {}
  }

  // ---------------------------------------------------------- widoki listy

  List<PairedDevice> get pairedDevices {
    final list = node?.paired.values.toList() ?? [];
    list.sort((a, b) => a.alias.toLowerCase().compareTo(b.alias.toLowerCase()));
    return list;
  }

  List<NearbyDevice> get unpairedNearby {
    final n = node;
    final d = discovery;
    if (n == null || d == null) return [];
    return d.devices.values.where((x) => !n.paired.containsKey(x.id)).toList()
      ..sort((a, b) => a.alias.toLowerCase().compareTo(b.alias.toLowerCase()));
  }

  bool isOnline(String deviceId) => discovery?.devices.containsKey(deviceId) ?? false;

  PairedDevice? get selectedDevice => selectedDeviceId == null ? null : node?.paired[selectedDeviceId];

  void select(String? deviceId) {
    selectedDeviceId = deviceId;
    notifyListeners();
  }

  List<TransferItem> historyFor(String deviceId) =>
      node?.history.where((h) => h.deviceId == deviceId).toList() ?? [];

  // --------------------------------------------------------------- akcje

  Future<void> rename(String alias) async {
    final n = node;
    final dir = _dataDir;
    if (n == null || dir == null) return;
    alias = alias.trim();
    if (alias.isEmpty) return;
    n.identity.alias = alias.length > 40 ? alias.substring(0, 40) : alias;
    await saveIdentity(dir, n.identity);
    notifyListeners();
    await discovery?.startBroadcast(alias: n.identity.alias, port: n.port, platform: n.platform);
  }

  Future<PairedDevice> pairWith({required String host, required int port, required String code}) async {
    final device = await node!.pairWith(host: host, port: port, code: code);
    selectedDeviceId = device.id;
    notifyListeners();
    return device;
  }

  Future<void> unpair(String deviceId) async {
    await node?.unpair(deviceId);
    if (selectedDeviceId == deviceId) selectedDeviceId = null;
    notifyListeners();
  }

  /// Wysyła pliki po kolei (nie wszystkie naraz). Zwraca listę błędów.
  Future<List<String>> sendFiles(String deviceId, List<String> paths) async {
    final errors = <String>[];
    for (final path in paths) {
      try {
        if (await FileSystemEntity.isDirectory(path)) {
          await node!.sendFolder(deviceId, path);
          continue;
        }
        await node!.sendFile(deviceId, path);
      } catch (e) {
        errors.add('${p.basename(path)}: $e');
      }
    }
    return errors;
  }

  Future<void> sendText(String deviceId, String text) => node!.sendText(deviceId, text);

  void cancelTransfer(TransferItem item) => node?.cancel(item);
  Future<void> retryTransfer(TransferItem item) async => node?.retry(item);

  @override
  void dispose() {
    _nodeChanges?.cancel();
    _syncChanges?.cancel();
    folderSync?.stop();
    _nodeReceived?.cancel();
    _clipboard?.stop();
    _clipboardReceived.close();
    discovery?.stop();
    node?.stop();
    _received.close();
    _shared.close();
    super.dispose();
  }
}
