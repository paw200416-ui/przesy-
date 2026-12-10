/// Urządzenie sparowane z tym komputerem/telefonem.
class PairedDevice {
  PairedDevice({
    required this.id,
    required this.alias,
    required this.platform,
    required this.fingerprint,
    required this.outToken,
    required this.inToken,
    this.lastHost,
    this.lastPort,
  });

  final String id;
  String alias;
  String platform;

  /// Odcisk certyfikatu TLS drugiej strony (pinning).
  final String fingerprint;

  /// Token, którym przedstawiamy się temu urządzeniu (wydało go ono).
  final String outToken;

  /// Token, którego to urządzenie używa wobec nas (wydaliśmy go my).
  final String inToken;

  String? lastHost;
  int? lastPort;

  Map<String, dynamic> toJson() => {
        'id': id,
        'alias': alias,
        'platform': platform,
        'fingerprint': fingerprint,
        'outToken': outToken,
        'inToken': inToken,
        'lastHost': lastHost,
        'lastPort': lastPort,
      };

  factory PairedDevice.fromJson(Map<String, dynamic> json) => PairedDevice(
        id: json['id'] as String,
        alias: json['alias'] as String,
        platform: json['platform'] as String? ?? '',
        fingerprint: json['fingerprint'] as String,
        outToken: json['outToken'] as String,
        inToken: json['inToken'] as String,
        lastHost: json['lastHost'] as String?,
        lastPort: json['lastPort'] as int?,
      );
}

/// Urządzenie widoczne w sieci (z mDNS), sparowane lub nie.
class NearbyDevice {
  NearbyDevice({
    required this.id,
    required this.alias,
    required this.platform,
    required this.host,
    required this.port,
  });

  final String id;
  final String alias;
  final String platform;
  final String host;
  final int port;
}

enum TransferDirection { incoming, outgoing }

enum TransferKind { file, text, clipboard, folder }

/// pending = czeka w skrzynce nadawczej, aż urządzenie będzie dostępne.
enum TransferStatus { inProgress, pending, done, failed }

/// Wiadomość w rozmowie z urządzeniem (tekst, schowek albo plik).
class TransferItem {
  TransferItem({
    required this.direction,
    required this.kind,
    required this.deviceId,
    required this.deviceAlias,
    required this.title,
    this.size = 0,
    this.path,
    this.text,
    this.transferId,
    DateTime? time,
  }) : time = time ?? DateTime.now();

  /// Id przesyłania folderu (to samo po obu stronach; pozwala wznowić).
  final String? transferId;

  final TransferDirection direction;
  final TransferKind kind;
  final String deviceId;
  final String deviceAlias;

  /// Nazwa pliku albo początek tekstu.
  final String title;
  final int size;
  String? path;
  final String? text;
  final DateTime time;

  int transferred = 0;

  /// Początek bieżącego przesyłania (do liczenia prędkości; nie zapisywane).
  DateTime? progressStart;
  int progressStartBytes = 0;

  void markProgressStart() {
    progressStart = DateTime.now();
    progressStartBytes = transferred;
  }
  TransferStatus status = TransferStatus.inProgress;
  String? error;

  /// Odebrany plik zapisany na stałe (dotąd leży w folderze tymczasowym).
  bool saved = false;

  /// Odebrany plik usunięty bez zapisywania (albo wygasł po zamknięciu aplikacji).
  bool discarded = false;

  double get progress => size <= 0 ? 0 : (transferred / size).clamp(0, 1).toDouble();

  Map<String, dynamic> toJson() => {
        'direction': direction.name,
        'kind': kind.name,
        'deviceId': deviceId,
        'deviceAlias': deviceAlias,
        'title': title,
        'size': size,
        'path': path,
        'text': text,
        'time': time.toIso8601String(),
        if (transferId != null) 'transferId': transferId,
        'transferred': transferred,
        'status': status.name,
        'error': error,
        'saved': saved,
        'discarded': discarded,
      };

  static TransferItem? fromJson(Map<String, dynamic> json) {
    try {
      final item = TransferItem(
        direction: TransferDirection.values.byName(json['direction'] as String),
        kind: TransferKind.values.byName(json['kind'] as String),
        deviceId: json['deviceId'] as String,
        deviceAlias: json['deviceAlias'] as String? ?? '',
        title: json['title'] as String? ?? '',
        size: json['size'] as int? ?? 0,
        path: json['path'] as String?,
        text: json['text'] as String?,
        time: DateTime.tryParse(json['time'] as String? ?? ''),
        transferId: json['transferId'] as String?,
      );
      item.transferred = json['transferred'] as int? ?? 0;
      item.status = TransferStatus.values.byName(json['status'] as String? ?? 'failed');
      item.error = json['error'] as String?;
      item.saved = json['saved'] == true;
      item.discarded = json['discarded'] == true;
      return item;
    } catch (_) {
      return null;
    }
  }
}
