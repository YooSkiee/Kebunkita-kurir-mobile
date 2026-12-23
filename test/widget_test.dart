import 'package:flutter_test/flutter_test.dart';
import 'package:kebunkita_kurir_mobile/main.dart';

void main() {
  testWidgets('Render aplikasi KebunKita Kurir', (WidgetTester tester) async {
    await tester.pumpWidget(const KebunKitaKurirApp());
    expect(find.text('KebunKita Kurir'), findsOneWidget);
  });
}