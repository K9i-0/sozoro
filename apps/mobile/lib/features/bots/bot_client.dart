import 'dart:async';
import 'dart:math';

import '../../models/messages.dart';
import '../../services/bridge_service_base.dart';
import 'bot_models.dart';

String botId() {
  final random = Random.secure();
  return List.generate(
    16,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

class BotException implements Exception {
  const BotException(this.code);
  final String code;
  @override
  String toString() => code;
}

String botErrorCode(Object e) => e is BotException ? e.code : 'unavailable';

class _Request {
  _Request(this.bot);
  final String? bot;
  final pending = Completer<BotJson>();
}

/// A request belongs to one connection, one bot, and one request id. The
/// operation id survives retries and is deliberately independent of all three.
class BotClient {
  BotClient(this.bridge) {
    _messages = bridge.messages.listen(_receive);
  }

  final BridgeServiceBase bridge;
  late final StreamSubscription<ServerMessage> _messages;
  final _requests = <String, _Request>{};

  void _receive(ServerMessage message) {
    if (message is ErrorMessage &&
        message.errorCode == 'unsupported_message' &&
        message.message == 'bot_request') {
      final request = _requests[message.requestId];
      if (message.requestId == null) {
        reset('unsupported');
      } else if (request != null && !request.pending.isCompleted) {
        request.pending.completeError(const BotException('unsupported'));
      }
    }
    if (message is! BotResponseMessage) return;
    final entry = _requests[message.requestId];
    if (entry == null ||
        entry.bot != message.botId ||
        entry.pending.isCompleted) {
      return;
    }
    if (message.error case final error?) {
      entry.pending.completeError(BotException(error));
    } else if (message.result case final result?) {
      entry.pending.complete(result);
    } else {
      entry.pending.completeError(const BotException('unavailable'));
    }
  }

  Future<BotJson> request(BotJson command) async {
    if (!bridge.isConnected) throw const BotException('disconnected');
    final id = botId();
    final entry = _Request(command['botId'] as String?);
    _requests[id] = entry;
    try {
      bridge.send(ClientMessage.botRequest(id, command));
      return await entry.pending.future.timeout(
        Duration(
          seconds: switch (command['op']) {
            'call' => 45,
            'speak' => 65,
            _ => 20,
          },
        ),
        onTimeout: () => throw const BotException('timeout'),
      );
    } finally {
      _requests.remove(id);
    }
  }

  void reset([String reason = 'disconnected']) {
    for (final entry in _requests.values) {
      if (!entry.pending.isCompleted) {
        entry.pending.completeError(BotException(reason));
      }
    }
    _requests.clear();
  }

  Future<void> dispose() async {
    reset();
    await _messages.cancel();
  }
}
