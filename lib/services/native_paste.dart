import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

/// Pliki i obrazki ze schowka systemowego (Ctrl+V / Cmd+V w rozmowie).
class NativePaste {
  static const _channel = MethodChannel('przesyl/pasteboard');

  /// Pliki skopiowane w Finderze (macOS). Pusta lista, gdy ich nie ma.
  static Future<List<String>> macFiles() async {
    if (!Platform.isMacOS) return const [];
    try {
      return await _channel.invokeListMethod<String>('files') ?? const [];
    } catch (_) {
      return const [];
    }
  }

  /// Licznik zmian schowka na macOS (tani, bez czytania zawartości).
  static Future<int?> macChangeCount() async {
    if (!Platform.isMacOS) return null;
    try {
      return await _channel.invokeMethod<int>('changeCount');
    } catch (_) {
      return null;
    }
  }

  /// Pliki albo obrazek (zapisany jako PNG w folderze tymczasowym).
  static Future<List<String>> filesOrImage() async {
    if (Platform.isMacOS) {
      final files = await macFiles();
      if (files.isNotEmpty) return files;
      try {
        final image = await _channel.invokeMethod<String>('image');
        return image == null ? const [] : [image];
      } catch (_) {
        return const [];
      }
    }
    if (Platform.isWindows) return _windows();
    return const [];
  }

  static const _windowsScript = r'''
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
$files = [System.Windows.Forms.Clipboard]::GetFileDropList()
if ($files.Count -gt 0) { foreach ($f in $files) { Write-Output ("F|" + $f) }; exit 0 }
$img = [System.Windows.Forms.Clipboard]::GetImage()
if ($img -ne $null) {
  $name = "Wklejony obraz " + (Get-Date -Format "yyyy-MM-dd HH.mm.ss") + ".png"
  $dir = Join-Path $env:TEMP "Przesyl-wklejone"
  New-Item -ItemType Directory -Force -Path $dir | Out-Null
  $path = Join-Path $dir $name
  $img.Save($path, [System.Drawing.Imaging.ImageFormat]::Png)
  Write-Output ("F|" + $path)
}
''';

  static Future<List<String>> _windows() async {
    try {
      final result = await Process.run(
        'powershell.exe',
        ['-NoProfile', '-NonInteractive', '-STA', '-ExecutionPolicy', 'Bypass', '-Command', _windowsScript],
        stdoutEncoding: utf8,
      ).timeout(const Duration(seconds: 10));
      return LineSplitter.split(result.stdout as String)
          .where((l) => l.startsWith('F|'))
          .map((l) => l.substring(2).trim())
          .where((path) => path.isNotEmpty && File(path).existsSync())
          .toList();
    } catch (_) {
      return const [];
    }
  }

  /// Kopiuje plik do schowka systemowego: obrazek jako obraz (do wklejenia
  /// w Wiadomościach, Wordzie…), inny plik jako plik (wklejasz w Finderze,
  /// Eksploratorze albo w Plikach na iPhonie). Zwraca false, gdy się nie udało.
  static Future<bool> copyFile(String path, {required bool image}) async {
    if (Platform.isMacOS || Platform.isIOS) {
      try {
        return await _channel.invokeMethod<bool>(image ? 'copyImage' : 'copyFile', {'path': path}) ?? false;
      } catch (_) {
        return false;
      }
    }
    if (Platform.isWindows) {
      const script = r'''
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
$p = $env:PRZESYL_PATH
if ($env:PRZESYL_IMAGE -eq '1') {
  $img = [System.Drawing.Image]::FromFile($p)
  [System.Windows.Forms.Clipboard]::SetImage($img)
} else {
  $list = New-Object System.Collections.Specialized.StringCollection
  [void]$list.Add($p)
  [System.Windows.Forms.Clipboard]::SetFileDropList($list)
}
''';
      try {
        final result = await Process.run(
          'powershell.exe',
          ['-NoProfile', '-NonInteractive', '-STA', '-ExecutionPolicy', 'Bypass', '-Command', script],
          environment: {'PRZESYL_PATH': path, 'PRZESYL_IMAGE': image ? '1' : '0'},
        ).timeout(const Duration(seconds: 15));
        return result.exitCode == 0;
      } catch (_) {
        return false;
      }
    }
    return false;
  }
}
