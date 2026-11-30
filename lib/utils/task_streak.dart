/// Uses the same rule as DIMI's profile: consecutive calendar days with a
/// completed To-Do due that day, with the streak active only when today has
/// a completion.
int currentTaskStreak(Iterable<DateTime> completedDueDates, {DateTime? now}) {
  final completedDates = <DateTime>{
    for (final dueDate in completedDueDates)
      DateTime(dueDate.year, dueDate.month, dueDate.day),
  };
  final current = now ?? DateTime.now();
  var date = DateTime(current.year, current.month, current.day);
  var streak = 0;
  while (completedDates.contains(date)) {
    streak++;
    date = date.subtract(const Duration(days: 1));
  }
  return streak;
}

/// Circle streak: consecutive days on which every planned task was completed.
/// Before today's tasks are finished, the streak is measured through yesterday.
/// A day with no planner entries or any incomplete entry breaks the streak.
int currentFullyCompletedPlannerStreak(
  Iterable<({DateTime dueDate, bool isCompleted})> tasks, {
  DateTime? now,
}) {
  final totals = <DateTime, int>{};
  final completed = <DateTime, int>{};
  for (final task in tasks) {
    final day = DateTime(
      task.dueDate.year,
      task.dueDate.month,
      task.dueDate.day,
    );
    totals.update(day, (count) => count + 1, ifAbsent: () => 1);
    if (task.isCompleted) {
      completed.update(day, (count) => count + 1, ifAbsent: () => 1);
    }
  }

  var day = now ?? DateTime.now();
  day = DateTime(day.year, day.month, day.day);
  bool completedEveryTask(DateTime date) =>
      (totals[date] ?? 0) > 0 && totals[date] == completed[date];

  // Today's plan is still in progress for most of the day. Keep the active
  // streak from yesterday until every task scheduled today is completed.
  if (!completedEveryTask(day)) {
    day = day.subtract(const Duration(days: 1));
  }
  var streak = 0;
  while (completedEveryTask(day)) {
    streak++;
    day = day.subtract(const Duration(days: 1));
  }
  return streak;
}
