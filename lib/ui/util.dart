import 'dart:io';

String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  const units = ['KB', 'MB', 'GB', 'TB'];
  double value = bytes / 1024;
  var i = 0;
  while (value >= 1024 && i < units.length - 1) {
    value /= 1024;
    i++;
  }
  return '${value.toStringAsFixed(value < 10 ? 1 : 0)} ${units[i]}';
}

String platformLabel(String platform) => switch (platform) {
      'macos' => 'Mac',
      'windows' => 'Windows',
      'ios' => 'iPhone',
      'android' => 'Android',
      'linux' => 'Linux',
      _ => platform,
    };

bool get isDesktop => Platform.isMacOS || Platform.isWindows || Platform.isLinux;

/// Otwiera plik domyślną aplikacją.
Future<void> openFile(String path) async {
  if (Platform.isMacOS) {
    await Process.run('open', [path]);
  } else if (Platform.isWindows) {
    await Process.run('explorer', [path]);
  } else if (Platform.isLinux) {
    await Process.run('xdg-open', [path]);
  }
}

/// Pokazuje plik w Finderze / Eksploratorze.
Future<void> revealFile(String path) async {
  if (Platform.isMacOS) {
    await Process.run('open', ['-R', path]);
  } else if (Platform.isWindows) {
    await Process.run('explorer', ['/select,$path']);
  } else if (Platform.isLinux) {
    await Process.run('xdg-open', [File(path).parent.path]);
  }
}
