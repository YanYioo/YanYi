import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/config/theme.dart';
import 'package:localsend_app/model/persistence/color_mode.dart';
import 'package:localsend_app/pages/home_page.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/web_helper/mailbox.dart';
import 'package:localsend_app/web_helper/panel.dart';
import 'package:localsend_app/web_helper/service.dart';
import 'package:localsend_app/widget/conversation_split.dart';
import 'package:localsend_app/widget/interface_text_size.dart';
import 'package:refena_flutter/refena_flutter.dart';

class _Preferences extends Fake implements PersistenceService {
  int percent = 100;
  @override
  int getInterfaceTextPercent() => percent;
  @override
  Future<void> setInterfaceTextPercent(int value) async {
    percent = value;
  }
}

void main() {
  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets('Text size previews, persists and respects OS scaling on $platform', (tester) async {
      final prefs = _Preferences();
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(platform == TargetPlatform.windows ? 650 : 320, 530);
      addTearDown(tester.view.reset);
      Widget app() => RefenaScope(
        overrides: [persistenceProvider.overrideWithValue(prefs)],
        child: MaterialApp(
          theme: ThemeData(platform: platform),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.2)),
            child: InterfaceTextSize(child: child!),
          ),
          home: const Scaffold(body: Column(children: [InterfaceTextSetting(), TextField()])),
        ),
      );
      double scaled() => MediaQuery.textScalerOf(tester.element(find.byType(TextField))).scale(20);
      await tester.pumpWidget(app());
      expect(scaled(), 24);
      await tester.enterText(find.byType(TextField), '未发送');
      await tester.tap(find.byTooltip('增大字号'));
      await tester.pumpAndSettle();
      expect(prefs.percent, 105);
      expect(scaled(), closeTo(25.2, .001));
      expect(find.text('未发送'), findsOneWidget);
      final drag = await tester.startGesture(tester.getCenter(find.byType(Slider)));
      await drag.moveBy(const Offset(400, 0));
      await tester.pumpAndSettle();
      expect(scaled(), 36);
      await drag.up();
      await tester.pumpAndSettle();
      expect(prefs.percent, 150);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(app());
      expect(scaled(), 36);
      await tester.tap(find.byTooltip('恢复默认字号'));
      await tester.pumpAndSettle();
      expect(prefs.percent, 100);
      expect(scaled(), 24);
      await tester.tap(find.byTooltip('减小字号'));
      await tester.pumpAndSettle();
      expect(prefs.percent, 95);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Narrow desktop navigation, contacts and conversation at largest text size', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final phone = mailHelper.peers['test-device'] = BrowserPeer('会议室的安卓平板设备', '');
    phone.items.addAll([
      BrowserItem('电脑已连接，画面看得清吗？', null, false, delivered: true),
      BrowserItem('看得清，试一下传文件。', null, true),
      BrowserItem('屏幕共享操作说明.pdf', 'test.pdf', false),
    ]);
    addTearDown(() => mailHelper.peers.remove('test-device'));
    for (final width in [700.0, 884.0]) {
      tester.view.physicalSize = Size(width, 390);
      final prefs = _Preferences()..percent = 150;
      await tester.pumpWidget(
        RefenaScope(
          overrides: [persistenceProvider.overrideWithValue(prefs)],
          child: MaterialApp(
            theme: getTheme(ColorMode.localsend, Colors.teal, Brightness.light, null),
            builder: (context, child) => InterfaceTextSize(child: child!),
            home: Scaffold(
              body: Row(
                children: [
                  DesktopNavigation(current: HomeTab.send, alias: '名称很长的测试设备', onSelect: (_) {}),
                  Expanded(
                    child: ConversationSplit(
                      devices: SingleChildScrollView(
                        child: Column(
                          children: [
                            BrowserPanel(const [], const {}, const [], (_) {}, selected: mailHelper.group),
                            const BrowserAccess([]),
                          ],
                        ),
                      ),
                      chat: const ConversationHome(),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip('发送'), findsOneWidget);
      final name = find.byTooltip('名称很长的测试设备');
      expect(name, findsOneWidget);
      expect(tester.widget<Text>(find.descendant(of: name, matching: find.byType(Text))).data, startsWith('名\n称\n'));
      expect(tester.getBottomLeft(name).dy, lessThan(tester.getTopLeft(find.byIcon(Icons.settings_outlined)).dy));
      expect(find.text('局域网群聊'), findsWidgets);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
