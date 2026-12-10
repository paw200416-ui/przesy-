import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../core/node.dart';

/// Okno z kodem parowania (pokazywane na urządzeniu, do którego się łączymy).
class ShowCodeDialog extends StatefulWidget {
  const ShowCodeDialog({super.key, required this.state});
  final AppState state;

  @override
  State<ShowCodeDialog> createState() => _ShowCodeDialogState();
}

class _ShowCodeDialogState extends State<ShowCodeDialog> {
  late ActivePairCode _code;
  late int _pairedAtStart;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    final node = widget.state.node!;
    _pairedAtStart = node.paired.length;
    _code = node.startPairing();
    widget.state.addListener(_onState);
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  void _onState() {
    final node = widget.state.node!;
    if (node.paired.length > _pairedAtStart && mounted) {
      Navigator.of(context).pop(true);
      return;
    }
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _timer?.cancel();
    widget.state.removeListener(_onState);
    if (widget.state.node?.pairCode == _code) widget.state.node?.cancelPairing();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final active = widget.state.node?.pairCode == _code;
    final left = _code.expires.difference(DateTime.now());
    final theme = Theme.of(context);
    final spaced = '${_code.code.substring(0, 3)} ${_code.code.substring(3)}';
    return AlertDialog(
      title: const Text('Kod parowania'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text('Na drugim urządzeniu wybierz to urządzenie i wpisz ten kod:'),
          const SizedBox(height: 20),
          if (active)
            SelectableText(
              spaced,
              style: theme.textTheme.displayMedium?.copyWith(
                fontWeight: FontWeight.w600,
                letterSpacing: 4,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            )
          else
            Text('Kod wygasł albo wpisano go źle zbyt wiele razy.',
                style: TextStyle(color: theme.colorScheme.error)),
          const SizedBox(height: 12),
          if (active)
            Text('Ważny jeszcze ${left.inMinutes}:${(left.inSeconds % 60).toString().padLeft(2, '0')}',
                style: theme.textTheme.bodySmall),
          const SizedBox(height: 8),
          if (widget.state.localAddresses.isNotEmpty)
            Text(
              'Adres tego urządzenia: ${widget.state.localAddresses.join(', ')} (port ${widget.state.node!.port})',
              style: theme.textTheme.bodySmall,
              textAlign: TextAlign.center,
            ),
        ],
      ),
      actions: [
        if (!active)
          TextButton(
            onPressed: () => setState(() => _code = widget.state.node!.startPairing()),
            child: const Text('Nowy kod'),
          ),
        TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Zamknij')),
      ],
    );
  }
}

/// Okno do wpisania kodu (na urządzeniu, które inicjuje parowanie).
/// Gdy [host] jest pusty, pozwala też wpisać adres IP ręcznie.
class EnterCodeDialog extends StatefulWidget {
  const EnterCodeDialog({super.key, required this.state, this.host, this.port, this.alias});
  final AppState state;
  final String? host;
  final int? port;
  final String? alias;

  @override
  State<EnterCodeDialog> createState() => _EnterCodeDialogState();
}

class _EnterCodeDialogState extends State<EnterCodeDialog> {
  final _code = TextEditingController();
  final _host = TextEditingController();
  final _port = TextEditingController(text: '53318');
  bool _busy = false;
  String? _error;

  bool get _manual => widget.host == null;

  Future<void> _submit() async {
    final host = _manual ? _host.text.trim() : widget.host!;
    final port = _manual ? int.tryParse(_port.text.trim()) : widget.port;
    if (host.isEmpty || port == null) {
      setState(() => _error = 'Wpisz adres IP i port.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.state.pairWith(host: host, port: port, code: _code.text);
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e is PrzesylException ? e.message : e.toString();
        });
      }
    }
  }

  @override
  void dispose() {
    _code.dispose();
    _host.dispose();
    _port.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.alias != null ? 'Paruj z „${widget.alias}”' : 'Paruj przez adres IP'),
      content: SizedBox(
        width: 340,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('Na drugim urządzeniu kliknij „Pokaż kod” i wpisz go tutaj.'),
            const SizedBox(height: 16),
            if (_manual) ...[
              TextField(
                controller: _host,
                decoration: const InputDecoration(labelText: 'Adres IP (np. 192.168.1.20)', border: OutlineInputBorder()),
                keyboardType: TextInputType.url,
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _port,
                decoration: const InputDecoration(labelText: 'Port', border: OutlineInputBorder()),
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              ),
              const SizedBox(height: 12),
            ],
            TextField(
              controller: _code,
              autofocus: true,
              enabled: !_busy,
              decoration: const InputDecoration(labelText: 'Kod (6 cyfr)', border: OutlineInputBorder()),
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(6)],
              onSubmitted: (_) => _submit(),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.of(context).pop(false), child: const Text('Anuluj')),
        FilledButton(
          onPressed: _busy ? null : _submit,
          child: _busy
              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
              : const Text('Paruj'),
        ),
      ],
    );
  }
}

class RenameDialog extends StatefulWidget {
  const RenameDialog({super.key, required this.current});
  final String current;

  @override
  State<RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<RenameDialog> {
  late final TextEditingController _c = TextEditingController(text: widget.current);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Nazwa tego urządzenia'),
      content: TextField(
        controller: _c,
        autofocus: true,
        maxLength: 40,
        decoration: const InputDecoration(border: OutlineInputBorder()),
        onSubmitted: (v) => Navigator.of(context).pop(v),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Anuluj')),
        FilledButton(onPressed: () => Navigator.of(context).pop(_c.text), child: const Text('Zapisz')),
      ],
    );
  }
}

/// Prośba o krótką nazwę (np. nowego folderu).
class NameDialog extends StatefulWidget {
  const NameDialog({super.key, required this.title, this.initial = ''});
  final String title;
  final String initial;

  @override
  State<NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<NameDialog> {
  late final TextEditingController _c = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _c,
        autofocus: true,
        maxLength: 60,
        decoration: const InputDecoration(border: OutlineInputBorder()),
        onSubmitted: (v) => Navigator.of(context).pop(v),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Anuluj')),
        FilledButton(onPressed: () => Navigator.of(context).pop(_c.text), child: const Text('Utwórz')),
      ],
    );
  }
}
