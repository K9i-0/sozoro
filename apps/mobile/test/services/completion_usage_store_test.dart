import 'dart:async';
import 'dart:convert';

import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:ccpocket/services/completion_usage_store.dart';
import 'package:ccpocket/widgets/slash_command_sheet.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _FakeBridge extends BridgeService {
  final ready = StreamController<bool>.broadcast(sync: true);
  final stateMessages = StreamController<ServerMessage>.broadcast(sync: true);
  final sent = <Object?>[];
  bool supported = true;

  @override
  Stream<bool> get sharedStateReady => ready.stream;
  @override
  Stream<ServerMessage> get sharedStateMessages => stateMessages.stream;
  @override
  bool get supportsCompletionUsage => supported;
  @override
  void send(ClientMessage message) => sent.add(jsonDecode(message.toJson()));
}

SlashCommand _command(
  String command, {
  SlashCommandCategory category = SlashCommandCategory.skill,
  Provider? sessionProvider,
}) => SlashCommand(
  command: command,
  description: '',
  icon: Icons.extension,
  category: category,
  sessionProvider: sessionProvider,
);

void main() {
  final now = DateTime.utc(2027, 1, 31);
  late _FakeBridge bridge;
  late CompletionUsageStore store;

  setUp(() {
    bridge = _FakeBridge();
    store = CompletionUsageStore(bridge: bridge, clock: () => now);
  });
  tearDown(() {
    store.dispose();
    bridge.dispose();
  });

  Map<String, Object> use(double score, {int daysAgo = 0}) => {
    'score': score,
    'usedAt': now.subtract(Duration(days: daysAgo)).millisecondsSinceEpoch,
  };

  test('shares counts between triggers and decays them', () {
    bridge.stateMessages.add(
      SharedStateMessage(
        storeId: 's',
        entries: {
          'completion_use/command:review': use(4, daysAgo: 30),
          'completion_use/command:old': use(1, daysAgo: 200),
          'completion_use/command:broken': 'x',
          'hidden_projects': const <String, Object>{},
        },
      ),
    );
    expect(store.usageOf(_command('/review')), closeTo(2, 1e-9));
    expect(store.usageOf(_command(r'$review')), closeTo(2, 1e-9));
    expect(store.usageOf(_command('/old')), 0);
    expect(store.usageOf(_command('/broken')), 0);
    expect(
      store.usageOf(_command('@review', category: SlashCommandCategory.plugin)),
      0,
    );
  });

  test('follows changes and drops the counts of another Bridge', () {
    void change(Object? value) => bridge.stateMessages.add(
      SharedStateChangedMessage(
        key: 'completion_use/command:review',
        value: value,
      ),
    );
    final review = _command('/review');
    change(use(3));
    expect(store.usageOf(review), 3);
    change(null);
    expect(store.usageOf(review), 0);
    change(use(3));
    bridge.stateMessages.add(
      const SharedStateMessage(storeId: 'b', entries: {}),
    );
    expect(store.usageOf(review), 0);
    change(use(3));
    bridge.ready.add(false);
    expect(store.usageOf(review), 0);
  });

  test('records by kind and name, but not session mentions', () {
    store
      ..record(_command(r'$review'))
      ..record(_command(r'$figma', category: SlashCommandCategory.app))
      ..record(_command('@docs', category: SlashCommandCategory.plugin))
      ..record(_command('@Render', sessionProvider: Provider.codex));
    expect(bridge.sent, [
      {'type': 'record_completion_use', 'kind': 'command', 'name': 'review'},
      {'type': 'record_completion_use', 'kind': 'app', 'name': 'figma'},
      {'type': 'record_completion_use', 'kind': 'plugin', 'name': 'docs'},
    ]);
  });

  test('sends nothing to a Bridge that does not count', () {
    bridge.supported = false;
    store.record(_command('/review'));
    expect(bridge.sent, isEmpty);
  });
}
