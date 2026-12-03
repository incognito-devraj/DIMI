import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;

import 'package:dimi_app/data/database.dart';
import 'package:dimi_app/services/planner_share_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    await db.localAccountDao.ensureOfflineAccount();
  });

  tearDown(() => db.close());

  test('normal events show one time and snoozed events show both', () async {
    final date = DateTime.now().add(const Duration(days: 1));
    final taskId = await db.taskDao.insertTask(
      TasksCompanion.insert(
        title: 'Review notes',
        category: 'Study',
        dueDate: date,
        dueTime: const Value('00:20'),
        isPlannerEntry: const Value(true),
        createdAt: date,
      ),
    );
    final task = (await db.taskDao.getById(taskId))!;
    final normal = PlannerShareEvent.fromTask(task, null);
    expect(normal.textTime, '12:20 AM');
    expect(normal.updatedTime, isNull);

    final reminderId = await db.reminderDao.insertReminder(
      RemindersCompanion.insert(
        taskId: Value(taskId),
        title: 'Review notes',
        dueAt: DateTime(date.year, date.month, date.day, 0, 20),
      ),
    );
    await db.reminderDao.updateReminder(
      RemindersCompanion(
        id: Value(reminderId),
        dueAt: Value(DateTime(date.year, date.month, date.day, 0, 25)),
      ),
    );
    final reminder =
        (await db.reminderDao.watchPlannerReminders().first).single;
    final snoozed = PlannerShareEvent.fromTask(task, reminder);
    expect(snoozed.textTime, '12:25 AM (originally 12:20 AM)');
  });

  test(
    'repeated snoozes preserve original task time and latest local dueAt',
    () async {
      final date = DateTime.now().add(const Duration(days: 1));
      final taskId = await db.taskDao.insertTask(
        TasksCompanion.insert(
          title: 'Prepare presentation',
          category: 'Personal',
          dueDate: date,
          dueTime: const Value('12:20'),
          isPlannerEntry: const Value(true),
          createdAt: date,
        ),
      );
      final reminderId = await db.reminderDao.insertReminder(
        RemindersCompanion.insert(
          taskId: Value(taskId),
          title: 'Prepare presentation',
          dueAt: DateTime(date.year, date.month, date.day, 12, 20),
        ),
      );
      final latest = DateTime(date.year, date.month, date.day, 12, 40);
      await db.reminderDao.updateReminder(
        RemindersCompanion(
          id: Value(reminderId),
          dueAt: Value(DateTime(date.year, date.month, date.day, 12, 25)),
        ),
      );
      await db.reminderDao.updateReminder(
        RemindersCompanion(id: Value(reminderId), dueAt: Value(latest)),
      );
      final task = (await db.taskDao.getById(taskId))!;
      final reminder =
          (await db.reminderDao.watchPlannerReminders().first).single;
      expect(task.dueTime, '12:20');
      expect(reminder.dueAt, latest);
      expect(
        PlannerShareEvent.fromTask(task, reminder).textTime,
        '12:40 PM (originally 12:20 PM)',
      );
    },
  );

  test('Planner text follows the compact layout and includes all events', () {
    final date = DateTime(2026, 11, 27);
    final events = [
      PlannerShareEvent(
        title: 'First event',
        category: 'Study',
        completed: false,
        date: date,
        originalTime: DateTime(2026, 11, 27, 9),
        updatedTime: null,
      ),
      PlannerShareEvent(
        title: 'Second event',
        category: 'Personal',
        completed: true,
        date: date,
        originalTime: DateTime(2026, 11, 27, 13),
        updatedTime: DateTime(2026, 11, 27, 13, 15),
      ),
    ];
    final text = PlannerShareService.buildText(
      dateLabel: 'Friday, 27 November 2026',
      events: events,
      profileName: 'Sanju',
    );
    expect(text, contains('2 events · 1 completed'));
    expect(text, startsWith('*Sanju\'s DIMI - Friday, 27 November 2026*'));
    expect(text, contains('9:00 AM - First event'));
    expect(text, contains('1:15 PM - ~Second event~'));
    expect(text, isNot(contains('✓')));
    expect(text, isNot(contains('○')));
    expect(text, isNot(contains('1:00 PM')));
    expect(text, endsWith('---'));
  });

  test(
    'portrait exports retain 3, 10, 20 and 50 events without clipping',
    () async {
      final date = DateTime(2026, 11, 27);
      final events = List.generate(
        50,
        (index) => PlannerShareEvent(
          title: index == 0
              ? List.filled(45, 'A long event title').join(' ')
              : 'Planner event $index',
          category: index.isEven ? 'Personal' : 'Study',
          completed: index.isEven,
          date: date.add(Duration(days: index)),
          originalTime: DateTime(2026, 11, 27, 9).add(Duration(minutes: index)),
          updatedTime: null,
        ),
      );
      for (final count in [3, 10, 20, 50]) {
        final png = await PlannerShareService.renderImage(
          dateLabel: '27 Nov – 14 Dec 2026',
          events: events.take(count).toList(),
          profileName: 'Devraj Mukherjee',
        );
        final decoded = image.decodePng(png)!;
        expect(decoded.width, 720);
        expect(decoded.height, greaterThan(count * 64 * 2));
        if (count == 3) {
          await File('build/planner_poster_review.png')
              .writeAsBytes(png, flush: true);
        }
      }
    },
  );

  test('text and image use the native share bridge', () async {
    const channel = MethodChannel('com.dimi.dimi_app/planner_share');
    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    final calls = <MethodCall>[];
    final tempDirectory = await Directory.systemTemp.createTemp('dimi_share_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      ..setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return null;
      })
      ..setMockMethodCallHandler(
        pathChannel,
        (call) async =>
            call.method == 'getTemporaryDirectory' ? tempDirectory.path : null,
      );
    addTearDown(() async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, null);
      messenger.setMockMethodCallHandler(pathChannel, null);
      await tempDirectory.delete(recursive: true);
    });
    await PlannerShareService.shareText(
      dateLabel: 'Today',
      events: const [],
      profileName: 'Sanju',
    );
    await PlannerShareService.shareImage(dateLabel: 'Today', events: const []);
    expect(calls.map((call) => call.method), ['shareText', 'shareImage']);
    expect(calls.first.arguments['text'], contains('0 events'));
    final sharedImagePath = calls.last.arguments['path'] as String;
    expect(File(sharedImagePath).existsSync(), isTrue);
    expect(File(sharedImagePath).uri.pathSegments.last, startsWith('planner_'));
  });
}
