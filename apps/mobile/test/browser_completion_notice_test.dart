import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:ccpocket/widgets/bubbles/assistant_bubble.dart';
import 'package:ccpocket/widgets/bubbles/browser_completion_notice.dart';
import 'package:ccpocket/widgets/bubbles/message_action_bar.dart';
import 'package:ccpocket/widgets/bubbles/thinking_bubble.dart';
import 'package:ccpocket/widgets/markdown/ccpocket_markdown.dart';
import 'package:ccpocket/widgets/message_bubble.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

AssistantServerMessage _message(
  String text, {
  bool mixed = false,
  bool thinking = false,
}) => AssistantServerMessage(
  message: AssistantMessage(
    id: 'activity',
    role: 'assistant',
    model: 'codex',
    content: [
      if (thinking) const ThinkingContent(thinking: 'Prior activity'),
      TextContent(text: text),
      if (mixed) const TextContent(text: 'Keep the rest'),
    ],
  ),
);

void main() {
  const directive = r'::browser-complete{title="Checked \"Release\" settings"}';

  test('only consumes the complete standalone directive', () {
    expect(
      browserCompletionTitle('  $directive\n'),
      'Checked "Release" settings',
    );
    for (final text in [
      'Example: $directive',
      '```\n$directive\n```',
      '$directive\nFollow-up',
      '$directive\n$directive',
      '::browser-complete{title=" "}',
      '::browser-complete{title="Unterminated}',
      '::browser-complete{title="Ok" extra="value"}',
      r'::browser-complete{title="First\nSecond"}',
    ]) {
      expect(browserCompletionTitle(text), isNull);
    }
  });

  testWidgets(
    'shows the title as selectable text only on a Codex assistant row',
    (tester) async {
      Future<void> show(
        bool isCodex, {
        bool mixed = false,
        bool thinking = false,
      }) => tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: Scaffold(
            body: SizedBox(
              width: 220,
              child: ServerMessageWidget(
                isCodex: isCodex,
                message: _message(directive, mixed: mixed, thinking: thinking),
                documentId: 'row',
              ),
            ),
          ),
        ),
      );
      await show(true);
      expect(find.byType(BrowserCompletionNotice), findsOneWidget);
      expect(find.text('Browser activity complete'), findsOneWidget);
      final title = tester.widget<CcpocketSelectableText>(
        find.byType(CcpocketSelectableText),
      );
      expect(title.text, 'Checked "Release" settings');
      expect(title.documentId, 'plain:row:browser');
      expect(find.byType(MessageActionBar), findsNothing);
      await show(true, thinking: true);
      expect(find.byType(BrowserCompletionNotice), findsOneWidget);
      expect(find.byType(ThinkingBubble), findsOneWidget);
      await show(true, mixed: true);
      expect(find.byType(BrowserCompletionNotice), findsNothing);
      expect(find.byType(CcpocketMarkdown), findsNWidgets(2));
      await show(false);
      expect(find.byType(BrowserCompletionNotice), findsNothing);
      expect(find.byType(AssistantBubble), findsOneWidget);
      expect(
        tester.widget<CcpocketMarkdown>(find.byType(CcpocketMarkdown)).data,
        directive,
      );
    },
  );
}
