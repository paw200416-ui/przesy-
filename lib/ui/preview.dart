import 'dart:io';

import 'package:flutter/services.dart';

import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import '../app_state.dart';
import '../core/models.dart';
import 'util.dart';

/// Wpis w historii z podglądem odebranych plików i przyciskami Zapisz/Usuń.
class HistoryTile extends StatelessWidget {
  const HistoryTile({super.key, required this.state, required this.item, required this.onToast});
  final AppState state;
  final TransferItem item;
  final void Function(String) onToast;

  bool get _incomingFile =>
      item.direction == TransferDirection.incoming &&
      item.kind == TransferKind.file &&
      item.status == TransferStatus.done &&
      item.path != null;

  bool get _previewable => _incomingFile && !item.discarded;

  Future<void> _save() async {
    try {
      await state.saveItem(item);
      onToast(Platform.isIOS && AppState.isImage(item.path!)
          ? 'Zapisano w Zdjęciach'
          : 'Zapisano: ${item.path}');
    } catch (e) {
      onToast('Nie udało się zapisać: $e');
    }
  }

  Future<void> _discard() => state.discardItem(item);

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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final incoming = item.direction == TransferDirection.incoming;
    final time = '${item.time.hour.toString().padLeft(2, '0')}:${item.time.minute.toString().padLeft(2, '0')}';
    final failed = item.status == TransferStatus.failed;
    var status = switch (item.status) {
      TransferStatus.inProgress => '${formatBytes(item.transferred)} / ${formatBytes(item.size)}',
      TransferStatus.done => item.kind == TransferKind.file ? formatBytes(item.size) : 'tekst',
      TransferStatus.failed => 'błąd: ${item.error ?? ''}',
    };
    if (_incomingFile) {
      status += item.discarded
          ? ' · usunięto'
          : item.saved
              ? ' · zapisano'
              : ' · tylko podgląd';
    }

    final isImage = _previewable && AppState.isImage(item.path!);
    final Widget leading = isImage
        ? ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: Image.file(
              File(item.path!),
              width: 56,
              height: 56,
              fit: BoxFit.cover,
              cacheWidth: 168,
              errorBuilder: (_, _, _) => const SizedBox(width: 56, height: 56, child: Icon(Icons.image)),
            ),
          )
        : Icon(incoming ? Icons.south_west : Icons.north_east,
            color: failed ? theme.colorScheme.error : theme.colorScheme.primary);

    final buttons = <Widget>[
      if (item.kind == TransferKind.text && item.text != null)
        TextButton.icon(
          icon: const Icon(Icons.copy, size: 18),
          label: const Text('Kopiuj'),
          onPressed: () {
            Clipboard.setData(ClipboardData(text: item.text!));
            onToast('Skopiowano do schowka');
          },
        ),
      if (_previewable)
        TextButton.icon(
          icon: const Icon(Icons.visibility_outlined, size: 18),
          label: const Text('Podgląd'),
          onPressed: () => _preview(context),
        ),
      if (_previewable && !item.saved) ...[
        TextButton.icon(icon: const Icon(Icons.save_alt, size: 18), label: const Text('Zapisz'), onPressed: _save),
        TextButton.icon(icon: const Icon(Icons.delete_outline, size: 18), label: const Text('Usuń'), onPressed: _discard),
      ],
      if (_previewable && item.saved && isDesktop)
        TextButton.icon(
          icon: const Icon(Icons.folder_open, size: 18),
          label: const Text('Pokaż w folderze'),
          onPressed: () => revealFile(item.path!),
        ),
    ];

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: _previewable ? () => _preview(context) : null,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              leading,
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(item.title.isEmpty ? '(pusty tekst)' : item.title, maxLines: 2, overflow: TextOverflow.ellipsis),
                  Text('$time · ${incoming ? 'odebrano' : 'wysłano'} · $status',
                      style: theme.textTheme.bodySmall?.copyWith(color: failed ? theme.colorScheme.error : null)),
                ]),
              ),
            ]),
            if (item.status == TransferStatus.inProgress && item.kind == TransferKind.file)
              Padding(
                padding: const EdgeInsets.only(top: 8, right: 8),
                child: LinearProgressIndicator(value: item.size == 0 ? null : item.progress),
              ),
            if (buttons.isNotEmpty) Wrap(alignment: WrapAlignment.end, children: buttons),
          ]),
        ),
      ),
    );
  }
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
