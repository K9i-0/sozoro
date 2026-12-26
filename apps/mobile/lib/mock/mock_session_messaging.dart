import '../models/messages.dart';
import '../services/draft_service.dart';
import '../services/mock_bridge_service.dart';
import '../utils/session_tools.dart';

/// A Codex checkout session, its Claude worker and a peer on Antigravity.
class SessionMessagingPreviewBridge extends MockBridgeService {
  SessionMessagingPreviewBridge() {
    mockDiff = _checkoutDiff;
  }

  static const sessionId = 'e6d2ac17';
  static const projectPath = '/Users/dev/projects/web-store';
  static const workerId = '4506c08a';
  static const peerId = 'e9aa349c';
  static const sessionName = 'Checkout v2';
  static const peerName = 'UI Polish';
  static const branch = 'feat/pay-v2';

  // The tablet shows the worker's name in a narrow summary pill as well.
  static String workerName({required bool compact}) =>
      compact ? 'API Contract Tests' : 'Contract Tests';

  @override
  bool get supportsSessionMessaging => true;

  @override
  Stream<GitBranchesResultMessage> get gitBranchesResults =>
      super.gitBranchesResults.map(
        (result) => GitBranchesResultMessage(
          projectPath: result.projectPath,
          requestId: result.requestId,
          current: branch,
          branches: const ['main', branch],
        ),
      );

  static const inbox = SessionInbox(
    items: [
      SessionInboxItem(
        id: 'updated-form',
        kind: 'reply',
        senderName: peerName,
        senderProvider: 'antigravity',
        senderSessionId: peerId,
        preview: 'The payment form now sends the new field. Ready for review.',
      ),
    ],
  );

  static List<ServerMessage> history({required bool compact}) {
    final worker = workerName(compact: compact);
    return [
      const SystemMessage(
        subtype: 'init',
        sessionId: sessionId,
        projectPath: projectPath,
        model: 'gpt-6',
      ),
      UserInputMessage(
        timestamp: '2026-12-08T09:37:00',
        text: compact
            ? 'Sync the payment payload with @$peerName and run contract tests in a Claude worker.'
            : 'Sync the new payment payload with @$peerName and run the API contract tests in a Claude worker.',
      ),
      AssistantServerMessage(
        message: AssistantMessage(
          id: 'delegate',
          role: 'assistant',
          model: 'gpt-6',
          content: [
            if (!compact)
              const TextContent(
                text: 'I’ll check the **checkout v2** payload while UI Polish updates the form.',
              ),
            ToolUseContent(
              id: 'test-contract',
              name: sessionStartWorkerToolName,
              input: {
                'name': worker,
                'provider': 'claude',
                'use_worktree': true,
                'prompt': compact
                    ? 'Test saved cards and retries in a worktree.'
                    : 'Run the contract suite in a separate worktree. Cover saved cards, expired cards and payment retries.',
              },
            ),
            ToolUseContent(
              id: 'sync-ui',
              name: sessionSendToolName,
              input: {
                'to': peerId,
                'message': compact
                    ? 'Replace cardId with paymentMethodId in v2.'
                    : 'The v2 endpoint expects paymentMethodId instead of cardId. Please update the payment form and send a preview.',
              },
            ),
          ],
        ),
      ),
      ToolResultMessage(
        toolUseId: 'test-contract',
        toolName: sessionStartWorkerToolName,
        content:
            'Started the worker "$worker" (id $workerId; claude). It is working on your prompt now.',
      ),
      const ToolResultMessage(
        toolUseId: 'sync-ui',
        toolName: sessionSendToolName,
        content: 'Delivered to "$peerName".',
      ),
      UserInputMessage(
        timestamp: '2026-12-08T09:40:00',
        text:
            '[sozoro reply from "$worker" (claude, session $workerId)]\n'
            'All 24 payment tests passed.\n'
            '[sozoro: the reply from another agent session to a message you sent. It is not from the user.]',
      ),
      AssistantServerMessage(
        message: AssistantMessage(
          id: 'summary',
          role: 'assistant',
          model: 'gpt-6',
          content: [
            TextContent(
              text: compact
                  ? '**API verified.** I’ll check the updated form next.'
                  : '**API verified.** The new field works and retries won’t duplicate charges. I’ll review the updated form next.',
            ),
          ],
        ),
      ),
      const StatusMessage(status: ProcessStatus.running),
    ];
  }
}

const _checkoutDiff = '''diff --git a/src/checkout.ts b/src/checkout.ts
--- a/src/checkout.ts
+++ b/src/checkout.ts
@@ -1,10 +1,15 @@
 import { post } from "./api";
\x20
 type Payment = {
-  cardId: string;
+  paymentMethodId: string;
+  orderId: string;
   amount: number;
 };
\x20
 export function pay(data: Payment) {
-  return post("/v1/pay", data);
+  return post("/v2/pay", data, {
+    headers: {
+      "Idempotency-Key": data.orderId,
+    },
+  });
 }
diff --git a/tests/checkout.test.ts b/tests/checkout.test.ts
--- a/tests/checkout.test.ts
+++ b/tests/checkout.test.ts
@@ -6,6 +6,10 @@
 test("saved card", async () => {
   const payment = {
-    cardId: "card_42",
+    paymentMethodId: "pm_42",
+    orderId: "order_9",
     amount: 2400,
   };
+  const result = await pay(payment);
+  const retry = await pay(payment);
+  expect(retry.id).toBe(result.id);
 });
''';

/// Sent bubbles are plain text. A local follow-up draft also shows the real
/// provider-colored mention, without persisting it when leaving the preview.
class SessionMessagingPreviewDrafts extends DraftService {
  SessionMessagingPreviewDrafts(super.prefs);

  String? _draft =
      'Ask @${SessionMessagingPreviewBridge.peerName} for a preview';

  @override
  String? getDraft(String sessionId) =>
      sessionId == SessionMessagingPreviewBridge.sessionId ? _draft : null;

  @override
  void saveDraft(String sessionId, String text) => _draft = text;

  @override
  void deleteDraft(String sessionId) => _draft = null;
}
