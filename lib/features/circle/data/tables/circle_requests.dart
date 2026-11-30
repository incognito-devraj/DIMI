import 'package:drift/drift.dart';

import '../../../../data/tables/local_accounts.dart';

class CircleRequests extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get localAccountId => integer().references(LocalAccounts, #id)();
  TextColumn get requestId => text()();
  TextColumn get otherUserId => text()();
  TextColumn get direction => text()(); // received | sent
  TextColumn get status =>
      text()(); // pending | accepted | rejected | cancelled
  DateTimeColumn get updatedAt => dateTime()();
  @override
  List<Set<Column>> get uniqueKeys => [
    {localAccountId, requestId},
  ];
}
