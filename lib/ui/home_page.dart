import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import 'device_panel.dart';
import 'dialogs.dart';
import 'sync_page.dart';
import 'util.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.state});
  final AppState state;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  AppLifecycleListener? _lifecycle;
  StreamSubscription<List<String>>? _shared;

  AppState get state => widget.state;

  @override
  void initState() {
    super.initState();
    // Bez pasków z powiadomieniami w aplikacji: zasłaniały przyciski.
    // Nowe wiadomości widać w rozmowie (i w powiadomieniu systemowym,
    // gdy okno na komputerze jest zamknięte).
    if (!isDesktop) _lifecycle = AppLifecycleListener(onResume: state.onResumed);
    _shared = state.sharedFiles.listen(_onShared);
  }

  @override
  void dispose() {
    _lifecycle?.dispose();
    _shared?.cancel();
    super.dispose();
  }

  /// Pliki udostępnione z innej aplikacji: pytamy, do kogo wysłać.
  Future<void> _onShared(List<String> paths) async {
    if (!mounted || paths.isEmpty) return;
    final devices = state.pairedDevices;
    if (devices.isEmpty) {
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Brak sparowanych urządzeń'),
          content: const Text('Najpierw sparuj komputer kodem, potem udostępnij plik jeszcze raz.'),
          actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('OK'))],
        ),
      );
      return;
    }
    final names = paths.map((x) => x.split(Platform.pathSeparator).last).toList();
    final target = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(
                names.length == 1 ? 'Wyślij „${names.first}” do:' : 'Wyślij ${names.length} pliki do:',
                style: Theme.of(context).textTheme.titleMedium,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            for (final d in devices)
              ListTile(
                leading: Icon(state.isOnline(d.id) ? Icons.computer : Icons.schedule),
                title: Text(d.alias),
                subtitle: Text(state.isOnline(d.id) ? 'w sieci' : 'poza siecią, wyślę, gdy się pojawi'),
                onTap: () => Navigator.pop(context, d.id),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (target == null) return;
    state.select(target);
    final errors = await state.sendFiles(target, paths);
    if (errors.isNotEmpty && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        duration: const Duration(seconds: 2),
        content: Text('Nie wysłano: ${errors.join('; ')}'),
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) {
        if (state.startupError != null) {
          return Scaffold(
            body: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text('Nie udało się uruchomić aplikacji:\n${state.startupError}', textAlign: TextAlign.center),
              ),
            ),
          );
        }
        if (!state.ready) {
          return const Scaffold(
            body: Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                CircularProgressIndicator(),
                SizedBox(height: 16),
                Text('Uruchamianie… (za pierwszym razem tworzę klucze szyfrowania)'),
              ]),
            ),
          );
        }
        return LayoutBuilder(builder: (context, constraints) {
          final wide = constraints.maxWidth >= 760;
          final selected = state.selectedDevice;
          if (wide) {
            return Scaffold(
              body: Row(children: [
                SizedBox(width: 300, child: DeviceList(state: state)),
                const VerticalDivider(width: 1),
                Expanded(
                  child: selected == null
                      ? const _EmptyPanel()
                      : DevicePanel(key: ValueKey(selected.id), state: state, device: selected),
                ),
              ]),
            );
          }
          if (selected != null) {
            return PopScope(
              canPop: false,
              onPopInvokedWithResult: (didPop, _) => state.select(null),
              child: Scaffold(
                appBar: AppBar(
                  leading: BackButton(onPressed: () => state.select(null)),
                  title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(selected.alias),
                    Text(state.isOnline(selected.id) ? 'w sieci' : 'niewidoczne',
                        style: Theme.of(context).textTheme.bodySmall),
                  ]),
                  actions: [
                    IconButton(
                      tooltip: 'Synchronizowane foldery',
                      icon: const Icon(Icons.folder_copy_outlined),
                      onPressed: () => SyncPage.open(context, state, selected),
                    ),
                    PopupMenuButton<String>(
                      onSelected: (v) async {
                        if (v != 'unpair') return;
                        final ok = await showDialog<bool>(
                          context: context,
                          builder: (context) => AlertDialog(
                            title: Text('Usunąć parowanie z „${selected.alias}”?'),
                            content: const Text('Żeby znów przesyłać, trzeba będzie sparować urządzenia kodem.'),
                            actions: [
                              TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Anuluj')),
                              FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Usuń')),
                            ],
                          ),
                        );
                        if (ok == true) await state.unpair(selected.id);
                      },
                      itemBuilder: (_) => const [PopupMenuItem(value: 'unpair', child: Text('Usuń parowanie'))],
                    ),
                  ],
                ),
                body: DevicePanel(key: ValueKey(selected.id), state: state, device: selected, showHeader: false),
              ),
            );
          }
          return Scaffold(body: SafeArea(child: DeviceList(state: state)));
        });
      },
    );
  }
}

class _EmptyPanel extends StatelessWidget {
  const _EmptyPanel();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.devices, size: 64, color: theme.colorScheme.primary),
          const SizedBox(height: 16),
          Text('Wybierz urządzenie z listy', style: theme.textTheme.titleLarge),
          const SizedBox(height: 8),
          const Text(
            'Pierwszy raz? Na jednym urządzeniu kliknij „Pokaż kod”,\n'
            'a na drugim wybierz je z listy „W pobliżu” i wpisz kod.',
            textAlign: TextAlign.center,
          ),
        ]),
      ),
    );
  }
}

class DeviceList extends StatelessWidget {
  const DeviceList({super.key, required this.state});
  final AppState state;

  Future<void> _rename(BuildContext context) async {
    final alias = await showDialog<String>(
      context: context,
      builder: (_) => RenameDialog(current: state.node!.identity.alias),
    );
    if (alias != null) await state.rename(alias);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final node = state.node!;
    final paired = state.pairedDevices;
    final nearby = state.unpairedNearby;
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 12),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
          child: Row(children: [
            Expanded(child: Text('Przesył', style: theme.textTheme.headlineSmall)),
            IconButton(
              tooltip: 'Szukaj urządzeń ponownie',
              icon: const Icon(Icons.refresh),
              onPressed: () {
                state.discovery?.refresh();
                state.refreshLocalAddresses();
              },
            ),
          ]),
        ),
        ListTile(
          leading: const Icon(Icons.computer),
          title: Text(node.identity.alias),
          subtitle: Text('To urządzenie · ${state.localAddresses.isEmpty ? 'brak sieci' : state.localAddresses.first}'),
          trailing: IconButton(
            tooltip: 'Zmień nazwę',
            icon: const Icon(Icons.edit_outlined),
            onPressed: () => _rename(context),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: FilledButton.tonalIcon(
            icon: const Icon(Icons.pin_outlined),
            label: const Text('Pokaż kod parowania'),
            onPressed: () => showDialog<bool>(context: context, builder: (_) => ShowCodeDialog(state: state)),
          ),
        ),
        SwitchListTile(
          title: const Text('Wspólny schowek'),
          subtitle: Text(!state.clipboardSync
              ? 'Wyłączony'
              : isDesktop
                  ? 'Kopiujesz tutaj, wklejasz na innym urządzeniu'
                  : 'Odbiera, gdy aplikacja jest otwarta'),
          value: state.clipboardSync,
          onChanged: state.setClipboardSync,
        ),
        if (!isDesktop && state.clipboardSync)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: OutlinedButton.icon(
              icon: const Icon(Icons.content_paste_go),
              label: const Text('Wyślij mój schowek'),
              onPressed: () async {
                final messenger = ScaffoldMessenger.of(context);
                final count = await state.pushClipboardNow();
                messenger.showSnackBar(SnackBar(
                  duration: const Duration(seconds: 2),
                  content: Text(count == null
                      ? 'Schowek jest pusty.'
                      : count == 0
                          ? 'Żadne urządzenie nie odebrało (czy jest włączone?).'
                          : 'Wysłano schowek do $count urządz.'),
                ));
              },
            ),
          ),
        if (isDesktop)
          SwitchListTile(
            title: const Text('Uruchamiaj z komputerem'),
            subtitle: const Text('Działa w tle i odbiera wiadomości, także przy zamkniętym oknie'),
            value: state.autoStart,
            onChanged: state.setAutoStart,
          ),
        SwitchListTile(
          title: const Text('Zapisuj odebrane pliki od razu'),
          subtitle: Text(state.autoSave
              ? 'Pliki trafiają prosto do folderu Przesyl'
              : 'Najpierw podgląd, zapisujesz tylko to, co chcesz'),
          value: state.autoSave,
          onChanged: state.setAutoSave,
        ),
        const Divider(),
        _Header('Moje urządzenia'),
        if (paired.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Text('Brak sparowanych urządzeń.'),
          ),
        for (final d in paired)
          ListTile(
            selected: d.id == state.selectedDeviceId,
            leading: _PlatformIcon(d.platform, online: state.isOnline(d.id)),
            title: Text(d.alias),
            subtitle: Text('${platformLabel(d.platform)} · ${state.isOnline(d.id) ? 'w sieci' : 'niewidoczne'}'
                '${node.pendingCount(d.id) > 0 ? ' · czeka: ${node.pendingCount(d.id)}' : ''}'),
            onTap: () => state.select(d.id),
          ),
        const Divider(),
        _Header('W pobliżu'),
        if (nearby.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Text('Szukam urządzeń z Przesyłem w tej sieci…'),
          ),
        for (final d in nearby)
          ListTile(
            leading: _PlatformIcon(d.platform, online: true),
            title: Text(d.alias),
            subtitle: Text(platformLabel(d.platform)),
            trailing: TextButton(
              child: const Text('Paruj'),
              onPressed: () => showDialog<bool>(
                context: context,
                builder: (_) => EnterCodeDialog(state: state, host: d.host, port: d.port, alias: d.alias),
              ),
            ),
          ),
        if (state.discovery?.lastError != null)
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(state.discovery!.lastError!, style: TextStyle(color: theme.colorScheme.error)),
          ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              icon: const Icon(Icons.lan_outlined),
              label: const Text('Paruj przez adres IP'),
              onPressed: () => showDialog<bool>(context: context, builder: (_) => EnterCodeDialog(state: state)),
            ),
          ),
        ),
      ],
    );
  }
}

class _Header extends StatelessWidget {
  const _Header(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
        child: Text(text, style: Theme.of(context).textTheme.labelLarge?.copyWith(color: Theme.of(context).colorScheme.primary)),
      );
}

class _PlatformIcon extends StatelessWidget {
  const _PlatformIcon(this.platform, {required this.online});
  final String platform;
  final bool online;

  @override
  Widget build(BuildContext context) {
    final icon = switch (platform) {
      'ios' || 'android' => Icons.smartphone,
      'macos' => Icons.laptop_mac,
      _ => Icons.desktop_windows,
    };
    return Badge(
      backgroundColor: online ? Colors.green : Colors.grey,
      smallSize: 10,
      child: Icon(icon),
    );
  }
}
