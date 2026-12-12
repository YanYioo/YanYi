import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/assist/assist_page.dart';
import 'package:localsend_app/assist/desktop_assist.dart';
import 'package:localsend_app/pages/home_page.dart';
import 'package:localsend_app/web_helper/panel.dart';
import 'package:localsend_app/web_helper/service.dart';

class _Peer extends Fake implements WebSocket {
  bool closed = false;
  final messages = <dynamic>[];
  @override
  void add(dynamic data) => messages.add(data);
  @override
  Future<void> close([int? code, String? reason]) async {
    closed = true;
  }
}

void main() {
  testWidgets('Desktop chat stays mounted and editable while assistance runs and ends', (tester) async {
    final assist = GlobalKey<AssistState>();
    final peer = _Peer();
    final chat = BrowserPeer('客厅', '');
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        builder: (_, child) => DesktopAssistHost(child: child!),
        home: Conversation(chat),
      ),
    );
    await tester.enterText(find.byType(TextField), '草稿');
    final original = tester.state(find.byType(Conversation));
    final done = DesktopAssistHost.present(original.context, '协助测试', (_, session) => AssistPage(key: assist, desktop: session));
    await tester.pumpAndSettle();
    final state = assist.currentState!;
    state.peer = peer;
    state.status = '已连接';
    state.accepted = true;
    state.refresh();
    await tester.pumpAndSettle();
    expect(find.textContaining('已连接'), findsOneWidget);
    expect(tester.state(find.byType(Conversation)), same(original));
    expect(find.text('草稿'), findsOneWidget);
    expect(tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus, isTrue);
    await tester.enterText(find.byType(TextField), '正在聊天');
    expect(peer.messages, isEmpty);
    await tester.tap(find.text('查看'));
    await tester.pumpAndSettle();
    expect(find.byType(AssistPage), findsOneWidget);
    await tester.tap(find.text('收起'));
    await tester.pumpAndSettle();
    expect(find.text('正在聊天'), findsOneWidget);
    final route = navigator.currentState!.push<void>(MaterialPageRoute(builder: (_) => Conversation(BrowserPeer('另一台设备', ''))));
    await tester.pumpAndSettle();
    expect(assist.currentState, same(state));
    expect(peer.closed, isFalse);
    state.end();
    await tester.pumpAndSettle();
    expect(assist.currentState, isNull);
    await done;
    expect(navigator.currentState!.canPop(), isTrue);
    expect(find.text('另一台设备'), findsOneWidget);
    expect(peer.closed, isTrue);
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    await route;
    expect(find.text('正在聊天'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('Collapsed viewer uses heartbeat and manual stop disposes only the link', (tester) async {
    final assist = GlobalKey<AssistState>();
    final peer = _Peer();
    await tester.pumpWidget(
      MaterialApp(
        builder: (_, child) => DesktopAssistHost(child: child!),
        home: const Scaffold(body: Text('聊天')),
      ),
    );
    final done = DesktopAssistHost.present(tester.element(find.text('聊天')), '等待连接', (_, session) => AssistPage(key: assist, desktop: session));
    await tester.pump();
    final state = assist.currentState!;
    state.peer = peer;
    state.controlling = state.accepted = state.adaptivePreview = true;
    state.requestFrame(state.epoch);
    expect(peer.messages, ['heartbeat']);
    await tester.tap(find.text('结束协助'));
    await tester.pump();
    expect(assist.currentState, isNull);
    await done;
    expect(peer.closed, isTrue);
    expect(find.text('聊天'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  for (final inset in [0.0, 24.0, 48.0]) {
    testWidgets('Android assist navigation uses exactly one inset $inset', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(
              padding: EdgeInsets.only(bottom: inset),
              viewPadding: EdgeInsets.only(bottom: inset),
            ),
            child: Scaffold(
              bottomNavigationBar: PhoneNavigation(current: HomeTab.assist, onSelect: (_) {}),
            ),
          ),
        ),
      );
      expect(tester.getSize(find.byType(NavigationBar)).height, 50 + inset);
      expect(tester.widget<NavigationBar>(find.byType(NavigationBar)).backgroundColor, const Color(0xff1d1d1d));
      expect(tester.takeException(), isNull);
    });
  }
}
