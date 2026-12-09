import 'package:ccpocket/features/chat_session/session_screen_shared.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  group('buildSessionScreenShortcuts', () {
    testWidgets('Windows/Linux approve pending tool use with Ctrl+Enter', (
      tester,
    ) async {
      var approved = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: CallbackShortcuts(
            bindings: buildSessionScreenShortcuts(
              onEscape: () {},
              onPermissionMode: () {},
              onApproveToolUse: () => approved++,
              useMetaModifier: false,
              isMacOS: false,
            ),
            child: const Focus(autofocus: true, child: SizedBox.shrink()),
          ),
        ),
      );

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      expect(approved, 1);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.numpadEnter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.numpadEnter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      expect(approved, 2);
    });

    testWidgets(
      'macOS uses Cmd+Enter and omits Cmd+Shift+P to avoid NSMenu double-firing',
      (tester) async {
        var approved = 0;
        var permissionToggled = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: CallbackShortcuts(
              bindings: buildSessionScreenShortcuts(
                onEscape: () {},
                onPermissionMode: () => permissionToggled++,
                onApproveToolUse: () => approved++,
                useMetaModifier: true,
                isMacOS: true,
              ),
              child: const Focus(autofocus: true, child: SizedBox.shrink()),
            ),
          ),
        );

        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        expect(approved, 1);

        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.keyP);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.keyP);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        expect(permissionToggled, 0);
      },
    );

    testWidgets('iOS keeps Cmd+Shift+P for iPad hardware keyboards', (
      tester,
    ) async {
      var permissionToggled = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: CallbackShortcuts(
            bindings: buildSessionScreenShortcuts(
              onEscape: () {},
              onPermissionMode: () => permissionToggled++,
              onApproveToolUse: () {},
              useMetaModifier: true,
              isMacOS: false,
            ),
            child: const Focus(autofocus: true, child: SizedBox.shrink()),
          ),
        ),
      );

      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyP);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyP);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      expect(permissionToggled, 1);
    });
  });
}
