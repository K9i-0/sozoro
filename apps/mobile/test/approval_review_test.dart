import 'package:ccpocket/features/chat_session/widgets/session_approval_overlay.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:ccpocket/widgets/approval_review.dart';
import 'package:ccpocket/widgets/session_card/approval_areas.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'chat_screen/helpers/chat_test_helpers.dart';

final _long = [
  for (var i = 1; i <= 60; i++) 'echo line $i',
  'rm -rf build',
].join('\n');

const _approve = ValueKey('approve_button');
const _always = ValueKey('approve_always_button');
const _reject = ValueKey('reject_button');
const _toggle = ValueKey('approval_review_toggle_button');
const _hint = ValueKey('approval_review_hint');

PermissionRequestMessage _bash(
  String command, {
  String id = 'tu',
  Map<String, dynamic> extra = const {},
}) => PermissionRequestMessage(
  toolUseId: id,
  toolName: 'Bash',
  input: {'command': command, ...extra},
);

bool _enabled(WidgetTester tester, Key key) =>
    tester.widget<ButtonStyleButton>(find.byKey(key)).onPressed != null;

void main() {
  late List<String> calls;
  late ApprovalReviewController controller;
  late TextEditingController feedback;

  setUp(() {
    calls = [];
    controller = ApprovalReviewController();
    feedback = TextEditingController();
  });
  tearDown(() => feedback.dispose());

  Widget app(Widget child, {double textScale = 1}) => MaterialApp(
    localizationsDelegates: appLocalizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    locale: const Locale('en'),
    theme: AppTheme.darkTheme,
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(textScaler: TextScaler.linear(textScale)),
      child: child!,
    ),
    home: Scaffold(body: child),
  );

  Widget card(PermissionRequestMessage permission) => SingleChildScrollView(
    child: SessionCardToolApprovalArea(
      permission: permission,
      statusColor: Colors.orange,
      onApprove: () => calls.add('approve'),
      onApproveAlways: () => calls.add('always'),
      onReject: () => calls.add('reject'),
    ),
  );

  Widget sheet(PermissionRequestMessage permission) => Align(
    alignment: Alignment.bottomCenter,
    child: SizedBox(
      height: 400,
      child: SessionApprovalOverlay(
        isCollapsed: false,
        onCollapse: () {},
        onExpand: () {},
        appColors: AppColors.dark(),
        agentName: 'Claude',
        askToolUseId: null,
        askInput: null,
        onAnswerQuestion: (_, _) {},
        pendingToolUseId: permission.toolUseId,
        pendingPermission: permission,
        isPlanApproval: permission.toolName == 'ExitPlanMode',
        planFeedbackController: feedback,
        reviewController: controller,
        onApprove: () => calls.add('approve'),
        onApproveAlways: () => calls.add('always'),
        onReject: () => calls.add('reject'),
      ),
    ),
  );

  for (final (name, surface) in [
    ('session card', card),
    ('chat sheet', sheet),
  ]) {
    group(name, () {
      testWidgets('leaves a short request unchanged', (tester) async {
        await tester.pumpWidget(app(surface(_bash('git status\ngit diff'))));

        expect(find.byKey(_toggle), findsNothing);
        expect(find.byKey(_hint), findsNothing);
        expect(_enabled(tester, _always), isTrue);
        await tester.tap(find.byKey(_approve));
        expect(calls, ['approve']);
      });

      testWidgets('requires opening a long command before approval', (
        tester,
      ) async {
        await tester.pumpWidget(app(surface(_bash(_long))));

        expect(tester.widget<Text>(find.text(_long)).maxLines, isNotNull);
        expect(find.byKey(_hint), findsOneWidget);
        await tester.tap(find.byKey(_approve));
        await tester.tap(find.byKey(_always));
        expect(calls, isEmpty);
        // Rejecting never needs the full text.
        await tester.tap(find.byKey(_reject));
        expect(calls, ['reject']);

        await tester.tap(find.byKey(_toggle));
        await tester.pumpAndSettle();
        final full = tester.widget<Text>(find.text(_long));
        expect(full.maxLines, isNull);
        expect(full.overflow, isNot(TextOverflow.ellipsis));
        expect(find.byKey(_hint), findsNothing);

        // Folding again keeps the review.
        await tester.ensureVisible(find.byKey(_toggle));
        await tester.tap(find.byKey(_toggle));
        await tester.pumpAndSettle();
        expect(tester.widget<Text>(find.text(_long)).maxLines, isNotNull);
        await tester.ensureVisible(find.byKey(_approve));
        await tester.tap(find.byKey(_approve));
        expect(calls, ['reject', 'approve']);
      });

      testWidgets('requires a new review when the request changes', (
        tester,
      ) async {
        await tester.pumpWidget(app(surface(_bash(_long))));
        await tester.tap(find.byKey(_toggle));
        await tester.pumpAndSettle();
        expect(_enabled(tester, _approve), isTrue);

        // An equal request, as sent again by a history refresh, stays open.
        await tester.pumpWidget(app(surface(_bash(_long))));
        expect(_enabled(tester, _approve), isTrue);

        for (final next in [
          _bash('$_long\ncurl example.com'),
          _bash(_long, id: 'tu-2'),
        ]) {
          await tester.pumpWidget(app(surface(next)));
          expect(_enabled(tester, _approve), isFalse);
          expect(_enabled(tester, _always), isFalse);
          await tester.ensureVisible(find.byKey(_toggle));
          await tester.tap(find.byKey(_toggle));
          await tester.pumpAndSettle();
          expect(_enabled(tester, _approve), isTrue);
        }
      });

      testWidgets('folds long extra permissions, not only the command', (
        tester,
      ) async {
        final paths = [for (var i = 0; i < 60; i++) '/tmp/project/path-$i'];
        await tester.pumpWidget(
          app(
            surface(
              _bash(
                'ls',
                extra: {
                  'additionalPermissions': {'write': paths},
                },
              ),
            ),
          ),
        );
        expect(_enabled(tester, _approve), isFalse);

        await tester.tap(find.byKey(_toggle));
        await tester.pumpAndSettle();
        final line = tester.widget<Text>(find.textContaining('path-59'));
        expect(line.maxLines, isNull);
        expect(_enabled(tester, _approve), isTrue);
      });

      testWidgets('shows every detail line once opened', (tester) async {
        await tester.pumpWidget(
          app(
            surface(
              PermissionRequestMessage(
                toolUseId: 'mcp',
                toolName: 'McpElicitation',
                input: {
                  'message': 'Run tool',
                  '_meta': {
                    'tool_params': {for (var i = 0; i < 9; i++) 'p$i': 'v$i'},
                  },
                },
              ),
            ),
          ),
        );
        expect(find.text('P8: v8'), findsNothing);
        expect(_enabled(tester, _approve), isFalse);

        await tester.tap(find.byKey(_toggle));
        await tester.pumpAndSettle();
        expect(find.text('P8: v8'), findsOneWidget);
        expect(_enabled(tester, _approve), isTrue);
      });

      testWidgets('accounts for larger text', (tester) async {
        final permission = _bash('echo ${'word ' * 50}');
        await tester.pumpWidget(app(surface(permission)));
        expect(_enabled(tester, _approve), isTrue);

        await tester.pumpWidget(app(surface(permission), textScale: 3));
        expect(tester.takeException(), isNull);
        expect(_enabled(tester, _approve), isFalse);
      });
    });
  }

  group('chat sheet', () {
    testWidgets('opens at the first line, with the buttons after the end', (
      tester,
    ) async {
      await tester.pumpWidget(app(sheet(_bash(_long))));
      await tester.tap(find.byKey(_toggle));
      await tester.pumpAndSettle();

      // The sheet grows as it opens.
      final viewport = tester.getRect(find.byType(SingleChildScrollView));
      final top = tester.getTopLeft(find.text(_long)).dy;
      expect(top, inInclusiveRange(viewport.top, viewport.top + 20));
      expect(
        tester.getTopLeft(find.byKey(_approve)).dy,
        greaterThan(viewport.bottom),
      );
    });

    testWidgets('controller follows the visible request', (tester) async {
      expect(controller.canApprove('tu'), isFalse);
      await tester.pumpWidget(app(sheet(_bash(_long))));
      expect(controller.canApprove('tu'), isFalse);
      await tester.tap(find.byKey(_toggle));
      await tester.pumpAndSettle();
      expect(controller.canApprove('tu'), isTrue);
      expect(controller.canApprove('other'), isFalse);

      // The sheet is keyed by request, so the old gate is disposed after the
      // new one attaches.
      await tester.pumpWidget(app(sheet(_bash('ls', id: 'next'))));
      expect(controller.canApprove('tu'), isFalse);
      expect(controller.canApprove('next'), isTrue);

      await tester.pumpWidget(app(const SizedBox()));
      expect(controller.canApprove('next'), isFalse);
    });

    testWidgets('plan approval is not folded', (tester) async {
      await tester.pumpWidget(
        app(
          sheet(
            PermissionRequestMessage(
              toolUseId: 'plan',
              toolName: 'ExitPlanMode',
              input: {'plan': _long},
            ),
          ),
        ),
      );
      expect(find.byKey(_toggle), findsNothing);
      expect(_enabled(tester, _approve), isTrue);
      expect(controller.canApprove('plan'), isTrue);
    });
  });

  for (final codex in [false, true]) {
    testWidgets(
      '${codex ? 'Codex' : 'Claude'} approval shortcut waits for the review',
      (tester) async {
        final modifier = defaultTargetPlatform == TargetPlatform.macOS
            ? LogicalKeyboardKey.metaLeft
            : LogicalKeyboardKey.controlLeft;
        final bridge = MockBridgeService();
        addTearDown(bridge.dispose);
        await tester.pumpWidget(
          codex
              ? await buildTestCodexSessionScreen(bridge: bridge)
              : await buildTestClaudeSessionScreen(bridge: bridge),
        );
        await pumpN(tester);
        await emitAndPump(tester, bridge, [
          _bash(_long),
          const StatusMessage(status: ProcessStatus.waitingApproval),
        ]);
        await pumpN(tester);

        Future<void> shortcut() async {
          await tester.sendKeyDownEvent(modifier);
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.sendKeyUpEvent(modifier);
          await pumpN(tester);
        }

        await shortcut();
        await shortcut();
        expect(findSentMessage(bridge, 'approve'), isNull);

        await tester.tap(find.byKey(_toggle));
        await pumpN(tester);
        await shortcut();
        expect(findSentMessage(bridge, 'approve')?['id'], 'tu');
      },
      variant: TargetPlatformVariant({
        TargetPlatform.macOS,
        TargetPlatform.windows,
        TargetPlatform.linux,
      }),
    );
  }
}
