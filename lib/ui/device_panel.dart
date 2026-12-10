import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../core/models.dart';
import '../core/node.dart';
import '../services/native_paste.dart';
import 'preview.dart';
import 'sync_page.dart';
import 'util.dart';

/// Rozmowa z wybranym urządzeniem (jak w komunikatorze): dymki z tekstem,
/// schowkiem, zdjęciami i plikami, a na dole pole do pisania.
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
  final _focus = FocusNode();
  bool _dragging = false;
  bool _sendingText = false;

  AppState get state => widget.state;
  PairedDevice get device => widget.device;

  @override
  void initState() {
    super.initState();
    _text.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _toast(String message) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(duration: const Duration(seconds: 2), content: Text(message)));
  }

  Future<void> _sendPaths(List<String> paths) async {
    if (paths.isEmpty) return;
    final errors = await state.sendFiles(device.id, paths);
    if (errors.isNotEmpty) _toast('Nie wysłano: ${errors.join('; ')}');
  }

  bool _pasting = false;

  Future<void> _paste() async {
    if (_pasting) return;
    _pasting = true;
    try {
      // Skopiowane pliki w Finderze mają też tekst (nazwę), więc najpierw pliki.
      final macFiles = await NativePaste.macFiles();
      if (macFiles.isNotEmpty) return await _confirmAndSend(macFiles);
      final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
      if (text != null && text.isNotEmpty) {
        final value = _text.value;
        final sel = value.selection.isValid
            ? value.selection
            : TextSelection.collapsed(offset: value.text.length);
        _text.value = TextEditingValue(
          text: value.text.replaceRange(sel.start, sel.end, text),
          selection: TextSelection.collapsed(offset: sel.start + text.length),
        );
        return;
      }
      final paths = await NativePaste.filesOrImage();
      if (paths.isNotEmpty) await _confirmAndSend(paths);
    } finally {
      _pasting = false;
    }
  }

  Future<void> _confirmAndSend(List<String> paths) async {
    final names = paths.map((x) => x.split(Platform.pathSeparator).last).toList();
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Wysłać do ${device.alias}?'),
        content: Text(names.length <= 5 ? names.join('\n') : '${names.take(5).join('\n')}\n… i ${names.length - 5} więcej'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Anuluj')),
          FilledButton(autofocus: true, onPressed: () => Navigator.pop(context, true), child: const Text('Wyślij')),
        ],
      ),
    );
    if (ok == true) await _sendPaths(paths);
  }

  Future<void> _pickFolder() async {
    final uri = await FilePicker.pickDirectory(dialogTitle: 'Folder do wysłania');
    if (uri == null) return;
    await _sendPaths([uri.isScheme('file') ? uri.toFilePath() : uri.path]);
  }

  Future<void> _pickAndSend({bool media = false}) async {
    final files = await FilePicker.pickFiles(type: media ? FileType.media : FileType.any);
    await _sendPaths([
      for (final f in files)
        if (f.path != null) f.path!,
    ]);
  }

  Future<void> _sendText() async {
    final text = _text.text;
    if (text.trim().isEmpty || _sendingText) return;
    setState(() => _sendingText = true);
    _text.clear();
    try {
      await state.sendText(device.id, text);
    } catch (e) {
      _toast(e is PrzesylException ? e.message : e.toString());
    } finally {
      if (mounted) setState(() => _sendingText = false);
      _focus.requestFocus();
    }
  }

  Future<void> _sendClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text ?? '';
    if (text.isEmpty) {
      _toast('Schowek nie zawiera tekstu.');
      return;
    }
    try {
      await state.node!.sendClipboard(device.id, text);
    } catch (e) {
      _toast(e is PrzesylException ? e.message : e.toString());
    }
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

  Widget _composer(ThemeData theme) {
    final canSend = _text.text.trim().isNotEmpty && !_sendingText;
    return Material(
      color: theme.colorScheme.surface,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
          child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
            PopupMenuButton<String>(
              tooltip: 'Załącz',
              icon: Icon(Icons.add_circle, color: theme.colorScheme.primary, size: 28),
              onSelected: (v) {
                switch (v) {
                  case 'files':
                    _pickAndSend();
                  case 'media':
                    _pickAndSend(media: true);
                  case 'clipboard':
                    _sendClipboard();
                  case 'folder':
                    _pickFolder();
                }
              },
              itemBuilder: (_) => [
                const PopupMenuItem(value: 'media', child: ListTile(leading: Icon(Icons.photo), title: Text('Zdjęcia i wideo'), subtitle: Text('można zaznaczyć kilka'))),
                const PopupMenuItem(value: 'files', child: ListTile(leading: Icon(Icons.attach_file), title: Text('Pliki'), subtitle: Text('można zaznaczyć kilka'))),
                if (isDesktop)
                  const PopupMenuItem(
                      value: 'folder',
                      child: ListTile(
                          leading: Icon(Icons.folder_outlined), title: Text('Folder'), subtitle: Text('z podfolderami'))),
                const PopupMenuItem(
                    value: 'clipboard', child: ListTile(leading: Icon(Icons.content_paste), title: Text('Mój schowek'))),
              ],
            ),
            Expanded(
              child: CallbackShortcuts(
                bindings: {
                  // Enter wysyła, Shift+Enter robi nową linię (na komputerze).
                  if (isDesktop) const SingleActivator(LogicalKeyboardKey.enter): _sendText,
                  // Wklejanie: tekst do pola, a pliki i obrazki jako wiadomość.
                  if (isDesktop)
                    SingleActivator(LogicalKeyboardKey.keyV, meta: Platform.isMacOS, control: !Platform.isMacOS):
                        _paste,
                },
                child: TextField(
                  controller: _text,
                  focusNode: _focus,
                  minLines: 1,
                  maxLines: 6,
                  textInputAction: isDesktop ? TextInputAction.newline : TextInputAction.newline,
                  decoration: InputDecoration(
                    hintText: 'Napisz wiadomość…',
                    filled: true,
                    fillColor: theme.colorScheme.surfaceContainerHighest,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(22), borderSide: BorderSide.none),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 4),
            IconButton(
              tooltip: 'Wyślij',
              icon: Icon(Icons.send, color: canSend ? theme.colorScheme.primary : theme.disabledColor),
              onPressed: canSend ? _sendText : null,
            ),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final online = state.isOnline(device.id);
    final history = state.historyFor(device.id); // najnowsze pierwsze

    final messages = history.isEmpty
        ? Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Text(
                isDesktop
                    ? 'Napisz wiadomość albo przeciągnij tu pliki lub foldery.\nSkopiowany tekst (⌘C / Ctrl+C) też trafi do rozmowy.'
                    : 'Napisz wiadomość albo stuknij +, żeby wysłać zdjęcia i pliki.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            ),
          )
        : ListView.builder(
            reverse: true,
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
            itemCount: history.length,
            itemBuilder: (context, i) {
              final item = history[i];
              final older = i + 1 < history.length ? history[i + 1] : null;
              final showDay = older == null || !_sameDay(older.time, item.time);
              return Column(children: [
                if (showDay) _DaySeparator(item.time),
                MessageBubble(state: state, item: item, onToast: _toast),
              ]);
            },
          );

    final body = Column(children: [
      if (widget.showHeader)
        Material(
          color: theme.colorScheme.surface,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 4, 8),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(device.alias, style: theme.textTheme.titleLarge),
                  Text('${platformLabel(device.platform)} · ${online ? 'w sieci' : 'niewidoczne'}',
                      style: theme.textTheme.bodySmall),
                ]),
              ),
              TextButton.icon(
                onPressed: () => SyncPage.open(context, state, device),
                icon: const Icon(Icons.folder_copy_outlined),
                label: Text(state.syncFoldersFor(device.id).isEmpty
                    ? 'Synchronizuj folder'
                    : 'Foldery (${state.syncFoldersFor(device.id).length})'),
              ),
              PopupMenuButton<String>(
                onSelected: (v) {
                  if (v == 'unpair') _confirmUnpair();
                },
                itemBuilder: (_) => const [PopupMenuItem(value: 'unpair', child: Text('Usuń parowanie'))],
              ),
            ]),
          ),
        ),
      if (widget.showHeader) const Divider(height: 1),
      Expanded(child: messages),
      const Divider(height: 1),
      _composer(theme),
    ]);

    if (!isDesktop) return body;
    return DropTarget(
      onDragEntered: (_) => setState(() => _dragging = true),
      onDragExited: (_) => setState(() => _dragging = false),
      onDragDone: (detail) {
        setState(() => _dragging = false);
        // Pliki i całe foldery (z podfolderami).
        _sendPaths([for (final f in detail.files) f.path]);
      },
      child: Stack(children: [
        body,
        if (_dragging)
          Positioned.fill(
            child: IgnorePointer(
              child: Container(
                margin: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: theme.colorScheme.primaryContainer.withValues(alpha: 0.85),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: theme.colorScheme.primary, width: 2),
                ),
                child: Center(
                  child: Text('Upuść, żeby wysłać do ${device.alias}', style: theme.textTheme.titleLarge),
                ),
              ),
            ),
          ),
      ]),
    );
  }

  static bool _sameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;
}

class _DaySeparator extends StatelessWidget {
  const _DaySeparator(this.time);
  final DateTime time;

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(time.year, time.month, time.day);
    final diff = today.difference(day).inDays;
    final label = diff == 0
        ? 'Dzisiaj'
        : diff == 1
            ? 'Wczoraj'
            : '${time.day.toString().padLeft(2, '0')}.${time.month.toString().padLeft(2, '0')}.${time.year}';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Text(label, style: Theme.of(context).textTheme.labelSmall),
    );
  }
}
