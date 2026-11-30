import 'dart:convert';

import 'package:dimi_app/data/database.dart';
import 'package:dimi_app/features/circle/data/circle_repository.dart';
import 'package:drift/drift.dart' show Value, Variable;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

String _jwt(String userId) {
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  String enc(Object value) =>
      base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
  return '${enc({'alg': 'HS256', 'typ': 'JWT'})}.${enc({'sub': userId, 'aud': 'authenticated', 'role': 'authenticated', 'iat': now, 'exp': now + 3600})}.${enc('signature')}';
}

Map<String, dynamic> _authUser(String userId) => {
  'id': userId,
  'aud': 'authenticated',
  'role': 'authenticated',
  'email': '$userId@example.test',
  'app_metadata': {
    'provider': 'google',
    'providers': ['google'],
  },
  'user_metadata': {},
  'created_at': '2026-01-01T00:00:00.000Z',
  'updated_at': '2026-01-01T00:00:00.000Z',
};

Future<SupabaseClient> _client(String userId, MockClient httpClient) async {
  final client = SupabaseClient(
    'https://circle-test.supabase.co',
    'test-publishable-key',
    authOptions: const AuthClientOptions(autoRefreshToken: false),
    httpClient: httpClient,
  );
  await client.auth.setSession('test-refresh-token', accessToken: _jwt(userId));
  return client;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'profile hydration calls the authenticated RPC and caches its fields',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      const userId = 'circle-user-1';
      final accountId = await db.localAccountDao.ensureAuthenticatedAccount(
        userId: userId,
        email: '$userId@example.test',
        displayName: 'Circle User',
        avatarUrl: null,
      );
      db.setActiveAccountId(accountId);
      var rpcCalled = false;
      final api = await _client(
        userId,
        MockClient((request) async {
          if (request.url.path.endsWith('/auth/v1/user')) {
            return http.Response(
              jsonEncode(_authUser(userId)),
              200,
              request: request,
            );
          }
          if (request.url.path.endsWith('/rest/v1/rpc/circle_get_profile')) {
            rpcCalled = true;
            expect(jsonDecode(request.body), {'target': userId});
            return http.Response(
              jsonEncode([
                {
                  'user_id': userId,
                  'username': 'circle.user',
                  'display_name': 'Circle User',
                  'avatar_url': 'https://example.test/avatar.png',
                  'bio': 'Working on routines',
                  'whatsapp_url': null,
                  'instagram_url': 'https://instagram.com/circle.user',
                  'is_public': false,
                  'share_progress': true,
                  'share_streak': false,
                  'share_heatmap': true,
                },
              ]),
              200,
              request: request,
            );
          }
          return http.Response('{}', 404, request: request);
        }),
      );

      final rpcResult = await api.rpc(
        'circle_get_profile',
        params: {'target': userId},
      );
      expect(rpcResult, isA<List>());
      final profile = await CircleRepository(db, api).myProfile();
      expect(rpcCalled, isTrue);
      expect(profile?['username'], 'circle.user');
      final cached = await db
          .customSelect(
            'SELECT * FROM circle_profiles WHERE local_account_id=? AND auth_user_id=?',
            variables: [
              Variable.withInt(accountId),
              Variable.withString(userId),
            ],
          )
          .getSingle();
      expect(cached.data['bio'], 'Working on routines');
      expect(cached.data['share_progress'], 1);
      expect(cached.data['share_streak'], 0);
      expect(cached.data['share_heatmap'], 1);

      await api.dispose();
      await db.close();
    },
  );

  test(
    'profile loading refuses a local account bound to another auth user',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      final accountId = await db.localAccountDao.ensureAuthenticatedAccount(
        userId: 'circle-user-2',
        email: 'circle-user-2@example.test',
        displayName: 'Other User',
        avatarUrl: null,
      );
      db.setActiveAccountId(accountId);
      final api = await _client(
        'circle-user-1',
        MockClient((request) async {
          if (request.url.path.endsWith('/auth/v1/user')) {
            return http.Response(
              jsonEncode(_authUser('circle-user-1')),
              200,
              request: request,
            );
          }
          fail('RPC must not be called with a mismatched local account');
        }),
      );

      expect(await CircleRepository(db, api).myProfile(), isNull);
      await api.dispose();
      await db.close();
    },
  );

  test('failed profile sync is retained and succeeds on retry', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    const userId = 'circle-retry-user';
    final accountId = await db.localAccountDao.ensureAuthenticatedAccount(
      userId: userId,
      email: '$userId@example.test',
      displayName: 'Retry User',
      avatarUrl: null,
    );
    db.setActiveAccountId(accountId);
    var upsertAttempts = 0;
    final api = await _client(
      userId,
      MockClient((request) async {
        if (request.url.path.endsWith('/auth/v1/user')) {
          return http.Response(
            jsonEncode(_authUser(userId)),
            200,
            request: request,
          );
        }
        if (request.url.path.endsWith('/rest/v1/rpc/circle_upsert_profile')) {
          upsertAttempts++;
          if (upsertAttempts == 1) {
            return http.Response(
              jsonEncode({'message': 'temporary failure'}),
              503,
              request: request,
            );
          }
          return http.Response('', 204, request: request);
        }
        return http.Response('{}', 404, request: request);
      }),
    );
    final repository = CircleRepository(db, api);

    await repository.saveProfile({
      'username': 'retry.user',
      'display_name': 'Retry User',
      'bio': '',
      'whatsapp_url': '',
      'instagram_url': '',
      'is_public': false,
      'share_progress': false,
      'share_streak': false,
      'share_heatmap': false,
    });
    // Network retries run in the background so saving stays local-first.
    await repository.syncPending();
    final pending = await db
        .customSelect(
          'SELECT attempts,state FROM circle_outbox WHERE local_account_id=? AND auth_user_id=?',
          variables: [Variable.withInt(accountId), Variable.withString(userId)],
        )
        .getSingle();
    expect(pending.data['attempts'], 1);
    expect(pending.data['state'], 'retryable');

    await db.customStatement(
      'UPDATE circle_outbox SET next_attempt_at=0 WHERE local_account_id=? AND auth_user_id=?',
      [accountId, userId],
    );
    await repository.syncPending();
    final remaining = await db
        .customSelect(
          'SELECT COUNT(*) AS count FROM circle_outbox WHERE local_account_id=? AND auth_user_id=?',
          variables: [Variable.withInt(accountId), Variable.withString(userId)],
        )
        .getSingle();
    expect(upsertAttempts, 2);
    expect(remaining.data['count'], 0);

    await api.dispose();
    await db.close();
  });

  test('server denial clears cached shared summaries', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    const userId = 'circle-cache-owner';
    const friendId = 'circle-now-private';
    final accountId = await db.localAccountDao.ensureAuthenticatedAccount(
      userId: userId,
      email: '$userId@example.test',
      displayName: 'Cache Reader',
      avatarUrl: null,
    );
    db.setActiveAccountId(accountId);
    final today = DateTime.now();
    final date = DateTime(
      today.year,
      today.month,
      today.day,
    ).millisecondsSinceEpoch;
    await db.customStatement(
      'INSERT INTO circle_summaries(local_account_id,owner_user_id,local_date,completed_tasks,total_tasks,streak_days,heatmap_level,activity_at) VALUES(?,?,?,?,?,?,?,?)',
      [accountId, friendId, date, 4, 5, 12, 3, date],
    );
    final api = await _client(
      userId,
      MockClient((request) async {
        if (request.url.path.endsWith('/auth/v1/user')) {
          return http.Response(
            jsonEncode(_authUser(userId)),
            200,
            request: request,
          );
        }
        return http.Response(
          jsonEncode({'message': 'profile unavailable', 'code': 'P0001'}),
          400,
          request: request,
        );
      }),
    );

    expect(await CircleRepository(db, api).profileSummaries(friendId), isEmpty);
    final count = await db
        .customSelect(
          'SELECT COUNT(*) AS count FROM circle_summaries WHERE local_account_id=? AND owner_user_id=?',
          variables: [
            Variable.withInt(accountId),
            Variable.withString(friendId),
          ],
        )
        .getSingle();
    expect(count.data['count'], 0);

    await api.dispose();
    await db.close();
  });

  test(
    'repeated offline friend request taps queue only one operation',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      const userId = 'circle-requester';
      const targetId = 'circle-request-target';
      final accountId = await db.localAccountDao.ensureAuthenticatedAccount(
        userId: userId,
        email: '$userId@example.test',
        displayName: 'Requester',
        avatarUrl: null,
      );
      db.setActiveAccountId(accountId);
      final api = await _client(
        userId,
        MockClient((request) async {
          if (request.url.path.endsWith('/auth/v1/user')) {
            return http.Response(
              jsonEncode(_authUser(userId)),
              200,
              request: request,
            );
          }
          if (request.url.path.endsWith('/rest/v1/rpc/circle_request_friend')) {
            return http.Response(
              jsonEncode({'message': 'temporary offline'}),
              503,
              request: request,
            );
          }
          return http.Response('{}', 404, request: request);
        }),
      );
      final repository = CircleRepository(db, api);

      await repository.sendRequest(targetId);
      await repository.sendRequest(targetId);
      final requests = await db
          .customSelect(
            'SELECT COUNT(*) AS count FROM circle_requests WHERE local_account_id=? AND other_user_id=? AND direction=\'sent\' AND status=\'pending\'',
            variables: [
              Variable.withInt(accountId),
              Variable.withString(targetId),
            ],
          )
          .getSingle();
      final queued = await db
          .customSelect(
            "SELECT COUNT(*) AS count FROM circle_outbox WHERE local_account_id=? AND auth_user_id=? AND operation='request'",
            variables: [
              Variable.withInt(accountId),
              Variable.withString(userId),
            ],
          )
          .getSingle();
      expect(requests.data['count'], 1);
      expect(queued.data['count'], 1);

      await api.dispose();
      await db.close();
    },
  );

  test(
    'optimistic request state wins over a stale server search result',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      const userId = 'circle-optimistic-search-user';
      const targetId = 'circle-optimistic-search-target';
      final accountId = await db.localAccountDao.ensureAuthenticatedAccount(
        userId: userId,
        email: '$userId@example.test',
        displayName: 'Search User',
        avatarUrl: null,
      );
      db.setActiveAccountId(accountId);
      final api = await _client(
        userId,
        MockClient((request) async {
          if (request.url.path.endsWith('/auth/v1/user')) {
            return http.Response(
              jsonEncode(_authUser(userId)),
              200,
              request: request,
            );
          }
          if (request.url.path.endsWith('/rest/v1/rpc/circle_search_users')) {
            return http.Response(
              jsonEncode([
                {
                  'user_id': targetId,
                  'username': 'target.person',
                  'display_name': 'Target Person',
                  'avatar_url': null,
                  'is_public': true,
                  'circle_state': 'add',
                },
              ]),
              200,
              request: request,
            );
          }
          if (request.url.path.endsWith('/rest/v1/rpc/circle_request_friend')) {
            return http.Response(
              jsonEncode({'message': 'offline'}),
              503,
              request: request,
            );
          }
          return http.Response('{}', 404, request: request);
        }),
      );
      final repository = CircleRepository(db, api);

      await repository.sendRequest(targetId);
      await repository.syncPending();
      final results = await repository.search('target');
      expect(results.single['circle_state'], 'requested');

      await api.dispose();
      await db.close();
    },
  );

  test(
    'canceling an offline queued request uses its server id after retry',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      const userId = 'circle-cancel-queued-user';
      const targetId = 'circle-cancel-queued-target';
      const serverRequestId = '00000000-0000-4000-8000-000000000042';
      final accountId = await db.localAccountDao.ensureAuthenticatedAccount(
        userId: userId,
        email: '$userId@example.test',
        displayName: 'Cancel User',
        avatarUrl: null,
      );
      db.setActiveAccountId(accountId);
      var online = false;
      String? cancelledServerId;
      final api = await _client(
        userId,
        MockClient((request) async {
          if (request.url.path.endsWith('/auth/v1/user')) {
            return http.Response(
              jsonEncode(_authUser(userId)),
              200,
              request: request,
            );
          }
          if (request.url.path.endsWith('/rest/v1/rpc/circle_request_friend')) {
            if (!online)
              return http.Response(
                '{"message":"offline"}',
                503,
                request: request,
              );
            return http.Response(
              jsonEncode(serverRequestId),
              200,
              request: request,
            );
          }
          if (request.url.path.endsWith('/rest/v1/rpc/circle_cancel_request')) {
            final requestId = jsonDecode(request.body)['request'] as String;
            if (requestId == serverRequestId) {
              cancelledServerId = requestId;
              return http.Response('', 204, request: request);
            }
            return http.Response(
              '{"message":"request id is not a UUID"}',
              400,
              request: request,
            );
          }
          return http.Response('{}', 404, request: request);
        }),
      );
      final repository = CircleRepository(db, api);

      await repository.sendRequest(targetId);
      await repository.syncPending();
      final localRequest = await db
          .customSelect(
            "SELECT request_id FROM circle_requests WHERE local_account_id=? AND other_user_id=? AND direction='sent' AND status='pending'",
            variables: [
              Variable.withInt(accountId),
              Variable.withString(targetId),
            ],
          )
          .getSingle();
      await repository.cancelRequest(localRequest.data['request_id'] as String);
      await repository.syncPending();
      online = true;
      await db.customStatement(
        'UPDATE circle_outbox SET next_attempt_at=0 WHERE local_account_id=?',
        [accountId],
      );
      await repository.syncPending();

      expect(cancelledServerId, serverRequestId);
      final remaining = await db
          .customSelect(
            'SELECT COUNT(*) AS count FROM circle_outbox WHERE local_account_id=?',
            variables: [Variable.withInt(accountId)],
          )
          .getSingle();
      expect(remaining.data['count'], 0);

      await api.dispose();
      await db.close();
    },
  );

  test('feed and notifications hydrate from authenticated Circle RPCs', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    const userId = 'circle-feed-reader';
    const friendId = 'circle-feed-friend';
    const noticeId = '00000000-0000-4000-8000-000000000001';
    final accountId = await db.localAccountDao.ensureAuthenticatedAccount(
      userId: userId,
      email: '$userId@example.test',
      displayName: 'Feed Reader',
      avatarUrl: null,
    );
    db.setActiveAccountId(accountId);
    var noticeRead = false;
    final api = await _client(
      userId,
      MockClient((request) async {
        if (request.url.path.endsWith('/auth/v1/user')) {
          return http.Response(
            jsonEncode(_authUser(userId)),
            200,
            request: request,
          );
        }
        if (request.url.path.endsWith('/rest/v1/rpc/circle_get_feed')) {
          final day = DateTime.now();
          final localDate =
              '${day.year.toString().padLeft(4, '0')}-${day.month.toString().padLeft(2, '0')}-${day.day.toString().padLeft(2, '0')}';
          return http.Response(
            jsonEncode([
              {
                'user_id': friendId,
                'username': 'feed.friend',
                'display_name': 'Feed Friend',
                'avatar_url': null,
                'bio': null,
                'whatsapp_url': null,
                'instagram_url': null,
                'is_public': false,
                'share_heatmap': true,
                'share_progress': true,
                'share_streak': true,
                'share_planner': true,
                'local_date': localDate,
                'heatmap_date': localDate,
                'completed_tasks': 3,
                'total_tasks': 4,
                'streak_days': 8,
                'heatmap_level': 3,
                'activity_at': DateTime.now().toUtc().toIso8601String(),
              },
            ]),
            200,
            request: request,
          );
        }
        if (request.url.path.endsWith(
          '/rest/v1/rpc/circle_get_shared_planner_tasks',
        )) {
          final day = DateTime.now();
          final localDate =
              '${day.year.toString().padLeft(4, '0')}-${day.month.toString().padLeft(2, '0')}-${day.day.toString().padLeft(2, '0')}';
          return http.Response(
            jsonEncode([
              {
                'user_id': friendId,
                'task_id': 'friend-planner-task-1',
                'title': 'Study for exam',
                'category': 'Study',
                'local_date': localDate,
                'due_time_hhmm': '18:30',
                'is_completed': false,
              },
            ]),
            200,
            request: request,
          );
        }
        if (request.url.path.endsWith(
          '/rest/v1/rpc/circle_get_notifications',
        )) {
          return http.Response(
            jsonEncode(
              noticeRead
                  ? []
                  : [
                      {
                        'id': noticeId,
                        'actor_id': friendId,
                        'username': 'feed.friend',
                        'display_name': 'Feed Friend',
                        'kind': 'friend_request',
                        'created_at': DateTime.now().toUtc().toIso8601String(),
                        'request_id': '00000000-0000-4000-8000-000000000002',
                      },
                    ],
            ),
            200,
            request: request,
          );
        }
        if (request.url.path.endsWith(
          '/rest/v1/rpc/circle_mark_notification_read',
        )) {
          noticeRead = true;
          return http.Response('', 204, request: request);
        }
        return http.Response('{}', 404, request: request);
      }),
    );
    final repository = CircleRepository(db, api);

    final feed = await repository.feed();
    expect(feed, hasLength(1));
    expect(feed.single['completed_tasks'], 3);
    expect(
      (feed.single['planner_tasks'] as List).single['title'],
      'Study for exam',
    );
    final summary = await db
        .customSelect(
          'SELECT completed_tasks,total_tasks,streak_days,heatmap_level FROM circle_summaries WHERE local_account_id=? AND owner_user_id=?',
          variables: [
            Variable.withInt(accountId),
            Variable.withString(friendId),
          ],
        )
        .getSingle();
    expect(summary.data['completed_tasks'], 3);
    expect(summary.data['total_tasks'], 4);

    final notifications = await repository.notifications();
    expect(notifications, hasLength(1));
    expect(notifications.single['kind'], 'friend_request');
    await repository.markNotificationRead(noticeId);
    expect(await repository.notifications(), isEmpty);

    await api.dispose();
    await db.close();
  });

  test('publishes Planner counts and a full yearly heatmap batch', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    const userId = 'circle-planner-publisher';
    final accountId = await db.localAccountDao.ensureAuthenticatedAccount(
      userId: userId,
      email: '$userId@example.test',
      displayName: 'Planner Publisher',
      avatarUrl: null,
    );
    db.setActiveAccountId(accountId);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    for (var i = 0; i < 4; i++) {
      await db.taskDao.insertTask(
        TasksCompanion.insert(
          title: 'Planner task $i',
          category: 'Personal',
          dueDate: today,
          isPlannerEntry: const Value(true),
          isCompleted: Value(i == 0),
          completedAt: Value(i == 0 ? now : null),
          createdAt: now,
        ),
      );
    }
    await db.customStatement(
      "INSERT INTO circle_profiles(local_account_id,auth_user_id,username,display_name,share_progress,share_streak,share_heatmap) VALUES(?,?,?,?,1,1,1)",
      [accountId, userId, 'planner.publisher', 'Planner Publisher'],
    );

    Map<String, dynamic>? batch;
    final api = await _client(
      userId,
      MockClient((request) async {
        if (request.url.path.endsWith('/auth/v1/user')) {
          return http.Response(
            jsonEncode(_authUser(userId)),
            200,
            request: request,
          );
        }
        if (request.url.path.endsWith(
          '/rest/v1/rpc/circle_publish_summaries',
        )) {
          batch = Map<String, dynamic>.from(jsonDecode(request.body) as Map);
          return http.Response('', 204, request: request);
        }
        return http.Response('{}', 404, request: request);
      }),
    );

    final repository = CircleRepository(db, api);
    await repository.publishLocalSummaryIfEnabled(force: true);
    await repository.syncPending();

    final summaries = (batch?['summaries'] as List?)
        ?.cast<Map<String, dynamic>>();
    expect(summaries, isNotNull);
    expect(summaries, hasLength(366));
    final todaySummary = summaries!.singleWhere(
      (summary) =>
          summary['local_day'] ==
          '${today.year.toString().padLeft(4, '0')}-${today.month.toString().padLeft(2, '0')}-${today.day.toString().padLeft(2, '0')}',
    );
    expect(todaySummary['total'], 4);
    expect(todaySummary['completed'], 1);
    expect(todaySummary['streak'], 0);
    expect(todaySummary['heatmap_level'], 2);

    await api.dispose();
    await db.close();
  });

  test(
    'offline search returns cached friends with the correct button state',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      const userId = 'circle-offline-search-user';
      const friendId = 'circle-offline-search-friend';
      final accountId = await db.localAccountDao.ensureAuthenticatedAccount(
        userId: userId,
        email: '$userId@example.test',
        displayName: 'Offline Search User',
        avatarUrl: null,
      );
      db.setActiveAccountId(accountId);
      await db.customStatement(
        'INSERT INTO circle_profiles(local_account_id,auth_user_id,username,display_name,updated_at) VALUES(?,?,?,?,?)',
        [
          accountId,
          friendId,
          'cached.friend',
          'Cached Friend',
          DateTime.now().millisecondsSinceEpoch,
        ],
      );
      await db.customStatement(
        'INSERT INTO circle_friendships(local_account_id,friend_user_id,created_at) VALUES(?,?,?)',
        [accountId, friendId, DateTime.now().millisecondsSinceEpoch],
      );
      final api = await _client(
        userId,
        MockClient((request) async {
          if (request.url.path.endsWith('/auth/v1/user')) {
            return http.Response(
              jsonEncode(_authUser(userId)),
              200,
              request: request,
            );
          }
          return http.Response(
            jsonEncode({'message': 'offline'}),
            503,
            request: request,
          );
        }),
      );

      final results = await CircleRepository(db, api).search('cached');
      expect(results, hasLength(1));
      expect(results.single['user_id'], friendId);
      expect(results.single['circle_state'], 'friend');

      await api.dispose();
      await db.close();
    },
  );

  test(
    'feed keeps its cached friend list if the friend RPC is unavailable',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      const userId = 'circle-offline-feed-user';
      const friendId = 'circle-offline-feed-friend';
      final accountId = await db.localAccountDao.ensureAuthenticatedAccount(
        userId: userId,
        email: '$userId@example.test',
        displayName: 'Offline Feed User',
        avatarUrl: null,
      );
      db.setActiveAccountId(accountId);
      await db.customStatement(
        'INSERT INTO circle_profiles(local_account_id,auth_user_id,username,display_name,updated_at) VALUES(?,?,?,?,?)',
        [
          accountId,
          friendId,
          'cached.feedfriend',
          'Cached Feed Friend',
          DateTime.now().millisecondsSinceEpoch,
        ],
      );
      await db.customStatement(
        'INSERT INTO circle_friendships(local_account_id,friend_user_id,created_at) VALUES(?,?,?)',
        [accountId, friendId, DateTime.now().millisecondsSinceEpoch],
      );
      final api = await _client(
        userId,
        MockClient((request) async {
          if (request.url.path.endsWith('/auth/v1/user')) {
            return http.Response(
              jsonEncode(_authUser(userId)),
              200,
              request: request,
            );
          }
          if (request.url.path.endsWith('/rest/v1/rpc/circle_get_feed')) {
            return http.Response('[]', 200, request: request);
          }
          return http.Response(
            jsonEncode({'message': 'temporarily offline'}),
            503,
            request: request,
          );
        }),
      );

      final feed = await CircleRepository(db, api).feed();
      expect(feed.any((row) => row['user_id'] == friendId), isTrue);

      await api.dispose();
      await db.close();
    },
  );

  test('sent and received requests remain isolated across refreshes', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    const userId = 'circle-requests-user';
    final accountId = await db.localAccountDao.ensureAuthenticatedAccount(
      userId: userId,
      email: '$userId@example.test',
      displayName: 'Requests User',
      avatarUrl: null,
    );
    db.setActiveAccountId(accountId);
    final api = await _client(
      userId,
      MockClient((request) async {
        if (request.url.path.endsWith('/auth/v1/user')) {
          return http.Response(
            jsonEncode(_authUser(userId)),
            200,
            request: request,
          );
        }
        if (request.url.path.endsWith('/rest/v1/rpc/circle_list_requests')) {
          final sent = jsonDecode(request.body)['sent'] as bool;
          return http.Response(
            jsonEncode([
              {
                'id': sent ? 'sent-request' : 'received-request',
                'other_user_id': sent ? 'sent-person' : 'received-person',
                'username': sent ? 'sent.person' : 'received.person',
                'display_name': sent ? 'Sent Person' : 'Received Person',
                'avatar_url': null,
              },
            ]),
            200,
            request: request,
          );
        }
        return http.Response('{}', 404, request: request);
      }),
    );
    final repository = CircleRepository(db, api);

    final sent = await repository.requests(sent: true);
    final received = await repository.requests(sent: false);
    final sentAgain = await repository.requests(sent: true);

    expect(sent.map((row) => row['id']), ['sent-request']);
    expect(received.map((row) => row['id']), ['received-request']);
    expect(sentAgain.map((row) => row['id']), ['sent-request']);

    await api.dispose();
    await db.close();
  });
}
