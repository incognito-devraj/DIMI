import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'data/database.dart';
import 'providers/database_provider.dart';
import 'providers/task_providers.dart';
import 'providers/reminder_providers.dart';
import 'providers/money_providers.dart';
import 'providers/profile_providers.dart';
import 'providers/note_providers.dart';
import 'providers/sync_status_provider.dart';
import 'features/youtube_playlist/providers.dart';
import 'routing/app_router.dart';
import 'services/notification_service.dart';
import 'services/circle_push_service.dart';
import 'services/dimi_alarm_service.dart';
import 'theme/app_theme.dart';
import 'services/auth_service.dart';
import 'config/supabase_config.dart';
import 'services/sync_service.dart';
import 'features/youtube_playlist/models/youtube_playlist.dart';
import 'features/youtube_playlist/models/youtube_video.dart';
import 'features/circle/providers.dart';
import 'features/circle/data/circle_repository.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final startupNotificationAction =
      await NotificationService.peekPendingNotificationAction();
  final startupNotificationLocation = _notificationActionLocation(
    startupNotificationAction,
  );
  NotificationService.skipStartupSplash = startupNotificationLocation != null;

  // Lock the app to portrait-up — DIMI is a vertical-only experience.
  await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);

  // Restore the offline-mode preference BEFORE runApp so the router's first
  // redirect decision is already correct — no login flash for returning
  // offline users.
  await SupabaseBootstrap.loadOfflineMode();

  // Register Supabase's deep-link observer before the first route exists so
  // a cold-start Google OAuth callback is consumed reliably by PKCE.
  await SupabaseBootstrap.initialize();

  // Create and expose the local database before the first frame. All other
  // startup work continues in the background so Android never shows a blank
  // window while Supabase, notifications, sync, and rescheduling initialize.
  final db = AppDatabase();
  db.onLocalMutationSync = () async {
    try {
      await SyncService(db).syncNow();
    } catch (error, stackTrace) {
      // The durable outbox keeps the item for retry; retain the failure in
      // device logs instead of silently swallowing the background error.
      debugPrint('[DIMI sync] background sync failed: $error');
      debugPrintStack(stackTrace: stackTrace);
    } finally {
      // Publish Circle's local Planner aggregate whenever a local mutation is
      // synced. The summary is queued locally before its network attempt.
      final circle = CircleRepository(db, SupabaseBootstrap.client);
      await circle.publishLocalSummaryIfEnabled();
      await circle.syncPending();
    }
  };
  NotificationService.instance.attachDatabase(db);

  // Restore the local account context before the first frame. This is a
  // SQLite-only operation and prevents a signed-in user's rows from being
  // queried through a newly-created offline account after a restart.
  await db.localAccountDao.ensureOfflineAccount();
  final restoredUser = SupabaseBootstrap.client?.auth.currentUser;
  if (restoredUser != null && !NotificationService.skipStartupSplash) {
    SyncUiStatus.instance.begin();
    // Profile refresh can involve remote I/O. Do it after the first dashboard
    // frame so the Android launch screen is not held up by the network.
    unawaited(
      AuthService.instance.syncLocalProfile(db, user: restoredUser).catchError((
        Object error,
        StackTrace stackTrace,
      ) {
        debugPrint('[DIMI] profile refresh failed: $error');
        debugPrintStack(stackTrace: stackTrace);
      }),
    );
  } else if (restoredUser != null) {
    SyncUiStatus.instance.begin();
  }

  // Make the destination the first Flutter route for notification actions.
  // This avoids drawing the splash/loading screen before the item screen.
  if (startupNotificationLocation != null) {
    appRouter.go(startupNotificationLocation);
  }

  // Run the app immediately — no awaits before runApp so Flutter draws its
  // first frame (the splash screen) as fast as possible. Account setup and
  // all other heavy init runs in the background via _finishStartup.
  runApp(
    ProviderScope(
      overrides: [databaseProvider.overrideWithValue(db)],
      child: const DimiApp(),
    ),
  );

  unawaited(
    _finishStartup(db, initialSyncStarted: restoredUser != null).catchError((
      Object error,
      StackTrace stackTrace,
    ) {
      if (restoredUser != null) {
        SyncUiStatus.instance.complete(successful: false);
      }
      debugPrint('[DIMI] startup setup failed: $error');
      debugPrintStack(stackTrace: stackTrace);
    }),
  );

  // Let the first frame/splash finish before opening Android settings. The
  // permission flow must never interrupt app launch.
  WidgetsBinding.instance.addPostFrameCallback((_) {
    unawaited(
      Future<void>.delayed(const Duration(milliseconds: 800), () {
        return NotificationService.instance.requestPermissions();
      }),
    );
  });
}

String? _notificationActionLocation(Map<String, dynamic>? action) {
  if (action == null ||
      !{'dimi_mark_done', 'dimi_open'}.contains(action['actionId'])) {
    return null;
  }
  try {
    final data =
        jsonDecode(action['payload'] as String) as Map<String, dynamic>;
    final type = data['type'];
    final taskId = data['task_id'];
    final timeMillis = data['time_millis'];
    if (type == 'planner') {
      final query = <String, String>{};
      if (timeMillis is int) query['focusDateMs'] = '$timeMillis';
      if (taskId is int) query['highlightTaskId'] = '$taskId';
      return Uri(path: AppRoutes.planner, queryParameters: query).toString();
    }
    if (type == 'playlist' || type == 'watch') {
      final playlistId = data['playlist_id'];
      if (playlistId is int) {
        return Uri(
          path: AppRoutes.playlistDetails,
          queryParameters: {'playlistId': '$playlistId', 'filter': 'unwatched'},
        ).toString();
      }
    }
    final reminderId = data['reminder_id'];
    return Uri(
      path: AppRoutes.reminders,
      queryParameters: reminderId is int
          ? {'highlightId': '$reminderId'}
          : null,
    ).toString();
  } catch (_) {
    return null;
  }
}

Future<void> _finishStartup(
  AppDatabase db, {
  required bool initialSyncStarted,
}) async {
  // Handle notification launches before auth/sync work. DimiReminderActivity
  // uses a separate Flutter engine, and delaying this causes the home route to
  // render first in debug mode.
  await NotificationService.instance.init();

  // Clean up stale alarm entries before rescheduling to prevent ghost alarms
  await DimiAlarmService.instance.cleanupStaleEntries();

  // Re-register all enabled alarms immediately after init — before any
  // network work — so that the window without live AlarmManager entries is
  // as short as possible. This also covers the post-reboot case where the
  // ScheduledNotificationBootReceiver has already restored alarms but the
  // Drift DB may have reminders that were added after the last boot.
  await db.reminderDao.repairNotificationIds();
  final expiredReminderIds = await db.reminderDao.expirePastStandardReminders();
  for (final id in expiredReminderIds) {
    await NotificationService.instance.cancelReminder(id);
  }
  final reminders = await db.reminderDao.getAllEnabled();
  await NotificationService.instance.rescheduleAll(reminders);

  final restoredUser = SupabaseBootstrap.client?.auth.currentUser;
  if (restoredUser != null) {
    var syncSucceeded = false;
    try {
      await AuthService.instance.synchronizeAuthState(db, restoredUser);
      await SyncService(
        db,
        onProgress: SyncUiStatus.instance.updateProgress,
      ).syncNow();
      final circle = CircleRepository(db, SupabaseBootstrap.client);
      await circle.publishLocalSummaryIfEnabled();
      await circle.syncPending();
      await circle.notifications();
      syncSucceeded = true;
    } catch (error, stackTrace) {
      // A remote/RLS outage must not prevent the local-first UI from opening.
      // SyncService has already logged the detailed remote error; preserve
      // the startup exception and stack trace for device diagnostics.
      debugPrint('[DIMI sync] startup sync failed; continuing locally: $error');
      debugPrintStack(stackTrace: stackTrace);
    } finally {
      SyncUiStatus.instance.complete(successful: syncSucceeded);
    }
  } else {
    await db.localAccountDao.ensureOfflineAccount();
    if (initialSyncStarted) {
      SyncUiStatus.instance.complete(successful: false);
    }
  }
}

class DimiApp extends ConsumerStatefulWidget {
  const DimiApp({super.key});
  @override
  ConsumerState<DimiApp> createState() => _DimiAppState();
}

class _DimiAppState extends ConsumerState<DimiApp> with WidgetsBindingObserver {
  Timer? _syncTimer;
  StreamSubscription? _authSubscription;
  late final SyncService _syncService;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _syncService = SyncService(
      ref.read(databaseProvider),
      onProgress: SyncUiStatus.instance.updateProgress,
    );
    NotificationService.instance.onLocalActionCommitted =
        _refreshLocalNotificationState;
    NotificationService.instance.onOpenPlaylistUnwatched =
        _openPlaylistUnwatched;
    NotificationService.instance.onOpenFullScreenReminder =
        _openFullScreenReminder;
    NotificationService.instance.onOpenPlanner = _openPlanner;
    NotificationService.instance.onOpenReminder = _openReminder;
    CirclePushService.instance.onNotificationOpened = () =>
        appRouter.go(AppRoutes.circle);
    CirclePushService.instance.onMessageReceived = _refreshCircleRequestState;
    unawaited(CirclePushService.instance.initialize());
    // Drain any tap that arrived while the app was launching from a killed
    // state (before these closures were assigned).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(NotificationService.instance.drainPendingTap());
    });
    _startForegroundSync();
    _authSubscription = SupabaseBootstrap.authChanges.listen((authState) {
      final db = ref.read(databaseProvider);
      SupabaseBootstrap.offlineMode = false;
      // Supabase can emit a transient null session while restoring persisted
      // auth during process/background resume. Do not switch the UI to the
      // offline account for that transient event; an explicit sign-out still
      // clears the local active context below.
      if (authState.session == null &&
          authState.event != AuthChangeEvent.signedOut) {
        return;
      }
      final showSyncState =
          authState.event == AuthChangeEvent.signedIn &&
          authState.session != null;
      if (showSyncState) SyncUiStatus.instance.begin();
      var syncSucceeded = false;
      unawaited(() async {
        try {
          await AuthService.instance.synchronizeAuthState(
            db,
            authState.session?.user,
          );
          if (authState.session != null) {
            await CirclePushService.instance.initialize();
            await CirclePushService.instance.syncCurrentUser();
          }
          await _syncAndRefresh(forceFullPull: false);
          syncSucceeded = true;
        } catch (error, stackTrace) {
          debugPrint('[DIMI sync] auth-change sync failed: $error');
          debugPrintStack(stackTrace: stackTrace);
        } finally {
          if (showSyncState) {
            SyncUiStatus.instance.complete(successful: syncSucceeded);
          }
        }
      }());
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    NotificationService.instance.onLocalActionCommitted = null;
    NotificationService.instance.onOpenPlaylistUnwatched = null;
    NotificationService.instance.onOpenFullScreenReminder = null;
    NotificationService.instance.onOpenPlanner = null;
    NotificationService.instance.onOpenReminder = null;
    _syncTimer?.cancel();
    _authSubscription?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(() async {
        await CirclePushService.instance.initialize();
        await CirclePushService.instance.syncCurrentUser();
      }());
      // Notification actions may have committed through the background
      // isolate's SQLite connection while the app was paused. Re-read the
      // local Drift rows before starting any remote sync so Planner reflects
      // the local completion immediately.
      unawaited(_restoreAccountThenSync());
      _startForegroundSync();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _syncTimer?.cancel();
      _syncTimer = null;
    }
  }

  Future<void> _restoreAccountThenSync() async {
    _refreshLocalNotificationState();
    await _expirePastReminders();
    final user = AuthService.instance.currentUser;
    if (user != null) {
      await AuthService.instance.synchronizeAuthState(
        ref.read(databaseProvider),
        user,
      );
    }
    try {
      await _syncAndRefresh(forceFullPull: false);
    } catch (error, stackTrace) {
      // Resume must remain local-first when the network/session is transient.
      debugPrint('[DIMI sync] resume sync failed; keeping local data: $error');
      debugPrintStack(stackTrace: stackTrace);
    }
  }

  Future<void> _syncAndRefresh({
    bool forceFullPull = false,
    bool refreshProviders = true,
  }) async {
    try {
      await ref.read(circleRepositoryProvider).publishLocalSummaryIfEnabled();
      await _syncService.syncNow(forceFullPull: forceFullPull);
      final circle = ref.read(circleRepositoryProvider);
      await circle.syncPending();
      final activeScope =
          '${ref.read(databaseProvider).activeAccountId}:${circle.userId ?? ''}';
      await NotificationService.instance.keepCircleNotificationsForScope(
        activeScope,
      );
      await circle.notifications();
    } finally {
      // Home is kept alive by the shell while other pages are opened. Refresh
      // all local-data providers after hydration so its cards cannot retain
      // the pre-sync empty state.
      if (refreshProviders) _refreshLocalNotificationState();
    }
  }

  void _refreshLocalNotificationState() {
    if (!mounted) return;
    ref.invalidate(tasksForDateProvider);
    ref.invalidate(tasksForWeekProvider);
    ref.invalidate(plannerTasksForMonthProvider);
    ref.invalidate(plannerHeatmapProvider);
    ref.invalidate(allRemindersProvider);
    ref.invalidate(todaysRemindersProvider);
    ref.invalidate(upcomingRemindersProvider);
    ref.invalidate(allTodosProvider);
    ref.invalidate(homeTodosProvider);
    ref.invalidate(allTasksProvider);
    ref.invalidate(allTransactionsProvider);
    ref.invalidate(thisWeeksTransactionsProvider);
    ref.invalidate(transactionsByTypeProvider);
    ref.invalidate(profileProvider);
    ref.invalidate(allNotesProvider);
    ref.invalidate(youtubePlaylistsProvider);
  }

  void _refreshCircleRequestState() {
    if (!mounted) return;
    ref.invalidate(circleRequestsProvider(false));
    ref.invalidate(circleRequestsProvider(true));
    ref.invalidate(circleUnreadCountProvider);
    unawaited(ref.read(circleRepositoryProvider).notifications());
  }

  Future<void> _openPlaylistUnwatched(int playlistId) async {
    final db = ref.read(databaseProvider);
    final row = await db.youtubePlaylistDao.getById(playlistId);
    if (!mounted || row == null) return;
    final videos = await db.youtubePlaylistDao.getVideos(row.id);
    if (!mounted) return;
    appRouter.go(
      '${AppRoutes.playlistDetails}?playlistId=${Uri.encodeComponent(row.youtubePlaylistId)}&filter=unwatched',
      extra: YouTubePlaylist(
        localId: row.id,
        playlistId: row.youtubePlaylistId,
        title: row.title,
        channelTitle: row.channelTitle,
        description: row.description,
        thumbnailUrl: row.thumbnailUrl,
        totalVideos: row.totalVideos,
        totalDurationSeconds: row.totalDurationSeconds,
        videos: videos
            .map(
              (video) => YouTubeVideo(
                localId: video.id,
                videoId: video.youtubeVideoId,
                title: video.title,
                thumbnailUrl: video.thumbnailUrl,
                position: video.position,
                durationISO: video.durationIso,
                durationSeconds: video.durationSeconds,
                isCompleted: video.completed,
                watchedAt: video.watchedAt,
              ),
            )
            .toList(),
      ),
    );
  }

  Future<void> _openFullScreenReminder(Map<String, dynamic> data) async {
    final type = data['type'];
    final reminderId = data['reminder_id'];
    final accountId = data['account_id'];
    final taskId = data['task_id'];
    final playlistId = data['playlist_id'];
    final title = data['title'];
    final body = data['body'];
    final timeMillis = data['time_millis'];
    final notificationId = data['notification_id'];
    if (title is! String || body is! String) return;

    final query = Uri(
      queryParameters: {
        'reminderId': '$reminderId',
        'accountId': '${accountId is int ? accountId : 0}',
        'taskId': '${taskId is int ? taskId : ''}',
        'playlistId': '${playlistId is int ? playlistId : ''}',
        'channel': '${data['channel'] is String ? data['channel'] : ''}',
        'playlistProgress':
            '${data['playlist_progress'] is int ? data['playlist_progress'] : 0}',
        'videosWatched':
            '${data['videos_watched'] is int ? data['videos_watched'] : 0}',
        'videosTotal':
            '${data['videos_total'] is int ? data['videos_total'] : 0}',
        'thumbnailUrl':
            '${data['thumbnail_url'] is String ? data['thumbnail_url'] : ''}',
        'kind': type == 'planner'
            ? 'planner'
            : type == 'playlist' || type == 'watch'
            ? 'youtube'
            : 'reminder',
        'title': title,
        'body': body,
        'timeMillis':
            '${timeMillis is int ? timeMillis : DateTime.now().millisecondsSinceEpoch}',
        'notifId': '${notificationId is int ? notificationId : 0}',
      },
    ).query;
    appRouter.go('${AppRoutes.fullScreenReminder}?$query');
  }

  /// Navigates to the Planner screen in Day view, focused on the event's date.
  /// Called for both notification body-taps and Mark Done on planner events.
  Future<void> _openPlanner(Map<String, dynamic> data) async {
    if (!mounted) return;
    final taskId = data['task_id'] as int?;
    final timeMillis = data['time_millis'];
    final focusMs = timeMillis is int
        ? timeMillis
        : DateTime.now().millisecondsSinceEpoch;
    final query = taskId != null
        ? 'focusDateMs=$focusMs&highlightTaskId=$taskId'
        : 'focusDateMs=$focusMs';
    appRouter.go('${AppRoutes.planner}?$query');
  }

  /// Navigates to the Reminders screen and highlights the specific reminder.
  /// Called for both notification body-taps and Mark Done on standard reminders.
  Future<void> _openReminder(Map<String, dynamic> data) async {
    if (!mounted) return;
    final reminderId = data['reminder_id'];
    if (reminderId is int) {
      appRouter.go('${AppRoutes.reminders}?highlightId=$reminderId');
    } else {
      appRouter.go(AppRoutes.reminders);
    }
  }

  void _startForegroundSync() {
    _syncTimer?.cancel();
    _syncTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      unawaited(_expirePastReminders());
      unawaited(_syncAndRefresh(refreshProviders: false));
    });
  }

  Future<void> _expirePastReminders() async {
    final ids = await ref
        .read(databaseProvider)
        .reminderDao
        .expirePastStandardReminders();
    for (final id in ids) {
      await NotificationService.instance.cancelReminder(id);
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp.router(
      title: 'DIMI',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      routerConfig: appRouter,
    );
  }
}
