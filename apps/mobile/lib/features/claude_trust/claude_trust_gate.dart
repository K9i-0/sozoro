import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../l10n/app_localizations.dart';
import '../../models/claude_project_trust.dart';
import '../../models/messages.dart';
import '../../services/bridge_service.dart';
import '../../widgets/app_toast.dart';
import 'state/claude_trust_cubit.dart';
import 'widgets/claude_trust_sheet.dart';

/// Remembers, on this device, the reviews the user answered with "start
/// restricted", so that the same content does not ask at every start.
///
/// This grants nothing: the Bridge decides what a session loads. New or
/// changed settings have another fingerprint and ask again.
class ClaudeRestrictedStartStore {
  const ClaudeRestrictedStartStore();

  static const _key = 'claude_trust_restricted_starts';
  static const _limit = 200;

  Future<bool> contains(String fingerprint) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getStringList(_key)?.contains(fingerprint) ?? false;
  }

  Future<void> add(String fingerprint) async {
    final prefs = await SharedPreferences.getInstance();
    final known = (prefs.getStringList(_key) ?? [])
      ..remove(fingerprint)
      ..add(fingerprint);
    await prefs.setStringList(
      _key,
      known.length > _limit ? known.sublist(known.length - _limit) : known,
    );
  }
}

/// Lets the user decide about the project's Claude settings before a session
/// starts. Returns false when the start was called off.
///
/// Without an answer from the Bridge the start goes on: the Bridge then loads
/// user-level settings only, and the chat offers the review.
Future<bool> confirmClaudeProjectTrust(
  BuildContext context,
  BridgeService bridge,
  ClaudeTrustTarget target, {
  ClaudeRestrictedStartStore restricted = const ClaudeRestrictedStartStore(),
}) async {
  if (!bridge.isConnected || !bridge.supportsClaudeProjectTrust) return true;
  final url = bridge.lastUrl;
  final identity = bridge.bridgeIdentity;
  final epoch = bridge.connectionEpoch;
  // The start was meant for this Bridge, not for one connected meanwhile.
  bool sameBridge() =>
      bridge.lastUrl == url &&
      (bridge.bridgeIdentity == null || bridge.bridgeIdentity == identity);

  final answer = await requestClaudeProjectTrust(
    bridge,
    (requestId) =>
        ClientMessage.getClaudeProjectTrust(target, requestId: requestId),
    epoch: epoch,
    timeout: const Duration(seconds: 5),
  );
  final review = answer?.review;
  if (review == null ||
      !review.needsConfirmation ||
      await restricted.contains(review.fingerprint)) {
    return sameBridge();
  }
  if (!context.mounted || !sameBridge()) return false;
  final result = await showClaudeTrustSheet(
    context,
    bridge: bridge,
    target: target,
    review: review,
    epoch: epoch,
  );
  if (result == null) return false;
  if (result.choice == ClaudeTrustChoice.restricted) {
    await restricted.add(result.fingerprint);
  }
  return sameBridge();
}

/// Reviews the project of a running session that started without its
/// settings, and loads them into the session once it is trusted.
///
/// Returns what became of the settings, to be shown in place of the offer to
/// review them, or null when they are still not trusted.
Future<String?> reviewRunningClaudeSession(
  BuildContext context,
  BridgeService bridge, {
  required String sessionId,
  required String projectPath,
}) async {
  final l = AppLocalizations.of(context);
  final toast = AppToast.maybeOf(context);
  final target = ClaudeTrustTarget(
    projectPath: projectPath,
    sessionId: sessionId,
  );
  final epoch = bridge.connectionEpoch;
  final answer = await requestClaudeProjectTrust(
    bridge,
    (requestId) =>
        ClientMessage.getClaudeProjectTrust(target, requestId: requestId),
    epoch: epoch,
    timeout: const Duration(seconds: 10),
  );
  final review = answer?.review;
  if (review == null) {
    toast?.show(answer?.error ?? l.claudeTrustNoResponse);
    return null;
  }
  // Trusted meanwhile, here or from another session or device. The session may
  // have been started again since, so whether it has them is not known.
  if (!review.needsConfirmation) {
    toast?.show(l.claudeTrustAlready);
    return l.claudeTrustAlready;
  }
  if (!context.mounted) return null;
  final result = await showClaudeTrustSheet(
    context,
    bridge: bridge,
    target: target,
    review: review,
    epoch: epoch,
  );
  if (result?.choice != ClaudeTrustChoice.trusted) return null;
  final outcome = result!.reloaded
      ? l.claudeTrustReloaded
      : l.claudeTrustNextStart;
  toast?.show(outcome);
  return outcome;
}
