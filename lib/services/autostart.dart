import 'dart:io';

/// Uruchamianie Przesyła razem z komputerem (w tle, bez okna).
///
/// macOS: plik LaunchAgent w ~/Library/LaunchAgents (aplikacja nie jest
/// w piaskownicy, więc może go zapisać). Okno ukrywamy dzięki zmiennej
/// środowiskowej PRZESYL_HIDDEN=1.
/// Windows: wpis w rejestrze HKCU\...\Run z argumentem --hidden.
class Autostart {
  static const _macLabel = 'pl.mrowka.przesyl';
  static const _winValue = 'Przesyl';
  static const _winKey = r'HKCU\Software\Microsoft\Windows\CurrentVersion\Run';

  static bool get supported => Platform.isMacOS || Platform.isWindows;

  /// Czy aplikację uruchomiono automatycznie przy starcie komputera.
  static bool launchedHidden(List<String> args) =>
      args.contains('--hidden') || Platform.environment['PRZESYL_HIDDEN'] == '1';

  static File get _macPlist =>
      File('${Platform.environment['HOME']}/Library/LaunchAgents/$_macLabel.plist');

  static String _xml(String s) =>
      s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');

  static Future<void> setEnabled(bool enabled) async {
    try {
      if (Platform.isMacOS) {
        if (enabled) {
          final exe = Platform.resolvedExecutable;
          await _macPlist.parent.create(recursive: true);
          await _macPlist.writeAsString('''<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>$_macLabel</string>
	<key>ProgramArguments</key>
	<array>
		<string>${_xml(exe)}</string>
	</array>
	<key>EnvironmentVariables</key>
	<dict>
		<key>PRZESYL_HIDDEN</key>
		<string>1</string>
	</dict>
	<key>RunAtLoad</key>
	<true/>
	<key>LimitLoadToSessionType</key>
	<string>Aqua</string>
	<key>ProcessType</key>
	<string>Interactive</string>
</dict>
</plist>
''');
        } else if (await _macPlist.exists()) {
          await _macPlist.delete();
        }
      } else if (Platform.isWindows) {
        if (enabled) {
          final exe = Platform.resolvedExecutable;
          await Process.run('reg', ['add', _winKey, '/v', _winValue, '/t', 'REG_SZ', '/d', '"$exe" --hidden', '/f']);
        } else {
          await Process.run('reg', ['delete', _winKey, '/v', _winValue, '/f']);
        }
      }
    } catch (_) {
      // Brak autostartu nie może psuć aplikacji.
    }
  }
}
