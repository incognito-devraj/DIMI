import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'tables/tasks.dart';
import 'tables/transactions.dart';
import 'tables/notes.dart';
import 'tables/reminders.dart';
import 'tables/local_accounts.dart';
import 'tables/profile_data.dart';
import 'tables/youtube_playlists.dart';
import 'tables/youtube_videos.dart';
import 'tables/sync_outbox.dart';

// DAOs
import 'daos/task_dao.dart';
import 'daos/money_dao.dart';
import 'daos/reminder_dao.dart';
import 'daos/profile_dao.dart';
import 'daos/note_dao.dart';
import 'daos/youtube_playlist_dao.dart';
import 'daos/local_account_dao.dart';
import 'daos/sync_outbox_dao.dart';

export 'tables/profile.dart';

part 'database.g.dart';

@DriftDatabase(
  tables: [
    Tasks,
    MoneyTransactions,
    Notes,
    Reminders,
    LocalAccounts,
    ProfileData,
    YoutubePlaylists,
    YoutubeVideos,
    SyncOutbox,
  ],
  daos: [
    TaskDao,
    MoneyDao,
    ReminderDao,
    ProfileDao,
    NoteDao,
    YoutubePlaylistDao,
    LocalAccountDao,
    SyncOutboxDao,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase() : super(_openConnection());

  /// Allow injecting a custom executor (e.g. in-memory DB for tests).
  AppDatabase.forTesting(super.executor);

  // Zero means no account context has been activated yet. Callers must await
  // account initialization instead of accidentally reading local account 1.
  int _activeAccountId = 0;
  Future<void> Function()? onLocalMutationSync;
  Timer? _localMutationSyncTimer;
  final StreamController<int> _activeAccountChanges =
      StreamController<int>.broadcast();
  int get activeAccountId => _activeAccountId;
  Stream<int> watchActiveAccountId() async* {
    yield _activeAccountId;
    yield* _activeAccountChanges.stream;
  }

  void setActiveAccountId(int id) {
    if (_activeAccountId == id) return;
    _activeAccountId = id;
    _activeAccountChanges.add(id);
  }

  /// Debounces outbox-triggered cloud pushes until the surrounding Drift
  /// transaction has committed. This keeps writes local-first while avoiding
  /// one network request per row in a playlist import.
  void scheduleLocalMutationSync() {
    final callback = onLocalMutationSync;
    if (callback == null) return;
    _localMutationSyncTimer?.cancel();
    _localMutationSyncTimer = Timer(const Duration(milliseconds: 150), () {
      unawaited(callback().catchError((_) {}));
    });
  }

  @override
  Future<void> close() async {
    _localMutationSyncTimer?.cancel();
    await _activeAccountChanges.close();
    await super.close();
  }

  @override
  int get schemaVersion => 23;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await m.createAll();
      await _createCircleTables();
      await _createCirclePlannerTaskCache();
    },
    onUpgrade: (m, from, to) async {
      if (from < 2) {
        await m.addColumn(tasks, tasks.completedAt);
      }
      if (from < 3) {
        await m.addColumn(tasks, tasks.isPlannerEntry);
      }
      if (from < 5) {
        // Transaction detection was removed. Its legacy tables are dropped
        // by the v14 cleanup below.
      }
      if (from < 6) {
        // transaction_candidates columns — detection feature removed.
        // The table itself is dropped in the v14 block below.
      }
      if (from < 7) {
        // transaction_candidates.bank_confirmation_status — detection feature
        // removed. The table itself is dropped in the v14 block below.
      }
      if (from < 8) {
        await m.createTable(youtubePlaylists);
        await m.createTable(youtubeVideos);
      }
      if (from < 9) {
        // The v9 table definitions are rebuilt below so existing rows are
        // copied into their renamed/expanded columns without recreating the DB.
        await customStatement('PRAGMA foreign_keys = OFF');
        await _migrateV8ToV9(m);
        await customStatement('PRAGMA foreign_keys = ON');
      }
      if (from < 10) {
        await _migrateV9ToV10();
      }
      if (from < 11) {
        await m.createTable(syncOutbox);
        await customStatement(
          'CREATE UNIQUE INDEX IF NOT EXISTS idx_sync_outbox_identity ON sync_outbox(local_account_id, entity_type, local_row_id)',
        );
      }
      if (from < 12) {
        await m.addColumn(tasks, tasks.remoteUpdatedAt);
      }
      if (from < 13) {
        await m.addColumn(youtubeVideos, youtubeVideos.remoteUpdatedAt);
      }
      if (from < 14) {
        await customStatement('DROP TABLE IF EXISTS merchant_category_rules');
        await customStatement('DROP TABLE IF EXISTS transaction_candidates');
        await customStatement(
          'DROP TABLE IF EXISTS transaction_detection_events',
        );
      }
      if (from < 15) {
        await _createCircleTables();
      }
      if (from < 16) await _createCircleNotificationCache();
      if (from >= 15 && from < 17) {
        await customStatement(
          'ALTER TABLE circle_summaries ADD COLUMN heatmap_level INTEGER',
        );
      }
      if (from < 18) await _createCircleLookupIndexes();
      if (from < 19) await _removeUnusedCircleRowIds();
      if (from < 20) await _migrateCirclePlannerSharing();
      if (from < 21) await _migrateCircleSocialProfiles();
      if (from < 22) await _migrateCircleSocialPlatforms();
      if (from < 23) {
        final videosTable = await customSelect(
          "SELECT name FROM sqlite_master WHERE type = 'table' "
          "AND name = 'youtube_videos'",
        ).get();
        if (videosTable.isNotEmpty) {
          final videoColumns = await customSelect(
            'PRAGMA table_info(youtube_videos)',
          ).get();
          if (!videoColumns.any(
            (column) => column.data['name'] == 'watched_intervals',
          )) {
            await m.addColumn(youtubeVideos, youtubeVideos.watchedIntervals);
          }
        }
      }
    },
  );

  Future<void> _createCircleTables() async {
    await customStatement('''CREATE TABLE IF NOT EXISTS circle_profiles (
          local_account_id INTEGER NOT NULL REFERENCES local_accounts(id), auth_user_id TEXT NOT NULL,
          username TEXT NOT NULL DEFAULT '', display_name TEXT NOT NULL DEFAULT '', bio TEXT, avatar_url TEXT, whatsapp_url TEXT, instagram_url TEXT,
          whatsapp_id TEXT, instagram_id TEXT, linkedin_id TEXT, github_id TEXT, youtube_id TEXT, youtube_url TEXT,
          x_url TEXT, linkedin_url TEXT, github_url TEXT, other_social_label TEXT, other_social_url TEXT,
          is_public INTEGER NOT NULL DEFAULT 0, share_progress INTEGER NOT NULL DEFAULT 0, share_streak INTEGER NOT NULL DEFAULT 0,
          share_heatmap INTEGER NOT NULL DEFAULT 0, share_planner INTEGER NOT NULL DEFAULT 0,
          updated_at INTEGER NOT NULL DEFAULT (strftime('%s','now') * 1000),
          UNIQUE(local_account_id,auth_user_id))''');
    await customStatement(
      '''CREATE TABLE IF NOT EXISTS circle_friendships (
          local_account_id INTEGER NOT NULL REFERENCES local_accounts(id),
          friend_user_id TEXT NOT NULL, created_at INTEGER NOT NULL, UNIQUE(local_account_id,friend_user_id))''',
    );
    await customStatement('''CREATE TABLE IF NOT EXISTS circle_requests (
          local_account_id INTEGER NOT NULL REFERENCES local_accounts(id),
          request_id TEXT NOT NULL, other_user_id TEXT NOT NULL, direction TEXT NOT NULL, status TEXT NOT NULL,
          updated_at INTEGER NOT NULL, UNIQUE(local_account_id,request_id))''');
    await customStatement(
      '''CREATE TABLE IF NOT EXISTS circle_summaries (
          local_account_id INTEGER NOT NULL REFERENCES local_accounts(id), owner_user_id TEXT NOT NULL,
          local_date INTEGER NOT NULL, completed_tasks INTEGER, total_tasks INTEGER, streak_days INTEGER, heatmap_level INTEGER,
          activity_at INTEGER NOT NULL, UNIQUE(local_account_id,owner_user_id,local_date))''',
    );
    await customStatement('''CREATE TABLE IF NOT EXISTS circle_outbox (
          id INTEGER PRIMARY KEY AUTOINCREMENT, local_account_id INTEGER NOT NULL REFERENCES local_accounts(id), auth_user_id TEXT NOT NULL,
          operation_id TEXT NOT NULL, operation TEXT NOT NULL, payload_json TEXT NOT NULL, state TEXT NOT NULL DEFAULT 'pending',
          attempts INTEGER NOT NULL DEFAULT 0, next_attempt_at INTEGER, last_error TEXT, created_at INTEGER NOT NULL,
          UNIQUE(local_account_id,operation_id))''');
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_circle_outbox_pending ON circle_outbox(local_account_id,state,next_attempt_at,id)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_circle_summaries_feed ON circle_summaries(local_account_id,activity_at)',
    );
    await _createCircleLookupIndexes();
    await _createCircleNotificationCache();
  }

  Future<void> _createCircleLookupIndexes() async {
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_circle_profiles_username ON circle_profiles(local_account_id,username COLLATE NOCASE)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_circle_requests_pending ON circle_requests(local_account_id,direction,status,updated_at)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_circle_requests_person ON circle_requests(local_account_id,other_user_id,direction,status)',
    );
  }

  Future<void> _createCircleNotificationCache() async {
    await customStatement(
      '''CREATE TABLE IF NOT EXISTS circle_notification_cache (
      local_account_id INTEGER NOT NULL REFERENCES local_accounts(id),
      notification_id TEXT NOT NULL, actor_name TEXT NOT NULL, kind TEXT NOT NULL, created_at INTEGER NOT NULL,
      is_read INTEGER NOT NULL DEFAULT 0, UNIQUE(local_account_id,notification_id))''',
    );
  }

  Future<void> _migrateCirclePlannerSharing() async {
    final columns = await customSelect('PRAGMA table_info(circle_profiles)')
        .get();
    if (!columns.any((row) => row.data['name'] == 'share_planner')) {
      await customStatement(
        'ALTER TABLE circle_profiles ADD COLUMN share_planner INTEGER NOT NULL DEFAULT 0',
      );
    }
    await _createCirclePlannerTaskCache();
  }

  Future<void> _migrateCircleSocialProfiles() async {
    final columns = await customSelect('PRAGMA table_info(circle_profiles)')
        .get();
    final existing = columns.map((row) => row.data['name']).toSet();
    for (final column in {
      'x_url': 'TEXT',
      'linkedin_url': 'TEXT',
      'github_url': 'TEXT',
      'other_social_label': 'TEXT',
      'other_social_url': 'TEXT',
    }.entries) {
      if (!existing.contains(column.key)) {
        await customStatement(
          'ALTER TABLE circle_profiles ADD COLUMN ${column.key} ${column.value}',
        );
      }
    }
  }

  Future<void> _migrateCircleSocialPlatforms() async {
    final columns = await customSelect('PRAGMA table_info(circle_profiles)')
        .get();
    final existing = columns.map((row) => row.data['name']).toSet();
    for (final column in {
      'whatsapp_id': 'TEXT',
      'instagram_id': 'TEXT',
      'linkedin_id': 'TEXT',
      'github_id': 'TEXT',
      'youtube_id': 'TEXT',
      'youtube_url': 'TEXT',
    }.entries) {
      if (!existing.contains(column.key)) {
        await customStatement(
          'ALTER TABLE circle_profiles ADD COLUMN ${column.key} ${column.value}',
        );
      }
    }
    // These fields belonged to the former arbitrary-social-links UI. Circle
    // now supports only the five validated platforms in this schema.
    await customStatement(
      'UPDATE circle_profiles SET x_url=NULL,other_social_label=NULL,other_social_url=NULL',
    );
  }

  Future<void> _createCirclePlannerTaskCache() async {
    await customStatement('''CREATE TABLE IF NOT EXISTS circle_planner_tasks (
      local_account_id INTEGER NOT NULL REFERENCES local_accounts(id),
      owner_user_id TEXT NOT NULL,
      task_id TEXT NOT NULL,
      title TEXT NOT NULL,
      category TEXT NOT NULL DEFAULT '',
      local_date INTEGER NOT NULL,
      due_time_hhmm TEXT,
      is_completed INTEGER NOT NULL DEFAULT 0,
      updated_at INTEGER NOT NULL,
      UNIQUE(local_account_id,owner_user_id,task_id))''');
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_circle_planner_tasks_feed ON circle_planner_tasks(local_account_id,local_date,owner_user_id)',
    );
  }

  Future<void> _removeUnusedCircleRowIds() async {
    const tables = <(String, String, String)>[
      (
        'circle_profiles',
        'local_account_id,auth_user_id,username,display_name,bio,avatar_url,whatsapp_url,instagram_url,is_public,share_progress,share_streak,share_heatmap,updated_at',
        'local_account_id INTEGER NOT NULL REFERENCES local_accounts(id),auth_user_id TEXT NOT NULL,username TEXT NOT NULL DEFAULT \'\',display_name TEXT NOT NULL DEFAULT \'\',bio TEXT,avatar_url TEXT,whatsapp_url TEXT,instagram_url TEXT,is_public INTEGER NOT NULL DEFAULT 0,share_progress INTEGER NOT NULL DEFAULT 0,share_streak INTEGER NOT NULL DEFAULT 0,share_heatmap INTEGER NOT NULL DEFAULT 0,updated_at INTEGER NOT NULL DEFAULT (strftime(\'%s\',\'now\') * 1000),UNIQUE(local_account_id,auth_user_id)',
      ),
      (
        'circle_friendships',
        'local_account_id,friend_user_id,created_at',
        'local_account_id INTEGER NOT NULL REFERENCES local_accounts(id),friend_user_id TEXT NOT NULL,created_at INTEGER NOT NULL,UNIQUE(local_account_id,friend_user_id)',
      ),
      (
        'circle_requests',
        'local_account_id,request_id,other_user_id,direction,status,updated_at',
        'local_account_id INTEGER NOT NULL REFERENCES local_accounts(id),request_id TEXT NOT NULL,other_user_id TEXT NOT NULL,direction TEXT NOT NULL,status TEXT NOT NULL,updated_at INTEGER NOT NULL,UNIQUE(local_account_id,request_id)',
      ),
      (
        'circle_summaries',
        'local_account_id,owner_user_id,local_date,completed_tasks,total_tasks,streak_days,heatmap_level,activity_at',
        'local_account_id INTEGER NOT NULL REFERENCES local_accounts(id),owner_user_id TEXT NOT NULL,local_date INTEGER NOT NULL,completed_tasks INTEGER,total_tasks INTEGER,streak_days INTEGER,heatmap_level INTEGER,activity_at INTEGER NOT NULL,UNIQUE(local_account_id,owner_user_id,local_date)',
      ),
      (
        'circle_notification_cache',
        'local_account_id,notification_id,actor_name,kind,created_at,is_read',
        'local_account_id INTEGER NOT NULL REFERENCES local_accounts(id),notification_id TEXT NOT NULL,actor_name TEXT NOT NULL,kind TEXT NOT NULL,created_at INTEGER NOT NULL,is_read INTEGER NOT NULL DEFAULT 0,UNIQUE(local_account_id,notification_id)',
      ),
    ];
    for (final (table, columns, definition) in tables) {
      final temporary = '${table}_without_unused_id';
      await customStatement('CREATE TABLE $temporary ($definition)');
      await customStatement(
        'INSERT INTO $temporary ($columns) SELECT $columns FROM $table',
      );
      await customStatement('DROP TABLE $table');
      await customStatement('ALTER TABLE $temporary RENAME TO $table');
    }
    await _createCircleLookupIndexes();
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_circle_summaries_feed ON circle_summaries(local_account_id,activity_at)',
    );
  }

  Future<void> _migrateV9ToV10() async {
    final syncTables = <String>[
      'local_accounts',
      'profile_data',
      'tasks',
      'reminders',
      'notes',
      'money_transactions',
      'youtube_playlists',
      'youtube_videos',
    ];
    for (final table in syncTables) {
      await customStatement('ALTER TABLE $table ADD COLUMN server_id TEXT');
      await customStatement('ALTER TABLE $table ADD COLUMN deleted_at INTEGER');
      await customStatement(
        'CREATE UNIQUE INDEX IF NOT EXISTS idx_${table}_server_id ON $table(server_id)',
      );
    }
    await customStatement(
      'ALTER TABLE local_accounts ADD COLUMN updated_at INTEGER NOT NULL DEFAULT 0',
    );
    await customStatement(
      'UPDATE local_accounts SET updated_at = created_at WHERE updated_at = 0',
    );
  }

  Future<void> _migrateV8ToV9(Migrator m) async {
    // Obsolete feature tables are intentionally removed in v9.
    for (final table in [
      'class_sessions',
      'study_sessions',
      'courses',
      'document_meta',
    ]) {
      await customStatement('DROP TABLE IF EXISTS $table');
    }
    await m.createTable(localAccounts);
    await m.createTable(profileData);
    // Preserve the old singleton profile before dropping its table. Identity
    // fields move to local_accounts; editable fields move to profile_data.
    await customStatement(
      'INSERT OR IGNORE INTO local_accounts (id, auth_provider, auth_user_id, email, display_name, avatar_url, is_active, created_at) SELECT 1, \'offline\', NULL, NULLIF(email, \'\'), COALESCE(NULLIF(name, \'\'), \'Student\'), photo_path, 1, strftime(\'%s\', \'now\') * 1000 FROM profile WHERE id = 1',
    );
    await customStatement(
      'INSERT OR IGNORE INTO local_accounts (id, auth_provider, is_active, display_name, created_at) VALUES (1, \'offline\', 1, \'Student\', strftime(\'%s\', \'now\') * 1000)',
    );
    await customStatement(
      'INSERT OR IGNORE INTO profile_data (local_account_id, role, phone, college, semester, points, created_at, updated_at) SELECT 1, role, phone, college, semester, points, strftime(\'%s\', \'now\') * 1000, strftime(\'%s\', \'now\') * 1000 FROM profile WHERE id = 1',
    );
    await customStatement(
      'INSERT OR IGNORE INTO profile_data (local_account_id, created_at, updated_at) VALUES (1, strftime(\'%s\', \'now\') * 1000, strftime(\'%s\', \'now\') * 1000)',
    );
    await customStatement('DROP TABLE IF EXISTS profile');

    // Add v9 columns and preserve v8 values. SQLite keeps legacy columns that
    // are not represented by the new Drift model harmlessly until compaction.
    await customStatement(
      'ALTER TABLE tasks RENAME COLUMN due_date TO local_date',
    );
    await customStatement(
      'ALTER TABLE tasks RENAME COLUMN due_time TO due_time_hhmm',
    );
    await customStatement(
      'ALTER TABLE tasks ADD COLUMN local_account_id INTEGER NOT NULL DEFAULT 1',
    );
    await customStatement(
      'ALTER TABLE tasks ADD COLUMN updated_at INTEGER NOT NULL DEFAULT 0',
    );
    await customStatement(
      'UPDATE tasks SET updated_at = created_at WHERE updated_at = 0',
    );
    await customStatement(
      'ALTER TABLE reminders ADD COLUMN local_account_id INTEGER NOT NULL DEFAULT 1',
    );
    await customStatement('ALTER TABLE reminders ADD COLUMN task_id INTEGER');
    await customStatement(
      'ALTER TABLE reminders ADD COLUMN notification_id INTEGER NOT NULL DEFAULT 0',
    );
    await customStatement(
      'ALTER TABLE reminders ADD COLUMN created_at INTEGER NOT NULL DEFAULT 0',
    );
    await customStatement(
      'ALTER TABLE reminders ADD COLUMN updated_at INTEGER NOT NULL DEFAULT 0',
    );
    await customStatement(
      'UPDATE reminders SET notification_id = id, created_at = due_at, updated_at = due_at WHERE notification_id = 0',
    );
    await customStatement('ALTER TABLE reminders RENAME TO reminders_v8');
    await customStatement('''
      CREATE TABLE reminders (
        id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
        local_account_id INTEGER NOT NULL DEFAULT 1 REFERENCES local_accounts(id),
        task_id INTEGER REFERENCES tasks(id) ON DELETE SET NULL,
        notification_id INTEGER NOT NULL DEFAULT 0 UNIQUE,
        title TEXT NOT NULL,
        due_at INTEGER NOT NULL,
        is_enabled INTEGER NOT NULL DEFAULT 1,
        created_at INTEGER NOT NULL DEFAULT 0,
        updated_at INTEGER NOT NULL DEFAULT 0
      )
    ''');
    await customStatement('''
      INSERT INTO reminders (id, local_account_id, task_id, notification_id, title, due_at, is_enabled, created_at, updated_at)
      SELECT id, local_account_id, task_id, notification_id, title, due_at, is_enabled, created_at, updated_at
      FROM reminders_v8
    ''');
    await customStatement('DROP TABLE reminders_v8');
    await customStatement(
      'CREATE INDEX idx_reminders_account_enabled_due ON reminders(local_account_id, is_enabled, due_at)',
    );
    await customStatement(
      'CREATE INDEX idx_reminders_task_id ON reminders(task_id)',
    );
    await customStatement(
      'ALTER TABLE notes ADD COLUMN local_account_id INTEGER NOT NULL DEFAULT 1',
    );
    await customStatement(
      'ALTER TABLE money_transactions RENAME COLUMN amount TO amount_minor',
    );
    await customStatement(
      'ALTER TABLE money_transactions RENAME COLUMN date TO occurred_on',
    );
    await customStatement(
      'ALTER TABLE money_transactions ADD COLUMN local_account_id INTEGER NOT NULL DEFAULT 1',
    );
    await customStatement(
      'ALTER TABLE money_transactions ADD COLUMN currency TEXT NOT NULL DEFAULT \'INR\'',
    );
    await customStatement(
      'ALTER TABLE money_transactions ADD COLUMN counterparty TEXT',
    );
    await customStatement(
      'ALTER TABLE money_transactions ADD COLUMN source TEXT NOT NULL DEFAULT \'manual\'',
    );
    await customStatement(
      'ALTER TABLE money_transactions ADD COLUMN detection_candidate_id TEXT',
    );
    await customStatement(
      'ALTER TABLE money_transactions ADD COLUMN created_at INTEGER NOT NULL DEFAULT 0',
    );
    await customStatement(
      'ALTER TABLE money_transactions ADD COLUMN updated_at INTEGER NOT NULL DEFAULT 0',
    );
    await customStatement(
      'UPDATE money_transactions SET amount_minor = ROUND(amount_minor * 100), created_at = occurred_on, updated_at = occurred_on WHERE created_at = 0',
    );
    await customStatement(
      'ALTER TABLE youtube_playlists ADD COLUMN local_account_id INTEGER NOT NULL DEFAULT 1',
    );
    await customStatement(
      'ALTER TABLE youtube_videos ADD COLUMN progress_updated_at INTEGER',
    );
  }
}

/// Opens the SQLite file in the app's documents directory.
LazyDatabase _openConnection() {
  return LazyDatabase(() async {
    final dir = await getApplicationDocumentsDirectory();
    final file = File(p.join(dir.path, 'dimi.sqlite'));
    return NativeDatabase.createInBackground(file);
  });
}
