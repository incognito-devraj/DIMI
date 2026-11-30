import 'package:drift/drift.dart' show Variable;
import 'package:drift/native.dart';

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:dimi_app/data/database.dart';

void main() {
  test('Circle pending operations survive a database restart', () async {
    final dir = await Directory.systemTemp.createTemp('dimi-circle-outbox-');
    final file = File('${dir.path}${Platform.pathSeparator}circle.sqlite');
    final first = AppDatabase.forTesting(NativeDatabase(file));
    final accountId = await first.localAccountDao.ensureAuthenticatedAccount(
      userId: 'google-user-persisted',
      email: 'persisted@example.test',
      displayName: 'Persisted User',
      avatarUrl: null,
    );
    await first.customStatement(
      "INSERT INTO circle_outbox(local_account_id,auth_user_id,operation_id,operation,payload_json,state,created_at) VALUES(?,?,?,?,?,'pending',?)",
      [
        accountId,
        'google-user-persisted',
        'stable-operation-id',
        'request',
        '{"target":"friend-id"}',
        DateTime.now().millisecondsSinceEpoch,
      ],
    );
    await first.close();

    final reopened = AppDatabase.forTesting(NativeDatabase(file));
    final pending = await reopened
        .customSelect(
          'SELECT operation_id,payload_json,state FROM circle_outbox WHERE local_account_id=? AND auth_user_id=?',
          variables: [
            Variable.withInt(accountId),
            Variable.withString('google-user-persisted'),
          ],
        )
        .getSingle();
    expect(pending.data['operation_id'], 'stable-operation-id');
    expect(pending.data['payload_json'], '{"target":"friend-id"}');
    expect(pending.data['state'], 'pending');
    await reopened.close();
    await dir.delete(recursive: true);
  });

  test(
    'Circle tables are created on fresh databases and isolated by account',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      final firstAccount = await db.localAccountDao.ensureAuthenticatedAccount(
        userId: 'google-user-1',
        email: 'user1@example.test',
        displayName: 'User 1',
        avatarUrl: null,
      );

      final tables = await db
          .customSelect(
            "SELECT name FROM sqlite_master WHERE type='table' AND name LIKE 'circle_%'",
          )
          .get();
      expect(
        tables.map((row) => row.data['name']).toSet(),
        containsAll([
          'circle_profiles',
          'circle_friendships',
          'circle_requests',
          'circle_summaries',
          'circle_outbox',
          'circle_planner_tasks',
        ]),
      );
      final indexes = await db
          .customSelect(
            "SELECT name FROM sqlite_master WHERE type='index' AND name LIKE 'idx_circle_%'",
          )
          .get();
      expect(
        indexes.map((row) => row.data['name']).toSet(),
        containsAll([
          'idx_circle_outbox_pending',
          'idx_circle_summaries_feed',
          'idx_circle_profiles_username',
          'idx_circle_requests_pending',
          'idx_circle_requests_person',
          'idx_circle_planner_tasks_feed',
        ]),
      );
      for (final table in [
        'circle_profiles',
        'circle_friendships',
        'circle_requests',
        'circle_summaries',
        'circle_notification_cache',
      ]) {
        final columns = await db
            .customSelect('PRAGMA table_info($table)')
            .get();
        expect(columns.map((row) => row.data['name']), isNot(contains('id')));
      }
      final profileColumns = await db
          .customSelect('PRAGMA table_info(circle_profiles)')
          .get();
      expect(
        profileColumns.map((row) => row.data['name']),
        contains('share_planner'),
      );
      expect(
        profileColumns.map((row) => row.data['name']),
        containsAll([
          'x_url',
          'linkedin_url',
          'github_url',
          'other_social_url',
        ]),
      );
      final outboxColumns = await db
          .customSelect('PRAGMA table_info(circle_outbox)')
          .get();
      expect(outboxColumns.map((row) => row.data['name']), contains('id'));

      await db.customStatement(
        "INSERT INTO circle_outbox(local_account_id,auth_user_id,operation_id,operation,payload_json,state,created_at) VALUES(?,?,?,?,?,'pending',?)",
        [
          firstAccount,
          'google-user-1',
          'op-a',
          'request',
          '{"target":"friend"}',
          DateTime.now().millisecondsSinceEpoch,
        ],
      );
      final secondAccount = await db.localAccountDao.ensureAuthenticatedAccount(
        userId: 'google-user-2',
        email: 'user2@example.test',
        displayName: 'User 2',
        avatarUrl: null,
      );
      expect(secondAccount, isNot(firstAccount));
      final isolated = await db
          .customSelect(
            'SELECT COUNT(*) AS count FROM circle_outbox WHERE local_account_id=?',
            variables: [Variable.withInt(secondAccount)],
          )
          .getSingle();
      expect(isolated.data['count'], 0);
      await db.close();
    },
  );

  test(
    'schema upgrade removes redundant ids and keeps cached Circle data',
    () async {
      final executor = NativeDatabase.memory(
        setup: (db) {
          db.execute('CREATE TABLE local_accounts(id INTEGER PRIMARY KEY)');
          db.execute('INSERT INTO local_accounts(id) VALUES(1)');
          db.execute('''CREATE TABLE circle_profiles(
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          local_account_id INTEGER NOT NULL REFERENCES local_accounts(id),
          auth_user_id TEXT NOT NULL,username TEXT NOT NULL DEFAULT '',
          display_name TEXT NOT NULL DEFAULT '',bio TEXT,avatar_url TEXT,
          whatsapp_url TEXT,instagram_url TEXT,is_public INTEGER NOT NULL DEFAULT 0,
          share_progress INTEGER NOT NULL DEFAULT 0,share_streak INTEGER NOT NULL DEFAULT 0,
          share_heatmap INTEGER NOT NULL DEFAULT 0,updated_at INTEGER NOT NULL,
          UNIQUE(local_account_id,auth_user_id))''');
          db.execute('''CREATE TABLE circle_friendships(
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          local_account_id INTEGER NOT NULL REFERENCES local_accounts(id),
          friend_user_id TEXT NOT NULL,created_at INTEGER NOT NULL,
          UNIQUE(local_account_id,friend_user_id))''');
          db.execute('''CREATE TABLE circle_requests(
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          local_account_id INTEGER NOT NULL REFERENCES local_accounts(id),
          request_id TEXT NOT NULL,other_user_id TEXT NOT NULL,direction TEXT NOT NULL,
          status TEXT NOT NULL,updated_at INTEGER NOT NULL,
          UNIQUE(local_account_id,request_id))''');
          db.execute('''CREATE TABLE circle_summaries(
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          local_account_id INTEGER NOT NULL REFERENCES local_accounts(id),
          owner_user_id TEXT NOT NULL,local_date INTEGER NOT NULL,completed_tasks INTEGER,
          total_tasks INTEGER,streak_days INTEGER,heatmap_level INTEGER,activity_at INTEGER NOT NULL,
          UNIQUE(local_account_id,owner_user_id,local_date))''');
          db.execute('''CREATE TABLE circle_notification_cache(
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          local_account_id INTEGER NOT NULL REFERENCES local_accounts(id),
          notification_id TEXT NOT NULL,actor_name TEXT NOT NULL,kind TEXT NOT NULL,
          created_at INTEGER NOT NULL,is_read INTEGER NOT NULL DEFAULT 0,
          UNIQUE(local_account_id,notification_id))''');
          db.execute(
            '''CREATE TABLE circle_outbox(
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          local_account_id INTEGER NOT NULL REFERENCES local_accounts(id),
          auth_user_id TEXT NOT NULL,operation_id TEXT NOT NULL,operation TEXT NOT NULL,
          payload_json TEXT NOT NULL,state TEXT NOT NULL DEFAULT 'pending',
          attempts INTEGER NOT NULL DEFAULT 0,next_attempt_at INTEGER,last_error TEXT,
          created_at INTEGER NOT NULL,UNIQUE(local_account_id,operation_id))''',
          );
          db.execute(
            "INSERT INTO circle_profiles(local_account_id,auth_user_id,username,display_name,share_heatmap,updated_at) VALUES(1,'friend-id','friend.name','Friend',1,100)",
          );
          db.execute(
            "INSERT INTO circle_friendships(local_account_id,friend_user_id,created_at) VALUES(1,'friend-id',100)",
          );
          db.execute(
            "INSERT INTO circle_requests(local_account_id,request_id,other_user_id,direction,status,updated_at) VALUES(1,'request-id','friend-id','sent','pending',100)",
          );
          db.execute(
            "INSERT INTO circle_summaries(local_account_id,owner_user_id,local_date,completed_tasks,total_tasks,streak_days,heatmap_level,activity_at) VALUES(1,'friend-id',100,2,3,4,2,100)",
          );
          db.execute(
            "INSERT INTO circle_notification_cache(local_account_id,notification_id,actor_name,kind,created_at) VALUES(1,'notice-id','Friend','friend_request',100)",
          );
          db.execute(
            "INSERT INTO circle_outbox(local_account_id,auth_user_id,operation_id,operation,payload_json,created_at) VALUES(1,'owner-id','stable-op','request','{}',100)",
          );
          db.execute('PRAGMA user_version=18');
        },
      );
      final db = AppDatabase.forTesting(executor);

      for (final table in [
        'circle_profiles',
        'circle_friendships',
        'circle_requests',
        'circle_summaries',
        'circle_notification_cache',
      ]) {
        final columns = await db
            .customSelect('PRAGMA table_info($table)')
            .get();
        expect(columns.map((row) => row.data['name']), isNot(contains('id')));
        final count = await db
            .customSelect('SELECT COUNT(*) AS count FROM $table')
            .getSingle();
        expect(count.data['count'], 1, reason: '$table data should survive');
      }
      final outbox = await db
          .customSelect('SELECT id,operation_id FROM circle_outbox')
          .getSingle();
      expect(outbox.data['id'], 1);
      expect(outbox.data['operation_id'], 'stable-op');
      final profileColumns = await db
          .customSelect('PRAGMA table_info(circle_profiles)')
          .get();
      expect(
        profileColumns.map((row) => row.data['name']),
        contains('share_planner'),
      );
      expect(
        profileColumns.map((row) => row.data['name']),
        containsAll([
          'x_url',
          'linkedin_url',
          'github_url',
          'other_social_url',
        ]),
      );
      final taskCacheTables = await db
          .customSelect(
            "SELECT name FROM sqlite_master WHERE type='table' AND name='circle_planner_tasks'",
          )
          .get();
      expect(taskCacheTables, hasLength(1));
      await db.close();
    },
  );
}
