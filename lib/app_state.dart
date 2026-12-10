import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'core/identity.dart';
import 'core/models.dart';
import 'core/node.dart';
import 'services/discovery.dart';

/// Stan całej aplikacji dla interfejsu.
class AppState extends ChangeNotifier {
  PrzesylNode? node;
  DiscoveryService? discovery;
  Directory? _dataDir;
  String? startupError;
  bool get ready => node != null;

  String? selectedDeviceId;
  List<String> localAddresses = [];

  final StreamController<TransferItem> _received = StreamController<TransferItem>.broadcast();
  Stream<TransferItem> get received => _received.stream;

  StreamSubscription<void>? _nodeChanges;
  StreamSubscription<TransferItem>? _nodeReceived;

  Future<void> init() async {
    try {
      final dataDir = await getApplicationSupportDirectory();
      _dataDir = dataDir;
      final identity = await loadOrCreateIdentity(dataDir);
      final node = PrzesylNode(
        identity: identity,
        dataDir: dataDir,
        downloadDir: await _receiveDir(),
        platform: Platform.operatingSystem,
      );
      await node.start();
      final discovery = DiscoveryService(selfId: identity.id, onChanged: notifyListeners);
      node.resolveAddress = (id) {
        final nearby = discovery.devices[id];
        return nearby == null ? null : (host: nearby.host, port: nearby.port);
      };
      _nodeChanges = node.changes.listen((_) => notifyListeners());
      _nodeReceived = node.received.listen(_received.add);
      this.node = node;
      this.discovery = discovery;
      notifyListeners();
      await discovery.start(alias: identity.alias, port: node.port, platform: node.platform);
      await refreshLocalAddresses();
    } catch (e) {
      startupError = e.toString();
      notifyListeners();
    }
  }

  /// Folder na odebrane pliki: Pobrane/Przesyl na komputerze,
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
        await node!.sendFile(deviceId, path);
      } catch (e) {
        errors.add('${p.basename(path)}: $e');
      }
    }
    return errors;
  }

  Future<void> sendText(String deviceId, String text) => node!.sendText(deviceId, text);

  @override
  void dispose() {
    _nodeChanges?.cancel();
    _nodeReceived?.cancel();
    discovery?.stop();
    node?.stop();
    _received.close();
    super.dispose();
  }
}
