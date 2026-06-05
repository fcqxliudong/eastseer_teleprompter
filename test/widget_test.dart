import 'package:flutter_test/flutter_test.dart';
import 'package:eastseer_teleprompter/main.dart';

void main() {
  testWidgets('Teleprompter app smoke test', (WidgetTester tester) async {
    await tester.pumpWidget(const TeleprompterApp());
    
    expect(find.text('东方提词'), findsOneWidget);
    expect(find.text('导入文本文件（支持多选）'), findsOneWidget);
    expect(find.text('开始提词'), findsOneWidget);
  });
}
