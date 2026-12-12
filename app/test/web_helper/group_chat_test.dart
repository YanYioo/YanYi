import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/web_helper/mailbox.dart';
import 'package:localsend_app/web_helper/panel.dart';
import 'package:localsend_app/web_helper/service.dart';

void main() {
  testWidgets('Android short histories start at the top in chronological order', (tester) async {
    final peer = BrowserPeer('设备', '')
      ..items.addAll([
        BrowserItem('第一条', null, true),
        BrowserItem('第二条', null, true),
      ]);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.android),
        home: Conversation(peer),
      ),
    );
    final first = tester.getTopLeft(find.text('第一条')).dy;
    final second = tester.getTopLeft(find.text('第二条')).dy;
    expect(first, lessThan(second));
    expect(first - tester.getBottomLeft(find.byType(AppBar)).dy, lessThan(100));
  });
  test('Broadcast fanout is durable, independent and deduplicated in the local timeline', () async {
    final store = await Directory.systemTemp.createTemp('yanyi-group-');
    final helper = BrowserHelper(() => Future.value(store), () {})..store = store;
    addTearDown(() => store.delete(recursive: true));
    final a = helper.peers['native:a'] = BrowserPeer('手机', '');
    final b = helper.peers['web'] = BrowserPeer('浏览器', '');
    final offline = helper.peers['native:offline'] = BrowserPeer('离线电脑', '');
    helper.onlineNativeKeys.add('native:a');
    helper.append(helper.group, BrowserItem('群发测试', null, false));
    expect(a.items.single.id, isNot(b.items.single.id));
    expect(offline.items, isEmpty);
    expect(helper.groupLines().single.recipients, 2);
    helper.acknowledge(a.items.single);
    expect(helper.groupLines().single.received, 1);
    expect(b.items.single.delivered, isFalse);
    helper.append(a, BrowserItem('来自手机', null, true));
    expect(helper.groupLines().last.author, '手机');
    expect(b.items.length, 1);
    helper.rememberAnonymous('临时设备', BrowserItem('临时文件', 'local.txt', true));
    expect(helper.groupLines().last.author, '临时设备');
    final saved = await File('${store.path}/mail.json').readAsString();
    expect(saved, contains(a.items.first.groupId!));
    expect(BrowserItem.restore({'id': 'old', 'name': '旧消息', 'in': true}).groupId, isNull);
    helper.deleteHistory(helper.group, message: a.items.first);
    expect(helper.groupLines().length, 2);
    expect(b.items.single.delivered, isFalse);
    expect(BrowserItem.restore(b.items.single.toJson()).hiddenInGroup, isTrue);
    helper.deleteHistory(a);
    expect(a.visibleItems, isEmpty);
    expect(a.listed, isFalse);
    helper.append(a, BrowserItem('新会话', null, true));
    expect(a.visibleItems.single.name, '新会话');
    expect(a.listed, isTrue);
  });
  for (final phone in [false, true]) {
    testWidgets('Default ${phone ? "mobile" : "desktop"} conversation opens the group and sends once to both peers', (tester) async {
      final one = mailHelper.peers['browser-a'] = BrowserPeer('电脑甲', '');
      final two = mailHelper.peers['browser-b'] = BrowserPeer('电脑乙', '');
      addTearDown(() => mailHelper.peers.clear());
      await tester.pumpWidget(
        MaterialApp(
          home: phone
              ? Builder(
                  builder: (context) => Scaffold(
                    body: BrowserPanel([], {}, [], (peer) {
                      unawaited(Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => Conversation(peer))));
                    }, phoneList: PhoneList.chats),
                  ),
                )
              : const ConversationHome(),
        ),
      );
      expect(find.text('局域网群聊'), findsOneWidget);
      if (phone) {
        expect(find.byType(TextField), findsNothing);
        await tester.tap(find.text('局域网群聊'));
        await tester.pumpAndSettle();
      }
      await tester.enterText(find.byType(TextField), '你好，局域网');
      await tester.tap(find.byTooltip('发送'));
      await tester.pump();
      expect(find.text('你好，局域网'), findsOneWidget);
      expect(one.items.single.name, two.items.single.name);
      expect(find.text('已接收 0/2'), findsOneWidget);
      if (phone) {
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.text('局域网群聊'), findsOneWidget);
        expect(find.text(one.name), findsOneWidget);
        expect(find.byType(TextField), findsNothing);
      }
      await tester.pumpWidget(const SizedBox());
    });
  }
}
