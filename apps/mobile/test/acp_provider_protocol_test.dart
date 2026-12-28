import 'dart:convert';

import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/services/chat_message_handler.dart';
import 'package:flutter_test/flutter_test.dart';

const _catalog = {
  'model': 'agent-fast',
  'models': [
    {'id': 'agent-fast', 'name': 'Fast'},
  ],
  'baseModel': 'agent',
  'modelOptions': [
    {
      'id': 'agent',
      'name': 'Agent',
      'thoughtLevels': ['minimal', 'intensive'],
    },
  ],
  'thoughtLevel': 'minimal',
  'permissionModes': ['default', 'plan', 'future'],
  'agentVersion': '2.3',
};

void main() {
  group('ACP provider protocol v1', () {
    test('sends opaque IDs, omitting unset settings and correlation keys', () {
      expect(
        jsonDecode(
          ClientMessage.getProviderCatalog(
            Provider.antigravity,
            requestId: 'catalog-1',
          ).toJson(),
        ),
        {
          'type': 'get_provider_catalog',
          'provider': 'antigravity',
          'requestId': 'catalog-1',
        },
      );
      expect(
        jsonDecode(
          ClientMessage.setProviderSettings(thoughtLevel: 'intensive').toJson(),
        ),
        {'type': 'set_provider_settings', 'thoughtLevel': 'intensive'},
      );
      expect(
        jsonDecode(
          ClientMessage.setProviderSettings(
            sessionId: 's1',
            model: 'agent',
          ).toJson(),
        ),
        {'type': 'set_provider_settings', 'sessionId': 's1', 'model': 'agent'},
      );
    });

    test(
      'parses catalog results and errors without assuming an auth scheme',
      () {
        final result = ServerMessage.fromJson({
          'type': 'provider_catalog',
          'provider': 'antigravity',
          'requestId': 'r1',
          'catalog': _catalog,
        }) as ProviderCatalogMessage;
        expect(result.provider, Provider.antigravity);
        expect(result.requestId, 'r1');
        expect(result.catalog!.currentModelOption!.thoughtLevels, [
          'minimal',
          'intensive',
        ]);
        expect(result.catalog!.permissionModes, [
          PermissionMode.defaultMode,
          PermissionMode.plan,
        ]);
        expect(result.catalog!.agentVersion, '2.3');
        expect(result.catalog!.authMode, isNull);

        final failed = ServerMessage.fromJson({
          'type': 'provider_catalog',
          'provider': 'unknown-agent',
          'error': 'not installed',
        }) as ProviderCatalogMessage;
        expect(failed.provider, isNull);
        expect(failed.catalog, isNull);
        expect(failed.error, 'not installed');
      },
    );

    test('prefers keyed catalogs and ignores unknown and built-in IDs', () {
      SessionListMessage parse(Map<String, Object?> extra) =>
          ServerMessage.fromJson({
            'type': 'session_list',
            'sessions': [],
            ...extra,
          }) as SessionListMessage;
      expect(parse({}).providerCatalogs, isEmpty);
      const legacy = {'model': 'legacy'};
      expect(
        parse({'antigravityCatalog': legacy}).antigravityCatalog?.model,
        'legacy',
      );
      final result = parse({
        'antigravityCatalog': legacy,
        'providerCatalogs': {
          'antigravity': _catalog,
          'future': {'models': false},
          'claude': _catalog,
        },
      });
      expect(result.providerCatalogs.keys, [Provider.antigravity]);
      expect(result.antigravityCatalog?.model, 'agent-fast');
    });

    test('uses acpSettings on summaries, live updates and replay without replacing the provider ID', () {
      final info = SessionInfo.fromJson({
        'id': 'runtime',
        'provider': 'antigravity',
        'projectPath': '/repo',
        'status': 'idle',
        'acpSettings': _catalog,
        'antigravitySettings': {'model': 'older'},
      });
      expect(info.copyWith(name: 'name').acpSettings?.model, 'agent-fast');
      final handler = ChatMessageHandler();
      final update = ServerMessage.fromJson({
        'type': 'system',
        'subtype': 'acp_settings',
        'sessionId': 'runtime',
        'provider': 'antigravity',
        'acpSettings': _catalog,
        'antigravity': {'model': 'older'},
      });
      final live = handler.handle(update, isBackground: false);
      expect(live.acpSettings?.model, 'agent-fast');
      expect(live.entriesToAdd, isEmpty);
      expect(live.claudeSessionId, isNull);
      final replay = handler.handle(
        HistoryMessage(
          messages: [
            const SystemMessage(
              subtype: 'init',
              sessionId: 'conversation',
              provider: 'antigravity',
            ),
            update,
          ],
        ),
        isBackground: false,
      );
      expect(replay.acpSettings, live.acpSettings);
      expect(replay.claudeSessionId, 'conversation');
      expect(replay.codexModel, isNull);
      expect(replay.entriesToAdd, isEmpty);
    });

    test('suppresses background requests and shows a Bridge update hint for explicit settings', () {
      final handler = ChatMessageHandler();
      List<ChatEntry> unsupported(String type) => handler
          .handle(
            ErrorMessage(errorCode: 'unsupported_message', message: type),
            isBackground: false,
          )
          .entriesToAdd;
      expect(unsupported('get_provider_catalog'), isEmpty);
      final entry =
          unsupported('set_provider_settings').single as ServerChatEntry;
      expect(
        (entry.message as ErrorMessage).errorCode,
        'bridge_update_required',
      );
    });
  });
}
