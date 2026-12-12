import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/assist/assist_page.dart';
import 'package:localsend_app/assist/preview_pacer.dart';

class Channel extends Fake implements WebSocket {
  final incoming = StreamController<dynamic>(sync: true);
  final sent = <dynamic>[];
  @override
  set pingInterval(Duration? value) {}
  @override
  StreamSubscription<dynamic> listen(void Function(dynamic)? data, {Function? onError, void Function()? onDone, bool? cancelOnError}) =>
      incoming.stream.listen(data, onError: onError, onDone: onDone);
  @override
  void add(dynamic data) => sent.add(data);
  @override
  Future<void> close([int? code, String? reason]) async {}
}

void main() {
  test('changing target rate keeps video profile and congestion estimates intact', () {
    final pacer = PreviewPacer()
      ..displayHz = 90
      ..hd = true
      ..transferMs = 11
      ..inputMs = 18;
    final profile = (pacer.edge, pacer.quality);
    for (final mode in [30, 60, 120, 0, 120, 30]) {
      pacer.mode = mode;
      expect(pacer.fps, mode == 0 ? 90 : mode);
      expect((pacer.edge, pacer.quality), profile);
      expect((pacer.transferMs, pacer.inputMs), (11.0, 18.0));
    }
  });

  test('4K requires capability and drops to HD when input stalls', () {
    final p = PreviewPacer()
      ..mode = 120
      ..preference = 'uhd';
    expect(p.edge, 960);
    p.uhd = true;
    expect(p.command, 'preview 120 3840 84');
    p.observeInput(130);
    expect(p.edge, 1920);
  });
  test('video preferences change the actual encoder budget and retain congestion fallback', () {
    final pacer = PreviewPacer();
    expect(pacer.command, 'preview 30 960 62');
    pacer.preference = 'responsive';
    expect(pacer.command, 'preview 30 720 48');
    pacer.observeInput(150);
    expect(pacer.command, 'preview 30 560 40');
    pacer.preference = 'detailed';
    expect(pacer.command, 'preview 30 800 64');
  });
  test('HD capture and recovery require explicit host capability', () {
    final p = PreviewPacer();
    expect(p.edge, 960);
    p.hd = true;
    expect(p.command, 'preview 30 1920 84');
    p.observeInput(130, nowMs: 100);
    expect(p.edge, 1280);
    p.observeVideoInterval(33, 3101);
    expect(p.edge, 1920);
    p.preference = 'responsive';
    expect(p.edge, 720);
  });
  test('new host sends preview capabilities only when explicitly requested', () async {
    final state = AssistState()..accepted = true;
    final ws = Channel();
    state.peer = ws;
    await state.hostMessage('input-caps', state.epoch);
    expect(ws.sent, isNot(contains('preview-v2')));
    await state.hostMessage('preview-caps', state.epoch);
    expect(ws.sent.last, 'preview-v2');
  });
  test('30 default, 60 target and display-limited maximum have distinct budgets', () {
    final p = PreviewPacer();
    expect(p.mode, 30);
    expect(p.delayMs(5), 29);
    p.mode = 60;
    expect(p.delayMs(5), 12);
    p.mode = 0;
    p.displayHz = 144;
    expect(p.fps, 144);
    expect(p.delayMs(5), 2);
  });
  test('congestion lowers resolution, bounds polling and recovers only after stability', () {
    final p = PreviewPacer();
    for (var i = 1; i <= 3; i++) {
      p.observeFrame(200, i * 200);
    }
    expect(p.edge, 640);
    expect(p.delayMs(200), greaterThanOrEqualTo(40));
    p.observeInput(250);
    expect(p.edge, 480);
    expect(p.delayMs(10), greaterThanOrEqualTo(490));
    for (var i = 0; i < 20; i++) {
      p.observeInput(5);
      p.observeFrame(10, 700 + i * 20);
    }
    expect(p.edge, 480);
    p.observeFrame(10, 5000);
    expect(p.edge, 640);
    expect(p.delayMs(0, empty: true), greaterThanOrEqualTo(8));
  });
  test('a slow input no longer throttles preview after the link recovers without further key presses', () {
    final p = PreviewPacer();
    p.observeInput(300, nowMs: 100);
    for (var i = 0; i < 20; i++) {
      p.observeFrame(10, 3000 + i * 100);
    }
    expect(p.inputMs, lessThan(100));
    expect(p.delayMs(10), lessThan(30));
  });
  testWidgets('one frame in flight; pending input pauses video but never queues the key', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: AssistPage()));
    final state = tester.state<AssistState>(find.byType(AssistPage));
    final ws = Channel();
    state.watchRemote(ws, state.epoch);
    ws.incoming.add('screen');
    ws.incoming.add('preview-v2');
    expect(ws.sent.where((m) => m == 'poll').length, 1);
    state.requestFrame(state.epoch);
    expect(ws.sent.where((m) => m == 'poll').length, 1);
    state.sendDirectInput('gesture 100 200 100 200');
    expect(ws.sent.last, 'gesture 100 200 100 200');
    ws.incoming.add('tick');
    await tester.pump(const Duration(milliseconds: 100));
    expect(ws.sent.where((m) => m == 'poll').length, 1);
    expect(ws.sent.last, 'heartbeat');
    ws.incoming.add('input-ack');
    await tester.pump(const Duration(milliseconds: 60));
    expect(ws.sent.where((m) => m == 'poll').length, 2);
    state.previewVisible = false;
    ws.incoming.add('tick');
    await tester.pump(const Duration(seconds: 1));
    expect(ws.sent.where((m) => m == 'poll').length, 2);
    state.end();
    unawaited(ws.incoming.close());
    await tester.pump();
  });
  testWidgets('old peer remains usable without preview capability or input acknowledgements', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: AssistPage()));
    final state = tester.state<AssistState>(find.byType(AssistPage));
    final ws = Channel();
    state.watchRemote(ws, state.epoch);
    ws.incoming.add('screen');
    state.sendDirectInput('gesture 100 200 100 200');
    expect(state.inputTimes, isEmpty);
    ws.incoming.add('tick');
    await tester.pump(const Duration(milliseconds: 700));
    expect(ws.sent.where((m) => m == 'poll').length, 2);
    expect(ws.sent.any((m) => m.toString().startsWith('preview ')), false);
    state.end();
    unawaited(ws.incoming.close());
    await tester.pump();
  });
}
