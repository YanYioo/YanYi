import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:localsend_app/widget/conversation_split.dart';

void main() {
  testWidgets('Reference desktop split can be resized and restored', (tester) async {
    await tester.binding.setSurfaceSize(const Size(884, 589));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const railWidth = 58.0;
    const chatStart = railWidth + 242 + 8;
    const chatKey = Key('chat');
    SharedPreferences.setMockInitialValues({'ls_version': 4, 'ls_security_context': '{}', 'ls_alias': 'Test'});
    Future<void> openWindow() async {
      await tester.pumpWidget(const SizedBox());
      final preferences = await PersistenceService.initialize(supportsDynamicColors: false);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.windows),
          home: Row(
            children: [
              const SizedBox(width: railWidth),
              Expanded(
                child: ConversationSplit(
                  preferences: preferences,
                  devices: const SizedBox.expand(),
                  chat: const SizedBox.expand(key: chatKey),
                ),
              ),
            ],
          ),
        ),
      );
    }

    await openWindow();
    double chatLeft() => tester.getTopLeft(find.byKey(chatKey)).dx;
    expect(chatLeft(), closeTo(chatStart, 1));
    final handle = find.byType(VerticalDivider);
    await tester.drag(handle, const Offset(70, 0));
    await tester.pump();
    expect(chatLeft(), greaterThan(330));
    final adjusted = chatLeft();
    await openWindow();
    expect(chatLeft(), closeTo(adjusted, 1));
    await tester.tap(handle);
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tap(handle);
    await tester.pumpAndSettle();
    expect(chatLeft(), closeTo(chatStart, 1));
    await openWindow();
    expect(chatLeft(), closeTo(chatStart, 1));
  });
}
