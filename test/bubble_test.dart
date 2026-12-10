import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:przesyl/app_state.dart';
import 'package:przesyl/core/models.dart';
import 'package:przesyl/ui/preview.dart';

TransferItem item(
  TransferDirection d,
  TransferKind k,
  String title, {
  String? text,
  String? path,
  int size = 0,
  TransferStatus status = TransferStatus.done,
}) {
  return TransferItem(
    direction: d,
    kind: k,
    deviceId: 'x',
    deviceAlias: 'Mac',
    title: title,
    text: text,
    path: path,
    size: size,
  )..status = status;
}

void main() {
  testWidgets('dymki rysują się bez błędów układu', (tester) async {
    final dir = Directory.systemTemp.createTempSync('bubble');
    final pdf = File(p.join(dir.path, 'raport.pdf'))
      ..writeAsBytesSync([1, 2, 3]);
    final state = AppState();
    final items = [
      item(
        TransferDirection.outgoing,
        TransferKind.text,
        'cześć',
        text: 'cześć, to jest dłuższa wiadomość ' * 5,
      ),
      item(TransferDirection.incoming, TransferKind.text, 'hej', text: 'hej'),
      item(
        TransferDirection.incoming,
        TransferKind.clipboard,
        'schowek',
        text: 'skopiowany tekst',
      ),
      item(
        TransferDirection.incoming,
        TransferKind.file,
        'raport.pdf',
        path: pdf.path,
        size: 3,
      ),
      item(
        TransferDirection.outgoing,
        TransferKind.file,
        'bardzo_dluga_nazwa_pliku_' * 4 + '.xlsx',
        path: '/nie/istnieje.xlsx',
        size: 123456,
        status: TransferStatus.inProgress,
      )..transferred = 1000,
      item(
        TransferDirection.outgoing,
        TransferKind.text,
        'x',
        text: 'x',
        status: TransferStatus.failed,
      )..error = 'Urządzenie nie odpowiada.',
      item(
        TransferDirection.incoming,
        TransferKind.file,
        'zdjecie.jpg',
        path: '/brak.jpg',
        size: 10,
      )..discarded = true,
    ];
    for (final size in [const Size(390, 800), const Size(1200, 800)]) {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: Column(
                children: [
                  for (final i in items)
                    MessageBubble(state: state, item: i, onToast: (_) {}),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('Schowek', skipOffstage: false), findsOneWidget);
      expect(find.text('raport.pdf', skipOffstage: false), findsOneWidget);
      expect(find.text('Zapisz', skipOffstage: false), findsOneWidget);
    }
    tester.view.resetPhysicalSize();
    dir.deleteSync(recursive: true);
  });
}
