import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../core/folder_sync.dart';
import '../core/models.dart';
import '../core/node.dart';
import 'dialogs.dart';
import 'util.dart';

/// Foldery synchronizowane z jednym urządzeniem.
class SyncPage extends StatefulWidget {
  const SyncPage({super.key, required this.state, required this.device});

  final AppState state;
  final PairedDevice device;

  static Future<void> open(BuildContext context, AppState state, PairedDevice device) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => SyncPage(state: state, device: device)));

  @override
  State<SyncPage> createState() => _SyncPageState();
}

class _SyncPageState extends State<SyncPage> {
  bool _busy = false;
  String? _error;

  AppState get state => widget.state;

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (e) {
      if (mounted) setState(() => _error = e is PrzesylException ? e.message : e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  static Future<String?> _pickDirectory(String title) async {
    final uri = await FilePicker.pickDirectory(dialogTitle: title);
    if (uri == null) return null;
    return uri.isScheme('file') ? uri.toFilePath() : uri.path;
  }

  Future<void> _add() async {
    if (isDesktop) {
      final path = await _pickDirectory('Folder do synchronizacji');
      if (path == null) return;
      await _run(() => state.addSyncFolder(widget.device.id, path));
    } else {
      final name = await showDialog<String>(
        context: context,
        builder: (_) => const NameDialog(title: 'Nazwa nowego folderu', initial: 'Wspólny'),
      );
      if (name == null || name.trim().isEmpty) return;
      await _run(() => state.addSyncFolderNamed(widget.device.id, name.trim()));
    }
  }

  Future<void> _change(SyncFolder folder) async {
    final path = await _pickDirectory('Nowy folder dla „${folder.name}”');
    if (path == null) return;
    await _run(() => state.changeSyncFolderPath(folder, path));
  }

  Future<void> _remove(SyncFolder folder) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Zakończyć synchronizację „${folder.name}”?'),
        content: const Text('Pliki zostaną na obu urządzeniach, ale zmiany nie będą już kopiowane.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Anuluj')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Zakończ')),
        ],
      ),
    );
    if (ok == true) await _run(() => state.removeSyncFolder(folder));
  }

  String _status(SyncFolder f) {
    if (f.running) return 'Synchronizuję…';
    if (f.lastSync == null) return 'Jeszcze nie zsynchronizowano';
    final t = f.lastSync!;
    final now = DateTime.now();
    final time = '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
    final day = t.year == now.year && t.month == now.month && t.day == now.day ? 'dziś' : '${t.day}.${t.month}';
    return 'Ostatnio: $day $time · plików: ${f.fileCount}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) {
        final folders = state.syncFoldersFor(widget.device.id);
        final online = state.isOnline(widget.device.id);
        return Scaffold(
          appBar: AppBar(title: Text('Foldery z: ${widget.device.alias}')),
          floatingActionButton: FloatingActionButton.extended(
            onPressed: _busy || !online ? null : _add,
            icon: const Icon(Icons.create_new_folder_outlined),
            label: const Text('Dodaj folder'),
          ),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
            children: [
              Text(
                'Zawartość folderu jest taka sama na obu urządzeniach. Zmiany kopiują się same, '
                'gdy oba są w tej samej sieci${isDesktop ? '' : ' (na iPhonie przy otwartej aplikacji)'}. '
                'Jeśli ten sam plik zmienisz w obu miejscach, zostaną obie wersje. '
                'Usunięte pliki trafiają na 30 dni do kosza Przesyła.',
                style: theme.textTheme.bodyMedium,
              ),
              if (!online)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text('„${widget.device.alias}” nie jest teraz w sieci. Folder dodasz, gdy będzie widoczne.',
                      style: TextStyle(color: theme.colorScheme.error)),
                ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
                ),
              if (_busy) const Padding(padding: EdgeInsets.only(top: 12), child: LinearProgressIndicator()),
              const SizedBox(height: 12),
              if (folders.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 24),
                  child: Text('Nie ma jeszcze synchronizowanych folderów.',
                      textAlign: TextAlign.center, style: theme.textTheme.bodyLarge),
                ),
              for (final f in folders)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Row(children: [
                        Icon(f.running ? Icons.sync : Icons.folder_outlined),
                        const SizedBox(width: 8),
                        Expanded(child: Text(f.name, style: theme.textTheme.titleMedium)),
                      ]),
                      const SizedBox(height: 4),
                      SelectableText(
                        isDesktop ? f.path : 'W aplikacji Pliki: Na iPhonie › Przesył › Synchronizacja › ${f.name}',
                        style: theme.textTheme.bodySmall,
                      ),
                      const SizedBox(height: 4),
                      Text(_status(f), style: theme.textTheme.bodySmall),
                      if (f.lastError != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(f.lastError!, style: TextStyle(color: theme.colorScheme.error)),
                        ),
                      Wrap(spacing: 4, children: [
                        TextButton.icon(
                          onPressed: f.running || !online ? null : () => _run(() => state.syncFolderNow(f)),
                          icon: const Icon(Icons.sync),
                          label: const Text('Synchronizuj teraz'),
                        ),
                        if (isDesktop)
                          TextButton.icon(
                            onPressed: () => openFile(f.path),
                            icon: const Icon(Icons.folder_open),
                            label: const Text('Otwórz'),
                          ),
                        if (isDesktop)
                          TextButton.icon(
                            onPressed: _busy ? null : () => _change(f),
                            icon: const Icon(Icons.drive_file_move_outline),
                            label: const Text('Zmień folder'),
                          ),
                        TextButton.icon(
                          onPressed: _busy ? null : () => _remove(f),
                          icon: const Icon(Icons.link_off),
                          label: const Text('Zakończ'),
                        ),
                      ]),
                    ]),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}
