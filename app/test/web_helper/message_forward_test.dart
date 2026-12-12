import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/web_helper/mailbox.dart';
import 'package:localsend_app/web_helper/panel.dart';
import 'package:localsend_app/web_helper/service.dart';
import 'package:localsend_app/web_helper/share_recipient.dart';

void main() {
  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets('$platform forwards text through the message menu', (tester) async {
      final store = (await tester.runAsync(() => Directory.systemTemp.createTemp('forward-')))!;
      mailHelper.store = store;
      final source = BrowserPeer('来源', '');
      final message = BrowserItem('待转发的消息', null, true, delivered: true);
      source.items.add(message);
      final target = mailHelper.peers['target'] = BrowserPeer('接收用户', '');
      addTearDown(() async {
        mailHelper.peers.clear();
        mailHelper.store = null;
        await store.delete(recursive: true);
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: platform),
          home: Conversation(source),
        ),
      );
      if (platform == TargetPlatform.android) {
        await tester.longPress(find.text(message.name));
      } else {
        final pointer = await tester.startGesture(
          tester.getCenter(find.text(message.name)),
          kind: PointerDeviceKind.mouse,
          buttons: kSecondaryMouseButton,
        );
        await pointer.up();
      }
      await tester.pumpAndSettle();
      await tester.tap(find.text('转发'));
      await tester.pumpAndSettle();
      expect(find.text('转发给联系人'), findsOneWidget);
      expect(target.items, isEmpty);
      await tester.tap(find.text('接收用户'));
      await tester.pumpAndSettle();
      expect(target.items.single.name, message.name);
      expect(target.items.single.id, isNot(message.id));
      expect(target.items.single.fromBrowser, isFalse);
      expect(target.items.single.delivered, isFalse);
      expect(source.items.single, same(message));
    });
  }
  testWidgets('file forwarding keeps original on cancellation and copies on send', (tester) async {
    final store = (await tester.runAsync(() => Directory.systemTemp.createTemp('forward-file-')))!;
    mailHelper.store = store;
    final file = (await tester.runAsync(() => File('${store.path}/原文件.txt').writeAsString('附件内容')))!;
    final source = BrowserPeer('来源', '')..items.add(BrowserItem('原文件.txt', file.path, true));
    final target = mailHelper.peers['target'] = BrowserPeer('接收用户', '');
    addTearDown(() async {
      mailHelper.peers.clear();
      mailHelper.store = null;
      await store.delete(recursive: true);
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.android),
        home: Conversation(source),
      ),
    );
    Future<void> open() async {
      await tester.runAsync(() async {
        unawaited(forwardChatMessage(tester.state<NavigatorState>(find.byType(Navigator)), source.items.single));
        await Future<void>.delayed(const Duration(milliseconds: 200));
      });
      await tester.pumpAndSettle();
    }

    await open();
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    expect(target.items, isEmpty);
    expect(await tester.runAsync(() => file.exists()), isTrue);
    expect(await tester.runAsync(() => Directory('${store.path}/outgoing').list().toList()), isEmpty);
    await open();
    await tester.tap(find.text('接收用户'));
    await tester.pumpAndSettle();
    final copy = File(target.items.single.path!);
    expect(copy.path, isNot(file.path));
    await tester.runAsync(() => file.delete());
    expect(await tester.runAsync(() => copy.readAsString()), '附件内容');
    await open();
    expect(find.textContaining('无法转发：'), findsOneWidget);
    expect(find.text('接收用户'), findsNothing);
    expect(target.items.length, 1);
  });
}
