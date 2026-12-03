import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:drift/drift.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../data/database.dart';
import '../../../services/notification_service.dart';
import '../../../utils/task_streak.dart';

/// Local cache and durable operation queue for Circle. Only summary aggregates
/// are accepted by [publishToday]; the source task rows remain local.
class CircleRepository {
  CircleRepository(this.db, this.client);

  final AppDatabase db;
  final SupabaseClient? client;
  Future<void>? _syncing;

  String? get userId => client?.auth.currentUser?.id;

  int get _accountId => db.activeAccountId;

  bool _isProfileUnavailable(Object error) =>
      error is PostgrestException &&
      error.code == 'P0001' &&
      error.message.contains('profile unavailable');

  Future<void> _forgetUnavailableProfile(String target, int accountId) async {
    await db.transaction(() async {
      await _execute(
        'DELETE FROM circle_summaries WHERE local_account_id=? AND owner_user_id=?',
        [Variable.withInt(accountId), Variable.withString(target)],
      );
      await _execute(
        'DELETE FROM circle_planner_tasks WHERE local_account_id=? AND owner_user_id=?',
        [Variable.withInt(accountId), Variable.withString(target)],
      );
      await _execute(
        'DELETE FROM circle_friendships WHERE local_account_id=? AND friend_user_id=?',
        [Variable.withInt(accountId), Variable.withString(target)],
      );
      await _execute(
        'DELETE FROM circle_requests WHERE local_account_id=? AND other_user_id=?',
        [Variable.withInt(accountId), Variable.withString(target)],
      );
      await _execute(
        'DELETE FROM circle_profiles WHERE local_account_id=? AND auth_user_id=?',
        [Variable.withInt(accountId), Variable.withString(target)],
      );
    });
  }

  Future<bool> _isBoundContext(int accountId, String uid) async {
    if (_accountId != accountId || userId != uid) return false;
    final account = await db
        .customSelect(
          "SELECT id FROM local_accounts WHERE id=? AND auth_provider='supabase' AND auth_user_id=? AND deleted_at IS NULL LIMIT 1",
          variables: [Variable.withInt(accountId), Variable.withString(uid)],
        )
        .getSingleOrNull();
    return account != null && _accountId == accountId && userId == uid;
  }

  String _id() =>
      '${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 32)}';

  /// Drift's customStatement accepts SQLite values directly, while the cache
  /// helpers below use Drift Variables to keep the call sites type clear.
  Future<void> _execute(String sql, List<Object?> parameters) =>
      db.customStatement(
        sql,
        parameters
            .map(
              (parameter) =>
                  parameter is Variable ? parameter.value : parameter,
            )
            .toList(),
      );

  Future<void> _queue(
    String operation,
    Map<String, dynamic> payload, {
    int? accountContext,
    String? userContext,
  }) async {
    final uid = userContext ?? userId;
    final accountId = accountContext ?? _accountId;
    if (uid == null) {
      throw const CircleException('Sign in with Google to use DIMI Circle.');
    }
    final operationId = _id();
    await _execute(
      'INSERT OR IGNORE INTO circle_outbox(local_account_id,auth_user_id,operation_id,operation,payload_json,state,created_at,next_attempt_at) VALUES(?,?,?,?,?,?,?,?)',
      [
        Variable.withInt(accountId),
        Variable.withString(uid),
        Variable.withString(operationId),
        Variable.withString(operation),
        Variable.withString(jsonEncode(payload)),
        Variable.withString('pending'),
        Variable.withInt(DateTime.now().millisecondsSinceEpoch),
        Variable.withInt(DateTime.now().millisecondsSinceEpoch),
      ],
    );
    // Persist the change before making a network attempt. A slow or missing
    // connection must never keep a local-first button spinning.
    if (_accountId == accountId && userId == uid) {
      unawaited(syncPending().catchError((_) {}));
    }
  }

  Future<void> syncPending() {
    final active = _syncing;
    if (active != null) return active;
    final current = _syncPending();
    _syncing = current;
    return current.whenComplete(() => _syncing = null);
  }

  Future<void> _syncPending() async {
    final api = client;
    final uid = userId;
    final accountId = _accountId;
    if (api == null ||
        uid == null ||
        accountId <= 0 ||
        !await _isBoundContext(accountId, uid)) {
      return;
    }
    var processed = 0;
    while (processed < 100) {
      final rows = await db
          .customSelect(
            "SELECT id FROM circle_outbox WHERE local_account_id=? AND auth_user_id=? AND state IN ('pending','retryable') AND (next_attempt_at IS NULL OR next_attempt_at<=?) ORDER BY id LIMIT 50",
            variables: [
              Variable.withInt(accountId),
              Variable.withString(uid),
              Variable.withInt(DateTime.now().millisecondsSinceEpoch),
            ],
          )
          .get();
      if (rows.isEmpty) return;
      for (final row in rows) {
        if (processed >= 100) return;
        processed++;
        if (!await _isBoundContext(accountId, uid)) return;
        // Re-read each row in case an earlier request just translated a local
        // request id to its server UUID while both operations were queued.
        final latest = await db
            .customSelect(
              'SELECT * FROM circle_outbox WHERE id=? AND local_account_id=? AND auth_user_id=? LIMIT 1',
              variables: [
                Variable.withInt(row.data['id'] as int),
                Variable.withInt(accountId),
                Variable.withString(uid),
              ],
            )
            .getSingleOrNull();
        if (latest == null) continue;
        final data = latest.data;
        if (!['pending', 'retryable'].contains(data['state'])) continue;
        final nextAttempt = data['next_attempt_at'] as int?;
        if (nextAttempt != null &&
            nextAttempt > DateTime.now().millisecondsSinceEpoch) {
          continue;
        }
        dynamic result;
        try {
          final payload = Map<String, dynamic>.from(
            jsonDecode(data['payload_json'] as String) as Map,
          );
          switch (data['operation'] as String) {
            case 'profile':
              await api
                  .rpc('circle_upsert_profile', params: {'payload': payload})
                  .timeout(const Duration(seconds: 15));
              break;
            case 'profile_social':
              await api
                  .rpc(
                    'circle_upsert_social_profile',
                    params: {'payload': payload},
                  )
                  .timeout(const Duration(seconds: 15));
              break;
            case 'request':
              result = await api
                  .rpc(
                    'circle_request_friend',
                    params: {'target': payload['target'], 'expected_user': uid},
                  )
                  .timeout(const Duration(seconds: 15));
              break;
            case 'decide':
              await api
                  .rpc(
                    'circle_decide_request',
                    params: {
                      'request': payload['request'],
                      'accept': payload['accept'],
                      'expected_user': uid,
                    },
                  )
                  .timeout(const Duration(seconds: 15));
              break;
            case 'cancel':
              await api
                  .rpc(
                    'circle_cancel_request',
                    params: {
                      'request': payload['request'],
                      'expected_user': uid,
                    },
                  )
                  .timeout(const Duration(seconds: 15));
              break;
            case 'remove':
              await api
                  .rpc(
                    'circle_remove_friend',
                    params: {
                      'target': payload['target'],
                      'should_block': payload['block'] ?? false,
                      'expected_user': uid,
                    },
                  )
                  .timeout(const Duration(seconds: 15));
              break;
            case 'summary':
              await api
                  .rpc(
                    'circle_publish_summary',
                    params: {
                      'local_day': payload['local_day'],
                      'completed': payload['completed'],
                      'total': payload['total'],
                      'streak': payload['streak'],
                      'heatmap_level': payload['heatmap_level'],
                      'expected_user': uid,
                    },
                  )
                  .timeout(const Duration(seconds: 15));
              break;
            case 'summary_batch':
              await api
                  .rpc(
                    'circle_publish_summaries',
                    params: {
                      'summaries': payload['summaries'],
                      'expected_user': uid,
                    },
                  )
                  .timeout(const Duration(seconds: 20));
              break;
            case 'planner_sharing':
              await api
                  .rpc(
                    'circle_set_planner_sharing',
                    params: {
                      'enabled': payload['enabled'],
                      'expected_user': uid,
                    },
                  )
                  .timeout(const Duration(seconds: 15));
              break;
            default:
              throw StateError('Unknown Circle operation');
          }
          if (!await _isBoundContext(accountId, uid)) return;
          await _applyAcceptedOperation(
            data['operation'] as String,
            payload,
            result,
            accountId,
            uid,
          );
          await _execute(
            'DELETE FROM circle_outbox WHERE id = ? AND local_account_id = ?',
            [Variable.withInt(data['id'] as int), Variable.withInt(accountId)],
          );
        } catch (error) {
          final attempts = (data['attempts'] as int) + 1;
          await _execute(
            "UPDATE circle_outbox SET state='retryable',attempts=?,next_attempt_at=?,last_error=? WHERE id=?",
            [
              Variable.withInt(attempts),
              Variable.withInt(
                DateTime.now()
                    .add(
                      Duration(
                        seconds: min(3600, 15 * (1 << min(attempts, 7))),
                      ),
                    )
                    .millisecondsSinceEpoch,
              ),
              Variable.withString(error.toString()),
              Variable.withInt(data['id'] as int),
            ],
          );
          if (data['operation'] == 'profile') return;
          // Continue so one rejected action cannot block newer actions.
        }
      }
    }
  }

  Future<void> _applyAcceptedOperation(
    String operation,
    Map<String, dynamic> payload,
    dynamic result,
    int accountId,
    String uid,
  ) async {
    final now = Variable.withInt(DateTime.now().millisecondsSinceEpoch);
    if (operation == 'request') {
      final localRequestId = payload['_local_request_id'] as String? ?? '';
      final localRequest = await db
          .customSelect(
            'SELECT other_user_id,status FROM circle_requests WHERE local_account_id=? AND request_id=? LIMIT 1',
            variables: [
              Variable.withInt(accountId),
              Variable.withString(localRequestId),
            ],
          )
          .getSingleOrNull();
      final wasCancelled = localRequest?.data['status'] == 'cancelled';
      final remoteRequestId = result?.toString() ?? '';
      if (remoteRequestId.isEmpty) {
        throw const CircleException('The Circle request was not confirmed.');
      }
      var remoteStatus = 'pending';
      try {
        final sentRequests = await _rpcList('circle_list_requests', {
          'sent': true,
        });
        remoteStatus =
            sentRequests
                .where((row) => row['id']?.toString() == remoteRequestId)
                .map((row) => row['status']?.toString())
                .firstWhere((status) => status != null, orElse: () => null) ??
            'pending';
      } catch (_) {
        // The durable request RPC succeeded. Keep its optimistic state and let
        // the next refresh reconcile Accepted/Pending from the server.
      }
      await _execute(
        'DELETE FROM circle_requests WHERE local_account_id=? AND request_id=?',
        [Variable.withInt(accountId), Variable.withString(localRequestId)],
      );
      await _execute(
        "INSERT OR REPLACE INTO circle_requests(local_account_id,request_id,other_user_id,direction,status,updated_at) VALUES(?,?,?,?,?,?)",
        [
          Variable.withInt(accountId),
          Variable.withString(remoteRequestId),
          Variable.withString(payload['target'] as String),
          Variable.withString('sent'),
          Variable.withString(wasCancelled ? 'cancelled' : remoteStatus),
          now,
        ],
      );
      if (wasCancelled) {
        final cancelRows = await db
            .customSelect(
              "SELECT id,payload_json FROM circle_outbox WHERE local_account_id=? AND auth_user_id=? AND operation='cancel' AND state IN ('pending','retryable')",
              variables: [
                Variable.withInt(accountId),
                Variable.withString(uid),
              ],
            )
            .get();
        for (final row in cancelRows) {
          final cancelPayload = Map<String, dynamic>.from(
            jsonDecode(row.data['payload_json'] as String) as Map,
          );
          if (cancelPayload['request'] != localRequestId) continue;
          cancelPayload['request'] = remoteRequestId;
          await _execute(
            "UPDATE circle_outbox SET payload_json=?,state='pending',next_attempt_at=? WHERE id=? AND local_account_id=?",
            [
              Variable.withString(jsonEncode(cancelPayload)),
              now,
              Variable.withInt(row.data['id'] as int),
              Variable.withInt(accountId),
            ],
          );
        }
      }
    }
    if (operation == 'cancel' || operation == 'decide') {
      await _execute(
        "DELETE FROM circle_requests WHERE local_account_id=? AND request_id=? AND status<>'pending'",
        [
          Variable.withInt(accountId),
          Variable.withString(payload['request'] as String),
        ],
      );
    }
    if (operation == 'summary') {
      await _cachePublishedSummary(uid, payload, accountId);
    }
    if (operation == 'summary_batch') {
      for (final summary in payload['summaries'] as List) {
        await _cachePublishedSummary(
          uid,
          Map<String, dynamic>.from(summary as Map),
          accountId,
        );
      }
    }
  }

  Future<void> _cachePublishedSummary(
    String owner,
    Map<String, dynamic> value, [
    int? cacheAccountId,
  ]) async {
    final day = DateTime.parse(value['local_day'] as String);
    await _execute(
      'INSERT INTO circle_summaries(local_account_id,owner_user_id,local_date,completed_tasks,total_tasks,streak_days,heatmap_level,activity_at) VALUES(?,?,?,?,?,?,?,?) ON CONFLICT(local_account_id,owner_user_id,local_date) DO UPDATE SET completed_tasks=excluded.completed_tasks,total_tasks=excluded.total_tasks,streak_days=excluded.streak_days,heatmap_level=excluded.heatmap_level,activity_at=excluded.activity_at',
      [
        Variable.withInt(cacheAccountId ?? _accountId),
        Variable.withString(owner),
        Variable.withInt(
          DateTime(day.year, day.month, day.day).millisecondsSinceEpoch,
        ),
        value['completed'] == null
            ? const Variable<int>(null)
            : Variable.withInt(value['completed'] as int),
        value['total'] == null
            ? const Variable<int>(null)
            : Variable.withInt(value['total'] as int),
        value['streak'] == null
            ? const Variable<int>(null)
            : Variable.withInt(value['streak'] as int),
        value['heatmap_level'] == null
            ? const Variable<int>(null)
            : Variable.withInt(value['heatmap_level'] as int),
        Variable.withInt(DateTime.now().millisecondsSinceEpoch),
      ],
    );
  }

  Future<void> saveProfile(Map<String, dynamic> profile) async {
    final uid = userId;
    final accountId = _accountId;
    if (uid == null) {
      throw const CircleException('Sign in with Google to use DIMI Circle.');
    }
    if (!await _isBoundContext(accountId, uid)) {
      throw const CircleException(
        'Your account is still switching. Try again in a moment.',
      );
    }
    profile['avatar_url'] ??=
        client?.auth.currentUser?.userMetadata?['avatar_url'] ??
        client?.auth.currentUser?.userMetadata?['picture'];
    profile['expected_user_id'] = uid;
    await _execute(
      'INSERT INTO circle_profiles(local_account_id,auth_user_id,username,display_name,bio,avatar_url,whatsapp_url,instagram_url,x_url,linkedin_url,github_url,other_social_label,other_social_url,whatsapp_id,instagram_id,linkedin_id,github_id,youtube_id,youtube_url,is_public,share_progress,share_streak,share_heatmap,share_planner,updated_at) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(local_account_id,auth_user_id) DO UPDATE SET username=excluded.username,display_name=excluded.display_name,bio=excluded.bio,avatar_url=excluded.avatar_url,whatsapp_url=excluded.whatsapp_url,instagram_url=excluded.instagram_url,x_url=excluded.x_url,linkedin_url=excluded.linkedin_url,github_url=excluded.github_url,other_social_label=excluded.other_social_label,other_social_url=excluded.other_social_url,whatsapp_id=excluded.whatsapp_id,instagram_id=excluded.instagram_id,linkedin_id=excluded.linkedin_id,github_id=excluded.github_id,youtube_id=excluded.youtube_id,youtube_url=excluded.youtube_url,is_public=excluded.is_public,share_progress=excluded.share_progress,share_streak=excluded.share_streak,share_heatmap=excluded.share_heatmap,share_planner=excluded.share_planner,updated_at=excluded.updated_at',
      [
        Variable.withInt(accountId),
        Variable.withString(uid),
        Variable.withString(profile['username'] as String? ?? ''),
        Variable.withString(profile['display_name'] as String? ?? ''),
        Variable.withString(profile['bio'] as String? ?? ''),
        profile['avatar_url'] == null
            ? const Variable<String>(null)
            : Variable.withString(profile['avatar_url'] as String),
        Variable.withString(profile['whatsapp_url'] as String? ?? ''),
        Variable.withString(profile['instagram_url'] as String? ?? ''),
        Variable.withString(profile['x_url'] as String? ?? ''),
        Variable.withString(profile['linkedin_url'] as String? ?? ''),
        Variable.withString(profile['github_url'] as String? ?? ''),
        Variable.withString(profile['other_social_label'] as String? ?? ''),
        Variable.withString(profile['other_social_url'] as String? ?? ''),
        for (final key in const [
          'whatsapp_id',
          'instagram_id',
          'linkedin_id',
          'github_id',
          'youtube_id',
          'youtube_url',
        ])
          Variable.withString(profile[key] as String? ?? ''),
        Variable.withInt(profile['is_public'] == true ? 1 : 0),
        Variable.withInt(profile['share_progress'] == true ? 1 : 0),
        Variable.withInt(profile['share_streak'] == true ? 1 : 0),
        Variable.withInt(profile['share_heatmap'] == true ? 1 : 0),
        Variable.withInt(profile['share_planner'] == true ? 1 : 0),
        Variable.withInt(DateTime.now().millisecondsSinceEpoch),
      ],
    );
    await _queue(
      'profile',
      profile,
      accountContext: accountId,
      userContext: uid,
    );
    if (profile['social_profile_updated'] == true ||
        const [
          'whatsapp_id',
          'whatsapp_url',
          'instagram_id',
          'instagram_url',
          'linkedin_id',
          'linkedin_url',
          'github_id',
          'github_url',
          'youtube_id',
          'youtube_url',
        ].any((key) => (profile[key]?.toString().trim() ?? '').isNotEmpty)) {
      await _queue(
        'profile_social',
        {
          'expected_user_id': uid,
          for (final key in const [
            'whatsapp_id',
            'whatsapp_url',
            'instagram_id',
            'instagram_url',
            'linkedin_id',
            'linkedin_url',
            'github_id',
            'github_url',
            'youtube_id',
            'youtube_url',
          ])
            if (profile.containsKey(key)) key: profile[key],
        },
        accountContext: accountId,
        userContext: uid,
      );
    }
    if (profile.containsKey('share_planner')) {
      await _queue(
        'planner_sharing',
        {'enabled': profile['share_planner'] == true},
        accountContext: accountId,
        userContext: uid,
      );
    }
    if (profile['share_progress'] == true ||
        profile['share_streak'] == true ||
        profile['share_heatmap'] == true) {
      await publishLocalSummaryIfEnabled(force: true);
    }
  }

  Future<void> sendRequest(String target) async {
    final accountId = _accountId;
    final userContext = userId;
    if (userContext == null) {
      throw const CircleException('Sign in with Google to use DIMI Circle.');
    }
    if (!await _isBoundContext(accountId, userContext)) {
      throw const CircleException(
        'Your account is still switching. Try again in a moment.',
      );
    }
    final existing = await db
        .customSelect(
          "SELECT 1 FROM circle_requests WHERE local_account_id=? AND other_user_id=? AND direction='sent' AND status='pending' LIMIT 1",
          variables: [Variable.withInt(accountId), Variable.withString(target)],
        )
        .getSingleOrNull();
    if (existing != null) return;
    final operationId = _id();
    await _execute(
      "INSERT OR IGNORE INTO circle_requests(local_account_id,request_id,other_user_id,direction,status,updated_at) VALUES(?,?,?,?,?,?)",
      [
        Variable.withInt(accountId),
        Variable.withString(operationId),
        Variable.withString(target),
        Variable.withString('sent'),
        Variable.withString('pending'),
        Variable.withInt(DateTime.now().millisecondsSinceEpoch),
      ],
    );
    await _queue(
      'request',
      {'target': target, '_local_request_id': operationId},
      accountContext: accountId,
      userContext: userContext,
    );
  }

  Future<void> decideRequest(String id, {required bool accept}) async {
    final accountId = _accountId;
    final uid = userId;
    if (uid == null) {
      throw const CircleException('Sign in with Google to use DIMI Circle.');
    }
    if (!await _isBoundContext(accountId, uid)) return;
    final request = await db
        .customSelect(
          'SELECT other_user_id FROM circle_requests WHERE local_account_id=? AND request_id=? LIMIT 1',
          variables: [Variable.withInt(accountId), Variable.withString(id)],
        )
        .getSingleOrNull();
    if (_accountId != accountId || userId != uid) return;
    await _execute(
      "UPDATE circle_requests SET status=?,updated_at=? WHERE local_account_id=? AND request_id=?",
      [
        Variable.withString(accept ? 'accepted' : 'rejected'),
        Variable.withInt(DateTime.now().millisecondsSinceEpoch),
        Variable.withInt(accountId),
        Variable.withString(id),
      ],
    );
    if (accept && request != null) {
      await _execute(
        'INSERT OR IGNORE INTO circle_friendships(local_account_id,friend_user_id,created_at) VALUES(?,?,?)',
        [
          Variable.withInt(accountId),
          Variable.withString(request.data['other_user_id'] as String),
          Variable.withInt(DateTime.now().millisecondsSinceEpoch),
        ],
      );
    }
    await _queue(
      'decide',
      {'request': id, 'accept': accept},
      accountContext: accountId,
      userContext: uid,
    );
  }

  Future<void> cancelRequest(String id) async {
    final accountId = _accountId;
    final uid = userId;
    if (uid == null) {
      throw const CircleException('Sign in with Google to use DIMI Circle.');
    }
    if (!await _isBoundContext(accountId, uid)) return;
    await _execute(
      "UPDATE circle_requests SET status='cancelled',updated_at=? WHERE local_account_id=? AND request_id=?",
      [
        Variable.withInt(DateTime.now().millisecondsSinceEpoch),
        Variable.withInt(accountId),
        Variable.withString(id),
      ],
    );
    await _queue(
      'cancel',
      {'request': id},
      accountContext: accountId,
      userContext: uid,
    );
  }

  Future<void> removeFriend(String id, {bool block = false}) async {
    final accountId = _accountId;
    final uid = userId;
    if (uid == null) {
      throw const CircleException('Sign in with Google to use DIMI Circle.');
    }
    if (!await _isBoundContext(accountId, uid)) return;
    await _execute(
      'DELETE FROM circle_friendships WHERE local_account_id=? AND friend_user_id=?',
      [Variable.withInt(accountId), Variable.withString(id)],
    );
    await _execute(
      'DELETE FROM circle_planner_tasks WHERE local_account_id=? AND owner_user_id=?',
      [Variable.withInt(accountId), Variable.withString(id)],
    );
    await _queue(
      'remove',
      {'target': id, 'block': block},
      accountContext: accountId,
      userContext: uid,
    );
  }

  Future<void> publishToday({
    required int? completed,
    required int? total,
    required int? streak,
    required int? heatmapLevel,
    bool force = false,
  }) async {
    final accountId = _accountId;
    final uid = userId;
    if (uid == null || !await _isBoundContext(accountId, uid)) return;
    final day = DateTime.now();
    final payload = {
      'local_day':
          '${day.year.toString().padLeft(4, '0')}-${day.month.toString().padLeft(2, '0')}-${day.day.toString().padLeft(2, '0')}',
      'completed': completed,
      'total': total,
      'streak': streak,
      'heatmap_level': heatmapLevel,
    };
    final pending = await db
        .customSelect(
          "SELECT payload_json FROM circle_outbox WHERE local_account_id=? AND auth_user_id=? AND operation='summary' AND state IN ('pending','retryable') ORDER BY id DESC LIMIT 1",
          variables: [Variable.withInt(accountId), Variable.withString(uid)],
        )
        .getSingleOrNull();
    if (!force && pending != null) {
      final old = Map<String, dynamic>.from(
        jsonDecode(pending.data['payload_json'] as String) as Map,
      );
      if (old['local_day'] == payload['local_day'] &&
          old['completed'] == completed &&
          old['total'] == total &&
          old['streak'] == streak &&
          old['heatmap_level'] == heatmapLevel) {
        return;
      }
    }
    if (!force) {
      final midnight = DateTime(
        day.year,
        day.month,
        day.day,
      ).millisecondsSinceEpoch;
      final cached = await db
          .customSelect(
            'SELECT completed_tasks,total_tasks,streak_days,heatmap_level FROM circle_summaries WHERE local_account_id=? AND owner_user_id=? AND local_date=? LIMIT 1',
            variables: [
              Variable.withInt(accountId),
              Variable.withString(uid),
              Variable.withInt(midnight),
            ],
          )
          .getSingleOrNull();
      if (cached != null &&
          cached.data['completed_tasks'] == completed &&
          cached.data['total_tasks'] == total &&
          cached.data['streak_days'] == streak &&
          cached.data['heatmap_level'] == heatmapLevel) {
        return;
      }
    }
    if (await _isBoundContext(accountId, uid)) {
      await _queue(
        'summary',
        payload,
        accountContext: accountId,
        userContext: uid,
      );
    }
  }

  Future<void> _publishSummaryBatch(
    List<Map<String, dynamic>> summaries, {
    required int accountId,
    required String uid,
  }) async {
    if (summaries.isEmpty || !await _isBoundContext(accountId, uid)) return;
    final payload = {'summaries': summaries};
    final encoded = jsonEncode(payload);
    final pending = await db
        .customSelect(
          "SELECT id,payload_json FROM circle_outbox WHERE local_account_id=? AND auth_user_id=? AND operation='summary_batch' AND state IN ('pending','retryable') ORDER BY id DESC LIMIT 1",
          variables: [Variable.withInt(accountId), Variable.withString(uid)],
        )
        .getSingleOrNull();
    if (pending != null && pending.data['payload_json'] == encoded) return;
    if (pending != null) {
      await _execute(
        "UPDATE circle_outbox SET payload_json=?,state='pending',attempts=0,next_attempt_at=?,last_error=NULL WHERE id=? AND local_account_id=? AND auth_user_id=?",
        [
          Variable.withString(encoded),
          Variable.withInt(DateTime.now().millisecondsSinceEpoch),
          Variable.withInt(pending.data['id'] as int),
          Variable.withInt(accountId),
          Variable.withString(uid),
        ],
      );
    } else {
      await _queue(
        'summary_batch',
        payload,
        accountContext: accountId,
        userContext: uid,
      );
    }
  }

  Future<void> publishLocalSummaryIfEnabled({bool force = false}) async {
    final uid = userId;
    final accountId = _accountId;
    if (uid == null ||
        accountId <= 0 ||
        !await _isBoundContext(accountId, uid)) {
      return;
    }
    final profile = await db
        .customSelect(
          'SELECT share_progress,share_streak,share_heatmap FROM circle_profiles WHERE local_account_id=? AND auth_user_id=? LIMIT 1',
          variables: [Variable.withInt(accountId), Variable.withString(uid)],
        )
        .getSingleOrNull();
    if (profile == null ||
        !(profile.data['share_progress'] == 1 ||
            profile.data['share_streak'] == 1 ||
            profile.data['share_heatmap'] == 1)) {
      return;
    }
    // Circle's progress and heatmap are based on Planner entries. The
    // To-Do-only stream omits these rows (is_planner_entry=true), which made
    // friends with a full planner look like they had no tasks or activity.
    final today = DateTime.now();
    final plannerEntries = await db.taskDao
        .watchPlannerEntriesInRange(
          DateTime(today.year - 1, today.month, today.day),
          DateTime(
            today.year,
            today.month,
            today.day,
          ).add(const Duration(days: 1)),
        )
        .first;
    if (_accountId != accountId || userId != uid) return;
    final streak = currentFullyCompletedPlannerStreak(
      plannerEntries.map(
        (task) => (dueDate: task.dueDate, isCompleted: task.isCompleted),
      ),
    );
    final firstDay = DateTime(today.year - 1, today.month, today.day);
    final todayDate = DateTime(today.year, today.month, today.day);
    final totals = <DateTime, int>{};
    final completions = <DateTime, int>{};
    for (final task in plannerEntries) {
      final due = task.dueDate;
      final date = DateTime(due.year, due.month, due.day);
      totals[date] = (totals[date] ?? 0) + 1;
      if (task.isCompleted) completions[date] = (completions[date] ?? 0) + 1;
    }
    final summaries = <Map<String, dynamic>>[];
    for (
      var day = firstDay;
      !day.isAfter(todayDate);
      day = day.add(const Duration(days: 1))
    ) {
      final dayTotal = totals[day] ?? 0;
      final dayCompleted = completions[day] ?? 0;
      final ratio = dayTotal == 0 ? 0.0 : dayCompleted / dayTotal;
      final heatmapLevel = dayCompleted == 0
          ? 0
          : ratio < .25
          ? 1
          : ratio < .5
          ? 2
          : ratio < .75
          ? 3
          : ratio < 1
          ? 4
          : 5;
      final localDay =
          '${day.year.toString().padLeft(4, '0')}-${day.month.toString().padLeft(2, '0')}-${day.day.toString().padLeft(2, '0')}';
      final item = <String, dynamic>{
        'local_day': localDay,
        'completed': profile.data['share_progress'] == 1 ? dayCompleted : null,
        'total': profile.data['share_progress'] == 1 ? dayTotal : null,
        'streak': profile.data['share_streak'] == 1 ? streak : null,
        'heatmap_level': profile.data['share_heatmap'] == 1
            ? heatmapLevel
            : null,
      };
      if (force || day == todayDate) {
        summaries.add(item);
        continue;
      }
      final cached = await db
          .customSelect(
            'SELECT completed_tasks,total_tasks,streak_days,heatmap_level FROM circle_summaries WHERE local_account_id=? AND owner_user_id=? AND local_date=? LIMIT 1',
            variables: [
              Variable.withInt(accountId),
              Variable.withString(uid),
              Variable.withInt(day.millisecondsSinceEpoch),
            ],
          )
          .getSingleOrNull();
      if (cached == null ||
          cached.data['completed_tasks'] != item['completed'] ||
          cached.data['total_tasks'] != item['total'] ||
          cached.data['streak_days'] != item['streak'] ||
          cached.data['heatmap_level'] != item['heatmap_level']) {
        summaries.add(item);
      }
    }
    if (summaries.isNotEmpty) {
      await _publishSummaryBatch(summaries, accountId: accountId, uid: uid);
    }
  }

  Future<int> localCurrentStreak() async {
    final accountId = _accountId;
    final uid = userId;
    if (uid == null || !await _isBoundContext(accountId, uid)) return 0;
    final todos = await db.taskDao.watchAllPlannerEntries().first;
    if (_accountId != accountId) return 0;
    if (!await _isBoundContext(accountId, uid)) return 0;
    return currentFullyCompletedPlannerStreak(
      todos.map(
        (task) => (dueDate: task.dueDate, isCompleted: task.isCompleted),
      ),
    );
  }

  Future<List<Map<String, dynamic>>> _rpcList(
    String name, [
    Map<String, dynamic>? params,
  ]) async {
    final api = client;
    if (api == null || userId == null) return const [];
    final result = await api
        .rpc(name, params: params)
        .timeout(const Duration(seconds: 15));
    if (result is! List) return const [];
    return result.map((e) => Map<String, dynamic>.from(e as Map)).toList();
  }

  Future<List<Map<String, dynamic>>> search(String query) async =>
      (await searchWithStatus(query)).users;

  /// Returns null when availability cannot be checked online. The database's
  /// UNIQUE constraint remains authoritative for concurrent/offline edits.
  Future<bool?> usernameAvailable(String username) async {
    final normalized = username.trim().toLowerCase();
    if (!RegExp(r'^[a-z0-9._]{4,24}$').hasMatch(normalized)) {
      throw const CircleException('Enter a valid Circle username.');
    }
    final api = client;
    final uid = userId;
    final accountId = _accountId;
    if (api == null || uid == null) return null;
    if (!await _isBoundContext(accountId, uid)) {
      throw const CircleException(
        'Your account is still switching. Try again in a moment.',
      );
    }
    try {
      final result = await api
          .rpc('circle_username_available', params: {'candidate': normalized})
          .timeout(const Duration(seconds: 4));
      if (!await _isBoundContext(accountId, uid)) {
        throw const CircleException(
          'Your account changed. Please try saving the username again.',
        );
      }
      return result == true;
    } catch (error) {
      if (error is CircleException) rethrow;
      return null;
    }
  }

  Future<({List<Map<String, dynamic>> users, bool offline})> searchWithStatus(
    String query,
  ) async {
    final currentUid = userId;
    final accountId = _accountId;
    final normalizedQuery = query
        .trim()
        .replaceFirst(RegExp(r'^@'), '')
        .toLowerCase();
    if (currentUid == null || normalizedQuery.length < 4) {
      return (users: const <Map<String, dynamic>>[], offline: false);
    }
    try {
      final results = await _rpcList('circle_search_users', {
        'query': normalizedQuery,
      }).timeout(const Duration(seconds: 4));
      if (userId != currentUid ||
          !await _isBoundContext(accountId, currentUid)) {
        return (users: const <Map<String, dynamic>>[], offline: false);
      }
      // The indexed server function returns relationship state in one request.
      if (results.every((row) => row.containsKey('circle_state'))) {
        return (
          users: await _overlayLocalRelationshipState(
            results,
            accountId,
            currentUid,
          ),
          offline: false,
        );
      }
      // Keep compatibility with a server that has not received the migration.
      final relationships = await Future.wait([
        friends(),
        requests(sent: true),
        requests(sent: false),
      ]);
      final friendIds = relationships[0].map((r) => r['user_id']).toSet();
      final sentIds = relationships[1]
          .map((r) => r['other_user_id'] ?? r['user_id'])
          .toSet();
      final receivedIds = relationships[2]
          .map((r) => r['other_user_id'] ?? r['user_id'])
          .toSet();
      if (userId != currentUid ||
          !await _isBoundContext(accountId, currentUid)) {
        return (users: const <Map<String, dynamic>>[], offline: false);
      }
      final mapped = results.map((row) {
        final id = row['user_id'];
        final state = friendIds.contains(id)
            ? 'friend'
            : sentIds.contains(id)
            ? 'requested'
            : receivedIds.contains(id)
            ? 'received'
            : 'add';
        return {...row, 'circle_state': state};
      }).toList();
      return (
        users: await _overlayLocalRelationshipState(
          mapped,
          accountId,
          currentUid,
        ),
        offline: false,
      );
    } catch (error) {
      if (userId != currentUid ||
          !await _isBoundContext(accountId, currentUid)) {
        return (users: const <Map<String, dynamic>>[], offline: true);
      }
      return (
        users: await _cachedSearch(normalizedQuery, accountId, currentUid),
        offline: true,
      );
    }
  }

  Future<List<Map<String, dynamic>>> _overlayLocalRelationshipState(
    List<Map<String, dynamic>> results,
    int accountId,
    String uid,
  ) async {
    if (results.isEmpty) return results;
    final targetIds = results
        .map((row) => row['user_id']?.toString())
        .whereType<String>()
        .where((id) => id.isNotEmpty)
        .toSet();
    if (targetIds.isEmpty) return results;
    final placeholders = List.filled(targetIds.length, '?').join(',');
    final targetArgs = targetIds.map(Variable.withString).toList();
    try {
      final relationshipResults = await Future.wait([
        db
            .customSelect(
              'SELECT friend_user_id AS target FROM circle_friendships WHERE local_account_id=? AND friend_user_id IN ($placeholders)',
              variables: [Variable.withInt(accountId), ...targetArgs],
            )
            .get(),
        db
            .customSelect(
              "SELECT other_user_id AS target,direction FROM circle_requests WHERE local_account_id=? AND status='pending' AND other_user_id IN ($placeholders)",
              variables: [Variable.withInt(accountId), ...targetArgs],
            )
            .get(),
        db
            .customSelect(
              'SELECT request_id,other_user_id FROM circle_requests WHERE local_account_id=?',
              variables: [Variable.withInt(accountId)],
            )
            .get(),
        db
            .customSelect(
              "SELECT operation,payload_json FROM circle_outbox WHERE local_account_id=? AND auth_user_id=? AND state IN ('pending','retryable') AND operation IN ('request','decide','cancel','remove') ORDER BY id DESC",
              variables: [
                Variable.withInt(accountId),
                Variable.withString(uid),
              ],
            )
            .get(),
      ]);
      final states = <String, String>{};
      for (final row in relationshipResults[0]) {
        states[row.data['target'] as String] = 'friend';
      }
      for (final row in relationshipResults[1]) {
        final target = row.data['target'] as String;
        states.putIfAbsent(
          target,
          () => row.data['direction'] == 'sent' ? 'requested' : 'received',
        );
      }
      final requestTargets = {
        for (final row in relationshipResults[2])
          row.data['request_id'] as String: row.data['other_user_id'] as String,
      };
      final latestQueuedState = <String, String>{};
      for (final row in relationshipResults[3]) {
        final payload = Map<String, dynamic>.from(
          jsonDecode(row.data['payload_json'] as String) as Map,
        );
        final operation = row.data['operation'] as String;
        final target = operation == 'request' || operation == 'remove'
            ? payload['target']?.toString()
            : requestTargets[payload['request']?.toString()];
        if (target == null || !targetIds.contains(target)) continue;
        latestQueuedState.putIfAbsent(
          target,
          () => switch (operation) {
            'request' => 'requested',
            'decide' => payload['accept'] == true ? 'friend' : 'add',
            _ => 'add',
          },
        );
      }
      if (userId != uid || !await _isBoundContext(accountId, uid)) {
        return const [];
      }
      return results.map((row) {
        final target = row['user_id']?.toString();
        if (target == null) return row;
        return {
          ...row,
          'circle_state':
              latestQueuedState[target] ??
              states[target] ??
              row['circle_state'],
        };
      }).toList();
    } catch (_) {
      return results;
    }
  }

  Future<List<Map<String, dynamic>>> _cachedSearch(
    String query,
    int accountId,
    String uid,
  ) async {
    final prefix = query.trim().replaceFirst('@', '').toLowerCase();
    if (!RegExp(r'^[a-z0-9_.]{4,24}$').hasMatch(prefix)) return const [];
    final rows = await db
        .customSelect(
          '''SELECT p.auth_user_id AS user_id,p.username,p.display_name,p.avatar_url,
        CASE WHEN EXISTS(SELECT 1 FROM circle_friendships f
          WHERE f.local_account_id=p.local_account_id AND f.friend_user_id=p.auth_user_id)
          THEN 'friend'
          WHEN EXISTS(SELECT 1 FROM circle_requests r WHERE r.local_account_id=p.local_account_id
            AND r.other_user_id=p.auth_user_id AND r.direction='sent' AND r.status='pending')
          THEN 'requested'
          WHEN EXISTS(SELECT 1 FROM circle_requests r WHERE r.local_account_id=p.local_account_id
            AND r.other_user_id=p.auth_user_id AND r.direction='received' AND r.status='pending')
          THEN 'received' ELSE 'add' END AS circle_state
        FROM circle_profiles p
        WHERE p.local_account_id=? AND p.auth_user_id<>? AND p.username LIKE ?
          AND (EXISTS(SELECT 1 FROM circle_friendships f WHERE f.local_account_id=p.local_account_id
              AND f.friend_user_id=p.auth_user_id)
            OR EXISTS(SELECT 1 FROM circle_requests r WHERE r.local_account_id=p.local_account_id
              AND r.other_user_id=p.auth_user_id AND r.status='pending'))
        ORDER BY p.username LIMIT 30''',
          variables: [
            Variable.withInt(accountId),
            Variable.withString(uid),
            Variable.withString('$prefix%'),
          ],
        )
        .get();
    if (userId != uid || !await _isBoundContext(accountId, uid)) {
      return const [];
    }
    return rows.map((row) => row.data).toList();
  }

  Future<List<Map<String, dynamic>>> friends() async {
    final accountId = _accountId;
    final uid = userId;
    try {
      final remote = await _rpcList('circle_list_friends');
      if (uid == null || !await _isBoundContext(accountId, uid)) {
        return const [];
      }
      await _execute(
        'DELETE FROM circle_friendships WHERE local_account_id=?',
        [Variable.withInt(accountId)],
      );
      for (final p in remote) {
        if (!await _isBoundContext(accountId, uid)) return const [];
        await _execute(
          'INSERT OR REPLACE INTO circle_friendships(local_account_id,friend_user_id,created_at) VALUES(?,?,?)',
          [
            Variable.withInt(accountId),
            Variable.withString(p['user_id'] as String),
            Variable.withInt(DateTime.now().millisecondsSinceEpoch),
          ],
        );
        await _cacheProfile(p, accountId);
      }
      return remote;
    } catch (_) {
      if (uid == null || !await _isBoundContext(accountId, uid)) {
        return const [];
      }
      return (await db
              .customSelect(
                'SELECT p.auth_user_id AS user_id,p.username,p.display_name,p.avatar_url FROM circle_profiles p INNER JOIN circle_friendships f ON f.friend_user_id=p.auth_user_id AND f.local_account_id=p.local_account_id WHERE p.local_account_id=?',
                variables: [Variable.withInt(_accountId)],
              )
              .get())
          .map((r) => r.data)
          .toList();
    }
  }

  Future<List<Map<String, dynamic>>> requests({required bool sent}) async {
    final accountId = _accountId;
    final uid = userId;
    try {
      final remote = await _rpcList('circle_list_requests', {'sent': sent});
      if (uid == null || !await _isBoundContext(accountId, uid)) {
        return const [];
      }
      // A successful refresh must not erase optimistic operations that are
      // still waiting in the durable outbox (for example, an offline request
      // or a local accept which has not reached Supabase yet).
      final queued = await db
          .customSelect(
            "SELECT operation,payload_json FROM circle_outbox WHERE local_account_id=? AND auth_user_id=? AND state IN ('pending','retryable') AND operation IN ('request','decide','cancel')",
            variables: [Variable.withInt(accountId), Variable.withString(uid)],
          )
          .get();
      final keepIds = <String>{};
      final locallyPendingPeople = <String>{};
      for (final row in queued) {
        final payload = Map<String, dynamic>.from(
          jsonDecode(row.data['payload_json'] as String) as Map,
        );
        if (row.data['operation'] == 'request') {
          final localId = payload['_local_request_id'] as String?;
          if (localId != null) keepIds.add(localId);
          locallyPendingPeople.add(payload['target'] as String);
        } else if (payload['request'] is String) {
          keepIds.add(payload['request'] as String);
        }
      }
      await _execute(
        "DELETE FROM circle_requests WHERE local_account_id=? AND direction=? AND status IN ('pending','accepted','rejected') AND request_id NOT IN (${keepIds.isEmpty ? "''" : List.filled(keepIds.length, '?').join(',')})",
        [
          Variable.withInt(accountId),
          Variable.withString(sent ? 'sent' : 'received'),
          ...keepIds.map(Variable.withString),
        ],
      );
      for (final r in remote) {
        if (!await _isBoundContext(accountId, uid)) return const [];
        // Resolved requests no longer belong in either actionable request
        // list or the local request cache.
        if ((r['status'] as String? ?? 'pending') != 'pending') continue;
        if (locallyPendingPeople.contains(r['other_user_id'] as String)) {
          continue;
        }
        await _execute(
          "INSERT OR REPLACE INTO circle_requests(local_account_id,request_id,other_user_id,direction,status,updated_at) VALUES(?,?,?,?,?,?)",
          [
            Variable.withInt(accountId),
            Variable.withString(r['id'] as String),
            Variable.withString(r['other_user_id'] as String),
            Variable.withString(sent ? 'sent' : 'received'),
            Variable.withString(r['status'] as String? ?? 'pending'),
            Variable.withInt(DateTime.now().millisecondsSinceEpoch),
          ],
        );
        await _cacheProfile(r, accountId);
      }
      return (await db
              .customSelect(
                "SELECT r.request_id AS id,r.other_user_id,p.username,p.display_name,p.avatar_url,r.status FROM circle_requests r LEFT JOIN circle_profiles p ON p.local_account_id=r.local_account_id AND p.auth_user_id=r.other_user_id WHERE r.local_account_id=? AND r.direction=? AND r.status='pending' ORDER BY r.updated_at DESC",
                variables: [
                  Variable.withInt(accountId),
                  Variable.withString(sent ? 'sent' : 'received'),
                ],
              )
              .get())
          .map((row) => row.data)
          .toList();
    } catch (_) {
      if (uid == null || !await _isBoundContext(accountId, uid)) {
        return const [];
      }
      final direction = sent ? 'sent' : 'received';
      if (!await _isBoundContext(accountId, uid)) return const [];
      return (await db
              .customSelect(
                "SELECT r.request_id AS id,r.other_user_id AS user_id,p.username,p.display_name,p.avatar_url,r.status FROM circle_requests r LEFT JOIN circle_profiles p ON p.local_account_id=r.local_account_id AND p.auth_user_id=r.other_user_id WHERE r.local_account_id=? AND r.direction=? AND r.status='pending'",
                variables: [
                  Variable.withInt(_accountId),

                  Variable.withString(direction),
                ],
              )
              .get())
          .map((r) => r.data)
          .toList();
    }
  }

  Future<List<Map<String, dynamic>>> cachedFeed() async {
    final accountId = _accountId;
    final uid = userId;
    if (uid == null) return const [];
    final profiles =
        (await db
                .customSelect(
                  "SELECT p.auth_user_id AS user_id,p.username,p.display_name,p.avatar_url,p.bio,p.share_progress,p.share_streak,p.share_heatmap,p.share_planner,CASE WHEN s.local_date IS NOT NULL THEN strftime('%Y-%m-%d',s.local_date/1000,'unixepoch','localtime') END AS local_date,CASE WHEN p.share_heatmap=1 THEN strftime('%Y-%m-%d',s.local_date/1000,'unixepoch','localtime') END AS heatmap_date,CASE WHEN p.share_progress=1 OR p.auth_user_id=? THEN s.completed_tasks END AS completed_tasks,CASE WHEN p.share_progress=1 OR p.auth_user_id=? THEN s.total_tasks END AS total_tasks,CASE WHEN p.share_streak=1 OR p.auth_user_id=? THEN s.streak_days END AS streak_days,CASE WHEN p.share_heatmap=1 OR p.auth_user_id=? THEN s.heatmap_level END AS heatmap_level,CASE WHEN s.activity_at IS NOT NULL THEN strftime('%Y-%m-%dT%H:%M:%SZ',s.activity_at/1000,'unixepoch') END AS activity_at FROM circle_profiles p LEFT JOIN circle_summaries s ON s.local_account_id=p.local_account_id AND s.owner_user_id=p.auth_user_id AND s.local_date>=strftime('%s','now','-365 days')*1000 WHERE p.local_account_id=? AND (p.auth_user_id=? OR EXISTS(SELECT 1 FROM circle_friendships f WHERE f.local_account_id=p.local_account_id AND f.friend_user_id=p.auth_user_id)) ORDER BY COALESCE(s.activity_at,p.updated_at) DESC LIMIT 10000",
                  variables: [
                    Variable.withString(uid),
                    Variable.withString(uid),
                    Variable.withString(uid),
                    Variable.withString(uid),
                    Variable.withInt(accountId),
                    Variable.withString(uid),
                  ],
                )
                .get())
            .map((r) => r.data)
            .toList();
    final tasks = await db
        .customSelect(
          "SELECT owner_user_id AS user_id,task_id,title,category,strftime('%Y-%m-%d',local_date/1000,'unixepoch','localtime') AS local_date,due_time_hhmm,is_completed FROM circle_planner_tasks WHERE local_account_id=? ORDER BY local_date,due_time_hhmm,title",
          variables: [Variable.withInt(accountId)],
        )
        .get();
    final tasksByUser = <String, List<Map<String, dynamic>>>{};
    for (final task in tasks) {
      final value = task.data;
      tasksByUser.putIfAbsent(value['user_id'] as String, () => []).add(value);
    }
    return profiles
        .map(
          (profile) => {
            ...profile,
            'planner_tasks':
                tasksByUser[profile['user_id']?.toString()] ??
                const <Map<String, dynamic>>[],
          },
        )
        .toList();
  }

  Future<List<Map<String, dynamic>>> feed() async {
    final accountId = _accountId;
    final uid = userId;
    try {
      final friendsFuture = _rpcList('circle_list_friends')
          .then<List<Map<String, dynamic>>?>(
            (rows) => rows,
            onError: (Object _) => null,
          );
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      String isoDay(DateTime day) =>
          '${day.year.toString().padLeft(4, '0')}-${day.month.toString().padLeft(2, '0')}-${day.day.toString().padLeft(2, '0')}';
      final plannerTasksFuture =
          _rpcList('circle_get_shared_planner_tasks', {
            'start_day': isoDay(today),
            'end_day': isoDay(today),
          }).then<List<Map<String, dynamic>>?>(
            (rows) => rows,
            onError: (Object _) => null,
          );
      final yearlyAcrFuture =
          _rpcList('circle_get_year_acr', {
            'start_day': isoDay(DateTime(now.year, 1, 1)),
            'end_day': isoDay(today),
          }).then<List<Map<String, dynamic>>?>(
            (rows) => rows,
            onError: (Object _) => null,
          );
      final remote = await _rpcList('circle_get_feed', {
        'start_day': isoDay(today.subtract(const Duration(days: 365))),
        'end_day': isoDay(today),
      });
      if (uid == null || !await _isBoundContext(accountId, uid)) {
        return const [];
      }
      final friends = await friendsFuture;
      final plannerTasks = await plannerTasksFuture;
      final yearlyAcrRows = await yearlyAcrFuture;
      if (yearlyAcrRows != null) {
        final acrByUser = <String, dynamic>{
          for (final row in yearlyAcrRows)
            if (row['user_id'] != null)
              row['user_id'].toString(): row['average_completion_rate'],
        };
        for (final row in remote) {
          row['yearly_acr'] = acrByUser[row['user_id']?.toString()];
        }
      }
      await db.transaction(() async {
        await _execute(
          'DELETE FROM circle_summaries WHERE local_account_id=?',
          [Variable.withInt(accountId)],
        );
        for (final p in remote) {
          if (!await _isBoundContext(accountId, uid)) {
            throw const CircleException(
              'Your account changed while the Circle feed was refreshing.',
            );
          }
          await _cacheProfile(p, accountId);
          await _cacheRemoteSummary(p, accountId);
        }
        // Preserve the last known friend list if only the secondary RPC failed.
        if (friends != null) {
          await _execute(
            'DELETE FROM circle_friendships WHERE local_account_id=?',
            [Variable.withInt(accountId)],
          );
          for (final friend in friends) {
            if (!await _isBoundContext(accountId, uid)) return;
            final friendId = friend['user_id']?.toString();
            if (friendId == null || friendId.isEmpty) continue;
            await _execute(
              'INSERT OR REPLACE INTO circle_friendships(local_account_id,friend_user_id,created_at) VALUES(?,?,?)',
              [
                Variable.withInt(accountId),
                Variable.withString(friendId),
                Variable.withInt(DateTime.now().millisecondsSinceEpoch),
              ],
            );
            await _cacheProfile(friend, accountId);
          }
        }
        if (plannerTasks != null) {
          await _execute(
            'DELETE FROM circle_planner_tasks WHERE local_account_id=?',
            [Variable.withInt(accountId)],
          );
          for (final task in plannerTasks) {
            if (!await _isBoundContext(accountId, uid)) return;
            final owner = task['user_id']?.toString();
            final taskId = task['task_id']?.toString();
            final dateString = task['local_date']?.toString();
            final day = DateTime.tryParse(dateString ?? '');
            if (owner == null || taskId == null || day == null) continue;
            await _execute(
              'INSERT OR REPLACE INTO circle_planner_tasks(local_account_id,owner_user_id,task_id,title,category,local_date,due_time_hhmm,is_completed,updated_at) VALUES(?,?,?,?,?,?,?,?,?)',
              [
                Variable.withInt(accountId),
                Variable.withString(owner),
                Variable.withString(taskId),
                Variable.withString(task['title'] as String? ?? ''),
                Variable.withString(task['category'] as String? ?? ''),
                Variable.withInt(
                  DateTime(day.year, day.month, day.day).millisecondsSinceEpoch,
                ),
                task['due_time_hhmm'] == null
                    ? const Variable<String>(null)
                    : Variable.withString(task['due_time_hhmm'] as String),
                Variable.withInt(_isTruthy(task['is_completed']) ? 1 : 0),
                Variable.withInt(DateTime.now().millisecondsSinceEpoch),
              ],
            );
          }
        }
      });
      if (!await _isBoundContext(accountId, uid)) {
        return const [];
      }
      final rows = remote
          .where((row) => row['user_id']?.toString() != uid)
          .toList();
      final included = rows.map((row) => row['user_id']?.toString()).toSet();
      // A friend with no shareable daily summary still has a valid feed card.
      // Their card shows the privacy-safe empty state until they share activity.
      final cachedRows = await cachedFeed();
      final cachedByUser = <String, Map<String, dynamic>>{};
      for (final row in cachedRows) {
        final id = row['user_id']?.toString();
        if (id == uid) continue;
        if (id != null) cachedByUser[id] = row;
        if (id != null && included.add(id)) rows.add(row);
      }
      final plannerTasksByUser = <String, List<Map<String, dynamic>>>{};
      for (final task in plannerTasks ?? const <Map<String, dynamic>>[]) {
        final owner = task['user_id']?.toString();
        if (owner == null || owner == uid) continue;
        plannerTasksByUser.putIfAbsent(owner, () => []).add(task);
      }
      return rows
          .map(
            (row) => {
              ...row,
              'planner_tasks':
                  plannerTasksByUser[row['user_id']?.toString()] ??
                  (plannerTasks == null
                      ? const <Map<String, dynamic>>[]
                      : cachedByUser[row['user_id']
                                ?.toString()]?['planner_tasks'] ??
                            const <Map<String, dynamic>>[]),
              'planner_sync_error': plannerTasks == null,
            },
          )
          .toList();
    } catch (error) {
      final cached = await cachedFeed();
      if (cached.isEmpty) {
        throw const CircleException(
          'Circle feed is unavailable. Check your connection and retry.',
        );
      }
      throw const CircleException(
        'Circle could not refresh. Check your connection and try again.',
      );
    }
  }

  Map<String, dynamic> signedInFeedProfile() {
    final uid = userId;
    if (uid == null) return const <String, dynamic>{};
    final user = client?.auth.currentUser;
    final metadata = user?.userMetadata ?? const <String, dynamic>{};
    final username =
        (metadata['username'] as String?)?.trim().isNotEmpty == true
        ? (metadata['username'] as String).trim()
        : (user?.email?.split('@').first ?? '');
    final displayName =
        (metadata['display_name'] as String?)?.trim().isNotEmpty == true
        ? (metadata['display_name'] as String).trim()
        : (metadata['full_name'] as String?)?.trim().isNotEmpty == true
        ? (metadata['full_name'] as String).trim()
        : (metadata['name'] as String?)?.trim().isNotEmpty == true
        ? (metadata['name'] as String).trim()
        : (username.isEmpty ? 'You' : username);
    return {
      'user_id': uid,
      'username': username,
      'display_name': displayName,
      'avatar_url': metadata['avatar_url'] ?? metadata['picture'],
      'share_heatmap': true,
      'share_progress': true,
      'share_streak': true,
      'share_planner': false,
      'local_date': DateTime.now().toIso8601String().substring(0, 10),
      'heatmap_date': null,
      'completed_tasks': null,
      'total_tasks': null,
      'streak_days': null,
      'heatmap_level': null,
      'activity_at': DateTime.now().toUtc().toIso8601String(),
    };
  }

  Future<void> _cacheProfile(
    Map<String, dynamic> p, [
    int? cacheAccountId,
  ]) async {
    final uid = p['user_id'] as String? ?? p['other_user_id'] as String?;
    if (uid == null) return;
    Variable<String> nullableString(String key) => p[key] == null
        ? const Variable<String>(null)
        : Variable.withString(p[key] as String);
    Variable<int> flagValue(String key) =>
        Variable.withInt(p[key] == true ? 1 : 0);
    await _execute(
      'INSERT INTO circle_profiles(local_account_id,auth_user_id,username,display_name,avatar_url,bio,whatsapp_url,instagram_url,x_url,linkedin_url,github_url,other_social_label,other_social_url,is_public,share_progress,share_streak,share_heatmap,share_planner,updated_at) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(local_account_id,auth_user_id) DO UPDATE SET username=CASE WHEN ?=1 THEN excluded.username ELSE circle_profiles.username END,display_name=CASE WHEN ?=1 THEN excluded.display_name ELSE circle_profiles.display_name END,avatar_url=CASE WHEN ?=1 THEN excluded.avatar_url ELSE circle_profiles.avatar_url END,bio=CASE WHEN ?=1 THEN excluded.bio ELSE circle_profiles.bio END,whatsapp_url=CASE WHEN ?=1 THEN excluded.whatsapp_url ELSE circle_profiles.whatsapp_url END,instagram_url=CASE WHEN ?=1 THEN excluded.instagram_url ELSE circle_profiles.instagram_url END,x_url=CASE WHEN ?=1 THEN excluded.x_url ELSE circle_profiles.x_url END,linkedin_url=CASE WHEN ?=1 THEN excluded.linkedin_url ELSE circle_profiles.linkedin_url END,github_url=CASE WHEN ?=1 THEN excluded.github_url ELSE circle_profiles.github_url END,other_social_label=CASE WHEN ?=1 THEN excluded.other_social_label ELSE circle_profiles.other_social_label END,other_social_url=CASE WHEN ?=1 THEN excluded.other_social_url ELSE circle_profiles.other_social_url END,is_public=CASE WHEN ?=1 THEN excluded.is_public ELSE circle_profiles.is_public END,share_progress=CASE WHEN ?=1 THEN excluded.share_progress ELSE circle_profiles.share_progress END,share_streak=CASE WHEN ?=1 THEN excluded.share_streak ELSE circle_profiles.share_streak END,share_heatmap=CASE WHEN ?=1 THEN excluded.share_heatmap ELSE circle_profiles.share_heatmap END,share_planner=CASE WHEN ?=1 THEN excluded.share_planner ELSE circle_profiles.share_planner END,updated_at=excluded.updated_at',
      [
        Variable.withInt(cacheAccountId ?? _accountId),
        Variable.withString(uid),
        Variable.withString(p['username'] as String? ?? ''),
        Variable.withString(p['display_name'] as String? ?? ''),
        nullableString('avatar_url'),
        nullableString('bio'),
        nullableString('whatsapp_url'),
        nullableString('instagram_url'),
        nullableString('x_url'),
        nullableString('linkedin_url'),
        nullableString('github_url'),
        nullableString('other_social_label'),
        nullableString('other_social_url'),
        flagValue('is_public'),
        flagValue('share_progress'),
        flagValue('share_streak'),
        flagValue('share_heatmap'),
        flagValue('share_planner'),
        Variable.withInt(DateTime.now().millisecondsSinceEpoch),
        for (final key in [
          'username',
          'display_name',
          'avatar_url',
          'bio',
          'whatsapp_url',
          'instagram_url',
          'x_url',
          'linkedin_url',
          'github_url',
          'other_social_label',
          'other_social_url',
          'is_public',
          'share_progress',
          'share_streak',
          'share_heatmap',
          'share_planner',
        ])
          Variable.withInt(p.containsKey(key) ? 1 : 0),
      ],
    );
    await _execute(
      'UPDATE circle_profiles SET whatsapp_id=?,instagram_id=?,linkedin_id=?,github_id=?,youtube_id=?,youtube_url=? WHERE local_account_id=? AND auth_user_id=?',
      [
        for (final key in const [
          'whatsapp_id',
          'instagram_id',
          'linkedin_id',
          'github_id',
          'youtube_id',
          'youtube_url',
        ])
          nullableString(key),
        Variable.withInt(cacheAccountId ?? _accountId),
        Variable.withString(uid),
      ],
    );
  }

  /// Loads the signed-in user's profile from Supabase and refreshes its local
  /// cache. The account-scoped cache remains available when the device is
  /// offline or the request fails.
  Future<Map<String, dynamic>?> myProfile() async {
    final accountId = _accountId;
    final uid = userId;
    if (uid == null || !await _isBoundContext(accountId, uid)) return null;

    List<Map<String, dynamic>> rows = const [];
    try {
      rows = await _rpcList('circle_get_profile', {'target': uid});
    } catch (_) {
      // Keep using the account-bound local profile when the server is
      // unavailable; offline viewing must not block the profile screen.
    }
    if (rows.isNotEmpty && await _isBoundContext(accountId, uid)) {
      await _cacheProfile(rows.first, accountId);
      if (await _isBoundContext(accountId, uid)) return rows.first;
      return null;
    }

    if (!await _isBoundContext(accountId, uid)) return null;
    final cached = await db
        .customSelect(
          'SELECT * FROM circle_profiles WHERE local_account_id=? AND auth_user_id=? LIMIT 1',
          variables: [Variable.withInt(accountId), Variable.withString(uid)],
        )
        .getSingleOrNull();
    if (!await _isBoundContext(accountId, uid)) return null;
    return cached?.data;
  }

  Future<void> _cacheRemoteSummary(
    Map<String, dynamic> p, [
    int? cacheAccountId,
  ]) async {
    final owner = p['user_id'] as String;
    final today = DateTime.now();
    final dateValue =
        p['heatmap_date'] ??
        p['local_date'] ??
        '${today.year.toString().padLeft(4, '0')}-${today.month.toString().padLeft(2, '0')}-${today.day.toString().padLeft(2, '0')}';
    final day = DateTime.parse(dateValue as String);
    final activity =
        DateTime.tryParse(p['activity_at']?.toString() ?? '') ?? DateTime.now();
    await _execute(
      'INSERT INTO circle_summaries(local_account_id,owner_user_id,local_date,completed_tasks,total_tasks,streak_days,heatmap_level,activity_at) VALUES(?,?,?,?,?,?,?,?) ON CONFLICT(local_account_id,owner_user_id,local_date) DO UPDATE SET completed_tasks=excluded.completed_tasks,total_tasks=excluded.total_tasks,streak_days=excluded.streak_days,heatmap_level=excluded.heatmap_level,activity_at=excluded.activity_at',
      [
        Variable.withInt(cacheAccountId ?? _accountId),
        Variable.withString(owner),
        Variable.withInt(
          DateTime(day.year, day.month, day.day).millisecondsSinceEpoch,
        ),
        p['completed_tasks'] == null
            ? const Variable<int>(null)
            : Variable.withInt(p['completed_tasks'] as int),
        p['total_tasks'] == null
            ? const Variable<int>(null)
            : Variable.withInt(p['total_tasks'] as int),
        p['streak_days'] == null
            ? const Variable<int>(null)
            : Variable.withInt(p['streak_days'] as int),
        p['heatmap_level'] == null
            ? const Variable<int>(null)
            : Variable.withInt(p['heatmap_level'] as int),
        Variable.withInt(activity.millisecondsSinceEpoch),
      ],
    );
  }

  Future<List<Map<String, dynamic>>> cachedNotifications() async {
    final accountId = _accountId;
    return (await db
            .customSelect(
              'SELECT notification_id AS id,actor_name AS display_name,kind,created_at FROM circle_notification_cache WHERE local_account_id=? AND is_read=0 ORDER BY created_at DESC LIMIT 100',
              variables: [Variable.withInt(accountId)],
            )
            .get())
        .map((row) => row.data)
        .toList();
  }

  Future<int> unreadNotificationCount() async {
    final accountId = _accountId;
    final uid = userId;
    if (uid != null && await _isBoundContext(accountId, uid)) {
      try {
        final count = await client?.rpc('circle_unread_notification_count');
        if (count is num && await _isBoundContext(accountId, uid)) {
          return count.toInt();
        }
      } catch (_) {
        // Use the account-scoped local notification cache while offline.
      }
    }
    final result = await db
        .customSelect(
          'SELECT COUNT(*) AS count FROM circle_notification_cache WHERE local_account_id=? AND is_read=0',
          variables: [Variable.withInt(accountId)],
        )
        .getSingle();
    return result.data['count'] as int? ?? 0;
  }

  Future<void> markAllNotificationsRead() async {
    final accountId = _accountId;
    final uid = userId;
    await _execute(
      'UPDATE circle_notification_cache SET is_read=1 WHERE local_account_id=? AND is_read=0',
      [Variable.withInt(accountId)],
    );
    if (uid == null || !await _isBoundContext(accountId, uid)) return;
    try {
      await client?.rpc('circle_mark_all_notifications_read');
    } catch (_) {
      // Local read state is durable; the server read state reconciles online.
    }
  }

  Future<List<Map<String, dynamic>>> notifications() async {
    final accountId = _accountId;
    final uid = userId;
    if (uid == null || !await _isBoundContext(accountId, uid)) return const [];
    try {
      final remote = await _rpcList('circle_get_notifications');
      if (!await _isBoundContext(accountId, uid)) return const [];
      final visible = <Map<String, dynamic>>[];
      for (final notice in remote) {
        final id = notice['id'] as String;
        final exists = await db
            .customSelect(
              'SELECT is_read FROM circle_notification_cache WHERE local_account_id=? AND notification_id=?',
              variables: [Variable.withInt(accountId), Variable.withString(id)],
            )
            .getSingleOrNull();
        if (exists?.data['is_read'] == 1) {
          try {
            await client?.rpc(
              'circle_mark_notification_read',
              params: {'notification': id},
            );
          } catch (_) {}
          continue;
        }
        if (exists != null) {
          visible.add(notice);
          continue;
        }
        await _execute(
          'INSERT OR IGNORE INTO circle_notification_cache(local_account_id,notification_id,actor_name,kind,created_at) VALUES(?,?,?,?,?)',
          [
            Variable.withInt(accountId),
            Variable.withString(id),
            Variable.withString(
              notice['display_name'] as String? ?? 'A friend',
            ),
            Variable.withString(notice['kind'] as String),
            Variable.withInt(
              DateTime.tryParse(notice['created_at']?.toString() ?? '')
                      ?.millisecondsSinceEpoch ??
                  DateTime.now().millisecondsSinceEpoch,
            ),
          ],
        );
        final kind = notice['kind']?.toString();
        final title = switch (kind) {
          'friend_request' => 'Circle request received',
          'request_declined' => 'Circle request declined',
          _ => 'Circle request accepted',
        };
        final action = switch (kind) {
          'friend_request' => 'sent you a Circle request',
          'request_declined' => 'declined your Circle request',
          _ => 'accepted your Circle request',
        };
        if (!await _isBoundContext(accountId, uid)) break;
        await NotificationService.instance.showCircleNotification(
          scope: '$accountId:$uid',
          id: id,
          title: title,
          body: '${notice['display_name']} $action',
        );
        visible.add(notice);
      }
      return visible;
    } catch (_) {
      return (await db
              .customSelect(
                'SELECT notification_id AS id,actor_name AS display_name,kind,created_at FROM circle_notification_cache WHERE local_account_id=? AND is_read=0 ORDER BY created_at DESC LIMIT 100',
                variables: [Variable.withInt(accountId)],
              )
              .get())
          .map((r) => r.data)
          .toList();
    }
  }

  Future<Map<String, dynamic>?> profile(String target) async {
    final accountId = _accountId;
    final uid = userId;
    if (uid == null || !await _isBoundContext(accountId, uid)) return null;
    try {
      final rows = await _rpcList('circle_get_profile', {'target': target});
      if (rows.isEmpty ||
          userId != uid ||
          !await _isBoundContext(accountId, uid)) {
        return null;
      }
      await _cacheProfile(rows.first, accountId);
      return rows.first;
    } catch (error) {
      if (!await _isBoundContext(accountId, uid)) return null;
      if (_isProfileUnavailable(error)) {
        await _forgetUnavailableProfile(target, accountId);
        return null;
      }
      final cached = await db
          .customSelect(
            'SELECT * FROM circle_profiles WHERE local_account_id=? AND auth_user_id=? LIMIT 1',
            variables: [
              Variable.withInt(accountId),
              Variable.withString(target),
            ],
          )
          .getSingleOrNull();
      return cached?.data;
    }
  }

  Future<List<Map<String, dynamic>>> profileSummaries(String target) async {
    final accountId = _accountId;
    final uid = userId;
    try {
      final rows = await _rpcList('circle_get_profile_summaries', {
        'target': target,
      });
      if (uid == null || !await _isBoundContext(accountId, uid)) {
        return const [];
      }
      await _execute(
        'DELETE FROM circle_summaries WHERE local_account_id=? AND owner_user_id=?',
        [Variable.withInt(accountId), Variable.withString(target)],
      );
      for (final row in rows) {
        if (!await _isBoundContext(accountId, uid)) return const [];
        await _cacheRemoteSummary(row, accountId);
      }
      return rows;
    } catch (error) {
      if (uid != null &&
          await _isBoundContext(accountId, uid) &&
          _isProfileUnavailable(error)) {
        await _forgetUnavailableProfile(target, accountId);
        return const [];
      }
      return (await db
              .customSelect(
                "SELECT owner_user_id AS user_id,strftime('%Y-%m-%d',local_date/1000,'unixepoch','localtime') AS local_date,CASE WHEN (SELECT share_heatmap FROM circle_profiles WHERE local_account_id=? AND auth_user_id=?)=1 THEN strftime('%Y-%m-%d',local_date/1000,'unixepoch','localtime') END AS heatmap_date,completed_tasks,total_tasks,streak_days,heatmap_level,strftime('%Y-%m-%dT%H:%M:%SZ',activity_at/1000,'unixepoch') AS activity_at FROM circle_summaries WHERE local_account_id=? AND owner_user_id=? ORDER BY local_date DESC LIMIT 365",
                variables: [
                  Variable.withInt(accountId),
                  Variable.withString(target),
                  Variable.withInt(accountId),
                  Variable.withString(target),
                ],
              )
              .get())
          .map((row) => row.data)
          .toList();
    }
  }

  Future<void> markNotificationRead(String id) async {
    final accountId = _accountId;
    final uid = userId;
    await _execute(
      'UPDATE circle_notification_cache SET is_read=1 WHERE local_account_id=? AND notification_id=?',
      [Variable.withInt(accountId), Variable.withString(id)],
    );
    if (uid != null && await _isBoundContext(accountId, uid)) {
      try {
        await client?.rpc(
          'circle_mark_notification_read',
          params: {'notification': id},
        );
      } catch (_) {}
    }
  }
}

class CircleException implements Exception {
  const CircleException(this.message);
  final String message;
  @override
  String toString() => message;
}

bool _isTruthy(dynamic value) => value == true || value == 1;
