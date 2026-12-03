import 'package:drift/drift.dart';

import '../database.dart';
import '../tables/tasks.dart';
import '../tables/reminders.dart';
import 'sync_outbox_dao.dart';
import '../sync/sync_timestamp.dart';

part 'task_dao.g.dart';

@DriftAccessor(tables: [Tasks, Reminders])
class TaskDao extends DatabaseAccessor<AppDatabase> with _$TaskDaoMixin {
  TaskDao(super.db);

  Future<Task?> getById(int id) {
    return (select(tasks)..where(
          (task) =>
              task.id.equals(id) &
              task.localAccountId.equals(db.activeAccountId) &
              task.deletedAt.isNull(),
        ))
        .getSingleOrNull();
  }

  // ── Streams ────────────────────────────────────────────────────────────────

  /// All tasks, newest first.
  Stream<List<Task>> watchAllTasks() =>
      (select(tasks)
            ..where(
              (t) =>
                  t.localAccountId.equals(db.activeAccountId) &
                  t.deletedAt.isNull() &
                  t.isPlannerEntry.equals(false),
            )
            ..orderBy([(t) => OrderingTerm.desc(t.createdAt)]))
          .watch();

  /// Long-term To-Do items. Completed items intentionally remain visible.
  Stream<List<Task>> watchAllTodos() =>
      (select(tasks)
            ..where(
              (t) =>
                  t.localAccountId.equals(db.activeAccountId) &
                  t.deletedAt.isNull() &
                  t.isPlannerEntry.equals(false),
            )
            ..orderBy([(t) => OrderingTerm.desc(t.createdAt)]))
          .watch();

  Stream<List<Task>> watchHomeTodos() =>
      (select(tasks)
            ..where(
              (t) =>
                  t.localAccountId.equals(db.activeAccountId) &
                  t.deletedAt.isNull() &
                  t.isPlannerEntry.equals(false),
            )
            ..orderBy([(t) => OrderingTerm.desc(t.createdAt)]))
          .watch();

  Stream<List<Task>> watchAllPlannerEntries() =>
      (select(tasks)
            ..where(
              (t) =>
                  t.localAccountId.equals(db.activeAccountId) &
                  t.deletedAt.isNull() &
                  t.isPlannerEntry.equals(true),
            )
            ..orderBy([(t) => OrderingTerm.asc(t.dueDate)]))
          .watch();

  Stream<List<Task>> watchPlannerEntriesInRange(DateTime from, DateTime to) =>
      (select(tasks)
            ..where(
              (t) =>
                  t.localAccountId.equals(db.activeAccountId) &
                  t.deletedAt.isNull() &
                  t.isPlannerEntry.equals(true) &
                  t.dueDate.isBiggerOrEqualValue(from) &
                  t.dueDate.isSmallerThanValue(to),
            )
            ..orderBy([(t) => OrderingTerm.asc(t.dueDate)]))
          .watch();

  /// Tasks whose dueDate falls on [date].
  Stream<List<Task>> watchTasksForDate(DateTime date) {
    final start = DateTime(date.year, date.month, date.day);
    final end = start.add(const Duration(days: 1));
    return (select(tasks)
          ..where(
            (t) =>
                t.localAccountId.equals(db.activeAccountId) &
                t.deletedAt.isNull() &
                t.dueDate.isBiggerOrEqualValue(start) &
                t.dueDate.isSmallerThanValue(end) &
                t.isPlannerEntry.equals(true),
          )
          ..orderBy([(t) => OrderingTerm.asc(t.dueDate)]))
        .watch();
  }

  /// Tasks due today (convenience wrapper).
  Stream<List<Task>> watchTodaysTasks() =>
      (select(tasks)
            ..where(
              (t) =>
                  t.localAccountId.equals(db.activeAccountId) &
                  t.deletedAt.isNull() &
                  t.dueDate.isBetweenValues(
                    DateTime(
                      DateTime.now().year,
                      DateTime.now().month,
                      DateTime.now().day,
                    ),
                    DateTime(
                      DateTime.now().year,
                      DateTime.now().month,
                      DateTime.now().day,
                    ).add(const Duration(days: 1)),
                  ) &
                  t.isPlannerEntry.equals(false),
            )
            ..orderBy([(t) => OrderingTerm.asc(t.dueDate)]))
          .watch();

  /// Completed tasks only.
  Stream<List<Task>> watchCompletedTasks() =>
      (select(tasks)
            ..where(
              (t) =>
                  t.localAccountId.equals(db.activeAccountId) &
                  t.deletedAt.isNull() &
                  t.isCompleted.equals(true) &
                  t.isPlannerEntry.equals(false),
            )
            ..orderBy([(t) => OrderingTerm.desc(t.dueDate)]))
          .watch();

  /// Upcoming uncompleted tasks (due today or later).
  Stream<List<Task>> watchUpcomingTasks() {
    final today = DateTime.now();
    final start = DateTime(today.year, today.month, today.day);
    return (select(tasks)
          ..where(
            (t) =>
                t.localAccountId.equals(db.activeAccountId) &
                t.deletedAt.isNull() &
                t.isCompleted.equals(false) &
                t.isPlannerEntry.equals(false) &
                t.dueDate.isBiggerOrEqualValue(start),
          )
          ..orderBy([(t) => OrderingTerm.asc(t.dueDate)]))
        .watch();
  }

  // ── Writes ─────────────────────────────────────────────────────────────────

  Future<int> insertTask(TasksCompanion entry) async {
    final plannerEntry =
        entry.isPlannerEntry.present && entry.isPlannerEntry.value;
    final dueDate = entry.dueDate.present ? entry.dueDate.value : null;
    if (plannerEntry && dueDate != null && _isPastPlannerDate(dueDate)) {
      throw StateError('Planner events cannot be added to previous days.');
    }
    final id = await into(tasks)
        .insert(entry.copyWith(localAccountId: Value(db.activeAccountId)));
    final row = await (select(
      tasks,
    )..where((t) => t.id.equals(id))).getSingle();
    await db.syncOutboxDao.enqueue(
      localAccountId: db.activeAccountId,
      entityType: OutboxEntity.task,
      localRowId: id,
      operation: OutboxOperation.create,
      serverId: row.serverId,
      dependencyRank: OutboxDependencyRank.task,
    );
    return id;
  }

  /// Materializes a recurring planner event as ordinary local task rows.
  /// Each row enters the existing sync outbox, so it works offline and syncs
  /// through the same path as a task created by hand.
  Future<List<Task>> createPlannerRecurrences({
    required Task source,
    required bool sameWeekday,
    required DateTime repeatUntil,
  }) async {
    if (!source.isPlannerEntry) {
      throw ArgumentError.value(source.id, 'source', 'Must be a planner task');
    }
    final currentSource = await getById(source.id);
    if (source.localAccountId != db.activeAccountId ||
        source.deletedAt != null ||
        currentSource == null ||
        !currentSource.isPlannerEntry) {
      throw StateError('Planner task is no longer available.');
    }
    final template = currentSource;
    final end = DateTime(repeatUntil.year, repeatUntil.month, repeatUntil.day);
    final start = DateTime(
      template.dueDate.year,
      template.dueDate.month,
      template.dueDate.day,
    );
    if (_isPastPlannerDate(start)) {
      throw StateError('Past planner events cannot be repeated.');
    }
    final now = DateTime.now();
    final dates = <DateTime>[];
    var occurrence = sameWeekday
        ? _addCalendarDays(start, 7)
        : _addMonthsPreservingDay(start, 1);
    // The custom end date is limited to ten years in the UI. This covers the
    // maximum weekly series in that range while keeping a hard safety bound.
    while (!occurrence.isAfter(end) && dates.length < 522) {
      dates.add(occurrence);
      occurrence = sameWeekday
          ? _addCalendarDays(occurrence, 7)
          : _addMonthsPreservingDay(start, dates.length + 1);
    }
    if (dates.isEmpty) return const [];
    final sourceReminder = await db.reminderDao.getByTaskId(template.id);
    final sourceTime = _plannerDateTime(start, template.dueTime);
    final reminderOffset = sourceReminder == null
        ? Duration.zero
        : sourceReminder.dueAt.difference(sourceTime);

    return transaction(() async {
      final created = <Task>[];
      for (final date in dates) {
        final dayEnd = date.add(const Duration(days: 1));
        final matches =
            await (select(tasks)..where(
                  (t) =>
                      t.localAccountId.equals(db.activeAccountId) &
                      t.deletedAt.isNull() &
                      t.isPlannerEntry.equals(true) &
                      t.title.equals(template.title) &
                      t.category.equals(template.category) &
                      (template.description == null
                          ? t.description.isNull()
                          : t.description.equals(template.description!)) &
                      t.dueDate.isBiggerOrEqualValue(date) &
                      t.dueDate.isSmallerThanValue(dayEnd) &
                      (template.dueTime == null
                          ? t.dueTime.isNull()
                          : t.dueTime.equals(template.dueTime!)),
                ))
                .get();
        if (matches.isNotEmpty) continue;

        final id = await into(tasks).insert(
          TasksCompanion.insert(
            localAccountId: Value(db.activeAccountId),
            title: template.title,
            description: Value(template.description),
            category: template.category,
            isPlannerEntry: const Value(true),
            dueDate: date,
            dueTime: Value(template.dueTime),
            isCompleted: const Value(false),
            completedAt: const Value(null),
            createdAt: now,
            updatedAt: Value(now),
          ),
        );
        final row = await (select(
          tasks,
        )..where((t) => t.id.equals(id))).getSingle();
        await db.syncOutboxDao.enqueue(
          localAccountId: db.activeAccountId,
          entityType: OutboxEntity.task,
          localRowId: id,
          operation: OutboxOperation.create,
          serverId: row.serverId,
          dependencyRank: OutboxDependencyRank.task,
        );
        if (sourceReminder != null) {
          await db.reminderDao.insertReminder(
            RemindersCompanion.insert(
              taskId: Value(id),
              title: template.title,
              dueAt: _plannerDateTime(
                date,
                template.dueTime,
              ).add(reminderOffset),
              isEnabled: const Value(true),
            ),
          );
        }
        created.add(row);
      }
      return created;
    });
  }

  Future<bool> updateTask(TasksCompanion entry) async {
    final before =
        await (select(tasks)..where(
              (t) =>
                  t.id.equals(entry.id.value) &
                  t.localAccountId.equals(db.activeAccountId) &
                  t.deletedAt.isNull(),
            ))
            .getSingleOrNull();
    if (before == null) return false;
    final changed =
        await (update(tasks)..where(
              (t) =>
                  t.id.equals(entry.id.value) &
                  t.localAccountId.equals(db.activeAccountId) &
                  t.deletedAt.isNull(),
            ))
            .write(
              entry.copyWith(
                localAccountId: Value(db.activeAccountId),
                updatedAt: Value(DateTime.now()),
              ),
            ) >
        0;
    if (changed) {
      final row = await (select(
        tasks,
      )..where((t) => t.id.equals(entry.id.value))).getSingle();
      await db.syncOutboxDao.enqueue(
        localAccountId: db.activeAccountId,
        entityType: OutboxEntity.task,
        localRowId: row.id,
        operation: OutboxOperation.update,
        serverId: row.serverId,
        baseRemoteUpdatedAt: _remoteVersion(before),
        localMutationAt: row.updatedAt,
        dependencyRank: OutboxDependencyRank.task,
      );
    }
    return changed;
  }

  Future<void> toggleCompleted(int id, bool value) async {
    final task =
        await (select(tasks)..where(
              (t) =>
                  t.id.equals(id) &
                  t.localAccountId.equals(db.activeAccountId) &
                  t.deletedAt.isNull(),
            ))
            .getSingleOrNull();
    if (task == null ||
        (task.isPlannerEntry && _isPastPlannerDate(task.dueDate))) {
      return;
    }
    await transaction(() async {
      final now = DateTime.now();
      await (update(tasks)..where(
            (t) =>
                t.id.equals(id) &
                t.localAccountId.equals(db.activeAccountId) &
                t.deletedAt.isNull(),
          ))
          .write(
            TasksCompanion(
              isCompleted: Value(value),
              completedAt: Value(value ? now : null),
              updatedAt: Value(now),
            ),
          );
      if (task.isPlannerEntry) {
        if (value) {
          await _disableLinkedReminders(id, now);
        } else {
          await _enableLinkedReminders(id, now);
        }
      }
      final row = await (select(
        tasks,
      )..where((t) => t.id.equals(id))).getSingle();
      await db.syncOutboxDao.enqueue(
        localAccountId: db.activeAccountId,
        entityType: OutboxEntity.task,
        localRowId: id,
        operation: OutboxOperation.update,
        serverId: row.serverId,
        baseRemoteUpdatedAt: _remoteVersion(task),
        localMutationAt: row.updatedAt,
        dependencyRank: OutboxDependencyRank.task,
      );
    });
  }

  Future<void> _enableLinkedReminders(int taskId, DateTime changedAt) async {
    final linked =
        await (select(reminders)..where(
              (r) =>
                  r.taskId.equals(taskId) &
                  r.localAccountId.equals(db.activeAccountId) &
                  r.deletedAt.isNull(),
            ))
            .get();
    for (final reminder in linked) {
      final shouldEnable = reminder.dueAt.isAfter(changedAt);
      if (reminder.isEnabled == shouldEnable) continue;
      await (update(reminders)..where(
            (r) =>
                r.id.equals(reminder.id) &
                r.localAccountId.equals(db.activeAccountId) &
                r.deletedAt.isNull(),
          ))
          .write(
            RemindersCompanion(
              isEnabled: Value(shouldEnable),
              updatedAt: Value(changedAt),
            ),
          );
      final updated = await (select(
        reminders,
      )..where((r) => r.id.equals(reminder.id))).getSingle();
      await db.syncOutboxDao.enqueue(
        localAccountId: db.activeAccountId,
        entityType: OutboxEntity.reminder,
        localRowId: updated.id,
        operation: OutboxOperation.update,
        serverId: updated.serverId,
        baseRemoteUpdatedAt: reminder.updatedAt,
        localMutationAt: changedAt,
        dependencyRank: OutboxDependencyRank.reminder,
      );
    }
  }

  /// Notification actions complete locally even when a planner date has passed.
  Future<void> completeFromNotification(int id) async {
    final task =
        await (select(tasks)..where(
              (t) =>
                  t.id.equals(id) &
                  t.localAccountId.equals(db.activeAccountId) &
                  t.deletedAt.isNull(),
            ))
            .getSingleOrNull();
    if (task == null) return;
    if (task.isCompleted) {
      await _disableLinkedReminders(id, DateTime.now());
      return;
    }
    final now = DateTime.now();
    final changed =
        await (update(tasks)..where(
              (t) =>
                  t.id.equals(id) &
                  t.localAccountId.equals(db.activeAccountId) &
                  t.deletedAt.isNull(),
            ))
            .write(
              TasksCompanion(
                isCompleted: const Value(true),
                completedAt: Value(now),
                updatedAt: Value(now),
              ),
            );
    if (changed > 0) {
      final row = await (select(
        tasks,
      )..where((t) => t.id.equals(id))).getSingle();
      await db.syncOutboxDao.enqueue(
        localAccountId: db.activeAccountId,
        entityType: OutboxEntity.task,
        localRowId: id,
        operation: OutboxOperation.update,
        serverId: row.serverId,
        baseRemoteUpdatedAt: _remoteVersion(task),
        localMutationAt: row.updatedAt,
        dependencyRank: OutboxDependencyRank.task,
      );
      await _disableLinkedReminders(id, now);
    }
  }

  Future<void> _disableLinkedReminders(int taskId, DateTime changedAt) async {
    final linked =
        await (select(reminders)..where(
              (r) =>
                  r.taskId.equals(taskId) &
                  r.localAccountId.equals(db.activeAccountId) &
                  r.deletedAt.isNull() &
                  r.isEnabled.equals(true),
            ))
            .get();
    if (linked.isEmpty) return;

    await (update(reminders)..where(
          (r) =>
              r.taskId.equals(taskId) &
              r.localAccountId.equals(db.activeAccountId) &
              r.deletedAt.isNull() &
              r.isEnabled.equals(true),
        ))
        .write(
          RemindersCompanion(
            isEnabled: const Value(false),
            updatedAt: Value(changedAt),
          ),
        );
    for (final reminder in linked) {
      final updated = await (select(
        reminders,
      )..where((r) => r.id.equals(reminder.id))).getSingle();
      await db.syncOutboxDao.enqueue(
        localAccountId: db.activeAccountId,
        entityType: OutboxEntity.reminder,
        localRowId: updated.id,
        operation: OutboxOperation.update,
        serverId: updated.serverId,
        baseRemoteUpdatedAt: reminder.updatedAt,
        localMutationAt: changedAt,
        dependencyRank: OutboxDependencyRank.reminder,
      );
    }
  }

  Future<int> deleteTask(int id) async {
    final task =
        await (select(tasks)..where(
              (t) =>
                  t.id.equals(id) &
                  t.localAccountId.equals(db.activeAccountId) &
                  t.deletedAt.isNull(),
            ))
            .getSingleOrNull();
    if (task == null ||
        (task.isPlannerEntry && _isPastPlannerDate(task.dueDate))) {
      return 0;
    }
    return transaction(() async {
      // Keep the tombstone version strictly after a timestamp captured just
      // before this operation, including stores that round DateTime values.
      final now = DateTime.now().add(const Duration(seconds: 1));
      final linkedReminders =
          await (select(reminders)..where(
                (r) =>
                    r.taskId.equals(id) &
                    r.localAccountId.equals(db.activeAccountId) &
                    r.deletedAt.isNull(),
              ))
              .get();
      await (update(reminders)..where(
            (r) =>
                r.taskId.equals(id) &
                r.localAccountId.equals(db.activeAccountId) &
                r.deletedAt.isNull(),
          ))
          .write(
            RemindersCompanion(deletedAt: Value(now), updatedAt: Value(now)),
          );
      for (final reminder in linkedReminders) {
        await db.syncOutboxDao.enqueue(
          localAccountId: db.activeAccountId,
          entityType: OutboxEntity.reminder,
          localRowId: reminder.id,
          operation: OutboxOperation.delete,
          serverId: reminder.serverId,
          baseRemoteUpdatedAt: reminder.updatedAt,
          localMutationAt: now,
          dependencyRank: OutboxDependencyRank.reminder,
        );
      }
      final changed =
          await (update(tasks)..where(
                (t) =>
                    t.id.equals(id) &
                    t.localAccountId.equals(db.activeAccountId) &
                    t.deletedAt.isNull(),
              ))
              .write(
                TasksCompanion(deletedAt: Value(now), updatedAt: Value(now)),
              );
      if (changed > 0) {
        await db.syncOutboxDao.enqueue(
          localAccountId: db.activeAccountId,
          entityType: OutboxEntity.task,
          localRowId: id,
          operation: OutboxOperation.delete,
          serverId: task.serverId,
          baseRemoteUpdatedAt: _remoteVersion(task),
          localMutationAt: now,
          dependencyRank: OutboxDependencyRank.task,
        );
      }
      return changed;
    });
  }

  Future<int?> deleteTaskWithReminder(int id) async {
    return transaction(() async {
      final task =
          await (select(tasks)..where(
                (t) =>
                    t.id.equals(id) &
                    t.localAccountId.equals(db.activeAccountId) &
                    t.deletedAt.isNull(),
              ))
              .getSingleOrNull();
      if (task == null ||
          (task.isPlannerEntry && _isPastPlannerDate(task.dueDate))) {
        return null;
      }
      final reminder =
          await (select(reminders)..where(
                (r) =>
                    r.taskId.equals(id) &
                    r.localAccountId.equals(db.activeAccountId) &
                    r.deletedAt.isNull(),
              ))
              .getSingleOrNull();
      final now = DateTime.now().add(const Duration(seconds: 1));
      if (reminder != null) {
        await (update(reminders)..where(
              (r) =>
                  r.id.equals(reminder.id) &
                  r.localAccountId.equals(db.activeAccountId) &
                  r.deletedAt.isNull(),
            ))
            .write(
              RemindersCompanion(deletedAt: Value(now), updatedAt: Value(now)),
            );
        await db.syncOutboxDao.enqueue(
          localAccountId: db.activeAccountId,
          entityType: OutboxEntity.reminder,
          localRowId: reminder.id,
          operation: OutboxOperation.delete,
          serverId: reminder.serverId,
          baseRemoteUpdatedAt: reminder.updatedAt,
          localMutationAt: now,
          dependencyRank: OutboxDependencyRank.reminder,
        );
      }
      await (update(tasks)..where(
            (t) =>
                t.id.equals(id) &
                t.localAccountId.equals(db.activeAccountId) &
                t.deletedAt.isNull(),
          ))
          .write(TasksCompanion(deletedAt: Value(now), updatedAt: Value(now)));
      await db.syncOutboxDao.enqueue(
        localAccountId: db.activeAccountId,
        entityType: OutboxEntity.task,
        localRowId: id,
        operation: OutboxOperation.delete,
        serverId: task.serverId,
        baseRemoteUpdatedAt: _remoteVersion(task),
        localMutationAt: now,
        dependencyRank: OutboxDependencyRank.task,
      );
      return reminder?.notificationId;
    });
  }

  /// Tasks for a full ISO week: [monday] .. [monday]+7 days.
  Stream<List<Task>> watchTasksForWeek(DateTime monday) {
    final start = DateTime(monday.year, monday.month, monday.day);
    final end = start.add(const Duration(days: 7));
    return (select(tasks)
          ..where(
            (t) =>
                t.localAccountId.equals(db.activeAccountId) &
                t.deletedAt.isNull() &
                t.dueDate.isBiggerOrEqualValue(start) &
                t.dueDate.isSmallerThanValue(end) &
                t.isPlannerEntry.equals(true),
          )
          ..orderBy([
            (t) => OrderingTerm.asc(t.dueDate),
            (t) => OrderingTerm.asc(t.createdAt),
          ]))
        .watch();
  }
}

bool _isPastPlannerDate(DateTime date) {
  final today = DateTime.now();
  final dueDay = DateTime(date.year, date.month, date.day);
  final todayDay = DateTime(today.year, today.month, today.day);
  return dueDay.isBefore(todayDay);
}

DateTime? _remoteVersion(Task task) =>
    SyncTimestamp.parse(task.remoteUpdatedAt);

DateTime _addMonthsPreservingDay(DateTime date, int months) {
  final monthIndex = date.year * 12 + date.month - 1 + months;
  final year = monthIndex ~/ 12;
  final month = monthIndex % 12 + 1;
  final lastDay = DateTime(year, month + 1, 0).day;
  return DateTime(year, month, date.day.clamp(1, lastDay));
}

DateTime _addCalendarDays(DateTime date, int days) =>
    DateTime(date.year, date.month, date.day + days);

DateTime _plannerDateTime(DateTime date, String? time) {
  final parts = time?.split(':') ?? const [];
  final hour = parts.length == 2 ? int.tryParse(parts[0]) ?? 0 : 0;
  final minute = parts.length == 2 ? int.tryParse(parts[1]) ?? 0 : 0;
  return DateTime(date.year, date.month, date.day, hour, minute);
}
