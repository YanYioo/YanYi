import 'package:localsend_app/assist/trusted_devices.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/assist/assist_page.dart';

import 'package:localsend_app/assist/gkme_editor.dart';

class _Decoder extends GkmeEditor {
  bool healthy = true;
  int frames = 0;
  @override
  bool feedVideo(Uint8List data) {
    frames++;
    return healthy;
  }
}

class _Page extends AssistPage {
  @override
  State<AssistPage> createState() => _State();
}

class _State extends AssistState {
  int opened = 0;
  @override
  Future<void> openEditor() async {
    opened++;
  }
}

void main() {
  test('trusted requests respect pin, screen permission and single-session mode', () async {
    SharedPreferences.setMockInitialValues({});
    await AssistTrust.remember('device1', false);
    expect(await AssistTrust.allows('device1', false), isTrue);
    expect(await AssistTrust.allows('device1', true), isFalse);
    expect(await AssistTrust.allows('device2', false), isFalse);
    await AssistTrust.setMode(false);
    await AssistTrust.setMode(true);
    expect(await AssistTrust.allows('device1', false), isFalse);
  });
  testWidgets('AVC requires both viewer and host, preserves input and falls back on decoder failure', (tester) async {
    await tester.pumpWidget(MaterialApp(home: _Page()));
    final state = tester.state<_State>(find.byType(_Page));
    await tester.runAsync(() async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final connected = Completer<WebSocket>();
      server.listen((r) async => connected.complete(await WebSocketTransformer.upgrade(r)));
      final controller = await WebSocket.connect('ws://127.0.0.1:${server.port}');
      final controlled = await connected.future;
      final messages = <dynamic>[];
      controlled.listen(messages.add);
      Future<void> until(bool Function() predicate) async {
        for (var i = 0; i < 100 && !predicate(); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(predicate(), true);
      }

      try {
        state.watchRemote(controller, state.epoch);
        controlled.add('screen');
        await until(() => messages.contains('poll'));
        final decoder = _Decoder();
        state.editor = decoder;
        controlled.add('avc-v1');
        await until(() => state.avcCapable);
        expect(messages, isNot(contains('avc-start')));
        state.avcWanted = true;
        state.syncVideo();
        await until(() => messages.contains('avc-start'));
        final frame = Uint8List.fromList([89, 65, 86, 49, 3, 192, 2, 28, 3, 71, 80, 85, 0, 0, 1, 0x65]);
        controlled.add(frame);
        await until(() => messages.contains('avc-credit'));
        expect(state.videoSize, (960, 540));
        expect(state.encoderName, 'GPU');
        state.sendDirectInput('release-input');
        await until(() => messages.contains('release-input'));
        decoder.healthy = false;
        controlled.add(frame);
        await until(() => messages.contains('avc-stop'));
        expect(state.videoSize, isNull);
        expect(state.avcFailed, true);
        controlled.add(frame); // A final packet may already be in the socket.
        controlled.add(Uint8List.fromList([255, 216, 255, 217]));
        await until(() => state.image != null);
        expect(state.image, [255, 216, 255, 217]);
        expect(decoder.frames, 2);
        expect(state.accepted, true);
      } finally {
        state.editor = null;
        await controlled.close();
        await controller.close();
        await server.close(force: true);
      }
    });
    await tester.pump();
  });
  testWidgets('preparing waits, approval opens viewer immediately, disconnect carries a reason', (tester) async {
    await tester.pumpWidget(MaterialApp(home: _Page()));
    final state = tester.state<_State>(find.byType(_Page));
    await tester.runAsync(() async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final connected = Completer<WebSocket>();
      server.listen((r) async {
        connected.complete(await WebSocketTransformer.upgrade(r));
      });
      final controller = await WebSocket.connect('ws://127.0.0.1:${server.port}');
      final controlled = await connected.future;
      final messages = <dynamic>[];
      controlled.listen(messages.add);
      try {
        state.watchRemote(controller, state.epoch);
        controlled.add('preparing');
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(state.opened, 0);
        expect(state.accepted, false);
        controlled.add('screen');
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(state.accepted, true);
        expect(state.choosing, false);
        expect(state.opened, 1);
        expect(messages, containsAll(['input-caps', 'preview-caps', 'poll']));
        await controlled.close(WebSocketStatus.normalClosure, '对方停止共享');
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(state.accepted, false);
        expect(state.status, '对方停止共享');
      } finally {
        await controlled.close(WebSocketStatus.normalClosure, '对方停止共享');
        await controller.close();
        await server.close(force: true);
      }
    });
    await tester.pump();
  });
}
