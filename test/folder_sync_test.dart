import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:przesyl/core/folder_sync.dart';
import 'package:przesyl/core/node.dart';

import 'node_test.dart' show makeNode;

FileState fs(String hash) => FileState(1, 1, hash);

void main() {
  group('plan synchronizacji', () {
    test('zmiana tylko po jednej stronie', () {
      expect(planFor(fs('a'), null, null), SyncAction.upload);
      expect(planFor(null, fs('a'), null), SyncAction.download);
      expect(planFor(fs('b'), fs('a'), 'a'), SyncAction.upload);
      expect(planFor(fs('a'), fs('b'), 'a'), SyncAction.download);
      expect(planFor(null, fs('a'), 'a'), SyncAction.deleteRemote);
      expect(planFor(fs('a'), null, 'a'), SyncAction.deleteLocal);
      expect(planFor(fs('a'), fs('a'), null), SyncAction.none);
    });

    test('zmiany po obu stronach', () {
      expect(planFor(fs('b'), fs('c'), 'a'), SyncAction.conflict);
      expect(planFor(fs('b'), fs('c'), null), SyncAction.conflict);
      expect(planFor(null, fs('c'), 'a'), SyncAction.download);
      expect(planFor(fs('b'), null, 'a'), SyncAction.upload);
    });
  });

  test('ścieżki spoza folderu są odrzucane', () {
    const root = '/tmp/x';
    expect(resolveInside(root, 'a/b.txt'), p.join(root, 'a', 'b.txt'));
    for (final bad in ['../a', '/etc/passwd', 'a/../../b', 'a//b', '.ukryty', 'a/.git/x', r'a\b', '', 'C:x']) {
      expect(resolveInside(root, bad), isNull, reason: bad);
    }
    expect(conflictName('dok/raport.docx', 'Mac'), 'dok/raport (konflikt Mac).docx');
    expect(conflictName('a.txt', 'P/C'), 'a (konflikt PC).txt');
  });

  group('synchronizacja dwóch urządzeń', () {
    late Directory root;
    late PrzesylNode mac;
    late PrzesylNode pc;
    late FolderSyncService macSync;
    late FolderSyncService pcSync;
    late Directory macDir;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('przesyl_sync');
      mac = await makeNode(root, 'mac');
      pc = await makeNode(root, 'pc');
      final code = pc.startPairing().code;
      await mac.pairWith(host: '127.0.0.1', port: pc.port, code: code);
      macSync = FolderSyncService(
        node: mac,
        dataDir: mac.dataDir,
        defaultLocation: (name) => p.join(root.path, 'mac', 'sync', name),
        isOnline: (_) => false,
        watchFolders: false,
      );
      pcSync = FolderSyncService(
        node: pc,
        dataDir: pc.dataDir,
        defaultLocation: (name) => p.join(root.path, 'pc', 'sync', name),
        isOnline: (_) => false,
        watchFolders: false,
      );
      await macSync.start();
      await pcSync.start();
      macDir = Directory(p.join(root.path, 'mac', 'Praca'));
      await Directory(p.join(macDir.path, 'pod')).create(recursive: true);
      await File(p.join(macDir.path, 'a.txt')).writeAsString('alfa');
      await File(p.join(macDir.path, 'pod', 'b.bin')).writeAsBytes(List.generate(300000, (i) => i % 251));
      await File(p.join(macDir.path, '.DS_Store')).writeAsString('pomijany');
    });

    tearDown(() async {
      await macSync.stop();
      await pcSync.stop();
      await mac.stop();
      await pc.stop();
      await root.delete(recursive: true);
    });

    Future<void> settle(SyncFolder f) async {
      for (var i = 0; i < 200 && f.running; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }

    Future<void> sync(SyncFolder f) async {
      await settle(f);
      await macSync.syncNow(f);
      expect(f.lastError, isNull);
    }

    String pcPath(String rel) => p.joinAll([root.path, 'pc', 'sync', 'Praca', ...rel.split('/')]);

    test('pierwsza synchronizacja kopiuje folder, potem zmiany idą w obie strony', () async {
      final folder = await macSync.addFolder(pc.identity.id, macDir.path);
      await sync(folder);
      expect(pcSync.folders.single.path, p.join(root.path, 'pc', 'sync', 'Praca'));
      expect(await File(pcPath('a.txt')).readAsString(), 'alfa');
      expect((await File(pcPath('pod/b.bin')).readAsBytes()).length, 300000);
      expect(File(pcPath('.DS_Store')).existsSync(), isFalse);
      expect(folder.fileCount, 2);

      // Zmiana i nowy plik na PC, usunięcie na Macu.
      await File(pcPath('a.txt')).writeAsString('alfa z PC');
      await File(pcPath('nowy.txt')).writeAsString('z PC');
      await File(p.join(macDir.path, 'pod', 'b.bin')).delete();
      await sync(folder);
      expect(await File(p.join(macDir.path, 'a.txt')).readAsString(), 'alfa z PC');
      expect(await File(p.join(macDir.path, 'nowy.txt')).readAsString(), 'z PC');
      expect(File(pcPath('pod/b.bin')).existsSync(), isFalse);
      // Usunięty plik trafił do kosza Przesyła na PC.
      final trash = pcSync.trashDir.listSync(recursive: true).whereType<File>().toList();
      expect(trash.map((f) => p.basename(f.path)), contains('b.bin'));
      expect(pcSync.folders.single.lastSync, isNotNull);
    });

    test('konflikt zachowuje obie wersje', () async {
      final folder = await macSync.addFolder(pc.identity.id, macDir.path);
      await sync(folder);
      await File(p.join(macDir.path, 'a.txt')).writeAsString('wersja Mac');
      await File(pcPath('a.txt')).writeAsString('wersja PC');
      await sync(folder);
      final other = 'a (konflikt ${pc.identity.alias}).txt';
      expect(await File(p.join(macDir.path, 'a.txt')).readAsString(), 'wersja Mac');
      expect(await File(p.join(macDir.path, other)).readAsString(), 'wersja PC');
      expect(await File(pcPath('a.txt')).readAsString(), 'wersja Mac');
      expect(await File(pcPath(other)).readAsString(), 'wersja PC');
      // Kolejna synchronizacja niczego już nie zmienia.
      await sync(folder);
      expect(Directory(p.join(macDir.path)).listSync().length, 4); // a, konflikt, pod, .DS_Store
    });

    test('foldery na obu urządzeniach są łączone, nic nie ginie', () async {
      final pcOwn = Directory(p.join(root.path, 'pc', 'moje'));
      await pcOwn.create(recursive: true);
      await File(p.join(pcOwn.path, 'tylko-pc.txt')).writeAsString('pc');
      final folder = await macSync.addFolder(pc.identity.id, macDir.path);
      await sync(folder);
      await pcSync.changePath(pcSync.folders.single, pcOwn.path);
      await sync(folder);
      expect(File(p.join(macDir.path, 'tylko-pc.txt')).existsSync(), isTrue);
      expect(File(p.join(pcOwn.path, 'a.txt')).existsSync(), isTrue);
      expect(File(p.join(pcOwn.path, 'pod', 'b.bin')).existsSync(), isTrue);
    });

    test('zakończenie synchronizacji i usunięcie parowania czyści wpisy', () async {
      final folder = await macSync.addFolder(pc.identity.id, macDir.path);
      await sync(folder);
      await macSync.removeFolder(folder);
      expect(macSync.folders, isEmpty);
      expect(pcSync.folders, isEmpty);
      expect(File(pcPath('a.txt')).existsSync(), isTrue, reason: 'pliki zostają');

      final again = await macSync.addFolder(pc.identity.id, macDir.path);
      await sync(again);
      await mac.unpair(pc.identity.id);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(macSync.folders, isEmpty);
      expect(pcSync.folders, isEmpty);
    });

    test('brak folderu nie jest traktowany jak usunięcie plików', () async {
      final folder = await macSync.addFolder(pc.identity.id, macDir.path);
      await sync(folder);
      final moved = '${macDir.path}-przeniesiony';
      await macDir.rename(moved);
      await settle(folder);
      await macSync.syncNow(folder);
      expect(folder.lastError, contains('Nie ma folderu'));
      expect(File(pcPath('a.txt')).existsSync(), isTrue);
    });
  });
}
