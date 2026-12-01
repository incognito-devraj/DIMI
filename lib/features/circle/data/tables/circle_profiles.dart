import 'package:drift/drift.dart';

import '../../../../data/tables/local_accounts.dart';

/// Circle-specific identity and sharing preferences, isolated from DIMI's
/// general profile data. Server identity is always the Supabase auth UID.
class CircleProfiles extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get localAccountId => integer().references(LocalAccounts, #id)();
  TextColumn get authUserId => text()();
  TextColumn get username => text().withDefault(const Constant(''))();
  TextColumn get displayName => text().withDefault(const Constant(''))();
  TextColumn get bio => text().nullable()();
  TextColumn get avatarUrl => text().nullable()();
  TextColumn get whatsappUrl => text().nullable()();
  TextColumn get instagramUrl => text().nullable()();
  BoolColumn get isPublic => boolean().withDefault(const Constant(false))();
  BoolColumn get shareProgress =>
      boolean().withDefault(const Constant(false))();
  BoolColumn get shareStreak => boolean().withDefault(const Constant(false))();
  BoolColumn get shareHeatmap => boolean().withDefault(const Constant(false))();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();

  @override
  List<Set<Column>> get uniqueKeys => [
    {localAccountId, authUserId},
  ];
}
