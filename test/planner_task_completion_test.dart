import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dimi_app/data/database.dart';
import 'package:dimi_app/data/daos/sync_outbox_dao.dart';

void main() {
  late AppDatabase db;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    await db.localAccountDao.ensureOfflineAccount();
  });

  tearDown(() => db.close());

  test(
    'monthly recurrence clamps dates, syncs, and keeps completions separate',
    () async {
      final start = DateTime(DateTime.now().year + 1, 1, 31, 10);
      final sourceId = await db.taskDao.insertTask(
        TasksCompanion.insert(
          title: 'Monthly planner event',
          description: const Value('Recurring test'),
          category: 'Study',
          dueDate: start,
          dueTime: const Value('10:00'),
          isPlannerEntry: const Value(true),
          createdAt: DateTime.now(),
        ),
      );
      await db.reminderDao.insertReminder(
        RemindersCompanion.insert(
          taskId: Value(sourceId),
          title: 'Monthly planner event',
          dueAt: DateTime(start.year, start.month, start.day, 9, 50),
        ),
      );
      final source = (await db.taskDao.getById(sourceId))!;

      final created = await db.taskDao.createPlannerRecurrences(
        source: source,
        sameWeekday: false,
        repeatUntil: DateTime(start.year, 4, 30),
      );

      expect(created, hasLength(3));
      expect(
        created.map(
          (task) =>
              DateTime(task.dueDate.year, task.dueDate.month, task.dueDate.day),
        ),
        [
          DateTime(start.year, 2, 28),
          DateTime(start.year, 3, 31),
          DateTime(start.year, 4, 30),
        ],
      );
      expect(created.every((task) => !task.isCompleted), isTrue);

      final firstReminder = await db.reminderDao.getByTaskId(created.first.id);
      expect(firstReminder?.dueAt, DateTime(start.year, 2, 28, 9, 50));

      await db.taskDao.toggleCompleted(created.first.id, true);
      expect((await db.taskDao.getById(sourceId))?.isCompleted, isFalse);
      expect((await db.taskDao.getById(created[1].id))?.isCompleted, isFalse);
      expect((await db.taskDao.getById(created.first.id))?.isCompleted, isTrue);

      expect(
        await db.taskDao.createPlannerRecurrences(
          source: source,
          sameWeekday: false,
          repeatUntil: DateTime(start.year, 4, 30),
        ),
        isEmpty,
      );
    },
  );

  test(
    'weekly recurrence uses calendar weekdays and creates independent rows',
    () async {
      final start = DateTime.now().add(const Duration(days: 20));
      final sourceId = await db.taskDao.insertTask(
        TasksCompanion.insert(
          title: 'Weekly planner event',
          category: 'Personal',
          dueDate: start,
          dueTime: const Value('08:00'),
          isPlannerEntry: const Value(true),
          createdAt: DateTime.now(),
        ),
      );
      final source = (await db.taskDao.getById(sourceId))!;
      final end = DateTime(start.year, start.month, start.day + 22);

      final created = await db.taskDao.createPlannerRecurrences(
        source: source,
        sameWeekday: true,
        repeatUntil: end,
      );

      expect(created, hasLength(3));
      expect(
        created.every((task) => task.dueDate.weekday == start.weekday),
        isTrue,
      );
      expect(created.every((task) => task.dueDate.isAfter(start)), isTrue);
    },
  );

  test('same-day planner events can be completed', () async {
    final id = await db.taskDao.insertTask(
      TasksCompanion.insert(
        title: 'Same-day planner event',
        category: 'Study',
        dueDate: DateTime.now(),
        isPlannerEntry: const Value(true),
        createdAt: DateTime.now(),
      ),
    );

    await db.taskDao.toggleCompleted(id, true);

    final task = await (db.select(
      db.tasks,
    )..where((t) => t.id.equals(id))).getSingle();
    final outbox =
        await (db.select(db.syncOutbox)..where(
              (o) =>
                  o.localRowId.equals(id) &
                  o.entityType.equals(OutboxEntity.task),
            ))
            .getSingle();
    expect(task.isCompleted, isTrue);
    expect(task.completedAt, isNotNull);
    // A create followed by an offline completion remains coalesced as create.
    expect(outbox.operation, OutboxOperation.create);
    expect(outbox.state, OutboxState.pending);
  });

  test('unchecking a planner event re-enables its future alarm', () async {
    final dueAt = DateTime.now().add(const Duration(hours: 2));
    final taskId = await db.taskDao.insertTask(
      TasksCompanion.insert(
        title: 'Re-enable event alarm',
        category: 'Study',
        dueDate: dueAt,
        isPlannerEntry: const Value(true),
        createdAt: DateTime.now(),
      ),
    );
    final reminderId = await db.reminderDao.insertReminder(
      RemindersCompanion.insert(
        taskId: Value(taskId),
        title: 'Re-enable event alarm',
        dueAt: dueAt,
      ),
    );

    await db.taskDao.toggleCompleted(taskId, true);
    expect((await db.reminderDao.getById(reminderId))?.isEnabled, isFalse);

    await db.taskDao.toggleCompleted(taskId, false);
    final task = await db.taskDao.getById(taskId);
    final reminder = await db.reminderDao.getById(reminderId);
    expect(task?.isCompleted, isFalse);
    expect(reminder?.isEnabled, isTrue);
  });

  test(
    'planner event reminders are excluded from the reminders page queries',
    () async {
      final dueAt = DateTime.now().add(const Duration(hours: 2));
      final plannerId = await db.taskDao.insertTask(
        TasksCompanion.insert(
          title: 'Planner-only event',
          category: 'Study',
          dueDate: dueAt,
          isPlannerEntry: const Value(true),
          createdAt: DateTime.now(),
        ),
      );
      final todoId = await db.taskDao.insertTask(
        TasksCompanion.insert(
          title: 'Todo-linked reminder',
          category: 'Personal',
          dueDate: dueAt,
          createdAt: DateTime.now(),
        ),
      );
      final plannerReminderId = await db.reminderDao.insertReminder(
        RemindersCompanion.insert(
          taskId: Value(plannerId),
          title: 'Planner-only event',
          dueAt: dueAt,
        ),
      );
      final todoReminderId = await db.reminderDao.insertReminder(
        RemindersCompanion.insert(
          taskId: Value(todoId),
          title: 'Todo-linked reminder',
          dueAt: dueAt,
        ),
      );

      final rows = await db.reminderDao.watchAllReminders().first;
      expect(rows.map((reminder) => reminder.id), contains(todoReminderId));
      expect(
        rows.map((reminder) => reminder.id),
        isNot(contains(plannerReminderId)),
      );
    },
  );

  test('editing a completed planner event clears completion and restores its reminder', () async {
    final originalDate = DateTime.now().add(const Duration(days: 1));
    final taskId = await db.taskDao.insertTask(
      TasksCompanion.insert(
        title: 'Completed event',
        category: 'Study',
        dueDate: originalDate,
        dueTime: const Value('10:00'),
        isPlannerEntry: const Value(true),
        createdAt: DateTime.now(),
      ),
    );
    final reminderId = await db.reminderDao.insertReminder(
      RemindersCompanion.insert(
        taskId: Value(taskId),
        title: 'Completed event',
        dueAt: originalDate,
      ),
    );

    await db.taskDao.toggleCompleted(taskId, true);
    final completedReminder = await db.reminderDao.getById(reminderId);
    expect(completedReminder?.isEnabled, isFalse);

    final editedDate = originalDate.add(const Duration(days: 2));
    await db.taskDao.updateTask(
      TasksCompanion(
        id: Value(taskId),
        title: const Value('Edited event'),
        dueDate: Value(editedDate),
        isCompleted: const Value(false),
        completedAt: const Value(null),
      ),
    );
    await db.reminderDao.updateByTaskId(
      taskId,
      title: 'Edited event',
      dueAt: editedDate,
    );

    final editedTask = await db.taskDao.getById(taskId);
    final editedReminder = await db.reminderDao.getById(reminderId);
    expect(editedTask?.isCompleted, isFalse);
    expect(editedTask?.completedAt, isNull);
    expect(editedReminder?.isEnabled, isTrue);
    expect(editedReminder?.title, 'Edited event');
    expect(
      editedReminder?.dueAt,
      DateTime.fromMillisecondsSinceEpoch(
        editedDate.millisecondsSinceEpoch ~/ 1000 * 1000,
      ),
    );
  });

  test('past planner events cannot be completed or deleted', () async {
    // Seed a legacy past row directly; the DAO now correctly blocks creating
    // new Planner entries for previous days.
    final id = await db
        .into(db.tasks)
        .insert(
          TasksCompanion.insert(
            localAccountId: Value(db.activeAccountId),
            title: 'Past planner event',
            category: 'Study',
            dueDate: DateTime.now().subtract(const Duration(days: 1)),
            isPlannerEntry: const Value(true),
            createdAt: DateTime.now(),
          ),
        );

    await db.taskDao.toggleCompleted(id, true);
    expect(await db.taskDao.deleteTask(id), 0);

    final task = await (db.select(
      db.tasks,
    )..where((t) => t.id.equals(id))).getSingle();
    expect(task.isCompleted, isFalse);
    expect(task.deletedAt, isNull);
  });

  test(
    'planner completion remains available to the local heatmap query',
    () async {
      final date = DateTime.now();
      final id = await db.taskDao.insertTask(
        TasksCompanion.insert(
          title: 'Heatmap event',
          category: 'Study',
          dueDate: date,
          isPlannerEntry: const Value(true),
          createdAt: DateTime.now(),
        ),
      );
      await db.taskDao.toggleCompleted(id, true);
      final rows = await db.taskDao
          .watchPlannerEntriesInRange(
            date.subtract(const Duration(days: 1)),
            date.add(const Duration(days: 1)),
          )
          .first;
      final row = rows.singleWhere((task) => task.id == id);
      expect(row.isCompleted, isTrue);
      expect(row.completedAt, isNotNull);
    },
  );

  test(
    'future planner events remain visible in the planner week range',
    () async {
      final future = DateTime.now().add(const Duration(days: 3));
      final id = await db.taskDao.insertTask(
        TasksCompanion.insert(
          title: 'Future planner event',
          category: 'Study',
          dueDate: future,
          isPlannerEntry: const Value(true),
          createdAt: DateTime.now(),
        ),
      );
      final monday = future.subtract(Duration(days: future.weekday - 1));

      final rows = await db.taskDao.watchTasksForWeek(monday).first;
      expect(rows.any((task) => task.id == id), isTrue);
    },
  );

  test(
    'same-day planner delete remains a tombstone and queues a delete',
    () async {
      final id = await db.taskDao.insertTask(
        TasksCompanion.insert(
          title: 'Delete planner event',
          category: 'Study',
          dueDate: DateTime.now(),
          isPlannerEntry: const Value(true),
          createdAt: DateTime.now(),
        ),
      );

      expect(await db.taskDao.deleteTask(id), 1);

      final task = await (db.select(
        db.tasks,
      )..where((t) => t.id.equals(id))).getSingle();
      final outbox =
          await (db.select(db.syncOutbox)..where(
                (o) =>
                    o.localRowId.equals(id) &
                    o.entityType.equals(OutboxEntity.task),
              ))
              .getSingle();
      expect(task.deletedAt, isNotNull);
      expect(outbox.operation, OutboxOperation.delete);
      expect(outbox.state, OutboxState.pending);
    },
  );

  test(
    'past standard and event reminders expire, playlist reminders remain',
    () async {
      final yesterday = DateTime.now().subtract(const Duration(days: 1));
      final standardId = await db.reminderDao.insertReminder(
        RemindersCompanion.insert(
          title: 'Call someone',
          dueAt: yesterday,
          notificationId: const Value(101),
          createdAt: Value(yesterday),
          updatedAt: Value(yesterday),
        ),
      );
      final eventId = await db.reminderDao.insertReminder(
        RemindersCompanion.insert(
          title: 'Event reminder',
          dueAt: yesterday,
          notificationId: const Value(102),
          createdAt: Value(yesterday),
          updatedAt: Value(yesterday),
        ),
      );
      final playlistId = await db.reminderDao.insertReminder(
        RemindersCompanion.insert(
          title: 'Watch: Algorithms',
          dueAt: yesterday,
          notificationId: const Value(103),
          createdAt: Value(yesterday),
          updatedAt: Value(yesterday),
        ),
      );

      final expired = await db.reminderDao.expirePastStandardReminders();
      expect(expired, containsAll(<int>[101, 102]));

      final standard = await (db.select(
        db.reminders,
      )..where((r) => r.id.equals(standardId))).getSingle();
      final event = await (db.select(
        db.reminders,
      )..where((r) => r.id.equals(eventId))).getSingle();
      final playlist = await (db.select(
        db.reminders,
      )..where((r) => r.id.equals(playlistId))).getSingle();
      expect(standard.deletedAt, isNotNull);
      expect(event.deletedAt, isNotNull);
      expect(playlist.deletedAt, isNull);
    },
  );
}
