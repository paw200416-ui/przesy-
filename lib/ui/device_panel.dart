import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../core/models.dart';
import '../core/node.dart';
import 'util.dart';

/// Panel wybranego urządzenia: wysyłanie plików i tekstu oraz historia.
class DevicePanel extends StatefulWidget {
  const DevicePanel({super.key, required this.state, required this.device, this.showHeader = true});
  final AppState state;
  final PairedDevice device;
  final bool showHeader;

  @override
  State<DevicePanel> createState() => _DevicePanelState();
}

class _DevicePanelState extends State<DevicePanel> {
  final _text = TextEditingController();
  bool _dragging = false;
  bool _sendingText = false;

  AppState get state => widget.state;
  PairedDevice get device => widget.device;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _sendPaths(List<String> paths) async {
    if (paths.isEmpty) return;
    final errors = await state.sendFiles(device.id, paths);
    if (errors.isNotEmpty) _toast('Nie wysłano: ${errors.join('; ')}');
  }

  Future<void> _pickAndSend({bool media = false}) async {
    final files = await FilePicker.pickFiles(type: media ? FileType.media : FileType.any);
    final paths = [
      for (final f in files)
        if (f.path != null) f.path!,
    ];
    await _sendPaths(paths);
  }

  Future<void> _sendText(String text) async {
    if (text.trim().isEmpty) return;
    setState(() => _sendingText = true);
    try {
      await state.sendText(device.id, text);
      if (text == _text.text) _text.clear();
    } catch (e) {
      _toast(e is PrzesylException ? e.message : e.toString());
    } finally {
      if (mounted) setState(() => _sendingText = false);
    }
  }

  Future<void> _sendClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text ?? '';
    if (text.isEmpty) {
      _toast('Schowek nie zawiera tekstu.');
      return;
    }
    await _sendText(text);
  }

  Future<void> _confirmUnpair() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Usunąć parowanie z „${device.alias}”?'),
        content: const Text('Żeby znów przesyłać, trzeba będzie sparować urządzenia kodem.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Anuluj')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Usuń')),
        ],
      ),
    );
    if (ok == true) await state.unpair(device.id);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final online = state.isOnline(device.id);
    final history = state.historyFor(device.id);

    final box = AnimatedContainer(
      duration: const Duration(milliseconds: 150),
      height: 150,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        color: _dragging ? theme.colorScheme.primaryContainer : theme.colorScheme.surfaceContainerHighest,
        border: Border.all(color: _dragging ? theme.colorScheme.primary : theme.colorScheme.outlineVariant, width: 2),
      ),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.upload_file, size: 40, color: theme.colorScheme.primary),
            const SizedBox(height: 8),
            Text(isDesktop ? 'Przeciągnij tu pliki' : 'Wyślij pliki lub zdjęcia', style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                OutlinedButton(onPressed: () => _pickAndSend(), child: const Text('Wybierz pliki')),
                if (!isDesktop)
                  OutlinedButton(onPressed: () => _pickAndSend(media: true), child: const Text('Zdjęcia')),
              ],
            ),
          ],
        ),
      ),
    );

    final dropZone = !isDesktop
        ? box
        : DropTarget(
            enable: isDesktop,
            onDragEntered: (_) => setState(() => _dragging = true),
            onDragExited: (_) => setState(() => _dragging = false),
            onDragDone: (detail) {
              setState(() => _dragging = false);
              final paths = [
                for (final f in detail.files)
                  if (f is! DropItemDirectory) f.path,
              ];
              if (paths.length < detail.files.length) {
                _toast('Foldery pomijam: wysyłanie folderów będzie razem z synchronizacją.');
              }
              _sendPaths(paths);
            },
            child: box,
          );

    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        if (widget.showHeader)
          Row(
            children: [
              Expanded(child: Text(device.alias, style: theme.textTheme.headlineSmall)),
              PopupMenuButton<String>(
                onSelected: (v) {
                  if (v == 'unpair') _confirmUnpair();
                },
                itemBuilder: (_) => const [PopupMenuItem(value: 'unpair', child: Text('Usuń parowanie'))],
              ),
            ],
          ),
        Text(
          '${platformLabel(device.platform)} · ${online ? 'w sieci' : 'niewidoczne — wyślę na ostatni znany adres'}',
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 16),
        dropZone,
        const SizedBox(height: 16),
        TextField(
          controller: _text,
          minLines: 2,
          maxLines: 6,
          decoration: const InputDecoration(labelText: 'Tekst do wysłania', border: OutlineInputBorder()),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.icon(
              icon: const Icon(Icons.send),
              label: const Text('Wyślij tekst'),
              onPressed: _sendingText ? null : () => _sendText(_text.text),
            ),
            OutlinedButton.icon(
              icon: const Icon(Icons.content_paste),
              label: const Text('Wyślij zawartość schowka'),
              onPressed: _sendingText ? null : _sendClipboard,
            ),
            if (!widget.showHeader) TextButton(onPressed: _confirmUnpair, child: const Text('Usuń parowanie')),
          ],
        ),
        const SizedBox(height: 24),
        Text('Historia', style: theme.textTheme.titleMedium),
        const SizedBox(height: 8),
        if (history.isEmpty) const Text('Jeszcze nic nie przesłano.'),
        for (final item in history) _HistoryTile(item: item, onToast: _toast),
      ],
    );
  }
}

class _HistoryTile extends StatelessWidget {
  const _HistoryTile({required this.item, required this.onToast});
  final TransferItem item;
  final void Function(String) onToast;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final incoming = item.direction == TransferDirection.incoming;
    final time = '${item.time.hour.toString().padLeft(2, '0')}:${item.time.minute.toString().padLeft(2, '0')}';
    final status = switch (item.status) {
      TransferStatus.inProgress => '${formatBytes(item.transferred)} / ${formatBytes(item.size)}',
      TransferStatus.done => item.kind == TransferKind.file ? formatBytes(item.size) : 'tekst',
      TransferStatus.failed => 'błąd: ${item.error ?? ''}',
    };
    final actions = <Widget>[
      if (item.kind == TransferKind.text && item.text != null)
        IconButton(
          tooltip: 'Kopiuj',
          icon: const Icon(Icons.copy),
          onPressed: () {
            Clipboard.setData(ClipboardData(text: item.text!));
            onToast('Skopiowano do schowka');
          },
        ),
      if (incoming && item.kind == TransferKind.file && item.status == TransferStatus.done && isDesktop) ...[
        IconButton(tooltip: 'Otwórz', icon: const Icon(Icons.open_in_new), onPressed: () => openFile(item.path!)),
        IconButton(
          tooltip: 'Pokaż w folderze',
          icon: const Icon(Icons.folder_open),
          onPressed: () => revealFile(item.path!),
        ),
      ],
    ];
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  incoming ? Icons.south_west : Icons.north_east,
                  color: item.status == TransferStatus.failed ? theme.colorScheme.error : theme.colorScheme.primary,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.title.isEmpty ? '(pusty tekst)' : item.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        '$time · ${incoming ? 'odebrano' : 'wysłano'} · $status',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: item.status == TransferStatus.failed ? theme.colorScheme.error : null,
                        ),
                      ),
                    ],
                  ),
                ),
                ...actions,
              ],
            ),
            if (item.status == TransferStatus.inProgress && item.kind == TransferKind.file)
              Padding(
                padding: const EdgeInsets.only(top: 8, right: 8),
                child: LinearProgressIndicator(value: item.size == 0 ? null : item.progress),
              ),
          ],
        ),
      ),
    );
  }
}
