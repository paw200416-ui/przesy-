import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'ui/home_page.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final state = AppState();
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
