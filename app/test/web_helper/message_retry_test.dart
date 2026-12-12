import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/web_helper/mailbox.dart';
import 'package:localsend_app/web_helper/message_retry.dart';
import 'package:localsend_app/web_helper/panel.dart';
import 'package:localsend_app/web_helper/service.dart';

void main() {
  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets('$platform shows retry only for outgoing pending messages', (tester) async {
      final peer = BrowserPeer('offline', '')..seen = DateTime(2000);
      final pending = BrowserItem('pending', null, false);
      peer.items.addAll([pending, BrowserItem('received', null, false, delivered: true), BrowserItem('incoming', null, true)]);
      mailHelper.peers['retry-test'] = peer;
      addTearDown(() => mailHelper.peers.remove('retry-test'));
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: platform),
          home: Conversation(peer),
        ),
      );
      expect(find.byTooltip('重新发送'), findsOneWidget);
      await tester.tap(find.byTooltip('重新发送'));
      await tester.pumpAndSettle();
      expect(find.text('尚未送达，已保留消息；对方上线后会继续投递'), findsOneWidget);
      expect(peer.items.length, 3);
      expect(peer.items.first, same(pending));
      pending.delivered = true;
      mailRevision.value++;
      await tester.pumpAndSettle();
      expect(find.byTooltip('重新发送'), findsNothing);
    });
  }

  test('retry preserves queue identity and skips received messages', () {
    final helper = BrowserHelper(() async => throw StateError('unused destination'), () {});
    final peer = BrowserPeer('offline', '');
    helper.peers['native:a'] = peer;
    final message = BrowserItem('hello', null, false);
    peer.items.add(message);
    expect(pendingRetries(helper, peer, message).single.value, same(message));
    expect(peer.items.length, 1);
    message.delivered = true;
    expect(pendingRetries(helper, peer, message), isEmpty);
    final incoming = BrowserItem('incoming', null, true);
    peer.items.add(incoming);
    expect(pendingRetries(helper, peer, incoming), isEmpty);
  });

  test('group retry selects only original outstanding recipients even if representative is delivered', () {
    final helper = BrowserHelper(() async => throw StateError('unused destination'), () {});
    final received = BrowserItem('hello', null, false, groupId: 'g', delivered: true);
    final pending = BrowserItem('hello', null, false, groupId: 'g');
    helper.peers['a'] = BrowserPeer('a', '')..items.add(received);
    helper.peers['b'] = BrowserPeer('b', '')..items.add(pending);
    helper.peers['c'] = BrowserPeer('new member', '')..items.add(BrowserItem('other', null, false, groupId: 'other'));
    final targets = pendingRetries(helper, helper.group, received);
    expect(targets.single.key, 'b');
    expect(targets.single.value, same(pending));
    expect(pendingRetries(helper, helper.peers['a']!, received), isEmpty);
  });

  testWidgets('round retry disables repeated taps until attempt completes', (tester) async {
    final completion = Completer<void>();
    var attempts = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MessageRetryButton(
            onRetry: () {
              attempts++;
              return completion.future;
            },
          ),
        ),
      ),
    );
    await tester.tap(find.byTooltip('重新发送'));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.tap(find.byType(IconButton));
    expect(attempts, 1);
    completion.complete();
    await tester.pumpAndSettle();
    expect(find.byTooltip('重新发送'), findsOneWidget);
  });
}
