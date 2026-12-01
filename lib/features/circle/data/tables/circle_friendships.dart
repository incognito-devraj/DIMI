import 'package:drift/drift.dart';

import '../../../../data/tables/local_accounts.dart';

class CircleFriendships extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get localAccountId => integer().references(LocalAccounts, #id)();
  TextColumn get friendUserId => text()();
  DateTimeColumn get createdAt => dateTime()();
  @override
  List<Set<Column>> get uniqueKeys => [
    {localAccountId, friendUserId},
  ];
}
