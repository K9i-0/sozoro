import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/services/chat_message_handler.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Claude per-turn init keeps command descriptions from the Bridge', () {
    final handler = ChatMessageHandler();
    final snapshot = ServerMessage.fromJson({
      'type': 'system',
      'subtype': 'supported_commands',
      'slashCommands': ['compact', 'deploy'],
      'skills': ['deploy'],
      'skillMetadata': [
        {
          'name': 'deploy',
          'path': '',
          'description': 'Ship it (project)',
          'shortDescription': 'Ship it (project)',
          'enabled': true,
          'scope': 'project',
        },
      ],
    });
    // The init as the Bridge forwards it: the SDK's skills list (empty here)
    // and the cached metadata without shortDescription.
    final init = ServerMessage.fromJson({
      'type': 'system',
      'subtype': 'init',
      'sessionId': 's1',
      'model': 'm',
      'slashCommands': ['compact', 'deploy'],
      'skills': <String>[],
      'skillMetadata': [
        {
          'name': 'deploy',
          'path': '',
          'description': 'Ship it (project)',
          'enabled': true,
          'scope': 'project',
        },
      ],
    });
    var current = handler.handle(snapshot, isBackground: false).slashCommands;
    current =
        handler.handle(init, isBackground: false).slashCommands ?? current;
    expect(
      current!.firstWhere((c) => c.command == '/deploy').description,
      'Ship it (project)',
    );
  });
}
