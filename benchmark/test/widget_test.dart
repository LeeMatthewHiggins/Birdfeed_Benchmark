import 'package:flutter_test/flutter_test.dart';

import 'package:benchmark/main.dart';

void main() {
  testWidgets('App starts', (WidgetTester tester) async {
    await tester.pumpWidget(const RiveBenchmarkApp());
    expect(find.text('Rendering Benchmark'), findsOneWidget);
    await tester.tap(find.text('MegaSprite'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pump();
    expect(find.text('Run baselines'), findsOneWidget);
  });
}
