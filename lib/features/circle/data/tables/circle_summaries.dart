import 'package:drift/drift.dart';

import '../../../../data/tables/local_accounts.dart';

/// Aggregates only. Never store task names, event details or other source rows.
class CircleSummaries extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get localAccountId => integer().references(LocalAccounts, #id)();
  TextColumn get ownerUserId => text()();
  DateTimeColumn get localDate => dateTime()();
  IntColumn get completedTasks => integer().nullable()();
  IntColumn get totalTasks => integer().nullable()();
  IntColumn get streakDays => integer().nullable()();
  IntColumn get heatmapLevel => integer().nullable()();
  DateTimeColumn get activityAt => dateTime()();
  @override
  List<Set<Column>> get uniqueKeys => [
    {localAccountId, ownerUserId, localDate},
  ];
}
