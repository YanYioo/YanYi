import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/widget/dialogs/text_field_with_actions.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('The name editor saves a confirmed name across settings reloads', (tester) async {
    SharedPreferences.setMockInitialValues({'ls_version': 4, 'ls_security_context': '{}', 'ls_alias': '旧名字'});
    final store = await PersistenceService.initialize(supportsDynamicColors: false);
    final controller = TextEditingController(text: store.getAlias());
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TextFieldWithActions(
            name: '修改设备名字',
            controller: controller,
            allowEmpty: false,
            actions: const [],
            onSubmitted: (value) => store.setAlias(value.trim()),
          ),
        ),
      ),
    );
    await tester.tap(find.text('旧名字'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), ' 新名字 ');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    final reopened = await PersistenceService.initialize(supportsDynamicColors: false);
    expect(reopened.getAlias(), '新名字');
  });
}
