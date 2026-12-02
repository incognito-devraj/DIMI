import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../config/supabase_config.dart';
import '../../providers/database_provider.dart';
import '../../providers/local_account_provider.dart';
import '../../providers/task_providers.dart';
import '../../utils/task_streak.dart';
import 'data/circle_repository.dart';

final circleRepositoryProvider = Provider<CircleRepository>(
  (ref) =>
      CircleRepository(ref.watch(databaseProvider), SupabaseBootstrap.client),
);

/// Direction is part of the provider key so a tab switch cannot briefly show
/// the previous request query while the new one is loading.
final circleRequestsProvider =
    FutureProvider.family<List<Map<String, dynamic>>, bool>((ref, sent) async {
      final repository = ref.watch(circleRepositoryProvider);
      return repository.requests(sent: sent);
    });

final circleUnreadCountProvider = FutureProvider<int>((ref) async {
  final repository = ref.watch(circleRepositoryProvider);
  return repository.unreadNotificationCount();
});

final circleFriendsProvider = FutureProvider<List<Map<String, dynamic>>>((
  ref,
) async {
  final repository = ref.watch(circleRepositoryProvider);
  return repository.friends();
});

final circleCurrentStreakProvider = Provider<int>((ref) {
  final plannerEntries = ref.watch(allPlannerEntriesProvider).valueOrNull ?? [];
  return currentFullyCompletedPlannerStreak(
    plannerEntries.map(
      (task) => (dueDate: task.dueDate, isCompleted: task.isCompleted),
    ),
  );
});

/// Streams the current user's Circle profile from local Drift / Supabase cache.
/// Returns null if no profile row exists yet. Re-fetches whenever the active
/// account changes so a switched account never shows the previous user's data.
final circleMyProfileProvider = StreamProvider<Map<String, dynamic>?>((ref) {
  // Depend on the active account so this stream resets on account switch.
  ref.watch(activeAccountIdProvider);
  final repo = ref.watch(circleRepositoryProvider);
  return Stream.fromFuture(repo.myProfile());
});
