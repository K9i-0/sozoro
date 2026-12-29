import 'dart:async';

import '../../models/messages.dart';
import '../../services/bridge_service_base.dart';
import 'bot_client.dart';
import 'worker_policy_models.dart';

/// Lightweight request/response client for `get_worker_policy` /
/// `set_worker_policy` over the existing Bridge WebSocket.
class WorkerPolicyClient {
  WorkerPolicyClient(this.bridge);

  final BridgeServiceBase bridge;

  Future<WorkerPolicySnapshot> fetch() async {
    if (!bridge.isConnected) throw const BotException('disconnected');
    final requestId = botId();
    final completer = Completer<WorkerPolicySnapshot>();
    late final StreamSubscription<ServerMessage> sub;
    sub = bridge.messages.listen((message) {
      if (completer.isCompleted) return;
      if (message is WorkerPolicyResultMessage &&
          message.requestId == requestId) {
        completer.complete(WorkerPolicySnapshot.fromJson(message.policy));
      } else if (message is ErrorMessage && message.requestId == requestId) {
        completer.completeError(
          BotException(message.errorCode ?? 'unavailable'),
        );
      }
    });
    try {
      bridge.send(ClientMessage.getWorkerPolicy(requestId: requestId));
      return await completer.future.timeout(
        const Duration(seconds: 15),
        onTimeout: () => throw const BotException('timeout'),
      );
    } finally {
      await sub.cancel();
    }
  }

  Future<WorkerPolicySnapshot> save({
    required int version,
    required String scope,
    String? scopeKey,
    required WorkerPolicyScope value,
  }) async {
    if (!bridge.isConnected) throw const BotException('disconnected');
    final requestId = botId();
    final completer = Completer<WorkerPolicySnapshot>();
    late final StreamSubscription<ServerMessage> sub;
    sub = bridge.messages.listen((message) {
      if (completer.isCompleted) return;
      if (message is WorkerPolicyResultMessage &&
          message.requestId == requestId) {
        completer.complete(WorkerPolicySnapshot.fromJson(message.policy));
      } else if (message is ErrorMessage && message.requestId == requestId) {
        completer.completeError(
          BotException(message.errorCode ?? 'unavailable'),
        );
      }
    });
    try {
      bridge.send(
        ClientMessage.setWorkerPolicy(
          requestId: requestId,
          version: version,
          scope: scope,
          scopeKey: scopeKey,
          disabledProviders: [
            for (final provider in value.disabledProviders) provider.value,
          ],
          autonomy: value.autonomy.value,
          rules: [for (final rule in value.rules) rule.toJson()],
        ),
      );
      return await completer.future.timeout(
        const Duration(seconds: 15),
        onTimeout: () => throw const BotException('timeout'),
      );
    } finally {
      await sub.cancel();
    }
  }
}
