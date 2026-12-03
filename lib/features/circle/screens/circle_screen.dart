import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/motion/dimi_motion.dart';
import '../../../providers/database_provider.dart';
import '../../../services/sync_service.dart';
import '../../../theme/app_theme.dart';
import '../../../utils/time_format.dart';
import '../../../providers/local_account_provider.dart';
import '../../../providers/profile_providers.dart';
import '../../../widgets/dimi_activity_heatmap.dart';
import '../../../widgets/pill_segmented_control.dart';
import '../../../widgets/dimi_action_dialog.dart';
import '../data/circle_repository.dart';
import '../providers.dart';
import '../widgets/circle_social_links.dart';

// â”€â”€ Shared design tokens â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

const _kCardRadius = 20.0;

BoxDecoration _cardDecoration() => BoxDecoration(
  color: AppColors.surface,
  borderRadius: BorderRadius.circular(_kCardRadius),
  border: Border.all(color: AppColors.divider),
  boxShadow: [
    BoxShadow(
      color: Colors.black.withValues(alpha: .04),
      blurRadius: 8,
      offset: const Offset(0, 2),
    ),
  ],
);

// â”€â”€ Feed state â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

sealed class _FeedState {}

class _FeedLoading extends _FeedState {}

class _FeedReady extends _FeedState {
  _FeedReady(this.users);
  final List<_FeedUser> users;
}

class _FeedError extends _FeedState {
  _FeedError(this.error, this.cachedUsers);
  final Object error;
  final List<_FeedUser> cachedUsers;
}

class _FeedUser {
  _FeedUser({required this.profile, required this.allRows});
  final Map<String, dynamic> profile;
  final List<Map<String, dynamic>> allRows;
  String? get userId => profile['user_id']?.toString();
}

int? _feedActivityTimestamp(dynamic value) {
  if (value is DateTime) return value.millisecondsSinceEpoch;
  if (value is num) return value.toInt();
  return value == null
      ? null
      : DateTime.tryParse(value.toString())?.millisecondsSinceEpoch;
}

List<_FeedUser> _groupFeedRows(List<Map<String, dynamic>> rows) {
  final byUser = <String, _FeedUser>{};
  for (final row in rows) {
    final id = row['user_id']?.toString();
    if (id == null || id.isEmpty) continue;
    final existing = byUser[id];
    if (existing == null) {
      byUser[id] = _FeedUser(profile: row, allRows: [row]);
    } else {
      existing.allRows.add(row);
      final existingAt = _feedActivityTimestamp(
        existing.profile['activity_at'],
      );
      final rowAt = _feedActivityTimestamp(row['activity_at']);
      if (rowAt != null && (existingAt == null || rowAt > existingAt)) {
        byUser[id] = _FeedUser(profile: row, allRows: existing.allRows);
      }
    }
  }
  final users = byUser.values.toList();
  users.sort((a, b) {
    final ta = _feedActivityTimestamp(a.profile['activity_at']);
    final tb = _feedActivityTimestamp(b.profile['activity_at']);
    if (ta == null && tb == null) return 0;
    if (ta == null) return 1;
    if (tb == null) return -1;
    return tb.compareTo(ta);
  });
  return users;
}

// â”€â”€ Screen â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

class CircleScreen extends ConsumerStatefulWidget {
  const CircleScreen({super.key});
  @override
  ConsumerState<CircleScreen> createState() => _CircleScreenState();
}

class _CircleScreenState extends ConsumerState<CircleScreen>
    with AutomaticKeepAliveClientMixin, WidgetsBindingObserver {
  _FeedState _feedState = _FeedLoading();
  Future<void>? _loadOperation;
  Timer? _requestRefreshTimer;
  Timer? _notificationDebounce;
  Timer? _feedRefreshDebounce;
  RealtimeChannel? _requestRealtimeChannel;
  RealtimeChannel? _feedRealtimeChannel;
  String? _requestRealtimeUid;
  String? _feedRealtimeUid;
  Timer? _searchDebounce;
  final _inlineSearchController = TextEditingController();
  final _inlineSearchFocus = FocusNode();
  List<Map<String, dynamic>> _inlineSearchResults = const [];
  final Set<String> _inlineActionInProgress = {};
  bool _searchExpanded = false;
  bool _inlineSearching = false;
  bool _inlineSearchOffline = false;
  String? _inlineSearchError;
  int _inlineSearchGeneration = 0;
  int? _lastAccountId;
  int _feedGeneration = 0;
  final PageController _circlePages = PageController();
  int _selectedCircleTab = 0;
  String _feedSearchQuery = '';

  @override
  bool get wantKeepAlive => true;

  CircleRepository get _repo => ref.read(circleRepositoryProvider);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadFeed());
    _requestRefreshTimer = Timer.periodic(const Duration(seconds: 20), (_) {
      if (!mounted) return;
      _bindRequestRealtime();
      ref.invalidate(circleRequestsProvider(false));
      ref.invalidate(circleRequestsProvider(true));
      ref.invalidate(circleUnreadCountProvider);
      unawaited(_repo.notifications());
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _bindRequestRealtime());
    WidgetsBinding.instance.addPostFrameCallback((_) => _bindFeedRealtime());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _bindFeedRealtime();
      _loadFeed(silent: true);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _requestRefreshTimer?.cancel();
    _notificationDebounce?.cancel();
    _feedRefreshDebounce?.cancel();
    final oldChannel = _requestRealtimeChannel;
    _requestRealtimeChannel = null;
    if (oldChannel != null) {
      unawaited(_repo.client?.removeChannel(oldChannel).then<void>((_) {}));
    }
    final oldFeedChannel = _feedRealtimeChannel;
    _feedRealtimeChannel = null;
    if (oldFeedChannel != null) {
      unawaited(_repo.client?.removeChannel(oldFeedChannel).then<void>((_) {}));
    }
    _searchDebounce?.cancel();
    _inlineSearchController.dispose();
    _inlineSearchFocus.dispose();
    _circlePages.dispose();
    super.dispose();
  }

  // â”€â”€ Load logic â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

  Future<void> _loadFeed({bool silent = false}) {
    final existing = _loadOperation;
    if (existing != null) return existing;
    final generation = _feedGeneration;
    late final Future<void> tracked;
    tracked = _doLoadFeed(silent: silent, generation: generation).whenComplete(
      () {
        if (identical(_loadOperation, tracked)) _loadOperation = null;
      },
    );
    _loadOperation = tracked;
    return tracked;
  }

  Future<void> _doLoadFeed({
    required int generation,
    bool silent = false,
  }) async {
    if (!mounted || generation != _feedGeneration) return;
    if (!silent) setState(() => _feedState = _FeedLoading());

    final repo = _repo;
    try {
      await repo.publishLocalSummaryIfEnabled();
      await repo.syncPending();
    } catch (_) {
      // Keep the locally cached Circle feed available offline.
    }
    if (!mounted || generation != _feedGeneration) return;

    final cached = await repo.cachedFeed();
    if (!mounted || generation != _feedGeneration) return;

    final uid = repo.userId;
    final cachedFriendRows = uid == null
        ? cached
        : cached.where((r) => r['user_id']?.toString() != uid).toList();
    final cachedUsers = _groupFeedRows(cachedFriendRows);

    if (cachedUsers.isNotEmpty && _feedState is _FeedLoading) {
      setState(() => _feedState = _FeedReady(cachedUsers));
    }

    try {
      final liveRows = await repo.feed();
      if (!mounted || generation != _feedGeneration) return;
      // Render the authenticated RPC result directly. Reading the local cache
      // again here could put a stale empty summary back over fresh friend data.
      final liveFriendRows = uid == null
          ? liveRows
          : liveRows.where((r) => r['user_id']?.toString() != uid).toList();
      setState(() => _feedState = _FeedReady(_groupFeedRows(liveFriendRows)));
    } catch (e) {
      if (!mounted || generation != _feedGeneration) return;
      setState(() => _feedState = _FeedError(e, cachedUsers));
    }
  }

  /// Full reset â€” called on account switch or manual retry.
  void _clearAndReload() {
    if (!mounted) return;
    _feedGeneration++;
    _loadOperation = null;
    // Invalidate the profile provider so the new account's data loads fresh.
    ref.invalidate(circleMyProfileProvider);
    ref.invalidate(circleFriendsProvider);
    setState(() => _feedState = _FeedLoading());
    _loadFeed();
  }

  Future<void> _refreshCircleAndRetrySync() async {
    final db = ref.read(databaseProvider);
    Object? syncError;
    try {
      // A manual pull is an explicit retry request: make queued, failed, and
      // interrupted rows immediately eligible before draining the outbox.
      await db.syncOutboxDao.retryUnresolved(db.activeAccountId);
      await SyncService(db).syncNow();
    } catch (error, stackTrace) {
      syncError = error;
      debugPrint('[DIMI sync] Circle pull-to-refresh failed: $error');
      debugPrintStack(stackTrace: stackTrace);
    }

    if (!mounted) return;
    _clearAndReload();
    final load = _loadOperation;
    if (load != null) await load;
    if (!mounted) return;

    final unresolved = await db.syncOutboxDao.unresolvedForAccount(
      db.activeAccountId,
    );
    if ((unresolved.isNotEmpty || syncError != null) && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Some changes are still waiting to sync. Check Settings → Data & Sync → Sync status.',
          ),
        ),
      );
    }
  }

  void _openProfileSheet() {
    context.push('/circle/profile').then((_) {
      if (mounted) _clearAndReload();
    });
  }

  void _toggleInlineSearch() {
    if (_searchExpanded) {
      _searchDebounce?.cancel();
      _inlineSearchGeneration++;
      _inlineSearchController.clear();
      _inlineSearchFocus.unfocus();
      setState(() {
        _searchExpanded = false;
        _inlineSearching = false;
        _inlineSearchOffline = false;
        _inlineSearchError = null;
        _inlineSearchResults = const [];
        _feedSearchQuery = '';
      });
      return;
    }
    setState(() => _searchExpanded = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _searchExpanded) _inlineSearchFocus.requestFocus();
    });
  }

  void _onInlineSearchChanged(String value) {
    _searchDebounce?.cancel();
    final generation = ++_inlineSearchGeneration;
    final query = value.trim().replaceFirst(RegExp(r'^@'), '').toLowerCase();
    setState(() => _feedSearchQuery = query);
    if (query.length < 4) {
      setState(() {
        _inlineSearching = false;
        _inlineSearchOffline = false;
        _inlineSearchError = null;
        _inlineSearchResults = const [];
      });
      return;
    }
    setState(() {
      _inlineSearching = true;
      _inlineSearchOffline = false;
      _inlineSearchError = null;
    });
    _searchDebounce = Timer(const Duration(milliseconds: 300), () async {
      try {
        final result = await _repo.searchWithStatus(query);
        if (!mounted || generation != _inlineSearchGeneration) return;
        setState(() {
          _inlineSearchResults = result.users;
          _inlineSearchOffline = result.offline;
          _inlineSearching = false;
        });
      } catch (error) {
        if (!mounted || generation != _inlineSearchGeneration) return;
        setState(() {
          _inlineSearching = false;
          _inlineSearchError = error.toString();
        });
      }
    });
  }

  Future<void> _actOnInlineSearchResult(Map<String, dynamic> user) async {
    final target = user['user_id']?.toString() ?? '';
    if (target.isEmpty || _inlineActionInProgress.contains(target)) return;
    final state = user['circle_state']?.toString() ?? 'add';
    setState(() {
      _inlineActionInProgress.add(target);
      if (state == 'add') {
        _setInlineResultState(target, 'requested');
      } else if (state == 'received') {
        _setInlineResultState(target, 'friend');
      } else if (state == 'requested') {
        _setInlineResultState(target, 'add');
      }
    });
    try {
      if (state == 'add') {
        await _repo.sendRequest(target);
      } else if (state == 'received') {
        final requests = await _repo.requests(sent: false);
        final request = requests.firstWhere(
          (row) =>
              (row['user_id'] ?? row['other_user_id'])?.toString() == target,
          orElse: () => const {},
        );
        final id = request['id']?.toString();
        if (id == null) {
          throw const CircleException('Request is no longer available.');
        }
        await _repo.decideRequest(id, accept: true);
      } else if (state == 'requested') {
        final requests = await _repo.requests(sent: true);
        final request = requests.firstWhere(
          (row) =>
              (row['user_id'] ?? row['other_user_id'])?.toString() == target,
          orElse: () => const {},
        );
        final id = request['id']?.toString();
        if (id == null) {
          throw const CircleException('Request is no longer available.');
        }
        await _repo.cancelRequest(id);
      }
      ref.invalidate(circleRequestsProvider(false));
      ref.invalidate(circleRequestsProvider(true));
      _clearAndReload();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _setInlineResultState(target, state);
        _inlineSearchError = error.toString();
      });
    } finally {
      if (mounted) {
        setState(() => _inlineActionInProgress.remove(target));
      }
    }
  }

  void _setInlineResultState(String target, String state) {
    _inlineSearchResults = [
      for (final row in _inlineSearchResults)
        if (row['user_id']?.toString() == target)
          {...row, 'circle_state': state}
        else
          row,
    ];
  }

  Future<void> _openInlineProfile(Map<String, dynamic> user) async {
    await context.push('/circle/profile', extra: user);
    if (!mounted) return;
    _clearAndReload();
    final query = _inlineSearchController.text.trim();
    if (query.length >= 4) _onInlineSearchChanged(query);
  }

  void _openRequestsSheet() {
    unawaited(
      _repo.markAllNotificationsRead().whenComplete(() {
        if (mounted) ref.invalidate(circleUnreadCountProvider);
      }),
    );
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) =>
          _CircleRequestsSheet(repo: _repo, onAccepted: _clearAndReload),
    );
  }

  void _bindRequestRealtime() {
    final repo = _repo;
    final api = repo.client;
    final uid = repo.userId;
    if (api == null || uid == null || uid == _requestRealtimeUid) return;
    final oldChannel = _requestRealtimeChannel;
    if (oldChannel != null) {
      unawaited(api.removeChannel(oldChannel).then<void>((_) {}));
    }
    _requestRealtimeUid = uid;
    void changed(PostgresChangePayload _) {
      if (!mounted || repo.userId != uid) return;
      ref.invalidate(circleRequestsProvider(false));
      ref.invalidate(circleRequestsProvider(true));
      ref.invalidate(circleUnreadCountProvider);
      _loadFeed(silent: true);
    }

    void notificationAdded(PostgresChangePayload payload) {
      changed(payload);
      _notificationDebounce?.cancel();
      _notificationDebounce = Timer(const Duration(milliseconds: 350), () {
        if (mounted && repo.userId == uid) unawaited(repo.notifications());
      });
    }

    _requestRealtimeChannel = api
        .channel('circle-requests-$uid')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'circle_friend_requests',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'receiver_id',
            value: uid,
          ),
          callback: changed,
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'circle_friend_requests',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'sender_id',
            value: uid,
          ),
          callback: changed,
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'circle_notifications',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'recipient_id',
            value: uid,
          ),
          callback: notificationAdded,
        )
        .subscribe();
  }

  void _bindFeedRealtime() {
    final repo = _repo;
    final api = repo.client;
    final uid = repo.userId;
    if (api == null || uid == null || uid == _feedRealtimeUid) return;
    final oldChannel = _feedRealtimeChannel;
    if (oldChannel != null) {
      unawaited(api.removeChannel(oldChannel).then<void>((_) {}));
    }
    _feedRealtimeUid = uid;
    _feedRealtimeChannel = api
        .channel(
          'circle-feed:$uid',
          opts: const RealtimeChannelConfig(private: true),
        )
        .onBroadcast(
          event: 'circle_feed_changed',
          callback: (_) {
            if (!mounted || repo.userId != uid) return;
            _feedRefreshDebounce?.cancel();
            _feedRefreshDebounce = Timer(const Duration(milliseconds: 180), () {
              if (mounted && repo.userId == uid) {
                unawaited(_refreshFeedAfterCurrentLoad(uid));
              }
            });
          },
        )
        .subscribe((status, _) {
          if (status == RealtimeSubscribeStatus.subscribed &&
              mounted &&
              repo.userId == uid) {
            // A fresh RPC snapshot after each (re)join reconciles any updates
            // missed while the app was backgrounded or offline.
            _loadFeed(silent: true);
          }
        });
  }

  Future<void> _refreshFeedAfterCurrentLoad(String uid) async {
    final inFlight = _loadOperation;
    if (inFlight != null) {
      try {
        await inFlight;
      } catch (_) {
        // The next snapshot below is also the recovery attempt.
      }
    }
    if (mounted && _repo.userId == uid) await _loadFeed(silent: true);
  }

  // â”€â”€ Build â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

  @override
  Widget build(BuildContext context) {
    super.build(context);

    // Account switch detection â€” invalidate all Circle state.
    ref.listen<AsyncValue<int>>(activeAccountIdProvider, (prev, next) {
      final prevId = prev?.valueOrNull;
      final nextId = next.valueOrNull;
      if (nextId != null && prevId != nextId) {
        _lastAccountId = nextId;
        _searchDebounce?.cancel();
        _inlineSearchGeneration++;
        _inlineSearchController.clear();
        _inlineSearchFocus.unfocus();
        _clearAndReload();
        _requestRealtimeUid = null;
        _feedRealtimeUid = null;
        _bindRequestRealtime();
        _bindFeedRealtime();
        setState(() {
          _searchExpanded = false;
          _inlineSearching = false;
          _inlineSearchOffline = false;
          _inlineSearchError = null;
          _inlineSearchResults = const [];
          _feedSearchQuery = '';
        });
      }
    });

    // Also guard on first build â€” seed _lastAccountId.
    final accountAsync = ref.watch(activeAccountIdProvider);
    final currentAccountId = accountAsync.valueOrNull;
    if (currentAccountId != null && _lastAccountId == null) {
      _lastAccountId = currentAccountId;
    }

    final homeProfilePhoto = ref.watch(profileProvider).valueOrNull?.photoPath;
    final pendingRequests = ref.watch(circleRequestsProvider(false));
    final circleFriends = ref.watch(circleFriendsProvider);
    final unreadCircleNotifications = ref.watch(circleUnreadCountProvider);
    // Use the same local profile photo source as Home so the header avatar
    // remains identical when switching between the two tabs.
    final avatarUrl =
        homeProfilePhoto != null && homeProfilePhoto.startsWith('http')
        ? homeProfilePhoto
        : null;

    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        bottom: false,
        child: Stack(
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _CircleHeader(
                  avatarUrl: avatarUrl,
                  onProfileTap: _openProfileSheet,
                  onRequestsTap: _openRequestsSheet,
                  onSearchTap: _toggleInlineSearch,
                  requestCount: unreadCircleNotifications.valueOrNull ?? 0,
                  requestDotFallback:
                      unreadCircleNotifications.valueOrNull == null &&
                      (pendingRequests.valueOrNull?.isNotEmpty ?? false),
                  searchExpanded: _searchExpanded,
                  searchController: _inlineSearchController,
                  searchFocusNode: _inlineSearchFocus,
                  onSearchChanged: _onInlineSearchChanged,
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                  child: PillSegmentedControl(
                    options: const ['Feed', 'Leaderboard', 'Friends'],
                    selected: _selectedCircleTab,
                    pageController: _circlePages,
                    onSelected: (index) => _circlePages.animateToPage(
                      index,
                      duration: DimiMotion.smooth,
                      curve: DimiMotion.transitionCurve,
                    ),
                  ),
                ),
                Expanded(
                  child: PillTabContent(
                    controller: _circlePages,
                    onPageChanged: (index) {
                      if (_selectedCircleTab == index) return;
                      setState(() => _selectedCircleTab = index);
                    },
                    children: [
                      _buildCircleFeedPage(),
                      _buildLeaderboardPage(),
                      _buildFriendsPage(circleFriends),
                    ],
                  ),
                ),
              ],
            ),
            if (_searchExpanded &&
                _inlineSearchController.text.trim().isNotEmpty)
              Positioned(
                top: 72,
                left: 16,
                right: 16,
                child: _InlineSearchResultsPanel(
                  query: _inlineSearchController.text,
                  results: _inlineSearchResults,
                  feedMatches: _matchingFeedUsers(),
                  searching: _inlineSearching,
                  offline: _inlineSearchOffline,
                  error: _inlineSearchError,
                  actionInProgress: _inlineActionInProgress,
                  onRetry: () =>
                      _onInlineSearchChanged(_inlineSearchController.text),
                  onOpenProfile: _openInlineProfile,
                  onOpenFeedProfile: (user) => context.push(
                    '/circle/profile',
                    extra: {...user.profile, 'circle_state': 'friend'},
                  ),
                  onAction: _actOnInlineSearchResult,
                ),
              ),
          ],
        ),
      ),
    );
  }

  List<_FeedUser> _leaderboardUsers() {
    final users = switch (_feedState) {
      _FeedReady(:final users) => users,
      _FeedError(:final cachedUsers) => cachedUsers,
      _ => const <_FeedUser>[],
    };
    final ranked =
        users
            .where((user) => _isTruthy(user.profile['share_progress']))
            .toList()
          ..sort((a, b) {
            final points = _leaderboardPoints(b)
                .compareTo(_leaderboardPoints(a));
            if (points != 0) return points;
            return (b.profile['streak_days'] as int? ?? 0).compareTo(
              a.profile['streak_days'] as int? ?? 0,
            );
          });
    return ranked;
  }

  int _leaderboardPoints(_FeedUser user) => user.allRows.fold<int>(
    0,
    (sum, row) => sum + ((row['completed_tasks'] as num?)?.toInt() ?? 0),
  );

  List<_FeedUser> _matchingFeedUsers() {
    final query = _feedSearchQuery;
    if (query.isEmpty) return const [];
    final users = switch (_feedState) {
      _FeedReady(:final users) => users,
      _FeedError(:final cachedUsers) => cachedUsers,
      _ => const <_FeedUser>[],
    };
    return users
        .where((user) {
          final name =
              user.profile['display_name']?.toString().toLowerCase() ?? '';
          final username =
              user.profile['username']?.toString().toLowerCase() ?? '';
          return name.contains(query) || username.contains(query);
        })
        .take(4)
        .toList();
  }

  List<_FeedUser> _filterFeedUsers(List<_FeedUser> users) {
    final query = _feedSearchQuery;
    if (query.isEmpty) return users;
    return users.where((user) {
      final name = user.profile['display_name']?.toString().toLowerCase() ?? '';
      final username = user.profile['username']?.toString().toLowerCase() ?? '';
      return name.contains(query) || username.contains(query);
    }).toList();
  }

  Widget _buildCircleFeedPage() => RefreshIndicator(
    color: AppColors.accent,
    onRefresh: _refreshCircleAndRetrySync,
    child: ScrollConfiguration(
      behavior: const MaterialScrollBehavior().copyWith(overscroll: false),
      child: CustomScrollView(
        key: const PageStorageKey('circle-feed-page'),
        physics: const AlwaysScrollableScrollPhysics(
          parent: ClampingScrollPhysics(),
        ),
        slivers: [
          _buildFeedSliver(),
          const SliverToBoxAdapter(child: SizedBox(height: 24)),
        ],
      ),
    ),
  );

  Widget _buildLeaderboardPage() => ListView(
    key: const PageStorageKey('circle-leaderboard-page'),
    physics: const AlwaysScrollableScrollPhysics(
      parent: ClampingScrollPhysics(),
    ),
    padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
    children: [
      _LeaderboardCard(
        users: _leaderboardUsers(),
        pointsOf: _leaderboardPoints,
      ),
    ],
  );

  Widget _buildFriendsPage(AsyncValue<List<Map<String, dynamic>>> friends) {
    return friends.when(
      loading: () => const Center(
        child: CircularProgressIndicator(color: AppColors.accent),
      ),
      error: (_, _) => Center(
        child: TextButton.icon(
          onPressed: () => ref.invalidate(circleFriendsProvider),
          icon: const Icon(Icons.refresh_rounded),
          label: const Text('Could not load friends. Retry'),
        ),
      ),
      data: (rows) {
        final sorted = [...rows]
          ..sort((a, b) {
            String name(Map<String, dynamic> row) {
              final display = row['display_name']?.toString().trim() ?? '';
              final username = row['username']?.toString().trim() ?? '';
              return (display.isNotEmpty ? display : username).toLowerCase();
            }

            return name(a).compareTo(name(b));
          });
        if (sorted.isEmpty) {
          return ListView(
            key: const PageStorageKey('circle-friends-page'),
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.all(24),
            children: const [
              SizedBox(height: 70),
              Icon(
                Icons.people_outline_rounded,
                size: 42,
                color: AppColors.textSecondary,
              ),
              SizedBox(height: 12),
              Center(
                child: Text(
                  'Your friends will appear here.',
                  textAlign: TextAlign.center,
                ),
              ),
            ],
          );
        }
        return ListView.separated(
          key: const PageStorageKey('circle-friends-page'),
          physics: const AlwaysScrollableScrollPhysics(
            parent: ClampingScrollPhysics(),
          ),
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
          itemCount: sorted.length,
          separatorBuilder: (_, _) => const SizedBox(height: 8),
          itemBuilder: (context, index) => _CircleFriendRow(
            profile: sorted[index],
            onTap: () => context.push(
              '/circle/profile',
              extra: {...sorted[index], 'circle_state': 'friend'},
            ),
          ),
        );
      },
    );
  }

  Widget _buildFeedSliver() {
    final state = _feedState;

    if (state is _FeedLoading) {
      return const SliverPadding(
        padding: EdgeInsets.fromLTRB(16, 12, 16, 0),
        sliver: SliverToBoxAdapter(child: _FeedLoadingSlot()),
      );
    }

    if (state is _FeedError) {
      final visibleUsers = _filterFeedUsers(state.cachedUsers);
      if (visibleUsers.isNotEmpty) {
        return SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          sliver: SliverList(
            delegate: SliverChildBuilderDelegate((ctx, i) {
              if (i == 0) {
                return Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: _NetworkBanner(
                    message: state.error.toString(),
                    onDismiss: _clearAndReload,
                  ),
                );
              }
              final user = visibleUsers[i - 1];
              return Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: _FriendCard(
                  key: ValueKey(user.userId),
                  feedUser: user,
                  repo: _repo,
                  onRemoved: _clearAndReload,
                ),
              );
            }, childCount: 1 + visibleUsers.length),
          ),
        );
      }
      return SliverPadding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
        sliver: SliverToBoxAdapter(
          child: _FeedErrorState(error: state.error, onRetry: _clearAndReload),
        ),
      );
    }

    if (state is _FeedReady) {
      final visibleUsers = _filterFeedUsers(state.users);
      if (visibleUsers.isEmpty) {
        return const SliverPadding(
          padding: EdgeInsets.fromLTRB(16, 12, 16, 0),
          sliver: SliverToBoxAdapter(child: _FeedEmptyState()),
        );
      }
      return SliverPadding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
        sliver: SliverList(
          delegate: SliverChildBuilderDelegate((ctx, i) {
            final user = visibleUsers[i];
            return Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: _FriendCard(
                key: ValueKey(user.userId),
                feedUser: user,
                repo: _repo,
                onRemoved: _clearAndReload,
              ),
            );
          }, childCount: visibleUsers.length),
        ),
      );
    }

    return const SliverToBoxAdapter(child: SizedBox.shrink());
  }
}

// â”€â”€ Search Bar Card â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

// â”€â”€ Header â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

class _CircleHeader extends StatelessWidget {
  const _CircleHeader({
    required this.avatarUrl,
    required this.onProfileTap,
    required this.onRequestsTap,
    required this.onSearchTap,
    required this.requestCount,
    required this.requestDotFallback,
    required this.searchExpanded,
    required this.searchController,
    required this.searchFocusNode,
    required this.onSearchChanged,
  });

  final String? avatarUrl;
  final VoidCallback onProfileTap;
  final VoidCallback onRequestsTap;
  final VoidCallback onSearchTap;
  final int requestCount;
  final bool requestDotFallback;
  final bool searchExpanded;
  final TextEditingController searchController;
  final FocusNode searchFocusNode;
  final ValueChanged<String> onSearchChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: AppColors.background,
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 10),
      child: Row(
        children: [
          Expanded(
            child: AnimatedSwitcher(
              duration: DimiMotion.smooth,
              reverseDuration: DimiMotion.smooth,
              switchInCurve: DimiMotion.transitionCurve,
              switchOutCurve: DimiMotion.transitionCurve,
              transitionBuilder: (child, animation) => FadeTransition(
                opacity: animation,
                child: SlideTransition(
                  position: Tween<Offset>(
                    begin: const Offset(.035, 0),
                    end: Offset.zero,
                  ).animate(animation),
                  child: ScaleTransition(
                    scale: Tween<double>(
                      begin: .985,
                      end: 1,
                    ).animate(animation),
                    child: child,
                  ),
                ),
              ),
              child: searchExpanded
                  ? SizedBox(
                      key: const ValueKey('circle-search-field'),
                      height: 46,
                      child: TextField(
                        controller: searchController,
                        focusNode: searchFocusNode,
                        autofocus: true,
                        onChanged: onSearchChanged,
                        textInputAction: TextInputAction.search,
                        style: const TextStyle(fontSize: 14),
                        decoration: InputDecoration(
                          hintText: 'Find in feed or search accounts',
                          hintStyle: const TextStyle(fontSize: 13),
                          prefixIcon: const Icon(
                            Icons.search_rounded,
                            size: 21,
                          ),
                          suffixIcon: IconButton(
                            tooltip: 'Close search',
                            onPressed: onSearchTap,
                            icon: const Icon(Icons.close_rounded),
                          ),
                          filled: true,
                          fillColor: AppColors.surface,
                          contentPadding: const EdgeInsets.symmetric(
                            vertical: 10,
                          ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(24),
                            borderSide: const BorderSide(
                              color: AppColors.accent,
                            ),
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(24),
                            borderSide: const BorderSide(
                              color: AppColors.accent,
                            ),
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(24),
                            borderSide: const BorderSide(
                              color: AppColors.accent,
                              width: 1.5,
                            ),
                          ),
                        ),
                      ),
                    )
                  : const Row(
                      key: ValueKey('circle-title'),
                      children: [
                        Icon(
                          Icons.groups_rounded,
                          color: AppColors.accent,
                          size: 28,
                        ),
                        SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Circle',
                                style: TextStyle(
                                  fontSize: 20,
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.textPrimary,
                                ),
                              ),
                              Text(
                                'Grow together on DIMI.',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: AppColors.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
            ),
          ),
          AnimatedContainer(
            width: searchExpanded ? 0 : 44,
            duration: DimiMotion.smooth,
            curve: DimiMotion.transitionCurve,
            child: IgnorePointer(
              ignoring: searchExpanded,
              child: AnimatedOpacity(
                opacity: searchExpanded ? 0 : 1,
                duration: DimiMotion.fast,
                child: IconButton(
                  tooltip: 'Search Circle',
                  onPressed: onSearchTap,
                  icon: const Icon(
                    Icons.search_rounded,
                    color: AppColors.textPrimary,
                    size: 22,
                  ),
                ),
              ),
            ),
          ),
          IconButton(
            tooltip: 'Circle requests',
            onPressed: onRequestsTap,
            icon: Stack(
              clipBehavior: Clip.none,
              children: [
                const Icon(
                  Icons.person_add_alt_1_rounded,
                  color: AppColors.textPrimary,
                  size: 22,
                ),
                if (requestCount > 0)
                  Positioned(
                    right: -9,
                    top: -8,
                    child: Container(
                      constraints: const BoxConstraints(
                        minWidth: 18,
                        minHeight: 18,
                      ),
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      alignment: Alignment.center,
                      decoration: const BoxDecoration(
                        color: AppColors.danger,
                        shape: BoxShape.circle,
                      ),
                      child: Text(
                        requestCount > 99 ? '99+' : '$requestCount',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  )
                else if (requestDotFallback)
                  Positioned(
                    right: -4,
                    top: -4,
                    child: Container(
                      width: 9,
                      height: 9,
                      decoration: BoxDecoration(
                        color: AppColors.success,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: AppColors.background,
                          width: 1.5,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          // Profile
          GestureDetector(
            onTap: onProfileTap,
            child: Transform.translate(
              offset: const Offset(0, -8),
              child: Padding(
                padding: const EdgeInsets.only(left: 2),
                child: _Avatar(url: avatarUrl, radius: 18),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// â”€â”€ My Activity Card â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

class _LeaderboardCard extends StatelessWidget {
  const _LeaderboardCard({required this.users, required this.pointsOf});
  final List<_FeedUser> users;
  final int Function(_FeedUser) pointsOf;

  @override
  Widget build(BuildContext context) {
    final podium = users.length >= 3
        ? <int>[1, 0, 2]
        : List<int>.generate(users.length, (index) => index);
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 18, 16, 12),
      decoration: _cardDecoration(),
      child: Column(
        children: [
          const Row(
            children: [
              Icon(
                Icons.emoji_events_rounded,
                color: AppColors.accent,
                size: 22,
              ),
              SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Leaderboard',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      'Ranked by completed tasks',
                      style: TextStyle(
                        fontSize: 11,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (users.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 28),
              child: Text(
                'Shared progress will appear here.',
                style: TextStyle(color: AppColors.textSecondary),
              ),
            )
          else ...[
            const SizedBox(height: 18),
            SizedBox(
              height: 232,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  for (final index in podium)
                    Expanded(
                      child: _LeaderboardPodiumSlot(
                        user: users[index],
                        rank: index + 1,
                        points: pointsOf(users[index]),
                        height: index == 0
                            ? 64
                            : index == 1
                            ? 48
                            : 36,
                      ),
                    ),
                ],
              ),
            ),
            if (users.length > 3) ...[
              const SizedBox(height: 12),
              for (var index = 3; index < users.length; index++)
                _LeaderboardRankRow(
                  user: users[index],
                  rank: index + 1,
                  points: pointsOf(users[index]),
                ),
            ],
          ],
        ],
      ),
    );
  }
}

class _LeaderboardPodiumSlot extends StatelessWidget {
  const _LeaderboardPodiumSlot({
    required this.user,
    required this.rank,
    required this.points,
    required this.height,
  });
  final _FeedUser user;
  final int rank;
  final int points;
  final double height;

  @override
  Widget build(BuildContext context) {
    final profile = user.profile;
    final name = profile['display_name']?.toString().trim().isNotEmpty == true
        ? profile['display_name'].toString().trim()
        : '@${profile['username'] ?? ''}';
    final color = rank == 1
        ? AppColors.accent
        : rank == 2
        ? const Color(0xFF9AA3AE)
        : const Color(0xFFB9794C);
    return InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: () => context.push(
        '/circle/profile',
        extra: {...profile, 'circle_state': 'friend'},
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          if (rank == 1)
            const Icon(
              Icons.workspace_premium_rounded,
              color: AppColors.accent,
              size: 24,
            ),
          Stack(
            alignment: Alignment.bottomCenter,
            clipBehavior: Clip.none,
            children: [
              Container(
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: color, width: 3),
                ),
                child: _Avatar(
                  url: profile['avatar_url'] as String?,
                  radius: rank == 1 ? 34 : 29,
                ),
              ),
              Positioned(
                bottom: -11,
                child: CircleAvatar(
                  radius: 14,
                  backgroundColor: color,
                  child: Text(
                    '$rank',
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w800,
                      fontSize: 13,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 15),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              name,
              maxLines: 2,
              textAlign: TextAlign.center,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                height: 1.1,
              ),
            ),
          ),
          const SizedBox(height: 4),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.local_fire_department_rounded,
                size: 14,
                color: AppColors.accent,
              ),
              const SizedBox(width: 2),
              Text(
                '${profile['streak_days'] ?? 0} days',
                style: const TextStyle(
                  fontSize: 10,
                  color: AppColors.textSecondary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Container(
            width: double.infinity,
            height: height,
            margin: const EdgeInsets.symmetric(horizontal: 4),
            decoration: BoxDecoration(
              color: color.withValues(alpha: .13),
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(16),
              ),
            ),
            alignment: Alignment.center,
            child: Text(
              '$points pts',
              style: TextStyle(
                color: color,
                fontWeight: FontWeight.w800,
                fontSize: 12,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _LeaderboardRankRow extends StatelessWidget {
  const _LeaderboardRankRow({
    required this.user,
    required this.rank,
    required this.points,
  });
  final _FeedUser user;
  final int rank;
  final int points;

  @override
  Widget build(BuildContext context) {
    final profile = user.profile;
    final name = profile['display_name']?.toString().trim().isNotEmpty == true
        ? profile['display_name'].toString().trim()
        : '@${profile['username'] ?? ''}';
    return Column(
      children: [
        if (rank > 4) const Divider(height: 1, indent: 54),
        ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 2),
          leading: SizedBox(
            width: 34,
            child: Text(
              '$rank',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
          ),
          title: Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
          subtitle: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.local_fire_department_rounded,
                size: 16,
                color: AppColors.accent,
              ),
              const SizedBox(width: 3),
              Text('${profile['streak_days'] ?? 0} days'),
            ],
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: AppColors.accentSoft,
                  borderRadius: BorderRadius.circular(22),
                ),
                child: Text(
                  '$points pts',
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 12,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              _Avatar(url: profile['avatar_url'] as String?, radius: 22),
            ],
          ),
          onTap: () => context.push(
            '/circle/profile',
            extra: {...profile, 'circle_state': 'friend'},
          ),
        ),
      ],
    );
  }
}

class _CircleFriendRow extends StatelessWidget {
  const _CircleFriendRow({required this.profile, required this.onTap});
  final Map<String, dynamic> profile;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final display = profile['display_name']?.toString().trim() ?? '';
    final username = profile['username']?.toString().trim() ?? '';
    return Material(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: _cardDecoration(),
          child: Row(
            children: [
              _Avatar(url: profile['avatar_url'] as String?, radius: 24),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      display.isNotEmpty
                          ? display
                          : (username.isNotEmpty ? username : 'Circle member'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    if (username.isNotEmpty)
                      Text(
                        '@$username',
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppColors.textSecondary,
                        ),
                      ),
                  ],
                ),
              ),
              const Icon(
                Icons.chevron_right_rounded,
                color: AppColors.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _InlineSearchResultsPanel extends StatelessWidget {
  const _InlineSearchResultsPanel({
    required this.query,
    required this.results,
    required this.feedMatches,
    required this.searching,
    required this.offline,
    required this.error,
    required this.actionInProgress,
    required this.onRetry,
    required this.onOpenProfile,
    required this.onOpenFeedProfile,
    required this.onAction,
  });

  final String query;
  final List<Map<String, dynamic>> results;
  final List<_FeedUser> feedMatches;
  final bool searching;
  final bool offline;
  final String? error;
  final Set<String> actionInProgress;
  final VoidCallback onRetry;
  final ValueChanged<Map<String, dynamic>> onOpenProfile;
  final ValueChanged<_FeedUser> onOpenFeedProfile;
  final ValueChanged<Map<String, dynamic>> onAction;

  @override
  Widget build(BuildContext context) => Material(
    elevation: 10,
    color: AppColors.surface,
    borderRadius: BorderRadius.circular(20),
    clipBehavior: Clip.antiAlias,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (searching)
          const LinearProgressIndicator(minHeight: 2, color: AppColors.accent),
        if (feedMatches.isNotEmpty) ...[
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'IN YOUR FEED',
                style: TextStyle(
                  color: AppColors.textSecondary,
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  letterSpacing: .7,
                ),
              ),
            ),
          ),
          for (final user in feedMatches)
            ListTile(
              dense: true,
              leading: _Avatar(
                url: user.profile['avatar_url'] as String?,
                radius: 19,
              ),
              title: Text(
                user.profile['display_name']?.toString().trim().isNotEmpty ==
                        true
                    ? user.profile['display_name'].toString()
                    : '@${user.profile['username'] ?? ''}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text('@${user.profile['username'] ?? ''}'),
              trailing: const Icon(Icons.chevron_right_rounded, size: 20),
              onTap: () => onOpenFeedProfile(user),
            ),
          if (results.isNotEmpty) const Divider(height: 1),
        ],
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 250),
          child: results.isNotEmpty
              ? ListView.separated(
                  shrinkWrap: true,
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  itemCount: results.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final user = results[index];
                    final id = user['user_id']?.toString() ?? '';
                    final status = user['circle_state']?.toString() ?? 'add';
                    final label = switch (status) {
                      'friend' => 'In Circle',
                      'requested' => 'Pending',
                      'received' => 'Accept',
                      _ => 'Add',
                    };
                    return ListTile(
                      onTap: () => onOpenProfile(user),
                      dense: true,
                      leading: _Avatar(
                        url: user['avatar_url'] as String?,
                        radius: 20,
                      ),
                      title: Text(
                        user['display_name']?.toString().trim().isNotEmpty ==
                                true
                            ? user['display_name'].toString()
                            : '@${user['username'] ?? ''}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        '@${user['username'] ?? ''}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: TextButton(
                        onPressed:
                            status == 'friend' || actionInProgress.contains(id)
                            ? null
                            : () => onAction(user),
                        style: TextButton.styleFrom(
                          foregroundColor: switch (status) {
                            'friend' => AppColors.textSecondary,
                            'received' => AppColors.success,
                            _ => AppColors.success,
                          },
                          backgroundColor: switch (status) {
                            'friend' => AppColors.accentSoft,
                            'received' => AppColors.success.withValues(
                              alpha: .12,
                            ),
                            _ => AppColors.success.withValues(alpha: .12),
                          },
                          side: BorderSide(
                            color: switch (status) {
                              'friend' => AppColors.divider,
                              'received' => AppColors.success.withValues(
                                alpha: .3,
                              ),
                              _ => AppColors.success.withValues(alpha: .3),
                            },
                          ),
                          shape: const StadiumBorder(),
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          visualDensity: VisualDensity.compact,
                        ),
                        child: actionInProgress.contains(id)
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : Text(label),
                      ),
                    );
                  },
                )
              : feedMatches.isNotEmpty && !searching && error == null
              ? const SizedBox.shrink()
              : Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        searching
                            ? 'Searching Circle…'
                            : error != null
                            ? 'Could not complete the search.'
                            : offline
                            ? 'Offline — no saved matches for this username.'
                            : query
                                      .trim()
                                      .replaceFirst(RegExp(r'^@'), '')
                                      .length <
                                  4
                            ? 'Type 4+ characters to search accounts.'
                            : 'No people found for “$query”.',
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: AppColors.textSecondary),
                      ),
                      if (error != null)
                        TextButton(
                          onPressed: onRetry,
                          child: const Text('Retry'),
                        ),
                    ],
                  ),
                ),
        ),
      ],
    ),
  );
}

Map<DateTime, int> _buildActivityLevels(
  List<Map<String, dynamic>> rows,
  String userId,
) {
  final result = <DateTime, int>{};
  for (final row in rows) {
    if (row['user_id']?.toString() != userId) continue;
    final heatmapDate = row['heatmap_date'] as String?;
    final heatmapLevel = row['heatmap_level'];
    if (heatmapDate == null || heatmapLevel == null) continue;
    final date = DateTime.tryParse(heatmapDate);
    if (date == null) continue;
    result[DateTime(date.year, date.month, date.day)] = (heatmapLevel as num)
        .toInt()
        .clamp(0, 5);
  }
  return result;
}

int? _averageCompletionRate(List<Map<String, dynamic>> rows, String userId) {
  final currentYear = DateTime.now().year;
  final dailyTotals = <DateTime, (int completed, int total)>{};
  for (final row in rows) {
    if (row['user_id']?.toString() != userId) continue;
    final date = DateTime.tryParse(row['local_date']?.toString() ?? '');
    if (date == null || date.year != currentYear) continue;
    final completed = row['completed_tasks'];
    final total = row['total_tasks'];
    if (completed is! num || total is! num || total <= 0) continue;
    dailyTotals[DateTime(date.year, date.month, date.day)] = (
      completed.toInt(),
      total.toInt(),
    );
  }
  if (dailyTotals.isEmpty) return null;
  final average = dailyTotals.values.fold<double>(
    0,
    (sum, counts) => sum + counts.$1 / counts.$2,
  );
  return (average * 100 / dailyTotals.length).round().clamp(0, 100);
}

int? _yearlyCompletionRate(
  List<Map<String, dynamic>> rows,
  String userId,
  dynamic serverRate,
) {
  if (serverRate is num) return serverRate.round().clamp(0, 100);
  return _averageCompletionRate(rows, userId);
}

int? _fullyCompletedStreakFromFeed(
  List<Map<String, dynamic>> rows,
  String userId, {
  DateTime? now,
}) {
  final counts = <DateTime, (int completed, int total)>{};
  for (final row in rows) {
    if (row['user_id']?.toString() != userId) continue;
    final rawDay = row['local_date']?.toString();
    final day = DateTime.tryParse(rawDay ?? '');
    final total = row['total_tasks'];
    final completed = row['completed_tasks'];
    if (day == null || total is! num || completed is! num || total <= 0) {
      continue;
    }
    counts[DateTime(day.year, day.month, day.day)] = (
      completed.toInt(),
      total.toInt(),
    );
  }

  var day = now ?? DateTime.now();
  day = DateTime(day.year, day.month, day.day);
  bool isComplete(DateTime date) {
    final count = counts[date];
    return count != null && count.$2 > 0 && count.$1 == count.$2;
  }

  if (!isComplete(day)) day = day.subtract(const Duration(days: 1));
  var streak = 0;
  while (true) {
    if (!isComplete(day)) break;
    streak++;
    day = day.subtract(const Duration(days: 1));
  }
  return streak;
}

// ── Friend Card ──────────────────────────────────────────────────────────────

class _FriendCard extends StatefulWidget {
  const _FriendCard({
    super.key,
    required this.feedUser,
    required this.repo,
    required this.onRemoved,
  });
  final _FeedUser feedUser;
  final CircleRepository repo;
  final VoidCallback onRemoved;

  @override
  State<_FriendCard> createState() => _FriendCardState();
}

class _FriendCardState extends State<_FriendCard> {
  void _showProfile() {
    final row = widget.feedUser.profile;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _FriendProfileSheet(
        profile: row,
        allRows: widget.feedUser.allRows,
        repo: widget.repo,
        onRemoved: widget.onRemoved,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final row = widget.feedUser.profile;
    final allRows = widget.feedUser.allRows;

    final userId = row['user_id']?.toString() ?? '';
    final rawName = (row['display_name'] as String?)?.trim();
    final username = row['username']?.toString() ?? '';
    final avatarUrl = row['avatar_url'] as String?;
    final name = (rawName == null || rawName.isEmpty)
        ? (username.isEmpty ? 'Circle member' : username)
        : rawName;
    final shareProgress = _isTruthy(row['share_progress']);
    final shareStreak = _isTruthy(row['share_streak']);
    final streakDays = shareProgress
        ? _fullyCompletedStreakFromFeed(allRows, userId) ??
              row['streak_days'] as int?
        : row['streak_days'] as int?;
    final sharePlanner = _isTruthy(row['share_planner']);

    final completedTasks = row['completed_tasks'] as int?;
    final totalTasks = row['total_tasks'] as int?;

    final year = DateTime.now().year;
    final activityLevels = _buildActivityLevels(allRows, userId);
    final averageCompletionRate = shareProgress
        ? _yearlyCompletionRate(allRows, userId, row['yearly_acr'])
        : null;

    return Container(
      decoration: _cardDecoration(),
      padding: const EdgeInsets.fromLTRB(15, 15, 15, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // â”€â”€ User row â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
          GestureDetector(
            onTap: _showProfile,
            child: Row(
              children: [
                _Avatar(url: avatarUrl, radius: 23),
                const SizedBox(width: 11),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: AppColors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '@$username · ${_timeAgo(row['activity_at'])}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                if (shareStreak) ...[
                  const SizedBox(width: 8),
                  _StreakBadge(streak: streakDays ?? 0),
                ],
              ],
            ),
          ), // end GestureDetector

          const SizedBox(height: 14),

          // â”€â”€ Today's Task Progress â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
          Row(
            children: const [
              Icon(
                Icons.calendar_today_rounded,
                size: 16,
                color: AppColors.textSecondary,
              ),
              SizedBox(width: 7),
              Text(
                "Today's Tasks",
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textPrimary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),

          _SharedTodayTasksSection(
            key: ValueKey('shared-tasks-$userId'),
            enabled: sharePlanner,
            syncError: _isTruthy(row['planner_sync_error']),
            tasks:
                (row['planner_tasks'] as List?)
                    ?.whereType<Map>()
                    .map((task) => Map<String, dynamic>.from(task))
                    .toList() ??
                const [],
            shareProgress: shareProgress,
            completedTasks: completedTasks,
            totalTasks: totalTasks,
          ),
          const SizedBox(height: 14),

          // â”€â”€ Heatmap â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€
          Row(
            children: [
              const Icon(
                Icons.bar_chart_rounded,
                size: 16,
                color: AppColors.textSecondary,
              ),
              const SizedBox(width: 7),
              const Text(
                'Activity Heatmap',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textPrimary,
                ),
              ),
              Text(
                ' · $year',
                style: const TextStyle(
                  fontSize: 13,
                  color: AppColors.textSecondary,
                ),
              ),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                decoration: BoxDecoration(
                  color: AppColors.accentSoft,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Text(
                  'ACR ${averageCompletionRate == null ? '—' : '$averageCompletionRate%'}',
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),

          if (activityLevels.isNotEmpty)
            DimiActivityHeatmap(
              key: ValueKey('circle-heatmap-$userId-$year'),
              title: '',
              subtitle: '',
              showCard: false,
              compact: false,
              year: year,
              activityLevels: activityLevels,
            )
          else
            const Text(
              'Activity heatmap is not shared.',
              style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
            ),
        ],
      ),
    );
  }
}

class _SharedTodayTasksSection extends StatefulWidget {
  const _SharedTodayTasksSection({
    super.key,
    required this.enabled,
    required this.syncError,
    required this.tasks,
    required this.shareProgress,
    required this.completedTasks,
    required this.totalTasks,
  });

  final bool enabled;
  final bool syncError;
  final List<Map<String, dynamic>> tasks;
  final bool shareProgress;
  final int? completedTasks;
  final int? totalTasks;

  @override
  State<_SharedTodayTasksSection> createState() =>
      _SharedTodayTasksSectionState();
}

class _SharedTodayTasksSectionState extends State<_SharedTodayTasksSection> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) {
      if (widget.shareProgress && widget.totalTasks != null) {
        return Text(
          widget.totalTasks == 0
              ? 'No tasks planned today.'
              : '${widget.completedTasks ?? 0}/${widget.totalTasks} completed',
          style: const TextStyle(fontSize: 13, color: AppColors.textSecondary),
        );
      }
      return const Text(
        'Today’s tasks are private.',
        style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
      );
    }
    if (widget.syncError) {
      return const Text(
        'Today’s tasks couldn’t refresh. Pull down to try again.',
        style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
      );
    }

    final now = DateTime.now();
    final todayKey =
        '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    final todayTasks =
        widget.tasks.where((task) => task['local_date'] == todayKey).toList()
          ..sort(
            (a, b) => (a['due_time_hhmm'] as String? ?? '').compareTo(
              b['due_time_hhmm'] as String? ?? '',
            ),
          );
    final completed = todayTasks
        .where((task) => _isTruthy(task['is_completed']))
        .length;
    const collapsedTaskCount = 10;
    final visibleTasks = _expanded
        ? todayTasks
        : todayTasks.take(collapsedTaskCount).toList();
    final hasMoreTasks = todayTasks.length > collapsedTaskCount;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (todayTasks.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              children: [
                const Icon(
                  Icons.check_circle_rounded,
                  size: 15,
                  color: AppColors.success,
                ),
                const SizedBox(width: 5),
                Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: '$completed/${todayTasks.length}',
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: AppColors.accent,
                        ),
                      ),
                      const TextSpan(
                        text: ' completed',
                        style: TextStyle(
                          fontSize: 13,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        if (todayTasks.isEmpty)
          const Text(
            'No tasks planned today.',
            style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
          )
        else
          AnimatedSize(
            duration: const Duration(milliseconds: 240),
            curve: Curves.easeInOut,
            alignment: Alignment.topCenter,
            child: Column(
              children: [
                for (final task in visibleTasks)
                  TweenAnimationBuilder<double>(
                    key: ValueKey('shared-task-${task['task_id']}'),
                    tween: Tween(begin: 0, end: 1),
                    duration: const Duration(milliseconds: 180),
                    curve: Curves.easeOutCubic,
                    builder: (context, value, child) => Opacity(
                      opacity: value,
                      child: Transform.translate(
                        offset: Offset(0, 5 * (1 - value)),
                        child: child,
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: _SharedTodayTaskRow(task: task),
                    ),
                  ),
              ],
            ),
          ),
        if (hasMoreTasks)
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: () => setState(() => _expanded = !_expanded),
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                foregroundColor: AppColors.accent,
              ),
              child: Text(
                _expanded ? 'Show less' : 'Show more',
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _SharedTodayTaskRow extends StatelessWidget {
  const _SharedTodayTaskRow({required this.task});
  final Map<String, dynamic> task;

  @override
  Widget build(BuildContext context) {
    final completed = _isTruthy(task['is_completed']);
    final rawTime = task['due_time_hhmm'] as String?;
    final time = rawTime == null || rawTime.isEmpty
        ? ''
        : formatTime12Hour(rawTime);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: AppColors.background,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(
            completed
                ? Icons.check_circle_rounded
                : Icons.radio_button_unchecked_rounded,
            size: 18,
            color: completed ? AppColors.success : AppColors.textSecondary,
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              task['title'] as String? ?? 'Planner task',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                color: completed
                    ? AppColors.textSecondary
                    : AppColors.textPrimary,
                decoration: completed ? TextDecoration.lineThrough : null,
              ),
            ),
          ),
          if (time.isNotEmpty) ...[
            const SizedBox(width: 6),
            Text(
              time,
              style: const TextStyle(
                fontSize: 12,
                color: AppColors.textSecondary,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _FriendProfileSheet extends StatefulWidget {
  const _FriendProfileSheet({
    required this.profile,
    required this.allRows,
    required this.repo,
    required this.onRemoved,
  });
  final Map<String, dynamic> profile;
  final List<Map<String, dynamic>> allRows;
  final CircleRepository repo;
  final VoidCallback onRemoved;
  @override
  State<_FriendProfileSheet> createState() => _FriendProfileSheetState();
}

class _FriendProfileSheetState extends State<_FriendProfileSheet> {
  bool _removing = false;
  String? _error;
  late Map<String, dynamic> _profile;

  @override
  void initState() {
    super.initState();
    _profile = Map<String, dynamic>.from(widget.profile);
    _loadProfile();
  }

  Future<void> _loadProfile() async {
    final id = widget.profile['user_id']?.toString() ?? '';
    if (id.isEmpty) return;
    final remote = await widget.repo.profile(id);
    if (mounted && remote != null) setState(() => _profile = remote);
  }

  Future<void> _remove() async {
    final id = widget.profile['user_id']?.toString() ?? '';
    if (id.isEmpty) return;
    final confirmed =
        await showDimiActionDialog<bool>(
          context,
          title: 'Remove from Circle?',
          message: 'They will no longer appear in your Circle feed.',
          actions: const [
            DimiDialogAction(label: 'Cancel', value: false),
            DimiDialogAction(
              label: 'Remove',
              value: true,
              primary: true,
              destructive: true,
            ),
          ],
        ) ??
        false;
    if (!confirmed || !mounted) return;
    setState(() {
      _removing = true;
      _error = null;
    });
    try {
      await widget.repo.removeFriend(id);
      if (mounted) {
        Navigator.pop(context);
        widget.onRemoved();
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _removing = false;
          _error = 'Could not remove this person right now. Try again.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = _profile;
    final username = p['username']?.toString() ?? '';
    final avatarUrl = p['avatar_url'] as String?;
    final displayName = p['display_name']?.toString().trim().isNotEmpty == true
        ? p['display_name'].toString()
        : username;
    final streakDays = _isTruthy(p['share_progress'])
        ? _fullyCompletedStreakFromFeed(
                widget.allRows,
                p['user_id']?.toString() ?? '',
              ) ??
              p['streak_days'] as int?
        : p['streak_days'] as int?;
    final averageCompletionRate = _isTruthy(p['share_progress'])
        ? _yearlyCompletionRate(
            widget.allRows,
            p['user_id']?.toString() ?? '',
            widget.profile['yearly_acr'],
          )
        : null;
    return SafeArea(
      child: Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .86,
        ),
        decoration: const BoxDecoration(
          color: AppColors.background,
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 24, 20, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              // Header
              Row(
                children: [
                  _Avatar(url: avatarUrl, radius: 28),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          displayName,
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                            color: AppColors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '@$username',
                          style: const TextStyle(
                            fontSize: 13,
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (_isTruthy(p['share_streak']))
                    _StreakBadge(streak: streakDays ?? 0),
                ],
              ),
              const SizedBox(height: 14),
              CircleSocialLinks(
                profile: p,
                center: true,
                showConnectionTick: false,
                showLabels: false,
              ),
              if (_isTruthy(p['share_progress'])) ...[
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.surface,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: AppColors.divider),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.donut_large_rounded,
                        size: 17,
                        color: AppColors.accent,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        'Yearly ACR  ${averageCompletionRate == null ? '—' : '$averageCompletionRate%'}',
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 10),
              // Remove from Circle
              if (_error != null) ...[
                Text(_error!, style: const TextStyle(color: AppColors.danger)),
                const SizedBox(height: 8),
              ],
              OutlinedButton.icon(
                onPressed: _removing ? null : _remove,
                icon: _removing
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: AppColors.danger,
                        ),
                      )
                    : const Icon(
                        Icons.person_remove_rounded,
                        size: 18,
                        color: AppColors.danger,
                      ),
                label: const Text(
                  'Remove from Circle',
                  style: TextStyle(
                    color: AppColors.danger,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppColors.danger,
                  side: const BorderSide(color: AppColors.danger),
                  shape: const StadiumBorder(),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// â”€â”€ Friend Requests Sheet â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

class _CircleRequestsSheet extends ConsumerStatefulWidget {
  const _CircleRequestsSheet({required this.repo, required this.onAccepted});
  final CircleRepository repo;
  final VoidCallback onAccepted;

  @override
  ConsumerState<_CircleRequestsSheet> createState() =>
      _CircleRequestsSheetState();
}

class _CircleRequestsSheetState extends ConsumerState<_CircleRequestsSheet> {
  List<Map<String, dynamic>> _received = const [];
  List<Map<String, dynamic>> _sent = const [];
  bool _loading = true;
  String? _error;
  bool _refreshing = false;
  bool _reloadQueued = false;
  int _selectedTab = 0;
  late final PageController _pages;
  final Set<String> _actionsInProgress = {};
  Timer? _refreshTimer;
  Timer? _reloadDebounce;
  RealtimeChannel? _channel;

  @override
  void initState() {
    super.initState();
    _pages = PageController(initialPage: _selectedTab);
    _load();
    _bindRealtime();
    _refreshTimer = Timer.periodic(const Duration(seconds: 20), (_) => _load());
  }

  void _bindRealtime() {
    final api = widget.repo.client;
    final uid = widget.repo.userId;
    if (api == null || uid == null) return;
    void changed(PostgresChangePayload _) {
      if (!mounted || widget.repo.userId != uid) return;
      if (_refreshing) {
        _reloadQueued = true;
        return;
      }
      _reloadDebounce?.cancel();
      _reloadDebounce = Timer(const Duration(milliseconds: 250), _load);
    }

    _channel = api
        .channel('circle-request-sheet-$uid')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'circle_friend_requests',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'receiver_id',
            value: uid,
          ),
          callback: changed,
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'circle_friend_requests',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'sender_id',
            value: uid,
          ),
          callback: changed,
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.insert,
          schema: 'public',
          table: 'circle_notifications',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'recipient_id',
            value: uid,
          ),
          callback: changed,
        )
        .subscribe();
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    _reloadDebounce?.cancel();
    _pages.dispose();
    final channel = _channel;
    if (channel != null) {
      unawaited(widget.repo.client?.removeChannel(channel).then<void>((_) {}));
    }
    super.dispose();
  }

  Future<void> _load() async {
    if (_refreshing || !mounted) return;
    _refreshing = true;
    if (_received.isEmpty && _sent.isEmpty) setState(() => _loading = true);
    try {
      final results = await Future.wait([
        widget.repo.requests(sent: false),
        widget.repo.requests(sent: true),
      ]);
      if (!mounted) return;
      setState(() {
        _received = results[0];
        _sent = results[1];
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    } finally {
      _refreshing = false;
      if (_reloadQueued && mounted) {
        _reloadQueued = false;
        scheduleMicrotask(_load);
      }
    }
  }

  Future<void> _decide(String id, bool accept) async {
    if (!_actionsInProgress.add(id)) return;
    setState(() {});
    try {
      await widget.repo.decideRequest(id, accept: accept);
      if (accept) widget.onAccepted();
      await _load();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not update Circle request: $error')),
        );
      }
    } finally {
      _actionsInProgress.remove(id);
      if (mounted) setState(() {});
    }
  }

  Widget _requestRow(Map<String, dynamic> request, {required bool received}) {
    final id = request['id'] as String;
    final name =
        request['display_name'] as String? ??
        request['username'] as String? ??
        'DIMI member';
    final username = request['username'] as String? ?? '';
    final status = request['status']?.toString() ?? 'pending';
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 8),
      leading: _Avatar(url: request['avatar_url'] as String?, radius: 22),
      title: Text(name, style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text(
        '@$username',
        style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
      ),
      trailing: received
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                FilledButton.icon(
                  onPressed: _actionsInProgress.contains(id)
                      ? null
                      : () => _decide(id, true),
                  icon: const Icon(Icons.check_rounded, size: 17),
                  label: const Text('Accept'),
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.success,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 11),
                    visualDensity: VisualDensity.compact,
                  ),
                ),
                const SizedBox(width: 6),
                OutlinedButton.icon(
                  onPressed: _actionsInProgress.contains(id)
                      ? null
                      : () => _decide(id, false),
                  icon: const Icon(Icons.close_rounded, size: 17),
                  label: const Text('Decline'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.danger,
                    side: BorderSide(
                      color: AppColors.danger.withValues(alpha: .4),
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 9),
                    visualDensity: VisualDensity.compact,
                  ),
                ),
              ],
            )
          : Container(
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
              decoration: BoxDecoration(
                color: status == 'accepted'
                    ? AppColors.success.withValues(alpha: .12)
                    : status == 'rejected'
                    ? AppColors.danger.withValues(alpha: .10)
                    : AppColors.accentSoft,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(
                  color: status == 'accepted'
                      ? AppColors.success.withValues(alpha: .28)
                      : status == 'rejected'
                      ? AppColors.danger.withValues(alpha: .24)
                      : AppColors.accent.withValues(alpha: .22),
                ),
              ),
              child: Text(
                switch (status) {
                  'accepted' => 'Accepted',
                  'rejected' => 'Declined',
                  _ => received ? 'Received' : 'Pending',
                },
                style: TextStyle(
                  fontSize: 12,
                  color: status == 'accepted'
                      ? AppColors.success
                      : status == 'rejected'
                      ? AppColors.danger
                      : AppColors.textSecondary,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .75,
        ),
        decoration: const BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: AppColors.divider,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 20),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Circle Requests',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 14),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: PillSegmentedControl(
                options: [
                  'Received (${_received.length})',
                  'Sent (${_sent.length})',
                ],
                selected: _selectedTab,
                pageController: _pages,
                onSelected: (index) => _pages.animateToPage(
                  index,
                  duration: DimiMotion.smooth,
                  curve: DimiMotion.transitionCurve,
                ),
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: _loading
                  ? const Center(
                      child: CircularProgressIndicator(
                        color: AppColors.accent,
                        strokeWidth: 2,
                      ),
                    )
                  : _error != null
                  ? Center(
                      child: Text(
                        _error!,
                        style: const TextStyle(color: AppColors.danger),
                      ),
                    )
                  : PillTabContent(
                      controller: _pages,
                      onPageChanged: (index) {
                        if (_selectedTab == index) return;
                        setState(() => _selectedTab = index);
                      },
                      children: [
                        _requestsListFor(received: true),
                        _requestsListFor(received: false),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _requestsListFor({required bool received}) {
    final rows = received ? _received : _sent;
    return ListView(
      key: PageStorageKey<String>(
        received ? 'circle-requests-received' : 'circle-requests-sent',
      ),
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 6),
      children: rows.isEmpty
          ? [
              Center(
                child: Padding(
                  padding: const EdgeInsets.only(top: 36),
                  child: Text(
                    received
                        ? 'No received requests yet'
                        : 'No sent requests yet',
                    style: const TextStyle(color: AppColors.textSecondary),
                  ),
                ),
              ),
            ]
          : [
              for (final request in rows)
                _requestRow(request, received: received),
            ],
    );
  }
}

// â”€â”€ Circle Profile Settings Sheet â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

class _StreakBadge extends StatelessWidget {
  const _StreakBadge({required this.streak});
  final int streak;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: AppColors.accentSoft,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.local_fire_department_rounded,
            size: 16,
            color: Color(0xFFFF6B35),
          ),
          const SizedBox(width: 4),
          Text(
            '$streak days',
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: AppColors.textPrimary,
            ),
          ),
        ],
      ),
    );
  }
}

class _Avatar extends StatelessWidget {
  const _Avatar({this.url, required this.radius});
  final String? url;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final u = url;
    return CircleAvatar(
      radius: radius,
      backgroundColor: AppColors.accentSoft,
      backgroundImage: (u != null && u.isNotEmpty) ? NetworkImage(u) : null,
      child: (u == null || u.isEmpty)
          ? Icon(
              Icons.person_rounded,
              size: radius * 1.1,
              color: AppColors.accent,
            )
          : null,
    );
  }
}

class _FeedLoadingSlot extends StatelessWidget {
  const _FeedLoadingSlot();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Column(
        children: [
          LinearProgressIndicator(
            color: AppColors.accent,
            backgroundColor: AppColors.accentSoft,
          ),
          const SizedBox(height: 8),
          const Text(
            'Loading friends…',
            style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }
}

class _FeedEmptyState extends StatelessWidget {
  const _FeedEmptyState();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 32, horizontal: 24),
      decoration: _cardDecoration(),
      child: const Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.group_add_rounded,
            size: 40,
            color: AppColors.textSecondary,
          ),
          SizedBox(height: 12),
          Text(
            'No friends in your Circle yet',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: AppColors.textPrimary,
            ),
            textAlign: TextAlign.center,
          ),
          SizedBox(height: 6),
          Text(
            'Use the search icon above to find and add friends.',
            style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }
}

class _FeedErrorState extends StatelessWidget {
  const _FeedErrorState({required this.error, required this.onRetry});
  final Object error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 20),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(_kCardRadius),
        border: Border.all(color: AppColors.accent.withValues(alpha: .3)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.wifi_off_rounded, size: 36, color: AppColors.accent),
          const SizedBox(height: 10),
          const Text(
            "Couldn't load Circle friends",
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 6),
          Text(
            'Circle couldn’t refresh. Check your connection and try again. Saved activity is available when possible.',
            style: const TextStyle(
              fontSize: 13,
              color: AppColors.textSecondary,
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            onPressed: onRetry,
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: const Text('Retry'),
            style: OutlinedButton.styleFrom(
              foregroundColor: AppColors.accent,
              side: const BorderSide(color: AppColors.accent),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _NetworkBanner extends StatelessWidget {
  const _NetworkBanner({required this.message, required this.onDismiss});
  final String message;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onDismiss,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: AppColors.danger.withValues(alpha: .10),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppColors.danger.withValues(alpha: .25)),
        ),
        child: Row(
          children: [
            const Icon(
              Icons.error_outline_rounded,
              size: 16,
              color: AppColors.danger,
            ),
            const SizedBox(width: 8),
            const Expanded(
              child: Text(
                'Showing cached data — tap to retry',
                style: TextStyle(fontSize: 12, color: AppColors.danger),
              ),
            ),
            const Icon(
              Icons.refresh_rounded,
              size: 16,
              color: AppColors.danger,
            ),
          ],
        ),
      ),
    );
  }
}

// â”€â”€ Helpers â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€â”€

bool _isTruthy(dynamic value) => value == true || value == 1;

String _timeAgo(dynamic value) {
  if (value == null) return 'Recently';
  final then = value is int
      ? DateTime.fromMillisecondsSinceEpoch(value).toLocal()
      : DateTime.tryParse(value.toString())?.toLocal();
  if (then == null) return 'Recently';
  final delta = DateTime.now().difference(then);
  if (delta.inMinutes < 1) return 'just now';
  if (delta.inMinutes < 60) return '${delta.inMinutes}m ago';
  if (delta.inHours < 24) return '${delta.inHours}h ago';
  if (delta.inDays == 1) return 'Yesterday';
  return '${delta.inDays}d ago';
}
