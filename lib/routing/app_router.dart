import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../screens/home/home_screen.dart';
import '../screens/splash/splash_screen.dart';
import '../screens/planner/planner_screen.dart';
import '../screens/todos/todos_screen.dart';
import '../screens/money/money_screen.dart';
import '../screens/reminders/reminders_screen.dart';
import '../screens/reminders/dimi_reminder_screen.dart';
import '../screens/settings/settings_screen.dart';
import '../screens/settings/update_screen.dart';
import '../screens/settings/help_support_screen.dart';
import '../screens/settings/feedback_screen.dart';
import '../screens/settings/privacy_policy_screen.dart';
import '../screens/settings/terms_screen.dart';
import '../screens/settings/about_screen.dart';
import '../screens/profile/profile_screen.dart';
import '../widgets/app_scaffold.dart';
import '../core/motion/dimi_motion.dart';
import '../core/motion/dimi_page_transition.dart';
import '../config/supabase_config.dart';
import '../screens/auth/login_screen.dart';
import '../features/youtube_playlist/data/mock_youtube_playlist.dart';
import '../features/youtube_playlist/models/youtube_playlist.dart';
import '../features/youtube_playlist/models/youtube_video.dart';
import '../features/youtube_playlist/models/youtube_player_queue.dart';
import '../features/youtube_playlist/screens/playlist_details_screen.dart';
import '../features/youtube_playlist/screens/video_details_screen.dart';
import '../features/circle/screens/circle_screen.dart';
import '../features/circle/screens/circle_profile_screen.dart';
import '../features/circle/screens/circle_search_screen.dart';
import '../features/circle/screens/circle_other_profile_screen.dart';

/// Route path constants.
abstract class AppRoutes {
  static const splash = '/splash';
  static const login = '/login';
  static const onboarding = '/onboarding';
  static const home = '/home';
  static const planner = '/planner';
  static const todos = '/todos';
  static const circle = '/circle';
  static const expense = '/expense';
  static const money = expense;
  static const legacyMoney = '/money';
  static const reminders = '/reminders';
  static const settings = '/settings';
  static const updates = '/settings/updates';
  static const helpSupport = '/settings/help';
  static const feedback = '/settings/feedback';
  static const privacyPolicy = '/settings/privacy';
  static const terms = '/settings/terms';
  static const about = '/settings/about';
  static const fullScreenReminder = '/notification-reminder';
  static const profile = '/profile';
  static const playlistDetails = '/youtube-playlist';
  static const videoDetails = '/youtube-playlist/video';
}

int _tabIndex(String location) {
  if (location.startsWith('/home')) return 0;
  if (location.startsWith('/todos')) return 1;
  if (location.startsWith('/circle')) return 2;
  if (location.startsWith('/planner')) return 3;
  if (location.startsWith('/expense') || location.startsWith('/money')) {
    return 4;
  }
  if (location.startsWith('/reminders')) return 5;
  return 0;
}

final GoRouter appRouter = GoRouter(
  initialLocation: AppRoutes.splash,
  refreshListenable: SupabaseAuthRefreshNotifier(SupabaseBootstrap.authChanges),
  onException: (context, state, router) {
    // supabase_flutter consumes this URI through its deep-link observer. If
    // the platform also forwards it to Flutter's route information parser,
    // keep it inside startup instead of exposing it as an app route.
    if (_isSupabaseCallback(state.uri)) {
      router.go(AppRoutes.splash);
    }
  },
  redirect: (context, state) async {
    final path = state.uri.path;

    if (_isSupabaseCallback(state.uri)) return AppRoutes.splash;

    // Alarms must remain actionable after sign-out because their data is
    // handled through the local reminder database.
    if (path == AppRoutes.fullScreenReminder) return null;

    // Splash never redirects itself.
    if (path == AppRoutes.splash) return null;

    // ── Offline mode: user tapped "Continue offline" ─────────────────────
    // Allow free navigation — no session required.
    if (SupabaseBootstrap.offlineMode) {
      // Keep them off the login screen once they've chosen offline.
      if (path == AppRoutes.login) return AppRoutes.home;
      return null;
    }

    // ── No Supabase configured (CI / offline-only build) ─────────────────
    if (!SupabaseConfig.isConfigured) {
      if (path == AppRoutes.login) return null;
      // Block until user picks an auth path (Google or offline).
      return AppRoutes.login;
    }

    // ── Supabase IS configured ───────────────────────────────────────────
    final hasSession = SupabaseBootstrap.client?.auth.currentSession != null;

    if (path == AppRoutes.login) {
      if (hasSession) return AppRoutes.home;
      return null;
    }

    // Block protected routes until session is started.
    return hasSession ? null : AppRoutes.login;
  },
  routes: [
    // Startup animation stays outside the main shell so the existing Home
    // screen and bottom navigation are reused unchanged after handoff.
    GoRoute(
      path: AppRoutes.splash,
      // The native launch screen already provides the handoff animation.
      // Avoid fading this route from transparent, which can reveal a white
      // platform frame before Flutter paints the splash canvas.
      pageBuilder: (context, state) =>
          NoTransitionPage(key: state.pageKey, child: const SplashScreen()),
    ),

    GoRoute(
      path: AppRoutes.login,
      pageBuilder: (context, state) => _fade(state, const LoginScreen()),
    ),

    // ── Main shell (bottom nav tabs 0–3) ──────────────────────────────────
    ShellRoute(
      builder: (context, state, child) =>
          AppScaffold(currentIndex: _tabIndex(state.uri.path), child: child),
      routes: [
        GoRoute(
          path: AppRoutes.home,
          pageBuilder: (ctx, state) => _fade(state, const HomeScreen()),
        ),
        GoRoute(
          path: AppRoutes.todos,
          pageBuilder: (ctx, state) => _fade(state, const TodosScreen()),
        ),
        GoRoute(
          path: AppRoutes.circle,
          pageBuilder: (ctx, state) => _fade(state, const CircleScreen()),
          routes: [
            GoRoute(
              path: 'profile',
              pageBuilder: (ctx, state) => _slide(
                state,
                state.extra is Map<String, dynamic>
                    ? CircleOtherProfileScreen(
                        profile: state.extra! as Map<String, dynamic>,
                      )
                    : const CircleProfileScreen(),
              ),
            ),
            GoRoute(
              path: 'search',
              pageBuilder: (ctx, state) =>
                  _slide(state, const CircleSearchScreen()),
            ),
          ],
        ),
        GoRoute(
          path: AppRoutes.planner,
          pageBuilder: (ctx, state) {
            final ms = int.tryParse(
              state.uri.queryParameters['focusDateMs'] ?? '',
            );
            final focusDate = ms != null
                ? DateTime.fromMillisecondsSinceEpoch(ms)
                : null;
            final highlightTaskId = int.tryParse(
              state.uri.queryParameters['highlightTaskId'] ?? '',
            );
            return _fade(
              state,
              PlannerScreen(
                focusDate: focusDate,
                highlightTaskId: highlightTaskId,
              ),
            );
          },
        ),
        GoRoute(
          path: AppRoutes.money,
          pageBuilder: (ctx, state) => _fade(state, const MoneyScreen()),
        ),
        GoRoute(
          path: AppRoutes.legacyMoney,
          pageBuilder: (ctx, state) => _fade(state, const MoneyScreen()),
        ),
        GoRoute(
          path: AppRoutes.reminders,
          pageBuilder: (ctx, state) {
            final highlightId = int.tryParse(
              state.uri.queryParameters['highlightId'] ?? '',
            );
            return _fade(state, RemindersScreen(highlightId: highlightId));
          },
        ),
      ],
    ),

    GoRoute(
      path: AppRoutes.profile,
      pageBuilder: (context, state) => _fade(state, const ProfileScreen()),
    ),

    GoRoute(
      path: AppRoutes.playlistDetails,
      pageBuilder: (context, state) => _slide(
        state,
        state.extra is YouTubePlaylist
            ? PlaylistDetailsScreen(
                playlist: state.extra! as YouTubePlaylist,
                initialFilter:
                    state.uri.queryParameters['filter'] == 'unwatched' ? 2 : 0,
              )
            : (state.uri.queryParameters['playlistId'] == null
                  ? PlaylistDetailsScreen(playlist: mockYouTubePlaylist)
                  : LocalPlaylistDetailsScreen(
                      playlistId: state.uri.queryParameters['playlistId']!,
                      initialFilter:
                          state.uri.queryParameters['filter'] == 'unwatched'
                          ? 2
                          : 0,
                    )),
      ),
    ),
    GoRoute(
      path: AppRoutes.videoDetails,
      pageBuilder: (context, state) => CustomTransitionPage<void>(
        key: state.pageKey,
        child: state.extra is YouTubePlayerQueue
            ? VideoDetailsScreen(
                video: (state.extra! as YouTubePlayerQueue)
                    .videos[(state.extra! as YouTubePlayerQueue).initialIndex],
                queue: state.extra! as YouTubePlayerQueue,
              )
            : VideoDetailsScreen(
                video: state.extra is YouTubeVideo
                    ? state.extra! as YouTubeVideo
                    : mockYouTubePlaylist.currentVideo,
              ),
        transitionDuration: DimiMotion.smooth,
        reverseTransitionDuration: DimiMotion.smooth,
        transitionsBuilder: (context, animation, secondaryAnimation, child) {
          final smooth = CurvedAnimation(
            parent: animation,
            curve: Curves.easeOutCubic,
            reverseCurve: Curves.easeInCubic,
          );
          return FadeTransition(
            opacity: smooth,
            child: ScaleTransition(
              scale: Tween<double>(begin: .94, end: 1).animate(smooth),
              child: child,
            ),
          );
        },
      ),
    ),

    // ── Settings — pushed on top (no bottom nav) ──────────────────────────
    GoRoute(
      path: AppRoutes.settings,
      pageBuilder: (ctx, state) => _slide(state, const SettingsScreen()),
    ),

    // ── Settings sub-screens ──────────────────────────────────────────────
    GoRoute(
      path: AppRoutes.updates,
      pageBuilder: (ctx, state) => _slide(state, const UpdateScreen()),
    ),
    GoRoute(
      path: AppRoutes.helpSupport,
      pageBuilder: (ctx, state) => _slide(state, const HelpSupportScreen()),
    ),
    GoRoute(
      path: AppRoutes.feedback,
      pageBuilder: (ctx, state) => _slide(state, const FeedbackScreen()),
    ),
    GoRoute(
      path: AppRoutes.privacyPolicy,
      pageBuilder: (ctx, state) => _slide(state, const PrivacyPolicyScreen()),
    ),
    GoRoute(
      path: AppRoutes.terms,
      pageBuilder: (ctx, state) => _slide(state, const TermsScreen()),
    ),
    GoRoute(
      path: AppRoutes.about,
      pageBuilder: (ctx, state) => _slide(state, const AboutScreen()),
    ),

    GoRoute(
      path: AppRoutes.fullScreenReminder,
      pageBuilder: (ctx, state) {
        final query = state.uri.queryParameters;
        final kind = switch (query['kind']) {
          'planner' => DimiNotificationKind.planner,
          'youtube' => DimiNotificationKind.youtube,
          _ => DimiNotificationKind.reminder,
        };
        return _fade(
          state,
          DimiReminderScreen(
            reminderId: int.tryParse(query['reminderId'] ?? '') ?? 0,
            accountId: int.tryParse(query['accountId'] ?? '') ?? 0,
            title: query['title'] ?? 'Reminder',
            body: query['body'] ?? '',
            scheduledTime: DateTime.fromMillisecondsSinceEpoch(
              int.tryParse(query['timeMillis'] ?? '') ??
                  DateTime.now().millisecondsSinceEpoch,
            ),
            notifId: int.tryParse(query['notifId'] ?? '') ?? 0,
            kind: kind,
            taskId: int.tryParse(query['taskId'] ?? ''),
            playlistId: int.tryParse(query['playlistId'] ?? ''),
            channel: query['channel'] ?? '',
            note: query['note'] ?? '',
            startTime: query['startTime'] ?? '',
            endTime: query['endTime'] ?? '',
            durationMinutes: int.tryParse(query['durationMinutes'] ?? '') ?? 0,
            playlistProgress:
                int.tryParse(query['playlistProgress'] ?? '') ?? 0,
            videosWatched: int.tryParse(query['videosWatched'] ?? '') ?? 0,
            videosTotal: int.tryParse(query['videosTotal'] ?? '') ?? 0,
            thumbnailUrl: query['thumbnailUrl'] ?? '',
          ),
        );
      },
    ),
  ],
);

bool _isSupabaseCallback(Uri uri) =>
    uri.scheme == 'com.dimi.dimi' || uri.path == '/login-callback';

CustomTransitionPage<void> _fade(GoRouterState state, Widget child) {
  return CustomTransitionPage<void>(
    key: state.pageKey,
    child: child,
    transitionDuration: DimiMotion.normal,
    transitionsBuilder: dimiPageTransition,
  );
}

CustomTransitionPage<void> _slide(GoRouterState state, Widget child) {
  return CustomTransitionPage<void>(
    key: state.pageKey,
    child: child,
    transitionDuration: DimiMotion.smooth,
    transitionsBuilder: (_, animation, _, child) {
      final tween = Tween(
        begin: const Offset(1.0, 0.0),
        end: Offset.zero,
      ).chain(CurveTween(curve: Curves.easeOutCubic));
      return SlideTransition(position: animation.drive(tween), child: child);
    },
  );
}
