import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:ccpocket/utils/session_message.dart';
import 'package:ccpocket/widgets/bubbles/session_message_bubble.dart';
import 'package:ccpocket/widgets/bubbles/session_tool_card.dart';
import 'package:ccpocket/widgets/bubbles/user_bubble.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Widget _wrap(Widget child, {Locale locale = const Locale('en')}) {
  return MaterialApp(
    theme: AppTheme.darkTheme,
    localizationsDelegates: appLocalizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    locale: locale,
    home: Scaffold(body: SingleChildScrollView(child: child)),
  );
}

const _reply =
    '[sozoro reply from "Render" (codex, session ab12cd34)]\n'
    'Saved to out/title.png\n'
    '[sozoro: the reply from another agent session to a message you sent. '
    'It is not from the user.]';
const _failure =
    '[sozoro failure from "Ideas" (claude, session 82cef9c8)]\n'
    'No reply: its turn was interrupted.\n'
    '[sozoro: a delivery report from Sozoro, not from the user.]';
const _legacyReply =
    '[ccpocket reply from "Render" (codex, session ab12cd34)]\n'
    'Saved to out/legacy.png\n'
    '[ccpocket: the reply from another agent session to a message you sent. '
    'It is not from the user.]';

void main() {
  testWidgets('shows who sent the message instead of the raw text', (
    tester,
  ) async {
    await tester.pumpWidget(_wrap(const UserBubble(text: _reply)));

    expect(find.text('Reply from Render'), findsOneWidget);
    expect(find.text('Saved to out/title.png'), findsOneWidget);
    // The header and the note for the agent are not shown.
    expect(find.textContaining('[sozoro'), findsNothing);
    expect(find.textContaining('[ccpocket'), findsNothing);
    // On the left, with the agents: it is not the user's own message.
    final header = tester.getRect(
      find.byKey(const ValueKey('session_message_sender')),
    );
    final screen = tester.getSize(find.byType(Scaffold)).width;
    expect(header.center.dx, lessThan(screen / 2));
  });

  testWidgets('shows one card per message delivered together', (tester) async {
    await tester.pumpWidget(
      _wrap(
        const UserBubble(text: '$_reply\n\n$_failure'),
        locale: const Locale('ja'),
      ),
    );

    expect(find.text('Renderからの返信'), findsOneWidget);
    expect(find.text('Ideasから返信なし'), findsOneWidget);
    expect(find.text('No reply: its turn was interrupted.'), findsOneWidget);
  });

  testWidgets('renders legacy ccpocket markers as session cards too', (
    tester,
  ) async {
    await tester.pumpWidget(_wrap(const UserBubble(text: _legacyReply)));

    expect(find.text('Reply from Render'), findsOneWidget);
    expect(find.text('Saved to out/legacy.png'), findsOneWidget);
    expect(find.textContaining('[ccpocket'), findsNothing);
  });

  testWidgets('names each kind of message', (tester) async {
    SessionMessage of(SessionMessageKind kind) => SessionMessage(
      kind: kind,
      senderName: 'A',
      senderProvider: 'antigravity',
      senderSessionId: 's-${kind.name}',
      body: 'x',
    );
    await tester.pumpWidget(
      _wrap(
        SessionMessageBubble(
          messages: [
            of(SessionMessageKind.message),
            of(SessionMessageKind.notice),
          ],
        ),
      ),
    );
    expect(find.text('Message from A'), findsOneWidget);
    expect(find.text('Notice from A'), findsOneWidget);
  });

  testWidgets('opens the sending session from the header', (tester) async {
    final opened = <String>[];
    await tester.pumpWidget(
      _wrap(
        SessionMessageBubble(
          messages: SessionMessage.parseAll(_reply)!,
          onOpenSender: (message) => opened.add(message.senderSessionId),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('session_message_sender')));
    expect(opened, ['ab12cd34']);
  });

  testWidgets('folds a long message without inner scrolling until expanded', (
    tester,
  ) async {
    final long = List.generate(30, (i) => 'line $i').join('\n');
    await tester.pumpWidget(
      _wrap(
        SessionMessageBubble(
          messages: [
            SessionMessage(
              kind: SessionMessageKind.reply,
              senderName: 'A',
              senderProvider: 'codex',
              senderSessionId: 's1',
              body: long,
            ),
          ],
        ),
      ),
    );
    final bodyFinder = find.byKey(const ValueKey('session_message_body'));
    final collapsedText = tester.widget<Text>(bodyFinder);
    expect(collapsedText.maxLines, 8);
    expect(collapsedText.overflow, TextOverflow.ellipsis);
    expect(
      find.descendant(
        of: find.byType(SessionMessageBubble),
        matching: find.byType(Scrollable),
      ),
      findsNothing,
    );

    await tester.tap(find.byKey(const ValueKey('session_message_expand')));
    await tester.pump();
    final expandedText = tester.widget<SelectableText>(bodyFinder);
    expect(expandedText.maxLines, isNull);
  });

  testWidgets('dragging on a collapsed card scrolls the parent list', (
    tester,
  ) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final long = List.generate(30, (i) => 'line $i').join('\n');
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.darkTheme,
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(
          body: ListView(
            controller: controller,
            children: [
              for (var i = 0; i < 6; i++)
                SessionMessageBubble(
                  messages: [
                    SessionMessage(
                      kind: SessionMessageKind.reply,
                      senderName: 'A$i',
                      senderProvider: 'codex',
                      senderSessionId: 's$i',
                      body: long,
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );

    expect(controller.offset, 0);
    await tester.drag(
      find.byKey(const ValueKey('session_message_body')).first,
      const Offset(0, -200),
    );
    await tester.pumpAndSettle();
    expect(controller.offset, greaterThan(0));
  });

  testWidgets(
    'folds a long SessionToolCard message without inner scrolling until expanded',
    (tester) async {
      final long = List.generate(20, (i) => 'line $i').join('\n');
      await tester.pumpWidget(
        _wrap(
          SessionToolCard(
            name: 'mcp__sozoro__send_message',
            input: {'to': 'Render', 'message': long},
          ),
        ),
      );

      final bodyFinder = find.byKey(const ValueKey('session_send_body'));
      final collapsedText = tester.widget<Text>(bodyFinder);
      expect(collapsedText.maxLines, 6);
      expect(collapsedText.overflow, TextOverflow.ellipsis);
      expect(
        find.descendant(
          of: find.byType(SessionToolCard),
          matching: find.byType(Scrollable),
        ),
        findsNothing,
      );

      await tester.tap(find.byKey(const ValueKey('session_send_expand')));
      await tester.pump();
      final expandedText = tester.widget<SelectableText>(bodyFinder);
      expect(expandedText.maxLines, isNull);
    },
  );

  testWidgets('keeps ordinary messages as they are', (tester) async {
    await tester.pumpWidget(_wrap(const UserBubble(text: 'hello')));
    expect(find.byKey(const ValueKey('session_message_sender')), findsNothing);
    expect(find.text('hello', findRichText: true), findsOneWidget);
  });
}
