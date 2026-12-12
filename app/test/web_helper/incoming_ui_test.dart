import 'dart:io';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/web_helper/chat_attachment.dart';
import 'package:localsend_app/web_helper/incoming_notice.dart';
import 'package:localsend_app/web_helper/service.dart';
import 'package:localsend_app/widget/conversation_split.dart';

void main() {
  test('Permanent deletion removes only the selected file', () async {
    final dir = await Directory.systemTemp.createTemp('yanyi-purge-');
    addTearDown(() => dir.delete(recursive: true));
    final target = await File('${dir.path}/received.txt').writeAsString('received');
    final neighbor = await File('${dir.path}/other.txt').writeAsString('other');
    await expectLater(deleteAttachmentFile(dir.path), throwsA(isA<FileSystemException>()));
    await deleteAttachmentFile(target.path);
    expect(await target.exists(), isFalse);
    expect(await neighbor.readAsString(), 'other');
  });
  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    testWidgets('File actions on $platform', (tester) async {
      var deleted = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: platform),
          home: Scaffold(
            body: Center(
              child: ChatAttachmentMenu(
                path: 'example.txt',
                allowFileDeletion: true,
                onDelete: () => deleted = true,
                child: const Text('example.txt'),
              ),
            ),
          ),
        ),
      );
      expect(find.text('打开所在文件夹'), findsNothing);
      final file = find.text('example.txt');
      if (platform == TargetPlatform.android) {
        await tester.longPress(file);
      } else {
        final click = await tester.startGesture(tester.getCenter(file), kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
        await click.up();
      }
      await tester.pumpAndSettle();
      expect(find.text('直接打开'), findsOneWidget);
      expect(find.text('彻底删除'), findsOneWidget);
      expect(find.text('打开所在文件夹'), findsOneWidget);
      await tester.tap(find.text('删除消息'));
      await tester.pumpAndSettle();
      expect(deleted, isFalse);
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      expect(deleted, isTrue);
    });
  }
  testWidgets('Incoming banner is dismissible, opens the chat only on tap and times out', (tester) async {
    final peer = BrowserPeer('测试手机', '');
    BrowserPeer? opened;
    await tester.pumpWidget(
      MaterialApp(
        home: IncomingNoticeHost(
          open: (p) => opened = p,
          child: const Scaffold(body: Text('当前界面')),
        ),
      ),
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    notifyIncoming(peer, BrowserItem('照片.png', '/tmp/photo', true));
    await tester.pump();
    expect(find.text('[文件] 照片.png'), findsOneWidget);
    expect(opened, isNull);
    expect(find.text('打开所在文件夹'), findsNothing);
    await tester.tap(find.text('测试手机'));
    await tester.pump();
    expect(opened, same(peer));
    notifyIncoming(peer, BrowserItem('你好', null, true));
    await tester.pump();
    expect(find.text('你好'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    expect(find.text('你好'), findsNothing);
    expect(find.text('当前界面'), findsOneWidget);
  });
  testWidgets('Dragging divider resizes list content and keeps chat usable', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: ConversationSplit(
            devices: Center(child: Icon(Icons.refresh, key: Key('refresh'))),
            chat: SizedBox.expand(key: Key('chat')),
          ),
        ),
      ),
    );
    final divider = find.byType(VerticalDivider);
    final before = tester.getTopLeft(find.byKey(const Key('chat'))).dx;
    final iconWidth = tester.getRect(find.byKey(const Key('refresh'))).width;
    await tester.drag(divider, const Offset(-95, 0));
    await tester.pump();
    expect(tester.getTopLeft(find.byKey(const Key('chat'))).dx, lessThan(before));
    expect(tester.getRect(find.byKey(const Key('refresh'))).width, lessThan(iconWidth));
    await tester.drag(divider, const Offset(800, 0));
    await tester.pump();
    expect(tester.getSize(find.byKey(const Key('chat'))).width, greaterThan(300));
    await tester.pump(const Duration(seconds: 1));
  });
}
