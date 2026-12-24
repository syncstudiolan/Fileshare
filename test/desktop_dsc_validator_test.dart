import 'dart:io';
import 'dart:typed_data';

import 'package:file_share/desktop_dsc_validator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/widgets.dart' as pw;

void main() {
  test('Windows native Rust DSC DLL loads and inspects a PDF cleanly', () async {
    if (!Platform.isWindows) return;
    expect(DesktopDscNativeBridge.instance.available, isTrue);

    final doc = pw.Document();
    doc.addPage(pw.Page(build: (_) => pw.Center(child: pw.Text('Unsigned test'))));
    final bytes = Uint8List.fromList(await doc.save());

    final result = DesktopDscNativeBridge.instance.verify(bytes);
    expect(result.error, isNull);
    expect(result.signatures, isEmpty);
  });

  testWidgets('DesktopPdfDscPage renders empty state with Insert PDF button',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: DesktopPdfDscPage()),
    );
    await tester.pump();
    expect(find.text('PDF Signature Validation (DSC)'), findsOneWidget);
    expect(find.text('Insert PDF to Validate'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
