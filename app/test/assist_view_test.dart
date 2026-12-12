import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/assist/assist_page.dart';
import 'package:localsend_app/assist/group_page.dart';
import 'package:localsend_app/assist/rfb_bridge.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:localsend_app/web_helper/mailbox.dart';
import 'package:localsend_app/web_helper/panel.dart';
import 'package:localsend_app/web_helper/service.dart';

class _Peer extends Fake implements WebSocket {
  final sent = <dynamic>[];
  @override
  void add(dynamic data) => sent.add(data);
  @override
  Future<void> close([int? code, String? reason]) async {}
}

class _Viewer extends _Peer {
  final events = StreamController<dynamic>(sync: true);
  @override
  StreamSubscription<dynamic> listen(void Function(dynamic)? onData, {Function? onError, void Function()? onDone, bool? cancelOnError}) =>
      events.stream.listen(onData, onDone: onDone, onError: onError, cancelOnError: cancelOnError);
}

void main() {
  testWidgets('empty conversation list can scan from the group row and from blank space', (tester) async {
    var scans = 0;
    await tester.pumpWidget(
      RefenaScope(
        child: MaterialApp(
          home: Scaffold(
            body: BrowserPanel(
              const [],
              const {},
              const [],
              (_) {},
              phoneList: PhoneList.chats,
              onRefresh: () async {
                scans++;
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(RefreshIndicator), findsOneWidget);
    expect(find.textContaining('下拉扫描设备'), findsOneWidget);
    await tester.dragFrom(const Offset(200, 260), const Offset(0, 285));
    await tester.pumpAndSettle();
    expect(scans, 1);
    await tester.drag(find.text(mailHelper.group.name), const Offset(0, 320));
    await tester.pumpAndSettle();
    expect(scans, 2);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('Android touch bridge streams holds, maps back and scroll, and releases on disconnect', () async {
    final socket = _Viewer();
    final log = <String>[];
    final bridge = RfbBridge(
      socket,
      frame: () => null,
      revision: () => 0,
      nativeInput: () => false,
      touchInput: () => true,
      send: log.add,
      videoSize: () => (101, 101),
      frameNotifications: true,
    );
    socket.events.add([...('RFB 003.008\n'.codeUnits), 1, 1]);
    void pointer(int mask, int x, int y) => socket.events.add([5, mask, 0, x, 0, y]);
    pointer(1, 20, 30);
    expect(log.single, 'contact 0 2000 3000 1');
    pointer(0, 45, 60);
    pointer(4, 45, 60);
    pointer(4, 45, 60);
    pointer(0, 45, 60);
    pointer(16, 50, 50);
    pointer(0, 50, 50);
    pointer(1, 90, 95);
    bridge.close();
    await socket.events.close();
    expect(log, [
      'contact 0 2000 3000 1',
      'contact 0 4500 6000 0',
      'touch-back',
      'gesture 5000 6400 5000 3600',
      'contact 0 9000 9500 1',
      'contact 0 9000 9500 0',
    ]);
    expect(validTouchInput('contact 8 0 10000 0'), isTrue);
    expect(validTouchInput('contact 1 2 10001 1'), isFalse);
    expect(validTouchInput('contact 9 20 20 1'), isFalse);
  });
  test('group input reaches consenting sessions only and respects native input support', () {
    final a = AssistState()
      ..accepted = true
      ..controlling = true
      ..nativeInput = true;
    final b = AssistState()
      ..accepted = true
      ..controlling = true;
    final pending = AssistState()..controlling = true;
    final first = _Peer(), second = _Peer(), third = _Peer();
    a.peer = first;
    b.peer = second;
    pending.peer = third;
    routeGroupInput([a, b, pending], 'gesture 100 200 100 200');
    expect(first.sent.length, 1);
    expect(second.sent.length, 1);
    expect(third.sent, isEmpty);
    routeGroupInput([a, b, pending], 'key 4 1');
    expect(first.sent.last, 'key 4 1');
    expect(second.sent.length, 1);
    routeGroupInput([b], 'gesture 300 400 300 400');
    expect(first.sent.length, 2);
    expect(second.sent.length, 2);
    b.accepted = false;
    routeGroupInput([a, b], 'gesture 0 0 0 0');
    expect(first.sent.length, 3);
    expect(second.sent.length, 2);
  });
  testWidgets('display choices wait for save before starting assistance, in either order', (tester) async {
    for (final rotateFirst in [false, true]) {
      await tester.pumpWidget(MaterialApp(home: AssistPage(key: UniqueKey())));
      final dynamic state = tester.state(find.byType(AssistPage));
      state.peer = _Peer();
      state.controlling = state.accepted = state.choosing = true;
      state.refresh();
      await tester.pump();
      expect(find.text('局域网直连'), findsOneWidget);
      await tester.tap(find.text(rotateFirst ? '不旋转' : '分屏'));
      await tester.pump();
      expect(state.choosing, true);
      await tester.runAsync(() async {
        await tester.tap(find.text(rotateFirst ? '不分屏' : '旋转 90°'));
      });
      await tester.pump();
      expect(state.choosing, true);
      expect(state.editor, isNull);
      await tester.runAsync(() async {
        await tester.tap(find.text('保存并开始控制'));
      });
      await tester.pump();
      expect(find.text('配对成功'), findsNothing);
      expect(state.editor, isNotNull);
      expect(state.split, !rotateFirst);
      expect(state.quarterTurns, rotateFirst ? 0 : 1);
    }
  });
  testWidgets('group toolbar selects mode and consent stays bound to the request sender', (tester) async {
    final pin = 'ab' * 32;
    final key = 'native:${pin.toUpperCase()}';
    final peer = mailHelper.peers[key] = BrowserPeer('测试手机', '');
    final link = 'yanyi-assist://192.168.0.2:1234/$pin/${'x' * 32}';
    final message = '言易远程协助/1 screen $link';
    peer.items.add(BrowserItem(message, null, true));
    peer.items.add(BrowserItem('言易远程协助/1 offer-screen $link', null, true));
    mailHelper.peers['other'] = BrowserPeer('另一设备', '')..items.add(BrowserItem(message, null, true));
    mailHelper.nativeAddresses[key] = {'https': true, 'ip': '192.168.0.2'};
    mailHelper.onlineNativeKeys.add(key);
    addTearDown(() {
      mailHelper.peers.clear();
      mailHelper.onlineNativeKeys.remove(key);
      mailHelper.nativeAddresses.remove(key);
    });
    await tester.pumpWidget(const MaterialApp(home: ConversationHome()));
    expect(find.text('同意对方看屏并操作'), findsOneWidget);
    expect(find.text('同意协助对方'), findsOneWidget);
    expect(find.text('无法验证协助请求的来源'), findsOneWidget);
    await tester.tap(find.text('协助'));
    await tester.pumpAndSettle();
    expect(find.text('控制对方'), findsOneWidget);
    expect(find.text('受对方控制'), findsOneWidget);
    expect(find.byType(AssistPage), findsNothing);
  });
  testWidgets('rotated preview maps taps to original remote coordinates in all four orientations', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: AssistPage()));
    final dynamic state = tester.state(find.byType(AssistPage));
    final peer = _Peer();
    state.peer = peer;
    state.accepted = true;
    state.controlling = true;
    final recording = ui.PictureRecorder();
    final canvas = Canvas(recording);
    canvas.drawRect(const Rect.fromLTWH(0, 0, 160, 90), Paint());
    final bytes = (await tester.runAsync(() async {
      final picture = recording.endRecording();
      final frame = await picture.toImage(160, 90);
      final data = await frame.toByteData(format: ui.ImageByteFormat.png);
      frame.dispose();
      picture.dispose();
      return data!.buffer.asUint8List();
    }))!;
    await tester.runAsync(() => precacheImage(MemoryImage(bytes), tester.element(find.byType(AssistPage))));
    state.image = bytes;
    state.refresh();
    await tester.pump();
    for (var turn = 0; turn < 4; turn++) {
      expect(tester.widget<RotatedBox>(find.byType(RotatedBox)).quarterTurns, turn);
      final image = tester.renderObject<RenderBox>(find.byType(Image));
      await tester.tapAt(image.localToGlobal(Offset(image.size.width * .25, image.size.height * .75)));
      expect(peer.sent.last, 'gesture 2500 7500 2500 7500');
      final drag = await tester.startGesture(image.localToGlobal(Offset(image.size.width * .25, image.size.height * .75)));
      await drag.moveTo(image.localToGlobal(Offset(image.size.width * .75, image.size.height * .25)));
      await drag.up();
      expect(peer.sent.last, 'gesture 2500 7500 7500 2500');
      state.touchInput = true;
      final hold = await tester.startGesture(image.localToGlobal(Offset(image.size.width * .25, image.size.height * .75)));
      expect(peer.sent.last, 'contact 0 2500 7500 1');
      await tester.pump(const Duration(milliseconds: 20));
      await hold.moveTo(image.localToGlobal(Offset(image.size.width * .75, image.size.height * .25)));
      await hold.up();
      expect(peer.sent.last, 'contact 0 7500 2500 0');
      final cancelled = await tester.startGesture(image.localToGlobal(image.size.center(Offset.zero)));
      await cancelled.cancel();
      expect(peer.sent.last, 'touch-reset');
      state.touchInput = false;
      await tester.tap(find.byTooltip('画面顺时针旋转 90°'));
      await tester.pump();
    }
  });
}
