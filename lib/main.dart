import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'services/autostart.dart';
import 'services/desktop_shell.dart';
import 'services/single_instance.dart';
import 'ui/home_page.dart';
import 'ui/util.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  // Przesył już działa (np. w tle): pokazujemy jego okno zamiast drugiej kopii.
  if (isDesktop && await SingleInstance.handOffToRunning()) exit(0);
  final state = AppState();
  if (isDesktop) {
    DesktopShell.instance.onQuit = state.shutdown;
    await DesktopShell.instance.init(startHidden: Autostart.launchedHidden(args));
  }
  state.init();
  runApp(PrzesylApp(state: state));
}

class PrzesylApp extends StatelessWidget {
  const PrzesylApp({super.key, required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    const seed = Color(0xFF2A6F97);
    return MaterialApp(
      title: 'Przesył',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: seed, brightness: Brightness.light),
      darkTheme: ThemeData(colorSchemeSeed: seed, brightness: Brightness.dark),
      home: HomePage(state: state),
    );
  }
}
