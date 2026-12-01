import 'package:dimi_app/utils/task_streak.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final today = DateTime(2026, 11, 28);

  test('current streak counts today and consecutive prior completion days', () {
    expect(
      currentTaskStreak([
        today,
        today.subtract(const Duration(days: 1)),
        today.subtract(const Duration(days: 2)),
      ], now: today),
      3,
    );
  });

  test('streak is zero when today has no completed task', () {
    expect(
      currentTaskStreak([today.subtract(const Duration(days: 1))], now: today),
      0,
    );
  });

  test('a missing day ends the streak', () {
    expect(
      currentTaskStreak([
        today,
        today.subtract(const Duration(days: 2)),
      ], now: today),
      1,
    );
  });

  test('Circle streak requires every planned task to be completed', () {
    expect(
      currentFullyCompletedPlannerStreak([
        (dueDate: today, isCompleted: true),
        (dueDate: today, isCompleted: true),
        (dueDate: today.subtract(const Duration(days: 1)), isCompleted: true),
      ], now: today),
      2,
    );
    expect(
      currentFullyCompletedPlannerStreak([
        (dueDate: today, isCompleted: true),
        (dueDate: today, isCompleted: false),
        (dueDate: today.subtract(const Duration(days: 1)), isCompleted: true),
      ], now: today),
      1,
    );
  });

  test('Circle streak stops at an empty planner day', () {
    expect(
      currentFullyCompletedPlannerStreak([
        (dueDate: today, isCompleted: true),
        (dueDate: today.subtract(const Duration(days: 2)), isCompleted: true),
      ], now: today),
      1,
    );
  });
}
