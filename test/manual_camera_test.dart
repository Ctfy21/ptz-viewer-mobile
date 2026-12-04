import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ptz_viewer_mobile/services/camera_store.dart';
import 'package:ptz_viewer_mobile/ui/home_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('manual entry validates an IPv4 address during discovery', (
    tester,
  ) async {
    final scan = Completer<List<String>>();
    await tester.pumpWidget(
      MaterialApp(home: HomePage(scan: () => scan.future)),
    );
    await tester.tap(find.text('Ввести IP'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final field = find.byType(TextField);
    for (final input in [
      '',
      '192.168.1',
      '192.168.1.256',
      '10.0.0.0/24',
      '::1',
    ]) {
      await tester.enterText(field, input);
      await tester.tap(find.text('Подключиться'));
      await tester.pump();
      expect(tester.widget<TextField>(field).decoration!.errorText, isNotNull);
    }

    await tester.enterText(field, ' 192.168.1.64 ');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Логин для 192.168.1.64'), findsOneWidget);

    scan.complete([]);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    expect(await CameraStore.loadManualIps(), isEmpty);
    expect(find.text('Выберите камеру'), findsOneWidget);
  });

  testWidgets('saved manual cameras survive an empty scan without duplicates', (
    tester,
  ) async {
    const ip = '10.8.0.7';
    await CameraStore.rememberManualIp(ip);
    await CameraStore.rememberManualIp(ip);
    expect(await CameraStore.loadManualIps(), [ip]);

    var discovered = [ip];
    await tester.pumpWidget(
      MaterialApp(home: HomePage(scan: () async => discovered)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Выберите камеру'));
    await tester.pumpAndSettle();
    expect(find.text('Всего: 1'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();

    discovered = [];
    await tester.tap(find.byTooltip('Обновить (авто-поиск)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Выберите камеру'));
    await tester.pumpAndSettle();
    final row = tester.widget<ListTile>(find.byType(ListTile));
    expect((row.title as Text).data, ip);
    expect(find.text('Всего: 1'), findsOneWidget);
  });
}
