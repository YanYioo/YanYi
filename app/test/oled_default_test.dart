import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/config/theme.dart';
import 'package:localsend_app/model/persistence/color_mode.dart';
import 'package:localsend_app/pages/home_page.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/util/ui/dynamic_colors.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    for (final supported in [true, false]) {
      testWidgets('OLED defaults on $platform with dynamic colors $supported', (tester) async {
        final previous = platform == TargetPlatform.android && supported ? 'system' : 'localsend';
        for (final initial in <Map<String, Object>>[
          {},
          {'ls_color': previous},
          {'ls_color': 'unknown'},
        ]) {
          SharedPreferences.setMockInitialValues(initial);
          final prefs = await SharedPreferences.getInstance();
          await PersistenceService.initializeAppearance(prefs, supportsDynamicColors: supported);
          expect(prefs.getString('ls_color'), 'oled');
          expect(prefs.getString('ls_theme'), 'dark');
          await prefs.setString('ls_color', previous);
          await prefs.setString('ls_theme', 'light');
          await PersistenceService.initializeAppearance(prefs, supportsDynamicColors: supported);
          expect(prefs.getString('ls_color'), previous);
          expect(prefs.getString('ls_theme'), 'light');
        }
        SharedPreferences.setMockInitialValues({'ls_color': 'custom', 'ls_custom_color': '004488'});
        final custom = await SharedPreferences.getInstance();
        await PersistenceService.initializeAppearance(custom, supportsDynamicColors: supported);
        expect(custom.getString('ls_color'), 'custom');
        expect(custom.getString('ls_custom_color'), '004488');
        final palette = supported
            ? DynamicColors(
                light: ColorScheme.fromSeed(seedColor: Colors.indigo),
                dark: ColorScheme.fromSeed(seedColor: Colors.indigo, brightness: Brightness.dark),
              )
            : null;
        final theme = getTheme(ColorMode.oled, Colors.teal, Brightness.dark, palette);
        expect(theme.isOled, isTrue);
        expect(theme.scaffoldBackgroundColor, Colors.black);
        if (platform == TargetPlatform.android) {
          for (final tab in [HomeTab.assist, HomeTab.send]) {
            await tester.pumpWidget(
              MaterialApp(
                theme: theme,
                home: Scaffold(
                  bottomNavigationBar: PhoneNavigation(current: tab, onSelect: (_) {}),
                ),
              ),
            );
            await tester.pumpAndSettle();
            expect(tester.widget<NavigationBar>(find.byType(NavigationBar)).backgroundColor, Colors.black);
          }
        }
      }, variant: TargetPlatformVariant.only(platform));
    }
  }
}
