import 'package:file_share/image_editing_page.dart';
import 'package:file_share/toolbox_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main(){
  testWidgets('Toolbox search finds Image Editing and filters future tools',
    (tester)async{
    await tester.pumpWidget(const MaterialApp(home:FileShareToolboxPage()));
    expect(find.text('Search tools...'),findsOneWidget);
    expect(find.text('Image Editing'),findsOneWidget);
    expect(find.text('Signature Edit'),findsOneWidget);
    await tester.enterText(find.byType(TextField),'pdf');
    await tester.pumpAndSettle();
    expect(find.text('PDF Signature Validation'),findsOneWidget);
    expect(find.text('Advanced PDF Editing Tools'),findsNothing);
    await tester.enterText(find.byType(TextField),'image');
    await tester.pump();
    expect(find.text('Image Editing'),findsOneWidget);
    expect(find.text('Signature Edit'),findsNothing);
    expect(find.text('PDF Signature Validation'),findsNothing);
  });

  testWidgets('Image Editing opens without a photo and shows Camera and Browse',
    (tester)async{
    await tester.pumpWidget(const MaterialApp(home:ImageEditingPage()));
    await tester.pump();
    expect(find.text('Choose an image'),findsOneWidget);
    expect(find.text('Camera'),findsOneWidget);
    expect(find.text('Browse images'),findsOneWidget);
    expect(find.text('Send to File Share Cart'),findsNothing);
    final cart=find.byTooltip('Send to File Share Cart');
    expect(cart,findsOneWidget);
    final cartButton=find.ancestor(of:cart,matching:find.byType(IconButton));
    expect(tester.widget<IconButton>(cartButton.first).onPressed,isNull);
    expect(find.byTooltip('Apply'),findsOneWidget);
    expect(find.byTooltip('Undo'),findsOneWidget);
    expect(find.byTooltip('Redo'),findsOneWidget);
  });

  testWidgets('Desktop PDF Toolbox opens PDF Signature Validation directly',
    (tester)async{
    await tester.pumpWidget(const MaterialApp(home:FileShareToolboxPage()));
    await tester.enterText(find.byType(TextField),'pdf');
    await tester.pumpAndSettle();
    await tester.tap(find.text('PDF Signature Validation'));
    await tester.pumpAndSettle();
    expect(find.text('PDF Signature Validation (DSC)'),findsOneWidget);
    expect(tester.takeException(),isNull);
  });
}
