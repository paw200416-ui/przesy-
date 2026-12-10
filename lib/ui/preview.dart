import 'dart:io';

import 'package:flutter/services.dart';

import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import '../app_state.dart';
import '../services/native_paste.dart';
import '../core/models.dart';
import 'util.dart';

/// Dymek w rozmowie: tekst, schowek, zdjęcie albo plik.
class MessageBubble extends StatelessWidget {
  const MessageBubble({super.key, required this.state, required this.item, required this.onToast});
  final AppState state;
  final TransferItem item;
  final void Function(String) onToast;

  bool get _outgoing => item.direction == TransferDirection.outgoing;

  bool get _incomingFile =>
      item.direction == TransferDirection.incoming &&
      item.kind == TransferKind.file &&
      item.status == TransferStatus.done &&
      item.path != null;

  /// Czy plik jest dostępny do podglądu (odebrany i nieusunięty albo
  /// wysłany od nas i nadal istniejący na dysku).
  bool get _fileAvailable {
    if (item.kind != TransferKind.file || item.path == null) return false;
    if (_incomingFile) return !item.discarded;
    return _outgoing && File(item.path!).existsSync();
  }

  bool get _isImage => item.kind == TransferKind.file && AppState.isImage(item.title);

  Future<void> _save() async {
    try {
      await state.saveItem(item);
      onToast(Platform.isIOS && AppState.isImage(item.path!) ? 'Zapisano w Zdjęciach' : 'Zapisano: ${item.path}');
    } catch (e) {
      onToast('Nie udało się zapisać: $e');
    }
  }

  Future<void> _preview(BuildContext context) async {
    final path = item.path!;
    if (AppState.isImage(path)) {
      await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => ImagePreviewPage(state: state, item: item, onToast: onToast),
      ));
    } else if (AppState.isText(path) && item.size <= 1024 * 1024) {
      await showDialog<void>(context: context, builder: (_) => TextPreviewDialog(path: path, title: item.title));
    } else {
      await systemPreview(context, path);
    }
  }

  Future<void> _copyFile() async {
    final ok = await NativePaste.copyFile(item.path!, image: _isImage);
    onToast(ok
        ? (_isImage ? 'Skopiowano zdjęcie, możesz je wkleić' : 'Skopiowano plik, możesz go wkleić')
        : 'Nie udało się skopiować (za duży plik?)');
  }

  /// Szacowany czas do końca (dla dłuższych przesłań).
  String _eta() {
    final started = item.progressStart;
    if (started == null) return '';
    final seconds = DateTime.now().difference(started).inMilliseconds / 1000;
    final done = item.transferred - item.progressStartBytes;
    if (seconds < 3 || done <= 0) return '';
    final rate = done / seconds;
    final left = ((item.size - item.transferred) / rate).round();
    final speed = ' · ${formatBytes(rate.round())}/s';
    if (left < 60) return '$speed · zostało <1 min';
    if (left < 3600) return '$speed · zostało ${(left / 60).round()} min';
    return '$speed · zostało ${left ~/ 3600} h ${(left % 3600) ~/ 60} min';
  }

  void _copy() {
    Clipboard.setData(ClipboardData(text: item.text ?? ''));
    onToast('Skopiowano');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final bg = _outgoing ? scheme.primary : scheme.surfaceContainerHighest;
    final fg = _outgoing ? scheme.onPrimary : scheme.onSurface;
    final sub = fg.withValues(alpha: 0.7);
    final time = '${item.time.hour.toString().padLeft(2, '0')}:${item.time.minute.toString().padLeft(2, '0')}';
    final failed = item.status == TransferStatus.failed;
    final maxWidth = MediaQuery.sizeOf(context).width * (isDesktop ? 0.55 : 0.78);

    final content = <Widget>[];

    if (item.kind == TransferKind.clipboard) {
      content.add(Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.content_paste, size: 14, color: sub),
        const SizedBox(width: 4),
        Text('Schowek', style: theme.textTheme.labelSmall?.copyWith(color: sub)),
      ]));
      content.add(const SizedBox(height: 2));
    }

    if (item.kind == TransferKind.text || item.kind == TransferKind.clipboard) {
      content.add(SelectableText(
        (item.text ?? '').isEmpty ? '(pusto)' : item.text!,
        style: theme.textTheme.bodyLarge?.copyWith(color: fg),
      ));
    } else if (_isImage && _fileAvailable) {
      content.add(GestureDetector(
        onTap: () => _preview(context),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 260, maxHeight: 320),
            child: Image.file(
              File(item.path!),
              fit: BoxFit.cover,
              cacheWidth: 520,
              errorBuilder: (_, _, _) => _fileRow(theme, fg, sub),
            ),
          ),
        ),
      ));
    } else {
      content.add(InkWell(
        onTap: _fileAvailable ? () => _preview(context) : null,
        child: _fileRow(theme, fg, sub),
      ));
    }

    if ((item.kind == TransferKind.file || item.kind == TransferKind.folder) &&
        item.status == TransferStatus.inProgress) {
      content.add(Padding(
        padding: const EdgeInsets.only(top: 6),
        child: SizedBox(
          width: 200,
          child: LinearProgressIndicator(
            value: item.size == 0 ? null : item.progress,
            color: fg,
            backgroundColor: fg.withValues(alpha: 0.2),
          ),
        ),
      ));
    }

    // Stopka: godzina i stan.
    var status = time;
    if (failed) {
      status = '$time · nie wysłano: ${item.error ?? ''}';
    } else if ((item.kind == TransferKind.file || item.kind == TransferKind.folder) &&
        item.status == TransferStatus.inProgress) {
      status = '$time · ${formatBytes(item.transferred)} / ${formatBytes(item.size)}${_eta()}';
    } else if (_incomingFile) {
      status = '$time · ${item.discarded ? 'usunięto' : item.saved ? 'zapisano' : 'tylko podgląd'}';
    } else if (item.status == TransferStatus.pending) {
      status = '$time · ⏳ czeka na dostarczenie';
    } else if (_outgoing && item.status == TransferStatus.done) {
      status = '$time · ✓ dostarczono';
    }
    content.add(Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Text(status,
          style: theme.textTheme.labelSmall?.copyWith(color: failed ? (_outgoing ? fg : scheme.error) : sub)),
    ));

    // Przyciski pod dymkiem.
    final actions = <Widget>[
      if (item.kind != TransferKind.file) _action(Icons.copy, 'Kopiuj', _copy),
      if (_fileAvailable) _action(Icons.copy, 'Kopiuj', _copyFile),
      if (_fileAvailable && !_isImage) _action(Icons.visibility_outlined, 'Podgląd', () => _preview(context)),
      if (_incomingFile && !item.discarded && !item.saved) ...[
        _action(Icons.save_alt, 'Zapisz', _save),
        _action(Icons.delete_outline, 'Usuń', () => state.discardItem(item)),
      ],
      if (_incomingFile && item.saved && isDesktop)
        _action(Icons.folder_open, 'Pokaż w folderze', () => revealFile(item.path!)),
      if (item.kind == TransferKind.folder &&
          isDesktop &&
          item.path != null &&
          (item.direction == TransferDirection.incoming ? item.status == TransferStatus.done : true))
        _action(Icons.folder_open, 'Otwórz folder', () => openFile(item.path!)),
      if (_outgoing &&
          (item.kind == TransferKind.file || item.kind == TransferKind.folder) &&
          (item.status == TransferStatus.inProgress || item.status == TransferStatus.pending))
        _action(Icons.close, 'Anuluj', () => state.cancelTransfer(item)),
      if (_outgoing && (item.kind == TransferKind.file || item.kind == TransferKind.folder) && failed)
        _action(Icons.refresh, item.kind == TransferKind.folder ? 'Wznów' : 'Wyślij ponownie',
            () => state.retryTransfer(item)),
    ];

    return Align(
      alignment: _outgoing ? Alignment.centerRight : Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Column(
          crossAxisAlignment: _outgoing ? CrossAxisAlignment.end : CrossAxisAlignment.start,
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxWidth),
              child: Container(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
                decoration: BoxDecoration(
                  color: failed && _outgoing
                      ? scheme.error
                      : item.status == TransferStatus.pending
                          ? bg.withValues(alpha: 0.6)
                          : bg,
                  borderRadius: BorderRadius.only(
                    topLeft: const Radius.circular(18),
                    topRight: const Radius.circular(18),
                    bottomLeft: Radius.circular(_outgoing ? 18 : 4),
                    bottomRight: Radius.circular(_outgoing ? 4 : 18),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: content,
                ),
              ),
            ),
            if (actions.isNotEmpty) Wrap(spacing: 0, children: actions),
          ],
        ),
      ),
    );
  }

  Widget _fileRow(ThemeData theme, Color fg, Color sub) {
    final icon = item.kind == TransferKind.folder
        ? Icons.folder_outlined
        : _isImage
            ? Icons.image_outlined
            : _iconFor(item.title);
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(icon, color: fg, size: 32),
      const SizedBox(width: 10),
      Flexible(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(item.title, maxLines: 2, overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyLarge?.copyWith(color: fg, fontWeight: FontWeight.w500)),
          Text(formatBytes(item.size), style: theme.textTheme.bodySmall?.copyWith(color: sub)),
        ]),
      ),
    ]);
  }

  static IconData _iconFor(String name) {
    final ext = name.split('.').last.toLowerCase();
    return switch (ext) {
      'pdf' => Icons.picture_as_pdf_outlined,
      'doc' || 'docx' || 'pages' || 'odt' || 'rtf' || 'txt' || 'md' => Icons.description_outlined,
      'xls' || 'xlsx' || 'csv' || 'numbers' || 'ods' => Icons.table_chart_outlined,
      'ppt' || 'pptx' || 'key' || 'odp' => Icons.slideshow_outlined,
      'zip' || 'rar' || '7z' => Icons.folder_zip_outlined,
      'mp4' || 'mov' || 'avi' || 'mkv' => Icons.movie_outlined,
      'mp3' || 'wav' || 'm4a' => Icons.audiotrack_outlined,
      _ => Icons.insert_drive_file_outlined,
    };
  }

  static Widget _action(IconData icon, String label, VoidCallback onPressed) => TextButton.icon(
        style: TextButton.styleFrom(
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          textStyle: const TextStyle(fontSize: 12),
        ),
        icon: Icon(icon, size: 16),
        label: Text(label),
        onPressed: onPressed,
      );
}

const _quickLook = MethodChannel('przesyl/quicklook');

/// Podgląd pliku, którego nie umiemy pokazać sami: Quick Look na Macu
/// i iPhonie (PDF, Word, Excel, PowerPoint...), domyślna aplikacja na Windows.
/// Gdy Quick Look nie zna formatu, na telefonie pokazujemy arkusz „Udostępnij”.
Future<void> systemPreview(BuildContext context, String path) async {
  if (Platform.isMacOS) {
    await Process.start('qlmanage', ['-p', path], mode: ProcessStartMode.detached);
    return;
  }
  if (Platform.isIOS) {
    try {
      final shown = await _quickLook.invokeMethod<bool>('preview', {'path': path});
      if (shown == true) return;
    } on PlatformException {
      // Brak podglądu: niżej arkusz „Udostępnij”.
    } on MissingPluginException {
      // jw.
    }
  }
  if (!context.mounted) return;
  if (Platform.isIOS || Platform.isAndroid) {
    final box = context.findRenderObject() as RenderBox?;
    await SharePlus.instance.share(ShareParams(
      files: [XFile(path)],
      sharePositionOrigin: box == null ? null : box.localToGlobal(Offset.zero) & box.size,
    ));
  } else {
    await openFile(path);
  }
}

class ImagePreviewPage extends StatefulWidget {
  const ImagePreviewPage({super.key, required this.state, required this.item, required this.onToast});
  final AppState state;
  final TransferItem item;
  final void Function(String) onToast;

  @override
  State<ImagePreviewPage> createState() => _ImagePreviewPageState();
}

class _ImagePreviewPageState extends State<ImagePreviewPage> {
  TransferItem get item => widget.item;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(item.title, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            tooltip: 'Kopiuj',
            icon: const Icon(Icons.copy),
            onPressed: () async {
              final ok = await NativePaste.copyFile(item.path!, image: true);
              widget.onToast(ok ? 'Skopiowano zdjęcie, możesz je wkleić' : 'Nie udało się skopiować');
            },
          ),
          if (!item.saved && !item.discarded) ...[
            TextButton(
              onPressed: () async {
                try {
                  await widget.state.saveItem(item);
                  widget.onToast(Platform.isIOS ? 'Zapisano w Zdjęciach' : 'Zapisano: ${item.path}');
                  if (mounted) setState(() {});
                } catch (e) {
                  widget.onToast('Nie udało się zapisać: $e');
                }
              },
              child: const Text('Zapisz', style: TextStyle(color: Colors.white)),
            ),
            TextButton(
              onPressed: () async {
                await widget.state.discardItem(item);
                if (context.mounted) Navigator.of(context).pop();
              },
              child: const Text('Usuń', style: TextStyle(color: Colors.white)),
            ),
          ] else if (item.saved)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16),
              child: Center(child: Text('Zapisano', style: TextStyle(color: Colors.white70))),
            ),
        ],
      ),
      body: InteractiveViewer(
        maxScale: 8,
        child: Center(
          child: Image.file(
            File(item.path!),
            errorBuilder: (_, _, _) => const Text('Nie można wyświetlić tego zdjęcia.',
                style: TextStyle(color: Colors.white)),
          ),
        ),
      ),
    );
  }
}

class TextPreviewDialog extends StatelessWidget {
  const TextPreviewDialog({super.key, required this.path, required this.title});
  final String path;
  final String title;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(title, overflow: TextOverflow.ellipsis),
      content: SizedBox(
        width: 600,
        height: 400,
        child: FutureBuilder<String>(
          future: File(path).readAsString().catchError((_) => '(Nie można odczytać pliku jako tekstu.)'),
          builder: (context, snap) => snap.hasData
              ? SingleChildScrollView(child: SelectableText(snap.data!, style: const TextStyle(fontFamily: 'monospace')))
              : const Center(child: CircularProgressIndicator()),
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Zamknij'))],
    );
  }
}
