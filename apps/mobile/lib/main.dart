/// Sozoro - Claude Code Mobile Client
///
/// This is the main entry point for the Sozoro Flutter application.
///
/// Key responsibilities:
/// - Initializes Marionette binding for E2E testing in debug and profile modes
/// - Sets up global error handling
/// - Initializes core services (BridgeService, DatabaseService, NotificationService, etc.)
/// - Configures repository and Bloc providers for state management
/// - Handles deep links for connection URLs and session navigation
///
/// Note: This file has been verified for Plan Mode workflow testing.
library;

import 'dart:async';
import 'dart:convert';

import 'package:app_links/app_links.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:marionette_flutter/marionette_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'core/app_bloc_observer.dart';
import 'core/logger.dart';
import 'l10n/app_localizations.dart';
import 'l10n/app_localizations_delegates.dart';
import 'features/bots/bot_calls.dart';
import 'features/bots/worker_review.dart';
import 'features/bots/bot_models.dart';
import 'features/bots/state/bot_cubit.dart';
import 'features/file_peek/playback/background_media_handler.dart';
import 'features/file_peek/state/local_bridge_locality_cubit.dart';
import 'features/session_list/state/session_list_cubit.dart';
import 'features/session_list/workspace_shell_screen.dart';
import 'features/git/state/git_status_cubit.dart';
import 'features/git/state/git_view_cache_service.dart';
import 'features/github/state/github_view_cache_service.dart';
import 'features/settings/state/markdown_image_cubit.dart';
import 'features/settings/state/settings_cubit.dart';
import 'features/settings/state/settings_state.dart';
import 'features/settings/widgets/keyboard_shortcuts_dialog.dart';
import 'features/terminal/state/terminal_cubit.dart';
import 'models/messages.dart';
import 'providers/bridge_cubits.dart';
import 'providers/machine_manager_cubit.dart';
import 'router/app_router.dart';
import 'router/session_route_observer.dart';
import 'router/session_stack_navigation.dart';
import 'services/app_icon_service.dart';
import 'services/bridge_service.dart';
import 'services/completion_usage_store.dart';
import 'services/hidden_projects_store.dart';
import 'services/connect_deep_link_scope.dart';
import 'services/connection_url_parser.dart';
import 'services/database_service.dart';
import 'services/deep_link_dispatcher.dart';
import 'services/desktop_menu_service.dart';
import 'services/draft_service.dart';
import 'services/file_index_cache_service.dart';
import 'services/floating_keyboard_service.dart';
import 'services/fcm_service.dart';
import 'services/in_app_review_service.dart';
import 'services/machine_manager_service.dart';
import 'services/marionette_configuration.dart';
import 'services/mock_preview_extension.dart';
import 'services/notification_service.dart';
import 'services/performance_probe_extension.dart';
import 'services/prompt_history_service.dart';
import 'services/revenuecat_service.dart';
import 'services/ssh_bridge_tunnel_service.dart';
import 'services/shared_state_adapters.dart';
import 'services/shared_state_sync.dart';
import 'services/ssh_startup_service.dart';
import 'services/support_banner_service.dart';
import 'theme/app_theme.dart';
import 'services/store_screenshot_extension.dart';
import 'theme/legacy_material_bridge.dart';
import 'theme/provider_style.dart';
import 'utils/platform_helper.dart';
import 'widgets/duo/duo_control_strip.dart';
import 'widgets/workspace_pane_chrome.dart';
import 'widgets/release_error_widget.dart';

/// Top-level handler for FCM background messages.
/// Required by firebase_messaging to process messages when app is in background.
@pragma('vm:entry-point')
Future<void> _firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  // No-op: FCM notification messages are automatically displayed by the OS.
  // This handler is registered to prevent the "no onBackgroundMessage handler"
  // warning on Android.
}

void main() async {
  if (!kReleaseMode && !kIsWeb) {
    MarionetteBinding.ensureInitialized(ccpocketMarionetteConfiguration());
    registerCcpocketDebugExtensions();
  } else {
    WidgetsFlutterBinding.ensureInitialized();
  }
  final bootstrap = await bootstrapCcpocket();
  runApp(bootstrap.wrap(CcpocketApp(fcmService: bootstrap.fcmService)));
}

/// Registers the debug-only Marionette extensions (store screenshots, mock
/// previews, performance probes). Call once, after the Marionette binding.
void registerCcpocketDebugExtensions() {
  registerStoreScreenshotExtensions();
  registerMockPreviewExtensions();
  registerPerformanceProbeExtensions();
}

/// Services created once per process by [bootstrapCcpocket].
class CcpocketBootstrap {
  const CcpocketBootstrap({required this.fcmService, required this.wrap});

  final FcmService fcmService;

  /// Places the app-wide repository and bloc providers above [child].
  ///
  /// Call it once: the providers own the services and dispose them.
  /// `multi_device_preview` uses it as its wrapper, so every previewed
  /// [CcpocketApp] shares the same services.
  final Widget Function(Widget child) wrap;
}

/// Initializes the services shared by the whole app. The binding must be
/// initialized first.
Future<CcpocketBootstrap> bootstrapCcpocket() async {
  // MediaKit and BackgroundMediaHandler are initialized lazily when a media
  // preview is opened, so cold startup avoids loading libmpv.so and binding
  // Android's AudioService (which would block Android's App Freezer).
  Bloc.observer = AppBlocObserver(logger: logger);

  FlutterError.onError = (details) {
    logger.error(
      '[FlutterError] ${details.exceptionAsString()}',
      details.exception,
      details.stack,
    );
  };
  installReleaseErrorWidget();
  // Initialize notifications eagerly so the Android notification channel is
  // created before any FCM message arrives. Without this, FCM falls back to
  // the low-importance fcm_fallback_notification_channel and notifications
  // appear only in the history drawer instead of as heads-up popups.
  try {
    await NotificationService.instance.init();
  } catch (e) {
    logger.error('[main] NotificationService init failed', e);
  }

  // Initialize SharedPreferences and services
  final prefs = await SharedPreferences.getInstance();
  const secureStorage = FlutterSecureStorage();
  final machineManagerService = MachineManagerService(prefs, secureStorage);
  // SSH is only supported on native platforms (not web)
  final sshStartupService = kIsWeb
      ? null
      : SshStartupService(machineManagerService);
  final sshBridgeTunnelService = kIsWeb
      ? null
      : SshBridgeTunnelService(machineManagerService);
  if (sshBridgeTunnelService != null) {
    machineManagerService.configureBridgeTunnelResolvers(
      wsUrlResolver: sshBridgeTunnelService.buildWsUrl,
      httpBaseUrlResolver: sshBridgeTunnelService.buildHttpBaseUrl,
      machineIdForLocalPort: sshBridgeTunnelService.machineIdForLocalPort,
    );
  }

  final dbService = DatabaseService();
  final fileIndexCacheService = FileIndexCacheService(dbService);
  final bridge = BridgeService(fileIndexCache: fileIndexCacheService);
  bridge.onDisconnect = sshBridgeTunnelService?.closeAll;
  bridge.endpointRouteResolver = sshBridgeTunnelService?.routeForUrl;
  final fcmService = FcmService();
  final draftService = DraftService(prefs);
  final inAppReviewService = InAppReviewService(prefs: prefs);
  await inAppReviewService.attachToBridge(bridge);
  final supportBannerService = SupportBannerService(
    prefs: prefs,
    reviewService: inAppReviewService,
  );
  StoreScreenshotState.draftService = draftService;
  final promptHistoryService = PromptHistoryService(
    dbService,
    sshBridgeTunnelService: sshBridgeTunnelService,
  );
  unawaited(promptHistoryService.warmUp());
  final detachPromptHistoryBridge = promptHistoryService.attachToBridge(bridge);
  final promptHistorySyncSub = bridge.connectionStatus.listen((state) {
    if (state == BridgeConnectionState.connected &&
        !bridge.isSuspendedForBackground) {
      unawaited(
        promptHistoryService.syncAll(
          machineManager: machineManagerService,
          bridgeService: bridge,
        ),
      );
    }
  });
  final appIconService = AppIconService();
  final revenueCatService = RevenueCatService();
  final settingsCubit = SettingsCubit(
    prefs,
    bridgeService: bridge,
    machineManager: machineManagerService,
    fcmService: fcmService,
    revenueCatService: revenueCatService,
    appIconService: appIconService,
  );
  // Created before any screen so that stores and cubits can share through it.
  final sharedStateSync = SharedStateSync(bridge: bridge, prefs: prefs);
  SharedStateSync.instance = sharedStateSync;
  registerPrefsSharedStateAdapters(
    sharedStateSync,
    prefs: prefs,
    bridge: bridge,
  );
  sharedStateSync.register(settingsCubit.sharedStateAdapter);
  final hiddenProjectsStore = HiddenProjectsStore(
    sharedStateMessages: bridge.sharedStateMessages,
  );
  HiddenProjectsStore.instance = hiddenProjectsStore;
  sharedStateSync.register(hiddenProjectsStore);
  CompletionUsageStore.instance = CompletionUsageStore(bridge: bridge);
  final gitStatusCubit = GitStatusCubit(
    bridge: bridge,
    remoteStatusBadgeEnabled: () =>
        settingsCubit.state.showRemoteGitStatusBadge,
  );
  final gitViewCacheService = GitViewCacheService(
    bridge: bridge,
    gitStatusCubit: gitStatusCubit,
  );
  unawaited(revenueCatService.initialize());
  return CcpocketBootstrap(
    fcmService: fcmService,
    wrap: (child) => MultiRepositoryProvider(
      providers: [
        RepositoryProvider.value(value: logger),
        RepositoryProvider<BridgeService>(
          create: (_) => bridge,
          lazy: false,
          dispose: (service) {
            unawaited(promptHistorySyncSub.cancel());
            detachPromptHistoryBridge();
            promptHistoryService.dispose();
            service.dispose();
          },
        ),
        RepositoryProvider<GitViewCacheService>(
          create: (_) => gitViewCacheService,
          lazy: false,
          dispose: (service) => unawaited(service.dispose()),
        ),
        RepositoryProvider<GitHubViewCacheService>(
          create: (_) => GitHubViewCacheService(bridge: bridge),
          dispose: (service) => unawaited(service.dispose()),
        ),
        RepositoryProvider<DatabaseService>(
          create: (_) => dbService,
          lazy: false,
          dispose: (service) => unawaited(service.close()),
        ),
        RepositoryProvider<FileIndexCacheService>.value(
          value: fileIndexCacheService,
        ),
        RepositoryProvider<DraftService>.value(value: draftService),
        RepositoryProvider<FloatingKeyboardService>(
          create: (_) => FloatingKeyboardService()..start(),
          dispose: (service) => service.dispose(),
        ),
        RepositoryProvider<InAppReviewService>(
          create: (_) => inAppReviewService,
          lazy: false,
          dispose: (service) => service.dispose(),
        ),
        RepositoryProvider<SupportBannerService>(
          create: (_) => supportBannerService,
          lazy: false,
          dispose: (service) => service.dispose(),
        ),
        RepositoryProvider<PromptHistoryService>.value(
          value: promptHistoryService,
        ),
        RepositoryProvider<AppIconService>.value(value: appIconService),
        RepositoryProvider<RevenueCatService>(
          create: (_) => revenueCatService,
          lazy: false,
          dispose: (service) => unawaited(service.dispose()),
        ),
        RepositoryProvider<MachineManagerService>(
          create: (_) => machineManagerService,
          lazy: false,
          dispose: (service) => service.dispose(),
        ),
        if (sshStartupService != null)
          RepositoryProvider<SshStartupService>.value(value: sshStartupService),
        if (sshBridgeTunnelService != null)
          RepositoryProvider<SshBridgeTunnelService>(
            create: (_) => sshBridgeTunnelService,
            lazy: false,
            dispose: (service) => unawaited(service.closeAll()),
          ),
      ],
      child: MultiBlocProvider(
        providers: [
          BlocProvider(create: (_) => MarkdownImageCubit(prefs)),
          BlocProvider<BotCubit>(
            create: (_) => BotCubit(
              bridge,
              prefs,
              () => bridge.protocolCompatibility == null
                  ? null
                  : bridge.botCapabilities,
              bridgeIdentity: () => bridge.promptHistoryBridgeId,
            ),
            lazy: false,
          ),
          BlocProvider(
            create: (_) => ConnectionCubit(
              BridgeConnectionState.disconnected,
              bridge.connectionStatus,
            ),
          ),
          BlocProvider(
            create: (_) => BridgeAuthRejectionCubit(
              bridge.authRejection,
              bridge.authRejectionStream,
            ),
          ),
          BlocProvider<GitStatusCubit>(
            create: (_) => gitStatusCubit,
            lazy: false,
          ),
          BlocProvider(
            create: (_) =>
                ActiveSessionsCubit(bridge.sessions, bridge.sessionList),
          ),
          BlocProvider(
            create: (_) =>
                RecentSessionsCubit(const [], bridge.recentSessionsStream),
          ),
          BlocProvider(
            create: (_) => GalleryCubit(const [], bridge.galleryStream),
          ),
          BlocProvider(create: (_) => FileListCubit(const [], bridge.fileList)),
          BlocProvider(
            create: (_) =>
                ProjectHistoryCubit(const [], bridge.projectHistoryStream),
          ),
          BlocProvider(
            create: (_) => WorkspaceProjectsCubit(
              bridge.projectsState,
              bridge.projectsStream,
            ),
          ),
          BlocProvider(
            create: (ctx) =>
                SessionListCubit(bridge: ctx.read<BridgeService>()),
          ),
          BlocProvider(
            create: (_) => MachineManagerCubit(
              machineManagerService,
              sshStartupService,
              refreshLatestBridgeVersionOnInit: true,
            ),
          ),
          BlocProvider<SettingsCubit>(
            create: (_) => settingsCubit,
            lazy: false,
          ),
          BlocProvider<LocalBridgeLocalityCubit>(
            create: (_) => LocalBridgeLocalityCubit(bridge),
            lazy: false,
          ),
        ],
        child: child,
      ),
    ),
  );
}

class CcpocketApp extends StatefulWidget {
  const CcpocketApp({required this.fcmService, super.key});

  final FcmService fcmService;

  @override
  State<CcpocketApp> createState() => _CcpocketAppState();
}

class _CcpocketAppState extends State<CcpocketApp> with WidgetsBindingObserver {
  AppLinks? _appLinks;
  final _deepLinkNotifier = ValueNotifier<ConnectionParams?>(null);
  StreamSubscription<Uri>? _linkSub;
  StreamSubscription<RemoteMessage>? _fcmOnMessageSub;
  StreamSubscription<RemoteMessage>? _fcmOnMessageOpenedAppSub;

  late final AppRouter _appRouter;
  late final DeepLinkDispatcher _deepLinkDispatcher;
  final GlobalKey _duoStripHostKey = GlobalKey();
  bool _routerInitialized = false;
  BotCubit? _botCubit;
  bool _fcmHandlersInitialized = false;
  late final AppLifecycleListener _lifecycleListener;
  Timer? _backgroundGraceTimer;
  bool _wasBackgrounded = false;
  bool _backgroundSuspended = false;
  bool _backgroundMediaListenerAttached = false;

  @override
  void didHaveMemoryPressure() =>
      context.read<BridgeService>().handleMemoryPressure();

  static const _defaultBackgroundGracePeriod = Duration(seconds: 15);
  static const _activeSessionNoFcmGracePeriod = Duration(seconds: 45);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _deepLinkDispatcher = DeepLinkDispatcher(_handleUri);

    // Coordinate foreground/background suspension and clear stale notifications
    // whenever the app returns to the foreground.
    _lifecycleListener = AppLifecycleListener(
      onStateChange: _handleAppLifecycleState,
    );
    NotificationService.instance.cancelAll();

    if (!kIsWeb) {
      _appLinks = AppLinks();
      _initDeepLinks();
    }
  }

  void _handleAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
        if (!isMobilePlatform) return;
        _wasBackgrounded = true;
        if (_backgroundSuspended || _backgroundGraceTimer != null) return;
        if (mounted) {
          context.read<BridgeService>().enterBackgroundGrace();
        }
        final grace = _computeBackgroundGracePeriod();
        _backgroundGraceTimer = Timer(grace, _suspendForBackground);
      case AppLifecycleState.resumed:
        NotificationService.instance.cancelAll();
        _backgroundGraceTimer?.cancel();
        _backgroundGraceTimer = null;
        _detachBackgroundMediaListener();
        if (!_wasBackgrounded) return;
        _wasBackgrounded = false;
        if (_backgroundSuspended) {
          _backgroundSuspended = false;
          if (!mounted) return;
          context.read<SshBridgeTunnelService?>()?.resumeFromBackground();
          context.read<BridgeService>().resumeFromBackground();
          TerminalCubit.resumeAllFromBackground();
        } else if (isMobilePlatform && mounted) {
          final bridge = context.read<BridgeService>();
          if (bridge.isBackgroundReconnectBlocked) {
            bridge.resumeFromBackground();
          } else {
            bridge.ensureConnected();
          }
        }
      case AppLifecycleState.detached:
        _backgroundGraceTimer?.cancel();
        _backgroundGraceTimer = null;
        // On Android, AudioService can keep the FlutterEngine alive after
        // MainActivity is evicted/finished while media is actively playing.
        // Keep the background media listener attached (cleaned up in dispose()
        // or on resumed) and ensure background suspension runs if detached
        // before the grace timer fired.
        if (isMobilePlatform &&
            _wasBackgrounded &&
            !_backgroundSuspended &&
            BackgroundMediaHandler.isActivelyPlaying) {
          _suspendForBackground();
        }
      case AppLifecycleState.inactive:
        break;
    }
  }

  Duration _computeBackgroundGracePeriod() {
    if (!mounted) return _defaultBackgroundGracePeriod;
    final settings = context.read<SettingsCubit>().state;
    final bridge = context.read<BridgeService>();
    final hasRunningSession = bridge.sessions.any(
      (s) =>
          s.status == 'running' ||
          s.status == 'starting' ||
          s.status == 'compacting',
    );
    final activeBot =
        _botCubit?.state.bots.any((bot) => bot.busy || bot.pending > 0) ??
        false;
    if (!settings.fcmReady && (hasRunningSession || activeBot)) {
      return _activeSessionNoFcmGracePeriod;
    }
    return _defaultBackgroundGracePeriod;
  }

  void _suspendForBackground() {
    _backgroundGraceTimer = null;
    if (!mounted || !_wasBackgrounded || _backgroundSuspended) return;
    _backgroundSuspended = true;
    // Detach terminal PTY streams while the socket is still open so the Bridge
    // immediately stops streaming output.
    TerminalCubit.suspendAllForBackground();
    context.read<BridgeService>().suspendForBackground();
    _attachBackgroundMediaListener();
    if (!BackgroundMediaHandler.isActivelyPlaying) {
      context.read<SshBridgeTunnelService?>()?.suspendAllForBackground();
    }
  }

  void _attachBackgroundMediaListener() {
    if (_backgroundMediaListenerAttached) return;
    _backgroundMediaListenerAttached = true;
    BackgroundMediaHandler.activelyPlayingListenable.addListener(
      _handleBackgroundMediaPlaybackChanged,
    );
  }

  void _detachBackgroundMediaListener() {
    if (!_backgroundMediaListenerAttached) return;
    _backgroundMediaListenerAttached = false;
    BackgroundMediaHandler.activelyPlayingListenable.removeListener(
      _handleBackgroundMediaPlaybackChanged,
    );
  }

  void _handleBackgroundMediaPlaybackChanged() {
    if (!mounted || !_wasBackgrounded || !_backgroundSuspended) return;
    final sshTunnels = context.read<SshBridgeTunnelService?>();
    if (sshTunnels == null) return;
    if (BackgroundMediaHandler.isActivelyPlaying) {
      if (sshTunnels.isSuspendedForBackground) {
        sshTunnels.resumeFromBackground();
      }
    } else {
      if (!sshTunnels.isSuspendedForBackground) {
        sshTunnels.suspendAllForBackground();
      }
    }
  }

  void _initRouter() {
    if (_routerInitialized) return;
    _routerInitialized = true;
    _appRouter = AppRouter();
    _botCubit = context.read<BotCubit?>();
    _botCubit?.onReport = _notifyBotReport;
    StoreScreenshotState.navigatorKeys.add(_appRouter.navigatorKey);
    // Navigate to session screen when user taps a notification
    NotificationService.instance.onNotificationTap = (payload) {
      _openSessionFromPayload(payload);
    };
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _deepLinkDispatcher.markReady();
      }
    });
  }

  void _notifyBotReport(BotProfile bot) {
    if (!mounted || kIsWeb) return;
    final settings = context.read<SettingsCubit>().state;
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (!shouldUseLocalNotificationFallback(
      isBackground:
          lifecycle == AppLifecycleState.paused ||
          lifecycle == AppLifecycleState.hidden,
      remoteNotificationsReady: settings.fcmReady,
    )) {
      return;
    }
    // A worker left open in the background already issues a local completion.
    final service = NotificationService.instance;
    if (bot.reportSessionId != null &&
        bot.reportSessionId == service.activeSessionId) {
      return;
    }
    final current = _appRouter.navigatorKey.currentContext;
    if (current == null) return;
    final l = AppLocalizations.of(current);
    final sessionId = 'bot-${bot.id}';
    unawaited(
      service.show(
        title: settings.fcmPrivacy ? 'Sozoro' : bot.name,
        body: bot.error == null ? l.botUnread : l.botError,
        id: _notificationId(sessionId, bot.provider, 'session_completed'),
        payload: jsonEncode({'sessionId': sessionId, 'provider': bot.provider}),
      ),
    );
  }

  void _initFcmHandlers() {
    if (kIsWeb || _fcmHandlersInitialized || !widget.fcmService.isAvailable) {
      return;
    }
    _fcmHandlersInitialized = true;

    FirebaseMessaging.onBackgroundMessage(_firebaseMessagingBackgroundHandler);

    _fcmOnMessageSub = FirebaseMessaging.onMessage.listen((message) {
      _handleForegroundFcmMessage(message);
    });
    _fcmOnMessageOpenedAppSub = FirebaseMessaging.onMessageOpenedApp.listen((
      message,
    ) {
      _openSessionFromData(message.data);
    });

    FirebaseMessaging.instance
        .getInitialMessage()
        .then((message) {
          if (message != null) {
            _openSessionFromData(message.data);
          }
        })
        .catchError((e) {
          logger.error('[fcm] getInitialMessage failed', e);
        });
  }

  Future<void> _handleForegroundFcmMessage(RemoteMessage message) async {
    final data = Map<String, dynamic>.from(message.data);
    final sessionId = data['sessionId']?.toString();
    final provider = _normalizeProvider(data['provider']?.toString());
    if (sessionId == null || sessionId.isEmpty) return;
    if (sessionId.startsWith('bot-') &&
        (_botCubit?.state.display ?? BotDisplay.hidden) == BotDisplay.hidden) {
      return;
    }
    if (NotificationService.instance.isActiveSession(
      sessionId: sessionId,
      provider: provider,
    )) {
      return;
    }

    // The Bridge already leaves these out for a registration it has; this
    // covers older Bridges and a change it has not acknowledged yet.
    final isWorker =
        data['isWorker'] == 'true' ||
        context.read<BridgeService>().sessions.any(
          (session) => session.id == sessionId && session.isWorker,
        );
    if (isWorker &&
        !context.read<SettingsCubit>().state.workerNotifications.allows(
          data['eventType']?.toString() ??
              (data['subtype'] == 'success' ? 'session_completed' : null),
        )) {
      return;
    }

    final notification = message.notification;
    final title = notification?.title ?? data['title']?.toString() ?? 'Sozoro';
    final body =
        notification?.body ??
        data['body']?.toString() ??
        'New update available';
    final eventType = data['eventType']?.toString() ?? '';
    final providerSessionId = data['providerSessionId']?.toString();
    final payload = jsonEncode({
      'sessionId': sessionId,
      'provider': provider,
      'providerSessionId': ?providerSessionId,
    });

    await NotificationService.instance.show(
      title: title,
      body: body,
      payload: payload,
      id: _notificationId(sessionId, provider, eventType),
    );
  }

  void _openSessionFromPayload(String? payload) {
    if (payload == null || payload.isEmpty) return;
    try {
      final decoded = jsonDecode(payload);
      if (decoded is Map<String, dynamic>) {
        _openSessionFromData(decoded);
        return;
      }
    } catch (_) {
      // Backward compatibility: payload may be plain sessionId text.
    }
    _openSessionFromData({'sessionId': payload, 'provider': 'claude'});
  }

  void _openSessionFromData(Map<String, dynamic> data) {
    final sessionId = data['sessionId']?.toString();
    if (sessionId == null || sessionId.isEmpty) return;
    if (sessionId.startsWith('bot-')) {
      _botCubit?.openNotification(sessionId.substring(4));
      return;
    }
    final provider = _normalizeProvider(data['provider']?.toString());
    if (SessionStackNavigation.revealStackedSession(
      _appRouter,
      sessionId: sessionId,
      provider: provider,
    )) {
      return;
    }
    if (NotificationService.instance.isActiveSession(
      sessionId: sessionId,
      provider: provider,
    )) {
      return;
    }
    final route = SessionLinkRoute(
      key: UniqueKey(),
      sessionId: sessionId,
      provider: provider,
      fallbackSessionId: data['providerSessionId']?.toString(),
    );
    if (_appRouter.current.name == SessionLinkRoute.name) {
      _appRouter.replace(route);
      return;
    }
    _appRouter.push(route);
  }

  /// Provider of a notification payload. Payloads without one predate the
  /// field and belong to Claude.
  String _normalizeProvider(String? provider) {
    return providerFromRaw(provider).value;
  }

  int _notificationId(String sessionId, String provider, String eventType) {
    final raw = '$provider:$sessionId:$eventType';
    var hash = 0;
    for (final code in raw.codeUnits) {
      hash = ((hash * 31) + code) & 0x7fffffff;
    }
    return hash;
  }

  void _initDeepLinks() {
    // app_links includes the cold-start URI as the first stream event.
    try {
      _linkSub = _appLinks!.uriLinkStream.listen(
        _deepLinkDispatcher.add,
        onError: (e) => logger.error('[deep_link] stream error', e),
      );
    } catch (e) {
      logger.error('[deep_link] uriLinkStream failed', e);
    }
  }

  void _handleUri(Uri uri) {
    final params = ConnectionUrlParser.parse(uri.toString());
    if (params == null) return;

    switch (params) {
      case ConnectionParams():
        _deepLinkNotifier.value = params;
      case SessionLinkParams(:final sessionId, :final provider):
        _openSessionFromData({'sessionId': sessionId, 'provider': provider});
    }
  }

  @override
  void didChangeLocales(List<Locale>? locales) {
    setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (_routerInitialized) {
      StoreScreenshotState.navigatorKeys.remove(_appRouter.navigatorKey);
    }
    _backgroundGraceTimer?.cancel();
    _detachBackgroundMediaListener();
    _lifecycleListener.dispose();
    _linkSub?.cancel();
    _botCubit?.onReport = null;
    _fcmOnMessageSub?.cancel();
    _fcmOnMessageOpenedAppSub?.cancel();
    _deepLinkNotifier.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Initialize router on first build (needs BlocProvider context)
    _initRouter();

    return BlocBuilder<SettingsCubit, SettingsState>(
      builder: (context, settings) {
        if (settings.fcmEnabledMachines.isNotEmpty && settings.fcmAvailable) {
          _initFcmHandlers();
        }
        final appLocale = settings.appLocaleId.isEmpty
            ? null
            : Locale(settings.appLocaleId);
        final themeLocale = AppTheme.resolveTypographyLocale(
          appLocale: appLocale,
          platformLocales: WidgetsBinding.instance.platformDispatcher.locales,
        );
        updateReleaseErrorWidgetLocale(appLocale);
        return ConnectDeepLinkScope(
          notifier: _deepLinkNotifier,
          child: MaterialApp.router(
            title: 'Sozoro',
            theme: AppTheme.lightThemeForLocale(themeLocale),
            darkTheme: AppTheme.darkThemeForLocale(themeLocale),
            themeMode: settings.themeMode,
            locale: appLocale,
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            routerConfig: _appRouter.config(
              navigatorObservers: () => [SessionRouteObserver()],
            ),
            builder: (context, child) {
              final bridged = LegacyMaterialBridge(
                child: WorkerReviewHost(
                  navigatorKey: _appRouter.navigatorKey,
                  child: BotCallHost(
                    navigatorKey: _appRouter.navigatorKey,
                    child: child ?? const SizedBox.shrink(),
                  ),
                ),
              );
              final app = MacOSWindowChromeHost(
                child: _AppDesktopShortcutsHost(
                  appRouter: _appRouter,
                  child: bridged,
                ),
              );
              final host = DuoStripHost(key: _duoStripHostKey, child: app);
              if (settings.textScale == 1.0) {
                return host;
              }
              final mediaQuery = MediaQuery.maybeOf(context);
              if (mediaQuery == null) return host;
              return MediaQuery(
                data: mediaQuery.copyWith(
                  textScaler: _AppTextScaler(
                    base: mediaQuery.textScaler,
                    multiplier: settings.textScale,
                  ),
                ),
                child: host,
              );
            },
            debugShowCheckedModeBanner: false,
          ),
        );
      },
    );
  }
}

class _AppDesktopShortcutsHost extends StatelessWidget {
  const _AppDesktopShortcutsHost({
    required this.appRouter,
    required this.child,
  });

  final AppRouter appRouter;
  final Widget child;

  void _dispatch(BuildContext context, DesktopMenuAction action) {
    final shell = WorkspaceShellScreen.activeShell;
    if (shell != null && shell.mounted) {
      shell.handleDesktopMenuAction(action);
      return;
    }
    switch (action) {
      case DesktopMenuAction.openSettings:
        appRouter.navigate(SettingsRoute());
      case DesktopMenuAction.closeActive:
        final nav = appRouter.navigatorKey.currentState;
        if (nav != null && nav.canPop()) {
          unawaited(nav.maybePop());
        }
      case DesktopMenuAction.zoomIn:
        context.read<SettingsCubit>().zoomIn();
      case DesktopMenuAction.zoomOut:
        context.read<SettingsCubit>().zoomOut();
      case DesktopMenuAction.actualSize:
        context.read<SettingsCubit>().resetZoom();
      case DesktopMenuAction.showShortcuts:
        final navContext = appRouter.navigatorKey.currentContext;
        if (navContext != null) {
          unawaited(KeyboardShortcutsDialog.show(navContext));
        }
      default:
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    // macOS handles menu key equivalents natively via AppMenuBridge.swift
    // (avoiding double-firing), and WorkspaceShellScreen handles Cmd+1..9.
    // On non-macOS desktop platforms, handle global app shortcuts even when
    // focus is inside a modal dialog or a pushed root route.
    if (!isDesktopPlatform || isMacOSPlatform) {
      return child;
    }
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(
          LogicalKeyboardKey.comma,
          control: true,
          includeRepeats: false,
        ): () =>
            _dispatch(context, DesktopMenuAction.openSettings),
        const SingleActivator(
          LogicalKeyboardKey.keyW,
          control: true,
          includeRepeats: false,
        ): () =>
            _dispatch(context, DesktopMenuAction.closeActive),
        const SingleActivator(
          LogicalKeyboardKey.digit0,
          control: true,
          includeRepeats: false,
        ): () =>
            _dispatch(context, DesktopMenuAction.actualSize),
        const SingleActivator(
          LogicalKeyboardKey.numpad0,
          control: true,
          includeRepeats: false,
        ): () =>
            _dispatch(context, DesktopMenuAction.actualSize),
        const SingleActivator(LogicalKeyboardKey.equal, control: true): () =>
            _dispatch(context, DesktopMenuAction.zoomIn),
        const SingleActivator(LogicalKeyboardKey.add, control: true): () =>
            _dispatch(context, DesktopMenuAction.zoomIn),
        const SingleActivator(
          LogicalKeyboardKey.numpadAdd,
          control: true,
        ): () =>
            _dispatch(context, DesktopMenuAction.zoomIn),
        const SingleActivator(LogicalKeyboardKey.minus, control: true): () =>
            _dispatch(context, DesktopMenuAction.zoomOut),
        const SingleActivator(
          LogicalKeyboardKey.numpadSubtract,
          control: true,
        ): () =>
            _dispatch(context, DesktopMenuAction.zoomOut),
        const SingleActivator(
          LogicalKeyboardKey.slash,
          control: true,
          includeRepeats: false,
        ): () =>
            _dispatch(context, DesktopMenuAction.showShortcuts),
      },
      child: child,
    );
  }
}

class _AppTextScaler extends TextScaler {
  const _AppTextScaler({required this.base, required this.multiplier});

  final TextScaler base;
  final double multiplier;

  @override
  double scale(double fontSize) => base.scale(fontSize) * multiplier;

  @override
  // Required by TextScaler for legacy callers.
  // ignore: deprecated_member_use
  double get textScaleFactor => base.textScaleFactor * multiplier;

  @override
  bool operator ==(Object other) {
    return other is _AppTextScaler &&
        other.base == base &&
        other.multiplier == multiplier;
  }

  @override
  int get hashCode => Object.hash(base, multiplier);
}
