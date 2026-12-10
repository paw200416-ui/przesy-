import 'dart:async';
import 'dart:io';

import 'package:bonsoir/bonsoir.dart';

import '../core/models.dart';
import '../core/protocol.dart';

/// Ogłaszanie siebie i wyszukiwanie innych urządzeń przez Bonjour/mDNS.
/// Działa na macOS, Windows 10+, iOS i Androidzie bez dodatkowych uprawnień.
class DiscoveryService {
  DiscoveryService({required this.selfId, required this.onChanged});

  final String selfId;
  final void Function() onChanged;

  /// Urządzenia w sieci według id.
  final Map<String, NearbyDevice> devices = {};
  final Map<String, String> _idByServiceName = {};

  BonsoirBroadcast? _broadcast;
  BonsoirDiscovery? _discovery;
  StreamSubscription<BonsoirDiscoveryEvent>? _subscription;

  /// Ostatni błąd wyszukiwania (np. brak uprawnień do sieci lokalnej).
  String? lastError;

  Future<void> start({required String alias, required int port, required String platform}) async {
    await startBroadcast(alias: alias, port: port, platform: platform);
    await _startDiscovery();
  }

  Future<void> startBroadcast({required String alias, required int port, required String platform}) async {
    await _broadcast?.stop();
    _broadcast = null;
    try {
      final shortId = selfId.length > 6 ? selfId.substring(0, 6) : selfId;
      final broadcast = BonsoirBroadcast(
        service: BonsoirService(
          name: '$alias ($shortId)',
          type: Protocol.serviceType,
          port: port,
          attributes: {
            'id': selfId,
            'alias': alias,
            'os': platform,
            'v': Protocol.version,
          },
        ),
      );
      await broadcast.initialize();
      await broadcast.start();
      _broadcast = broadcast;
    } catch (e) {
      lastError = 'Nie udało się ogłosić urządzenia w sieci: $e';
      onChanged();
    }
  }

  Future<void> _startDiscovery() async {
    try {
      final discovery = BonsoirDiscovery(type: Protocol.serviceType);
      await discovery.initialize();
      _subscription = discovery.eventStream?.listen((event) => _onEvent(discovery, event));
      await discovery.start();
      _discovery = discovery;
    } catch (e) {
      lastError = 'Nie udało się uruchomić wyszukiwania urządzeń: $e';
      onChanged();
    }
  }

  void _onEvent(BonsoirDiscovery discovery, BonsoirDiscoveryEvent event) {
    final service = event.service;
    switch (event) {
      case BonsoirDiscoveryServiceFoundEvent():
        if (service == null || service.attributes['id'] == selfId) return;
        service.resolve(discovery.serviceResolver).catchError((_) {});
      case BonsoirDiscoveryServiceResolvedEvent():
      case BonsoirDiscoveryServiceUpdatedEvent():
        if (service != null) _upsert(service);
      case BonsoirDiscoveryServiceLostEvent():
        if (service == null) return;
        final id = _idByServiceName.remove(service.name);
        if (id != null && devices.remove(id) != null) onChanged();
      default:
        break;
    }
  }

  void _upsert(BonsoirService service) {
    final id = service.attributes['id'];
    if (id == null || id.isEmpty || id == selfId) return;
    final host = _pickAddress(service.hostAddresses);
    if (host == null) return;
    _idByServiceName[service.name] = id;
    devices[id] = NearbyDevice(
      id: id,
      alias: service.attributes['alias'] ?? service.name,
      platform: service.attributes['os'] ?? '',
      host: host,
      port: service.port,
    );
    onChanged();
  }

  /// Preferujemy IPv4, potem zwykłe IPv6 (bez adresów lokalnych łącza).
  static String? _pickAddress(List<String> addresses) {
    InternetAddress? v6;
    for (final raw in addresses) {
      final parsed = InternetAddress.tryParse(raw.split('%').first);
      if (parsed == null || parsed.isLoopback) continue;
      if (parsed.type == InternetAddressType.IPv4) return parsed.address;
      if (!parsed.isLinkLocal) v6 ??= parsed;
    }
    return v6?.address;
  }

  /// Wyszukuje od nowa (przycisk „Odśwież”).
  Future<void> refresh() async {
    await _subscription?.cancel();
    await _discovery?.stop();
    _discovery = null;
    devices.clear();
    _idByServiceName.clear();
    lastError = null;
    onChanged();
    await _startDiscovery();
  }

  Future<void> stop() async {
    await _subscription?.cancel();
    await _discovery?.stop();
    await _broadcast?.stop();
  }
}
