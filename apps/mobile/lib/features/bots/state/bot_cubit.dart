import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../models/messages.dart';
import '../../../services/bridge_service.dart';
import '../../../services/bridge_service_base.dart';
import '../bot_artwork_cache.dart';
import '../bot_audio.dart';
import '../bot_client.dart';
import '../bot_models.dart';
import '../bot_tts_player.dart';
import 'bot_state.dart';

part 'bot_worker_approvals.dart';

typedef AudioFactory = BotAudio Function(VoidCallback onLost);

class BotCubit extends Cubit<BotState> {
  BotCubit(
    this.bridge,
    this.prefs,
    this.capabilities, {
    AudioFactory? audioFactory,
    BotTtsAudioBackend? ttsBackend,
    this.bridgeIdentity,
  }) : client = BotClient(bridge),
       _audioFactory = audioFactory ?? BotWebRtcAudio.new,
       super(
         BotState(
           checkingSupport: true,
           display:
               BotDisplay.values
                   .where((v) => v.name == prefs.getString(_display))
                   .firstOrNull ??
               BotDisplay.hidden,
           botsFirst: prefs.getBool(_first) ?? false,
         ),
       ) {
    ttsPlayer = BotTtsPlayer(
      speakPost: speakPost,
      speakPreview: speakPreview,
      httpBaseUrl: () => bridge.httpBaseUrl,
      backend: ttsBackend,
    );
    _subscriptions.addAll([
      bridge.connectionStatus.listen((status) {
        if (status == BridgeConnectionState.connected) {
          _syncCapabilities();
        } else {
          final live = bridge;
          // The stream is asynchronous. A failed write or a very short
          // suspension can already be reconnecting by the time we listen.
          final transientDisconnect =
              status == BridgeConnectionState.disconnected &&
              live is BridgeService &&
              (live.isBackgroundConnectionPaused ||
                  live.currentBridgeConnectionState ==
                      BridgeConnectionState.reconnecting);
          _reset(
            retainSnapshot:
                transientDisconnect ||
                status == BridgeConnectionState.reconnecting,
            checkingSupport:
                transientDisconnect ||
                status != BridgeConnectionState.disconnected,
          );
        }
      }),
      bridge.sessionList.listen((sessions) {
        _syncCapabilities();
        if (!state.visible) return;
        // Streaming token changes do not affect the worker count or
        // eligibility. Status, identity, and approval changes do.
        final snapshot = Object.hashAll(
          sessions.map(
            (s) => Object.hash(
              s.id,
              s.claudeSessionId,
              s.status,
              s.provider,
              s.name,
              s.projectPath,
              s.worktreePath,
              s.workspace?.projectId,
              s.pendingPermission?.toolUseId,
            ),
          ),
        );
        if (_sessionSnapshot != snapshot) {
          _sessionSnapshot = snapshot;
          if (state.loaded) _schedule();
        }
      }),
      bridge.messages.listen((message) {
        if (message is BotUpdateMessage) {
          _invalidateClosedThread(message.botId);
          if (message.callId != null &&
              message.callId == state.activeCall?.id &&
              message.botId == state.activeCall?.botId) {
            unawaited(hangup(reason: message.reason, notify: false));
          }
          _schedule();
        } else if (message is ProjectsMessage ||
            message is RecentSessionsMessage) {
          _schedule();
        }
      }),
    ]);
    if (bridge.isConnected) _syncCapabilities();
  }

  static const _display = 'bot_display_v1';
  static const _first = 'bots_first_v1';
  static const _remember = 'bot_call_choices_v1';
  static const _autoSpeakPrefix = 'bot_auto_speak_v1_';
  final BridgeServiceBase bridge;
  final SharedPreferences prefs;
  final Set<String>? Function() capabilities;
  final BotClient client;
  final AudioFactory _audioFactory;
  late final BotTtsPlayer ttsPlayer;
  final _autoSpeakChanges = ValueNotifier<int>(0);
  ValueListenable<int> get autoSpeakChanges => _autoSpeakChanges;
  final String? Function()? bridgeIdentity;
  String? get _reportedBridgeId => bridgeIdentity?.call() ?? bridge.httpBaseUrl;
  // The instance ID is briefly absent between connect() and session_list.
  // Keep the draft, scroll controller and artwork keyed to the same instance.
  String? _snapshotBridgeId;
  String? get bridgeId => _snapshotBridgeId ?? _reportedBridgeId;
  final _subscriptions = <StreamSubscription<dynamic>>[];
  final _watching = <String, int>{};
  final _reportFileStamps = <String, int>{};
  final _icons = BotArtworkCache();
  final _loading = <String, int>{};
  final _acting = <String>{};
  final _lastChoice = <String, String>{};
  int? _sessionSnapshot;
  int _generation = 0;
  int _serial = 0;
  Timer? _debounce;
  bool _refreshQueued = false;
  BotAudio? _audio;
  String? _pendingLink;
  ValueChanged<String>? onOpen;
  ValueChanged<BotProfile>? onReport;

  void _reset({
    bool keepSupport = false,
    bool checkingSupport = true,
    bool retainSnapshot = false,
  }) {
    _generation++;
    _debounce?.cancel();
    _debounce = null;
    _refreshQueued = false;
    _loading.clear();
    _reportFileStamps.clear();
    _icons.disconnect();
    final restoring = retainSnapshot && state.loaded && state.visible;
    // The Bridge may have already accepted a command. Don't tell the user to
    // reconnect manually or automatically retry an unacknowledged operation.
    client.reset(restoring ? 'timeout' : 'disconnected');
    unawaited(hangup(notify: false));
    unawaited(ttsPlayer.stop());
    if (restoring) {
      emit(
        state.copyWith(
          restoring: true,
          checkingSupport: true,
          supported: false,
          error: null,
          callError: null,
        ),
      );
      return;
    }
    _snapshotBridgeId = null;
    emit(
      BotState(
        display: state.display,
        botsFirst: state.botsFirst,
        botsSelected: state.botsSelected,
        checkingSupport: keepSupport ? state.checkingSupport : checkingSupport,
        supported: keepSupport && state.supported,
        canCall: keepSupport && state.canCall,
        canSpeak: keepSupport && state.canSpeak,
        canWatch: keepSupport && state.canWatch,
        canAutoCloseWorkers: keepSupport && state.canAutoCloseWorkers,
        canSetEffort: keepSupport && state.canSetEffort,
        canSetPersona: keepSupport && state.canSetPersona,
        canSchedule: keepSupport && state.canSchedule,
        canAutoDelegate: keepSupport && state.canAutoDelegate,
        canResume: keepSupport && state.canResume,
        canConfigurePermissions: keepSupport && state.canConfigurePermissions,
      ),
    );
  }

  void _syncCapabilities() {
    if (!bridge.isConnected) return;
    final flags = capabilities();
    if (flags == null) return;
    if (_snapshotBridgeId != null && _snapshotBridgeId != _reportedBridgeId) {
      _reset();
    }
    if (!flags.contains('bots_v1')) {
      if (state.supported || state.checkingSupport) {
        _reset(checkingSupport: false);
      }
      return;
    }
    final enable = !state.supported;
    _snapshotBridgeId = _reportedBridgeId;
    final calls = flags.contains('bot_calls_v1');
    final speak = flags.contains('bot_tts_v1');
    if (!calls && state.activeCall != null) unawaited(hangup());
    if (!speak && ttsPlayer.state.isActive) unawaited(ttsPlayer.stop());
    emit(
      state.copyWith(
        checkingSupport: false,
        supported: true,
        canCall: calls,
        canSpeak: speak,
        canWatch: flags.contains('bot_watches_v1'),
        canAutoCloseWorkers: flags.contains('bot_auto_close_workers_v1'),
        canSetEffort: flags.contains('bot_effort_v1'),
        canSetPersona: flags.contains('bot_persona_v1'),
        canSchedule: flags.contains('bot_schedules_v1'),
        canAutoDelegate: flags.contains('bot_auto_delegate_v1'),
        canResume: flags.contains('bot_resume_v1'),
        canConfigurePermissions: flags.contains('bot_permissions_v1'),
        workerDefaults: flags.contains('bot_worker_defaults_v1')
            ? state.workerDefaults
            : null,
      ),
    );
    if (enable) {
      _notifyPreference();
      if (state.visible) unawaited(refresh());
    }
  }

  void _notifyPreference() {
    if (!state.supported || !bridge.isConnected) return;
    unawaited(
      client.request({
        'op': 'notifications',
        'enabled': state.visible,
      }).ignoreErrors(),
    );
  }

  void setDisplay(BotDisplay display) {
    if (display == state.display) return;
    if (display == BotDisplay.hidden) {
      unawaited(hangup());
      unawaited(ttsPlayer.stop());
      _pendingLink = null;
      _reset(keepSupport: true);
    }
    emit(state.copyWith(display: display));
    unawaited(prefs.setString(_display, display.name));
    _notifyPreference();
    if (state.visible) unawaited(refresh());
  }

  void setFirst(bool first) {
    emit(state.copyWith(botsFirst: first));
    unawaited(prefs.setBool(_first, first));
  }

  void selectTab(bool bots) => emit(state.copyWith(botsSelected: bots));

  void openNotification(String id) {
    if (state.display == BotDisplay.hidden) return;
    _pendingLink = id;
    consumeLink();
  }

  void consumeLink() {
    final id = _pendingLink;
    if (!state.ready || !state.loaded || id == null || onOpen == null) return;
    _pendingLink = null;
    if (state.bot(id) != null) onOpen!(id);
  }

  /// Each surface retains only the details it needs. Upon reconnect all
  /// open surfaces are hydrated from the new, capability-checked list.
  void watch(String id) {
    _watching.update(id, (v) => v + 1, ifAbsent: () => 1);
    if (state.ready) unawaited(load(id));
  }

  void unwatch(String id) {
    final remaining = (_watching[id] ?? 1) - 1;
    if (remaining > 0) {
      _watching[id] = remaining;
    } else {
      _watching.remove(id);
      if (_watching.isEmpty) _reportFileStamps.clear();
    }
  }

  /// Visible summaries and their original replies share one file list. Refresh
  /// it after newer work, never by following a path found in message text.
  void ensureReportFiles(String botId, String operationId, String root) {
    final live = bridge;
    if (!state.ready ||
        live is! BridgeService ||
        !live.isConnected ||
        bridgeId != _reportedBridgeId) {
      return;
    }
    final current = state.threads[botId]?.operation(operationId);
    final bot = state.bot(botId);
    if (current == null || bot == null || current.status != 'reply') return;
    final checkout = current.worktree;
    final path = checkout != null && checkout.isNotEmpty
        ? checkout
        : current.roots.singleOrNull;
    if (path != root) return;
    final assigned = state
        .assigned(bot)
        .any(
          (p) =>
              p.id == current.target?.projectId &&
              listEquals(p.roots, current.roots),
        );
    if (!assigned) return;
    if ((_reportFileStamps[root] ?? -1) >= current.updatedAt) return;
    _reportFileStamps[root] = current.updatedAt;
    live.requestProjectFileList(root, liveOnly: true);
  }

  void _schedule() {
    if (!state.canRefresh || _debounce != null) return;
    if (_loading.containsKey('list')) {
      // Awaiters (e.g. project assignment) need this snapshot, including
      // watched details. A notification must never supersede it mid-flight.
      _refreshQueued = true;
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 130), () {
      _debounce = null;
      unawaited(refresh());
    });
  }

  bool get canReorder =>
      state.ready && capabilities()?.contains('bot_order_v1') == true;

  Future<void> saveWorkerDefaults(
    String id,
    int version,
    BotWorkerSettings settings, {
    bool confirmFullAccess = false,
  }) async {
    if (!state.ready || !state.loaded || bridgeId != id) {
      throw const BotException('disconnected');
    }
    if (state.workerDefaults == null ||
        capabilities()?.contains('bot_worker_defaults_v1') != true) {
      throw const BotException('unsupported');
    }
    if (state.workerDefaults?.version != version) {
      throw const BotException('version_conflict');
    }
    try {
      final result = await send(
        'setWorkerDefaults',
        args: {
          'workerDefaults': settings.toDefaultsJson(version),
          if (confirmFullAccess) 'confirmFullAccess': true,
        },
      );
      final saved = botWorkerDefaults(result['workerDefaults']);
      if (saved == null) throw const BotException('unsupported');
      final current = state.workerDefaults;
      if (current != null && current.version < saved.version) {
        emit(state.copyWith(workerDefaults: saved));
      }
    } catch (_) {
      if (!isClosed && bridgeId == id) _schedule();
      rethrow;
    }
  }

  Future<void> reorderBots(
    String id,
    List<BotProfile> displayed,
    int from,
    int to,
  ) async {
    if (!canReorder || bridgeId != id || from == to) return;
    final original = state.bots;
    if (!listEquals(
      displayed.map((b) => b.id).toList(),
      original.map((b) => b.id).toList(),
    )) {
      return;
    }
    final bots = original.toList();
    final moved = bots.removeAt(from);
    final beforeId = bots.elementAtOrNull(to)?.id;
    bots.insert(to, moved);
    emit(state.copyWith(bots: bots));
    final generation = _generation;
    try {
      await send('reorder', id: moved.id, args: {'beforeId': beforeId});
    } catch (_) {
      if (!isClosed && generation == _generation) {
        if (listEquals(state.bots, bots)) {
          emit(state.copyWith(bots: original));
        }
        _schedule();
      }
      rethrow;
    }
  }

  bool _firstBot = true;
  bool get firstBot => _firstBot && state.bots.isEmpty;

  Future<void> refresh() async {
    if (!state.canRefresh || !bridge.isConnected) return;
    if (state.restoring && _loading.containsKey('list')) {
      // A stream of updates must not keep superseding a slow list + get.
      _refreshQueued = true;
      return;
    }
    // This request already includes notifications received before it began.
    _debounce?.cancel();
    _debounce = null;
    _refreshQueued = false;
    final serial = _loading['list'] = ++_serial;
    try {
      final data = await client.request({'op': 'list'});
      if (_loading['list'] != serial || isClosed) return;
      final bots = botRows(data['bots']).map(BotProfile.new).toList();
      final ids = bots.map((bot) => bot.id).toSet();
      final projects = botRows(data['projects']).map(BotProject.new).toList();
      final restoring = state.restoring;
      // Never enable a command using a thread from the old socket. Publish
      // the new list and open threads together, and discard unwatched caches.
      final threads = restoring
          ? <String, BotThread>{}
          : (Map.of(state.threads)..removeWhere((id, _) => !ids.contains(id)));
      if (restoring) {
        final watched = _watching.keys.where(ids.contains).toList();
        await Future.wait(
          watched.map((id) async {
            threads[id] = await _fetchThread(id);
          }),
        );
        if (_loading['list'] != serial || isClosed) return;
      }
      _firstBot = data['firstBot'] == true;
      _snapshotBridgeId = _reportedBridgeId;
      _icons.retain(bridgeId, bots);
      _forgetDeleted(ids);
      if (state.activeCall != null && !ids.contains(state.activeCall!.botId)) {
        unawaited(hangup(notify: false));
      }
      final previous = state;
      emit(
        state.copyWith(
          restoring: false,
          loaded: true,
          bots: bots,
          workerDefaults:
              capabilities()?.contains('bot_worker_defaults_v1') == true
              ? botWorkerDefaults(data['workerDefaults'])
              : null,
          projects: projects,
          error: null,
          threads: threads,
        ),
      );
      for (final bot in state.newReportsSince(previous)) {
        onReport?.call(bot);
      }
      consumeLink();
      final needed = {..._watching.keys, ?state.activeCall?.botId};
      await Future.wait(
        needed
            .where(
              (id) =>
                  ids.contains(id) && (!restoring || !threads.containsKey(id)),
            )
            .map(load),
      );
    } catch (e) {
      if (_loading['list'] == serial && !isClosed) {
        if (botErrorCode(e) == 'bot_not_found') _schedule();
        emit(state.copyWith(error: botErrorCode(e)));
      }
    } finally {
      if (_loading['list'] == serial) {
        _loading.remove('list');
        if (_refreshQueued) {
          _refreshQueued = false;
          _schedule();
        }
      }
    }
  }

  Future<BotThread> _fetchThread(String id) async {
    final data = await client.request({'op': 'get', 'botId': id});
    final thread = BotThread(data);
    if (thread.bot.id != id) throw const BotException('unavailable');
    return thread;
  }

  Future<void> load(String id) async {
    if (!state.ready) return;
    final serial = _loading[id] = ++_serial;
    try {
      final thread = await _fetchThread(id);
      if (_loading[id] != serial || isClosed) return;
      emit(
        state.copyWith(threads: {...state.threads, id: thread}, error: null),
      );
    } catch (e) {
      if (_loading[id] != serial || isClosed) return;
      if (botErrorCode(e) == 'bot_not_found') _schedule();
      emit(state.copyWith(error: botErrorCode(e)));
    }
  }

  Future<BotJson> send(String op, {String? id, BotJson args = const {}}) async {
    if (state.restoring) throw const BotException('disconnected');
    if (!state.visible) throw const BotException('disabled');
    final generation = _generation;
    final result = await client.request({'op': op, 'botId': ?id, ...args});
    if (generation != _generation || isClosed) {
      throw const BotException('disconnected');
    }
    if (op != 'pets' &&
        op != 'preview' &&
        op != 'dryRunSchedule' &&
        op != 'ttsVoices' &&
        op != 'speak') {
      _schedule();
    }
    return result;
  }

  String _autoSpeakKey(String botId) =>
      '$_autoSpeakPrefix${bridgeId?.hashCode ?? 0}_$botId';

  bool autoSpeakEnabled(String botId) =>
      prefs.getBool(_autoSpeakKey(botId)) ?? false;

  void setAutoSpeakEnabled(String botId, bool enabled) {
    final key = _autoSpeakKey(botId);
    if (enabled) {
      unawaited(prefs.setBool(key, true));
    } else {
      unawaited(prefs.remove(key));
      if (ttsPlayer.state.botId == botId) unawaited(ttsPlayer.stop());
    }
    _autoSpeakChanges.value++;
  }

  Future<BotTtsVoices> ttsVoices() async {
    if (!state.canSpeak) throw const BotException('tts_not_configured');
    final result = await send('ttsVoices');
    return BotTtsVoices.fromJson(result);
  }

  Future<BotTtsSpeech> speakPost(String botId, String postId) async {
    if (!state.canSpeak) throw const BotException('tts_not_configured');
    final result = await send('speak', id: botId, args: {'postId': postId});
    return BotTtsSpeech.fromJson(result);
  }

  Future<BotTtsSpeech> speakPreview(
    String text, {
    String? botId,
    BotTtsConfig? tts,
  }) async {
    if (!state.canSpeak) throw const BotException('tts_not_configured');
    final result = await send(
      'speak',
      id: botId,
      args: {'text': text, if (tts != null) 'tts': tts.toJson()},
    );
    return BotTtsSpeech.fromJson(result);
  }

  // A closed chat is not refreshed by the normal list + watched loads.
  void _invalidateClosedThread(String id) {
    if (_watching.containsKey(id) || state.activeCall?.botId == id) return;
    // Leave explicit loads (e.g. opening the editor) in flight.
    if (state.threads.containsKey(id)) {
      emit(state.copyWith(threads: Map.of(state.threads)..remove(id)));
    }
  }

  Future<void> dismissIssue(
    String id,
    String token, {
    String? operationId,
  }) async {
    if (!state.ready || !_acting.add(token)) return;
    try {
      await send(
        'dismissIssue',
        id: id,
        args: {'token': token, 'operationId': ?operationId},
      );
      _invalidateClosedThread(id);
    } catch (_) {
      // Refresh stale tokens and uncertain outcomes without retrying the write.
      if (!isClosed) _schedule();
      rethrow;
    } finally {
      _acting.remove(token);
    }
  }

  Future<void> execute(
    String id,
    String operationId,
    BotJson action, {
    BotJson? expected,
  }) async {
    if (!_acting.add(operationId)) return;
    try {
      await send(
        'execute',
        id: id,
        args: {
          'operationId': operationId,
          'action': action,
          'expected': ?expected,
        },
      );
    } finally {
      _acting.remove(operationId);
    }
  }

  Future<BotArtwork> artwork(BotProfile bot) => _icons.load(
    bridgeId,
    bot,
    () => client.request({'op': 'icon', 'botId': bot.id, 'revision': bot.icon}),
  );

  String _choiceKey(String id) => '${bridgeId?.hashCode ?? 0}/$id';

  void _forgetDeleted(Set<String> ids) {
    final values = prefs.getStringList(_remember) ?? [];
    final prefix = '${bridgeId?.hashCode ?? 0}/';
    final keep = values
        .where((s) => !s.startsWith(prefix) || ids.contains(s.split('=').last))
        .toList();
    if (keep.length != values.length) {
      unawaited(prefs.setStringList(_remember, keep));
    }
    _lastChoice.removeWhere(
      (k, id) => k.startsWith(prefix) && !ids.contains(id),
    );
  }

  String? preferred(String session) {
    final key = _choiceKey(session);
    return _lastChoice[key] ??
        prefs
            .getStringList(_remember)
            ?.where((s) => s.startsWith('$key='))
            .firstOrNull
            ?.split('=')
            .last;
  }

  void _rememberChoices(String bot, List<String> ids) {
    if (ids.isEmpty) return;
    final choices = (prefs.getStringList(_remember) ?? []).toList();
    for (final id in ids) {
      final key = _choiceKey(id);
      _lastChoice[key] = bot;
      choices.removeWhere((s) => s.startsWith('$key='));
      choices.add('$key=$bot');
    }
    unawaited(
      prefs.setStringList(
        _remember,
        choices.skip(choices.length > 64 ? choices.length - 64 : 0).toList(),
      ),
    );
  }

  Future<void> call(
    String bot,
    List<String> targets,
    List<String> shared,
  ) async {
    if (state.activeCall != null || !state.ready || !state.canCall) {
      throw const BotException('calls_unavailable');
    }
    if (targets.length > 32) throw const BotException('too_many_targets');
    unawaited(ttsPlayer.stop());
    final id = botId();
    final audio = _audioFactory(() {
      if (state.activeCall?.id == id) unawaited(hangup(reason: 'call_failed'));
    });
    _audio = audio;
    emit(
      state.copyWith(
        activeCall: BotCallState(botId: bot, id: id, targets: targets),
        callError: null,
      ),
    );
    unawaited(load(bot));
    try {
      final sdp = await audio.offer();
      if (state.activeCall?.id != id) return;
      final result = await client.request({
        'op': 'call',
        'botId': bot,
        'callId': id,
        'sdp': sdp,
        'targets': targets,
        'shareClaude': shared,
      });
      if (state.activeCall?.id != id) return;
      if (result['callId'] != id) throw const BotException('call_failed');
      await audio.answer(result['sdp'] as String);
      if (state.activeCall?.id != id) return;
      _rememberChoices(bot, targets);
      emit(
        state.copyWith(
          activeCall: state.activeCall!.copyWith(
            connected: true,
            targets: botIds(result['targets']),
          ),
        ),
      );
    } catch (e) {
      if (state.activeCall?.id != id) return;
      await hangup(reason: e is BotException ? e.code : 'call_failed');
    }
  }

  Future<void> setTargets(List<String> targets, List<String> shared) async {
    final call = state.activeCall;
    if (call == null || !call.connected || call.changing) return;
    if (targets.length > 32) throw const BotException('too_many_targets');
    emit(state.copyWith(activeCall: call.copyWith(changing: true)));
    try {
      final result = await client.request({
        'op': 'targets',
        'botId': call.botId,
        'callId': call.id,
        'targets': targets,
        'shareClaude': shared,
      });
      if (state.activeCall?.id != call.id) return;
      if (result['callId'] != call.id) throw const BotException('call_failed');
      emit(
        state.copyWith(
          activeCall: state.activeCall!.copyWith(
            targets: botIds(result['targets']),
          ),
        ),
      );
      _rememberChoices(call.botId, targets);
    } catch (error) {
      // Validation errors leave the previous selection intact. Never imply
      // removal if the acknowledgement itself was lost.
      if (state.activeCall?.id == call.id &&
          !const {
            'too_many_targets',
            'invalid_arguments',
            'unavailable',
          }.contains(botErrorCode(error))) {
        await hangup(reason: 'call_failed');
      }
      rethrow;
    } finally {
      if (state.activeCall?.id == call.id) {
        emit(
          state.copyWith(
            activeCall: state.activeCall!.copyWith(changing: false),
          ),
        );
      }
    }
  }

  void mute() {
    final call = state.activeCall;
    if (call == null || !call.connected) return;
    _audio?.mute(!call.muted);
    emit(state.copyWith(activeCall: call.copyWith(muted: !call.muted)));
  }

  void clearCallError() => emit(state.copyWith(callError: null));

  Future<void> hangup({String? reason, bool notify = true}) async {
    final call = state.activeCall;
    if (call == null) return;
    final audio = _audio;
    _audio = null;
    emit(
      state.copyWith(
        activeCall: null,
        callError: reason == 'call_ended' ? null : reason,
      ),
    );
    if (notify && bridge.isConnected) {
      unawaited(
        client.request({
          'op': 'hangup',
          'botId': call.botId,
          'callId': call.id,
        }).ignoreErrors(),
      );
    }
    await audio?.close();
  }

  @override
  Future<void> close() async {
    _generation++;
    _debounce?.cancel();
    _loading.clear();
    _icons.disconnect();
    for (final sub in _subscriptions) {
      await sub.cancel();
    }
    await hangup();
    await ttsPlayer.dispose();
    _autoSpeakChanges.dispose();
    await client.dispose();
    return super.close();
  }
}

extension on Future<BotJson> {
  Future<void> ignoreErrors() async {
    try {
      await this;
    } catch (_) {
      /* Optional notification or an already ended call. */
    }
  }
}
