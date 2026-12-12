import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/web_helper/chat_attachment.dart';

void main() {
  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final entry in [
      {'text': '言易\n第二行'},
      {'path': '/data/test.pdf'},
      if (platform == TargetPlatform.android) {'path': 'content://test/42'},
    ]) {
      testWidgets('share $platform: $entry', (tester) async {
        final channel = MethodChannel(platform == TargetPlatform.android ? 'org.localsend.localsend_app/localsend' : 'ios-delegate-channel');
        final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        final calls = <MethodCall>[];
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return null;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(platform: platform),
            home: Scaffold(
              body: ChatAttachmentMenu(path: entry['path'], copyText: entry['text'], child: const Text('消息')),
            ),
          ),
        );
        await tester.longPress(find.text('消息'));
        await tester.pumpAndSettle();
        expect(calls, isEmpty);
        await tester.tap(find.text('转发到其他应用'));
        await tester.pumpAndSettle();
        expect(calls.single.method, 'shareChatMessage');
        expect(calls.single.arguments, entry);
      });
    }
  }
}
