import 'package:drift/drift.dart';

import '../../../../data/tables/local_accounts.dart';

/// Circle's durable idempotent operation queue. Payloads contain only Circle
/// actions and opt-in aggregate counts, never source task or planner content.
class CircleOutbox extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get localAccountId => integer().references(LocalAccounts, #id)();
  TextColumn get authUserId => text()();
  TextColumn get operationId => text()();
  TextColumn get operation => text()();
  TextColumn get payloadJson => text()();
  TextColumn get state => text().withDefault(const Constant('pending'))();
  IntColumn get attempts => integer().withDefault(const Constant(0))();
  DateTimeColumn get nextAttemptAt => dateTime().nullable()();
  TextColumn get lastError => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  @override
  List<Set<Column>> get uniqueKeys => [
    {localAccountId, operationId},
  ];
}
