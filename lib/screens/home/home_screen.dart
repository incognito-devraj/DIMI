import 'dart:math' as math;
import 'dart:async';

import 'package:fl_chart/fl_chart.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../data/database.dart';
import '../../core/widgets/dimi_fade_slide.dart';
import '../../core/motion/dimi_motion.dart';
import '../../providers/money_providers.dart';
import '../../providers/profile_providers.dart';
import '../../providers/reminder_providers.dart';
import '../../providers/sync_status_provider.dart';
import '../../providers/task_providers.dart';
import '../../providers/update_availability_provider.dart';
import '../../routing/app_router.dart';
import '../../services/persistent_image_cache.dart';
import '../../theme/app_theme.dart';
import '../../widgets/section_card.dart';
import '../../widgets_modals/add_expense_sheet.dart';
import '../../utils/time_format.dart';
import '../../utils/todo_text.dart';
import '../../widgets_modals/add_reminder_sheet.dart';
import '../../widgets_modals/add_task_sheet.dart';
import '../../widgets/dimi_activity_heatmap.dart';
import '../../widgets/youtube_playlist_card.dart';

final _currencyFmt = NumberFormat('#,##0', 'en_IN');

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(ref.read(updateAvailabilityProvider).checkIfNeeded());
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      unawaited(ref.read(updateAvailabilityProvider).checkIfNeeded());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final profileAsync = ref.watch(profileProvider);
    final updateAvailability = ref.watch(updateAvailabilityProvider);
    final plannerEntriesAsync = ref.watch(plannerHeatmapProvider);
    final syncStatus = ref.watch(syncUiStatusProvider);
    final isSyncing = syncStatus.isShowingDashboardStatus;

    final fullName = profileAsync.valueOrNull?.name ?? 'Student';
    final name = fullName.trim().split(RegExp(r'\s+')).first;
    const homeCardInset = 12.0;

    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: CustomScrollView(
          slivers: [
            // ── App bar + greeting hero (no card, bleeds into bg) ─────
            SliverToBoxAdapter(
              child: DimiFadeSlide(
                child: _GreetingHero(
                  name: name,
                  profileAsync: profileAsync,
                  updateAvailable: updateAvailability.hasUpdate,
                  onProfileTap: () => context.push(AppRoutes.profile),
                  onUpdateTap: () => context.push(AppRoutes.updates),
                ),
              ),
            ),
            const SliverToBoxAdapter(child: SizedBox(height: 8)),

            // ── YouTube playlist card (replaces dark stats card) ───────
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: homeCardInset),
                child: DimiFadeSlide(
                  delay: const Duration(milliseconds: 45),
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 220),
                    child: isSyncing
                        ? _HomeSyncStatusCard(
                            key: ValueKey('home-sync-status'),
                            phase: syncStatus.phase,
                            progress: syncStatus.progress,
                          )
                        : const YoutubePlaylistCard(
                            key: ValueKey('home-playlist-card'),
                          ),
                  ),
                ),
              ),
            ),
            const SliverToBoxAdapter(child: SizedBox(height: 8)),

            // ── Today's tasks ──────────────────────────────────────────
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: homeCardInset),
                child: DimiFadeSlide(
                  delay: const Duration(milliseconds: 90),
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 220),
                    child: isSyncing
                        ? const _HomeSyncCardsSkeleton(
                            key: ValueKey('home-sync-skeleton'),
                          )
                        : const _HomeContentGrid(
                            key: ValueKey('home-content-grid'),
                          ),
                  ),
                ) /*
                child: todaysTasksAsync.when(
                  data: (t) => plannerTasksAsync.when(
                    data: (plannerTasks) => Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: _TodayTasksCard(tasks: t, compact: true),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _PlannerPreviewCard(
                            tasks: plannerTasks,
                            compact: true,
                          ),
                        ),
                      ],
                    ),
                    loading: () => const _Shimmer(height: 280),
                    error: (_, _) => const SizedBox.shrink(),
                  ),
                  loading: () => const _Shimmer(height: 280),
                  error: (_, _) => const SizedBox.shrink(),
                ),
              ),
            ),
            const SliverToBoxAdapter(child: SizedBox(height: 8)),

            // ── Weekly spending ────────────────────────────────────────
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: homeCardInset,
                ),
                child: allTxnAsync.when(
                  data: (all) => weeklyTxnAsync.when(
                    data: (weekly) => Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: _SpendingCard(
                            transactions: weekly,
                            compact: true,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _BalanceCard(transactions: all, compact: true),
                        ),
                      ],
                    ),
                    loading: () => const _Shimmer(height: 190),
                    error: (_, _) => const SizedBox.shrink(),
                  ),
                  loading: () => const _Shimmer(height: 190),
                  error: (_, _) => const SizedBox.shrink(),
                ),
              ),
            ),
            */,
              ),
            ),
            const SliverToBoxAdapter(child: SizedBox(height: 8)),

            // Adaptive GitHub-style completion history.
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: homeCardInset),
                child: isSyncing
                    ? const _SyncSkeletonCard(height: 155)
                    : plannerEntriesAsync.valueOrNull != null
                    ? _HomeHeatmapCard(tasks: plannerEntriesAsync.valueOrNull!)
                    : plannerEntriesAsync.when(
                        data: (tasks) => _HomeHeatmapCard(tasks: tasks),
                        loading: () => const _Shimmer(height: 155),
                        error: (_, _) => const SizedBox.shrink(),
                      ),
              ),
            ),
            const SliverToBoxAdapter(child: SizedBox(height: 28)),
          ],
        ),
      ),
    );
  }
}

class _HomeSyncStatusCard extends StatelessWidget {
  const _HomeSyncStatusCard({
    super.key,
    required this.phase,
    required this.progress,
  });

  final SyncUiPhase phase;
  final double progress;

  bool get _isComplete => phase == SyncUiPhase.complete;

  @override
  Widget build(BuildContext context) {
    final progressColor = _isComplete ? AppColors.success : AppColors.accent;
    final percent = (progress * 100).round();

    return Container(
      height: 170,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: const Color(0xFFFFFBFA),
        borderRadius: BorderRadius.circular(25),
        border: Border.all(color: AppColors.divider),
        boxShadow: const [
          BoxShadow(
            color: Color(0x141C1C1E),
            blurRadius: 18,
            offset: Offset(0, 5),
          ),
        ],
      ),
      child: Stack(
        children: [
          Positioned(
            top: -64,
            left: -40,
            child: Container(
              width: 150,
              height: 150,
              decoration: BoxDecoration(
                color: AppColors.accent.withValues(alpha: 0.09),
                shape: BoxShape.circle,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 11),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 420),
                  switchInCurve: Curves.easeOutBack,
                  transitionBuilder: (child, animation) => ScaleTransition(
                    scale: animation,
                    child: FadeTransition(opacity: animation, child: child),
                  ),
                  child: _isComplete
                      ? const _SyncSuccessMark(
                          key: ValueKey('sync-complete-mark'),
                        )
                      : const _SyncCloudIndicator(
                          key: ValueKey('sync-progress-cloud'),
                        ),
                ),
                Column(
                  children: [
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 220),
                      child: Text(
                        _isComplete
                            ? 'Dashboard is up to date'
                            : 'Syncing your Dashboard',
                        key: ValueKey(_isComplete),
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.titleLarge
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                    ),
                    const SizedBox(height: 5),
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 220),
                      child: Text(
                        _isComplete
                            ? 'All your data is in sync'
                            : 'Bringing your latest updates together',
                        key: ValueKey('sync-subtitle-$_isComplete'),
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.bodyMedium
                            ?.copyWith(color: AppColors.textSecondary),
                      ),
                    ),
                  ],
                ),
                Row(
                  children: [
                    Expanded(
                      child: TweenAnimationBuilder<double>(
                        tween: Tween(end: progress),
                        duration: const Duration(milliseconds: 420),
                        curve: Curves.easeOutCubic,
                        builder: (context, value, _) => _SyncProgressLine(
                          progress: value,
                          color: progressColor,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 180),
                      child: Text(
                        '$percent%',
                        key: ValueKey(percent),
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(
                              fontWeight: FontWeight.w700,
                              color: _isComplete
                                  ? AppColors.success
                                  : AppColors.textPrimary,
                            ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SyncCloudIndicator extends StatefulWidget {
  const _SyncCloudIndicator({super.key});

  @override
  State<_SyncCloudIndicator> createState() => _SyncCloudIndicatorState();
}

class _SyncCloudIndicatorState extends State<_SyncCloudIndicator>
    with SingleTickerProviderStateMixin {
  late final AnimationController _loading;

  @override
  void initState() {
    super.initState();
    _loading = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1050),
    )..repeat();
  }

  @override
  void dispose() {
    _loading.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final indicator = const SizedBox(
      width: 62,
      height: 54,
      child: CustomPaint(painter: _SyncCloudPainter(0)),
    );
    if (MediaQuery.disableAnimationsOf(context)) return indicator;

    return AnimatedBuilder(
      animation: _loading,
      builder: (context, _) => CustomPaint(
        size: const Size(62, 54),
        painter: _SyncCloudPainter(_loading.value),
      ),
    );
  }
}

class _SyncCloudPainter extends CustomPainter {
  const _SyncCloudPainter(this.progress);

  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    final scaleX = size.width / 62;
    final scaleY = size.height / 54;
    canvas.save();
    canvas.scale(scaleX, scaleY);

    final cloud = Path()
      ..moveTo(14, 37)
      ..cubicTo(7.9, 37, 4, 32.8, 4, 27.2)
      ..cubicTo(4, 21.7, 8.4, 17.3, 14, 16.9)
      ..cubicTo(15.5, 9.8, 21.6, 5, 28.8, 5)
      ..cubicTo(36.3, 5, 42, 10.1, 43, 17.2)
      ..cubicTo(51.2, 16.5, 57.5, 20.7, 57.5, 27.4)
      ..cubicTo(57.5, 33, 53, 37, 46.8, 37)
      ..close();
    canvas.drawPath(
      cloud,
      Paint()
        ..color = AppColors.accentSoft.withValues(alpha: .52)
        ..style = PaintingStyle.fill,
    );
    canvas.drawPath(
      cloud,
      Paint()
        ..color = AppColors.accent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.2
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );

    for (var i = 0; i < 3; i++) {
      final phase = (progress * 3 - i).remainder(3);
      final distance = phase < 0 ? phase + 3 : phase;
      final opacity = progress == 0
          ? .48
          : (.28 + .72 * (1 - (distance - 1).abs()).clamp(0, 1));
      canvas.drawCircle(
        Offset(
          23 + i * 8.5,
          46 - (progress == 0 ? 0 : math.sin(distance * math.pi / 3) * 2),
        ),
        2.1,
        Paint()..color = AppColors.accent.withValues(alpha: opacity),
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _SyncCloudPainter oldDelegate) =>
      oldDelegate.progress != progress;
}

class _SyncSuccessMark extends StatelessWidget {
  const _SyncSuccessMark({super.key});

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 620),
      curve: Curves.easeOutCubic,
      builder: (context, progress, _) => CustomPaint(
        size: const Size.square(58),
        painter: _SyncSuccessPainter(progress),
      ),
    );
  }
}

class _SyncSuccessPainter extends CustomPainter {
  const _SyncSuccessPainter(this.progress);

  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    final raysPaint = Paint()
      ..color = AppColors.success.withValues(alpha: progress)
      ..strokeWidth = 2.2
      ..strokeCap = StrokeCap.round;
    final rays = [
      (Offset(.14, .35), Offset(.04, .31)),
      (Offset(.20, .17), Offset(.14, .09)),
      (Offset(.50, .10), Offset(.50, .00)),
      (Offset(.81, .17), Offset(.87, .09)),
      (Offset(.87, .37), Offset(.98, .34)),
      (Offset(.83, .74), Offset(.91, .81)),
      (Offset(.19, .72), Offset(.11, .80)),
    ];
    if (progress > .5) {
      for (final ray in rays) {
        canvas.drawLine(
          Offset(ray.$1.dx * size.width, ray.$1.dy * size.height),
          Offset(ray.$2.dx * size.width, ray.$2.dy * size.height),
          raysPaint,
        );
      }
    }

    final tick = Path()
      ..moveTo(size.width * .27, size.height * .52)
      ..lineTo(size.width * .44, size.height * .68)
      ..lineTo(size.width * .76, size.height * .32);
    final metrics = tick.computeMetrics().first;
    final revealed = metrics.extractPath(
      0,
      metrics.length * progress.clamp(0.0, 1.0),
    );
    canvas.drawPath(
      revealed,
      Paint()
        ..color = AppColors.success
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4.5
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(covariant _SyncSuccessPainter oldDelegate) =>
      oldDelegate.progress != progress;
}

class _SyncProgressLine extends StatelessWidget {
  const _SyncProgressLine({required this.progress, required this.color});

  final double progress;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 4,
      child: LayoutBuilder(
        builder: (context, constraints) => Stack(
          children: [
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(color: AppColors.divider),
              ),
            ),
            AnimatedContainer(
              duration: const Duration(milliseconds: 360),
              curve: Curves.easeOutCubic,
              width: constraints.maxWidth * progress.clamp(0.0, 1.0),
              decoration: BoxDecoration(color: color),
            ),
          ],
        ),
      ),
    );
  }
}

class _HomeSyncCardsSkeleton extends StatelessWidget {
  const _HomeSyncCardsSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'Syncing your dashboard',
      child: Column(
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Expanded(child: _SyncSkeletonCard(height: 180)),
              const SizedBox(width: 10),
              Expanded(child: _SyncSkeletonCard(height: 205, dense: true)),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: _SyncSkeletonCard(height: 196, dense: true)),
              const SizedBox(width: 10),
              const Expanded(child: _SyncSkeletonCard(height: 170)),
            ],
          ),
        ],
      ),
    );
  }
}

class _SyncSkeletonCard extends StatelessWidget {
  const _SyncSkeletonCard({required this.height, this.dense = false});

  final double height;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: height,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(AppSpacing.cardRadius),
        border: Border.all(color: AppColors.divider),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _SyncSkeletonShape(
                width: dense ? 26 : 32,
                height: dense ? 26 : 32,
                radius: 10,
              ),
              const SizedBox(width: 9),
              Expanded(
                child: _SyncSkeletonShape(
                  width: dense ? 62 : 82,
                  height: 12,
                  radius: 6,
                ),
              ),
            ],
          ),
          SizedBox(height: dense ? 16 : 20),
          _SyncSkeletonShape(width: dense ? 72 : 92, height: 10, radius: 5),
          const SizedBox(height: 9),
          const _SyncSkeletonShape(
            width: double.infinity,
            height: 12,
            radius: 6,
          ),
          const SizedBox(height: 7),
          _SyncSkeletonShape(width: dense ? 58 : 104, height: 9, radius: 5),
          const Spacer(),
          Row(
            children: [
              const _SyncSkeletonShape(width: 24, height: 24, radius: 12),
              const SizedBox(width: 8),
              Expanded(
                child: _SyncSkeletonShape(
                  width: dense ? 46 : 70,
                  height: 9,
                  radius: 5,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SyncSkeletonShape extends StatelessWidget {
  const _SyncSkeletonShape({
    required this.width,
    required this.height,
    required this.radius,
  });

  final double width;
  final double height;
  final double radius;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: AppColors.background,
        borderRadius: BorderRadius.circular(radius),
      ),
    );
  }
}

class _HomeHeatmapCard extends StatelessWidget {
  const _HomeHeatmapCard({required this.tasks});
  final List<Task> tasks;

  @override
  Widget build(BuildContext context) {
    return DimiActivityHeatmap(
      tasks: tasks,
      title: 'Completion Rhythm',
      subtitle: 'Activity over the last year',
      onViewDetails: (date) => context.go(
        '${AppRoutes.planner}?focusDateMs=${date.millisecondsSinceEpoch}',
      ),
    );
  }
}

double _homeMajorAmount(int amountMinor) => amountMinor / 100.0;

class _HomeContentGrid extends ConsumerWidget {
  const _HomeContentGrid({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final now = DateTime.now();
    final tasks = ref.watch(homeTodosProvider);
    final planner = ref.watch(
      tasksForDateProvider(DateTime(now.year, now.month, now.day)),
    );
    final weekly = ref.watch(thisWeeksTransactionsProvider);
    final all = ref.watch(allTransactionsProvider);
    final reminders = ref.watch(upcomingRemindersProvider);

    return tasks.when(
      data: (taskItems) => planner.when(
        data: (plannerItems) => weekly.when(
          data: (weeklyItems) => all.when(
            data: (allItems) => reminders.when(
              data: (reminderItems) {
                final noReminders = reminderItems
                    .where((r) => r.isEnabled)
                    .isEmpty;
                Widget todoCard() => _HomeNavigationCard(
                  onTap: () => context.go(AppRoutes.todos),
                  child: taskItems.isEmpty
                      ? _HomeEmptyCard(
                          asset: 'assets/illustrations/Todo.png',
                          icon: Icons.check_circle_outline_rounded,
                          title: 'To-Do\'s',
                          emptyTitle: 'No to-dos yet',
                          subtitle: 'Add a task to get started',
                          action: 'Add To-Do',
                          onAction: () =>
                              _showHomeQuickTaskComposer(context, ref),
                        )
                      : _TodayTasksCard(tasks: taskItems, compact: true),
                );
                Widget plannerCard() => _HomeNavigationCard(
                  onTap: () => context.go(AppRoutes.planner),
                  child: plannerItems.isEmpty
                      ? _HomeEmptyCard(
                          asset: 'assets/illustrations/Planner.png',
                          icon: Icons.calendar_today_outlined,
                          title: 'Planner',
                          iconSize: 26,
                          emptyTitle: 'No plans for today',
                          subtitle: 'Add an event to plan your day',
                          action: 'Add Event',
                          onAction: () => showAddTaskSheet(
                            context,
                            initialDate: DateTime.now(),
                            plannerEntry: true,
                          ),
                        )
                      : _PlannerPreviewCard(tasks: plannerItems, compact: true),
                );
                Widget financeCard() => _HomeNavigationCard(
                  onTap: () => context.go(AppRoutes.money),
                  child: allItems.isEmpty
                      ? _HomeEmptyCard(
                          asset: 'assets/illustrations/Finance.png',
                          icon: Icons.account_balance_wallet_outlined,
                          title: 'Finance',
                          emptyTitle: 'No transactions yet',
                          subtitle: 'Add income or expenses to track finances',
                          action: 'Add Transaction',
                          onAction: () => showAddExpenseSheet(context),
                        )
                      : _FinanceCard(
                          weeklyTransactions: weeklyItems,
                          allTransactions: allItems,
                          compact: true,
                        ),
                );
                Widget reminderCard() => _HomeNavigationCard(
                  onTap: () => context.go(AppRoutes.reminders),
                  child: noReminders
                      ? _HomeEmptyCard(
                          asset: 'assets/illustrations/Reminder.png',
                          icon: Icons.notifications_none_outlined,
                          title: 'Reminders',
                          iconSize: 27,
                          emptyTitle: 'No reminders yet',
                          subtitle:
                              'Add a reminder so you do not miss anything',
                          action: 'Add Reminder',
                          onAction: () => showAddReminderSheet(context),
                        )
                      : _RemindersCard(reminders: reminderItems, compact: true),
                );
                final cards = [
                  todoCard(),
                  plannerCard(),
                  financeCard(),
                  reminderCard(),
                ];
                // Use the measured masonry layout for every data state. The
                // empty state is still just another card; keeping a separate
                // fixed-height grid here could clip a card when its content
                // changes or when the available width is smaller.
                return _AdaptiveMasonry(children: cards);
              },
              loading: () => const _Shimmer(height: 220),
              error: (_, _) => const SizedBox.shrink(),
            ),
            loading: () => const _Shimmer(height: 220),
            error: (_, _) => const SizedBox.shrink(),
          ),
          loading: () => const _Shimmer(height: 220),
          error: (_, _) => const SizedBox.shrink(),
        ),
        loading: () => const _Shimmer(height: 280),
        error: (_, _) => const SizedBox.shrink(),
      ),
      loading: () => const _Shimmer(height: 280),
      error: (_, _) => const SizedBox.shrink(),
    );
  }
}

/// Places cards in stable priority order, always assigning the next card to
/// the column with the least accumulated height. Children are laid out first,
/// so their real content height drives placement without fixed-height guesses.
class _HomeNavigationCard extends StatelessWidget {
  const _HomeNavigationCard({required this.child, required this.onTap});

  final Widget child;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: child,
    );
  }
}

class _HomeEmptyCard extends StatelessWidget {
  const _HomeEmptyCard({
    required this.asset,
    required this.icon,
    required this.title,
    required this.emptyTitle,
    required this.subtitle,
    required this.action,
    required this.onAction,
    this.iconSize,
  });
  final String asset;
  final IconData icon;
  final String title;
  final String emptyTitle;
  final String subtitle;
  final String action;
  final VoidCallback onAction;
  final double? iconSize;

  @override
  Widget build(BuildContext context) => SectionCard(
    padding: const EdgeInsets.fromLTRB(10, 10, 10, 8),
    child: Column(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Row(
          children: [
            Icon(icon, size: iconSize ?? 27, color: AppColors.accent),
            const SizedBox(width: 7),
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontFamily: 'Poppins',
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        // This placeholder also lives in the original masonry when only
        // some cards are empty, so its height must never be unbounded.
        ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 150),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Image.asset(asset, width: 104, height: 80, fit: BoxFit.contain),
              const SizedBox(height: 8),
              Text(
                emptyTitle,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontFamily: 'Poppins',
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                subtitle,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontFamily: 'Poppins',
                  fontSize: 9,
                  color: AppColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
        GestureDetector(
          onTap: onAction,
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(vertical: 8),
            decoration: BoxDecoration(
              color: AppColors.accentSoft,
              borderRadius: BorderRadius.circular(20),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(Icons.add_rounded, size: 17),
                const SizedBox(width: 5),
                Flexible(
                  child: Text(
                    action,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontFamily: 'Poppins',
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}

class _AdaptiveMasonry extends MultiChildRenderObjectWidget {
  const _AdaptiveMasonry({required super.children});

  @override
  RenderObject createRenderObject(BuildContext context) {
    return _RenderAdaptiveMasonry();
  }
}

class _MasonryParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderAdaptiveMasonry extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _MasonryParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _MasonryParentData> {
  static const double _gap = 8;
  static const double _singleColumnBreakpoint = 320;

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _MasonryParentData) {
      child.parentData = _MasonryParentData();
    }
  }

  @override
  void performLayout() {
    final width = constraints.maxWidth;
    final columnCount = width < _singleColumnBreakpoint ? 1 : 2;
    final columnWidth = columnCount == 1 ? width : (width - _gap) / 2;
    final children = <RenderBox>[];
    RenderBox? child = firstChild;
    while (child != null) {
      child.layout(
        BoxConstraints.tightFor(width: columnWidth),
        parentUsesSize: true,
      );
      children.add(child);
      child = (child.parentData! as _MasonryParentData).nextSibling;
    }

    final columnIndices = List<List<int>>.generate(columnCount, (_) => <int>[]);
    if (columnCount == 1) {
      columnIndices[0].addAll(List<int>.generate(children.length, (i) => i));
    } else if (children.isNotEmpty) {
      // All cards have been measured at their real width. Evaluate every
      // non-empty partition and choose the most balanced column heights.
      // This lets a very tall card occupy one side while the other cards
      // stack on the other side, instead of locking cards to fixed columns.
      var bestMask = 1;
      var bestDifference = double.infinity;
      var bestTallest = double.infinity;
      var bestPreference = double.infinity;
      var bestOrderPenalty = double.infinity;
      final partitionCount = 1 << children.length;

      for (var mask = 1; mask < partitionCount - 1; mask++) {
        final partitionHeights = [0.0, 0.0];
        final counts = [0, 0];
        for (var index = 0; index < children.length; index++) {
          final column = (mask & (1 << index)) == 0 ? 1 : 0;
          partitionHeights[column] += children[index].size.height;
          counts[column]++;
        }
        for (var column = 0; column < 2; column++) {
          if (counts[column] > 1) {
            partitionHeights[column] += _gap * (counts[column] - 1);
          }
        }

        final difference = (partitionHeights[0] - partitionHeights[1]).abs();
        final tallest = partitionHeights[0] > partitionHeights[1]
            ? partitionHeights[0]
            : partitionHeights[1];

        // Keep To-Dos at the top-left and Planner at the top-right. Balance
        // card heights only after honoring the requested top-row placement.
        var preference = 0.0;
        if ((mask & 1) == 0) preference++;
        if ((mask & (1 << 1)) != 0) preference++;

        // For equally balanced layouts, prefer the natural alternating order
        // (To-Dos/Finance on the left, Planner/Reminders on the right).
        var orderPenalty = 0.0;
        for (var index = 0; index < children.length; index++) {
          final preferredColumn = index.isEven ? 0 : 1;
          final actualColumn = (mask & (1 << index)) == 0 ? 1 : 0;
          if (actualColumn != preferredColumn) orderPenalty++;
        }

        final isBetter =
            preference < bestPreference ||
            (preference == bestPreference && difference < bestDifference) ||
            (preference == bestPreference &&
                difference == bestDifference &&
                tallest < bestTallest) ||
            (preference == bestPreference &&
                difference == bestDifference &&
                tallest == bestTallest &&
                orderPenalty < bestOrderPenalty);
        if (isBetter) {
          bestMask = mask;
          bestDifference = difference;
          bestTallest = tallest;
          bestPreference = preference;
          bestOrderPenalty = orderPenalty;
        }
      }

      for (var index = 0; index < children.length; index++) {
        final column = (bestMask & (1 << index)) == 0 ? 1 : 0;
        columnIndices[column].add(index);
      }
    }

    final heights = List<double>.filled(columnCount, 0);
    for (var column = 0; column < columnCount; column++) {
      for (final index in columnIndices[column]) {
        final child = children[index];
        final parentData = child.parentData! as _MasonryParentData;
        parentData.offset = Offset(
          column == 0 ? 0 : columnWidth + _gap,
          heights[column],
        );
        heights[column] += child.size.height + _gap;
      }
    }

    final contentHeight = heights.isEmpty
        ? 0.0
        : heights.reduce((a, b) => a > b ? a : b) - _gap;
    size = constraints.constrain(Size(width, contentHeight));
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    defaultPaint(context, offset);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    return defaultHitTestChildren(result, position: position);
  }
}

// ── Unified greeting hero — no card, bleeds into app background ──────────────

class _HomeUpdateButton extends StatelessWidget {
  const _HomeUpdateButton({required this.onTap, required this.updateAvailable});

  final VoidCallback onTap;
  final bool updateAvailable;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: updateAvailable ? 'Update available' : 'Check for updates',
      child: Tooltip(
        message: updateAvailable ? 'Update available' : 'Check for updates',
        child: InkWell(
          onTap: onTap,
          customBorder: const CircleBorder(),
          child: SizedBox(
            width: 36,
            height: 36,
            child: Stack(
              clipBehavior: Clip.none,
              alignment: Alignment.center,
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: AppColors.surface.withValues(alpha: .72),
                    shape: BoxShape.circle,
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x141C1C1E),
                        blurRadius: 10,
                        offset: Offset(0, 3),
                      ),
                    ],
                  ),
                  child: const SizedBox(
                    width: 36,
                    height: 36,
                    child: Icon(
                      Icons.system_update_alt_rounded,
                      color: AppColors.textPrimary,
                      size: 19,
                    ),
                  ),
                ),
                if (updateAvailable)
                  Positioned(
                    top: 0,
                    right: 0,
                    child: Container(
                      width: 8,
                      height: 8,
                      decoration: const BoxDecoration(
                        color: AppColors.accent,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _GreetingHero extends StatelessWidget {
  const _GreetingHero({
    required this.name,
    required this.profileAsync,
    required this.updateAvailable,
    required this.onProfileTap,
    required this.onUpdateTap,
  });

  final String name;
  final AsyncValue<dynamic> profileAsync;
  final bool updateAvailable;
  final VoidCallback onProfileTap;
  final VoidCallback onUpdateTap;

  static String _greeting() {
    final h = DateTime.now().hour;
    if (h < 12) return 'Good morning,';
    if (h < 17) return 'Good afternoon,';
    return 'Good evening,';
  }

  static String _tagline() {
    final h = DateTime.now().hour;
    if (h < 12) return '"Discipline today,\na better tomorrow."';
    if (h < 17) return 'Keep the momentum going.';
    return 'You showed up. That matters.';
  }

  @override
  Widget build(BuildContext context) {
    final photoPath = profileAsync.valueOrNull?.photoPath as String?;
    final avatarUrl = photoPath != null && photoPath.startsWith('http')
        ? photoPath
        : null;
    final initials = name.isEmpty ? 'DM' : name[0].toUpperCase();

    // The image zone starts below the DIMI title (~72px from top)
    // and extends to the bottom of the hero area.
    const double imageTopOffset = 72.0;
    const double totalHeight = 260.0;

    return SizedBox(
      height: totalHeight,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          // ── Artwork — starts below the title row ──────────────────────
          Positioned(
            top: imageTopOffset,
            left: 0,
            right: 0,
            bottom: 0,
            child: Image.asset(
              'assets/Greeting/GreetingsBG.png',
              fit: BoxFit.cover,
              alignment: Alignment.topCenter,
              opacity: const AlwaysStoppedAnimation(0.75),
            ),
          ),

          // ── Top fade: bg colour → transparent (hides hard image edge) ─
          Positioned(
            top: imageTopOffset,
            left: 0,
            right: 0,
            height: 60,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    AppColors.background,
                    AppColors.background.withAlpha(0),
                  ],
                ),
              ),
            ),
          ),

          // ── Bottom fade: transparent → bg colour (melts into next card) ─
          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            height: 80,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    AppColors.background.withAlpha(0),
                    AppColors.background,
                  ],
                ),
              ),
            ),
          ),

          // ── Left fade: keeps text legible over the artwork ────────────
          Positioned(
            top: imageTopOffset,
            left: 0,
            bottom: 0,
            width: 220,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.centerLeft,
                  end: Alignment.centerRight,
                  colors: [
                    AppColors.background,
                    AppColors.background.withAlpha(180),
                    AppColors.background.withAlpha(0),
                  ],
                  stops: const [0.0, 0.55, 1.0],
                ),
              ),
            ),
          ),

          // ── DIMI title + action buttons ───────────────────────────────
          Positioned(
            top: 20,
            left: AppSpacing.screenHorizontal,
            right: AppSpacing.screenHorizontal,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'DIMI',
                        style: TextStyle(
                          fontFamily: 'Poppins',
                          fontSize: 28,
                          height: 1,
                          fontWeight: FontWeight.w700,
                          color: AppColors.textPrimary,
                          letterSpacing: 1.5,
                        ),
                      ),
                      SizedBox(height: 5),
                      Text(
                        'Plan  ·  Track  ·  Grow',
                        style: TextStyle(
                          fontFamily: 'Poppins',
                          fontSize: 11,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                Transform.translate(
                  offset: const Offset(0, -8),
                  child: _HomeUpdateButton(
                    onTap: onUpdateTap,
                    updateAvailable: updateAvailable,
                  ),
                ),
                const SizedBox(width: 8),
                Transform.translate(
                  offset: const Offset(0, -8),
                  child: GestureDetector(
                    onTap: onProfileTap,
                    child: CircleAvatar(
                      radius: 18,
                      backgroundColor: AppColors.surfaceDark,
                      child: avatarUrl == null
                          ? Text(
                              initials,
                              style: const TextStyle(
                                fontFamily: 'Poppins',
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: AppColors.surface,
                              ),
                            )
                          : ClipOval(
                              child: DimiCachedImage(
                                url: avatarUrl,
                                refreshInBackground: true,
                                fit: BoxFit.cover,
                                fallback: Container(
                                  color: AppColors.surfaceDark,
                                  alignment: Alignment.center,
                                  child: Text(
                                    initials,
                                    style: const TextStyle(
                                      fontFamily: 'Poppins',
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600,
                                      color: AppColors.surface,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                    ),
                  ),
                ),
              ],
            ),
          ),

          // ── Greeting text — lower left ────────────────────────────────
          Positioned(
            bottom: 32,
            left: AppSpacing.screenHorizontal,
            right: 160,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  _greeting(),
                  style: const TextStyle(
                    fontFamily: 'Poppins',
                    fontSize: 17,
                    fontWeight: FontWeight.w500,
                    color: AppColors.textPrimary,
                    height: 1.2,
                  ),
                ),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Text(
                      name,
                      style: const TextStyle(
                        fontFamily: 'Poppins',
                        fontSize: 26,
                        fontWeight: FontWeight.w700,
                        color: AppColors.accent,
                        height: 1.2,
                      ),
                    ),
                    const SizedBox(width: 6),
                    const Text('👋', style: TextStyle(fontSize: 22)),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  _tagline(),
                  style: const TextStyle(
                    fontFamily: 'Poppins',
                    fontSize: 12,
                    fontWeight: FontWeight.w400,
                    color: AppColors.textSecondary,
                    height: 1.5,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ── Quick actions ─────────────────────────────────────────────────────────────

// Retained for reuse on another dashboard surface; the Home screen now uses
// inline actions inside each data card.
// ignore: unused_element
class _QuickActions extends StatelessWidget {
  const _QuickActions();

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: _QATile(
            icon: Icons.check_rounded,
            label: 'Task',
            subtitle: 'Stay on track',
            color: AppColors.accent,
            onTap: () => showAddTaskSheet(context),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: _QATile(
            icon: Icons.account_balance_wallet_outlined,
            label: 'Finance',
            subtitle: 'Track spending',
            color: AppColors.danger,
            onTap: () => showAddExpenseSheet(context),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: _QATile(
            icon: Icons.notifications_outlined,
            label: 'Reminder',
            subtitle: 'Never forget',
            color: AppColors.success,
            onTap: () => showAddReminderSheet(context),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: _QATile(
            icon: Icons.calendar_today_outlined,
            label: 'Planner',
            subtitle: 'Plan your day',
            color: AppColors.info,
            onTap: () => context.go(AppRoutes.planner),
          ),
        ),
      ],
    );
  }
}

class _QATile extends StatelessWidget {
  const _QATile({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
    required this.subtitle,
  });
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 132,
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: AppColors.divider),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: color.withAlpha(26),
                shape: BoxShape.circle,
              ),
              child: Icon(icon, size: 21, color: color),
            ),
            const SizedBox(height: 8),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontFamily: 'Poppins',
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontFamily: 'Poppins',
                fontSize: 8,
                color: AppColors.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ── Today's tasks card ────────────────────────────────────────────────────────

class _HomeCardHeader extends StatelessWidget {
  const _HomeCardHeader({
    required this.icon,
    required this.title,
    this.trailing,
    this.onTap,
    this.compact = false,
    this.iconSize,
  });

  final IconData icon;
  final String title;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool compact;
  final double? iconSize;

  @override
  Widget build(BuildContext context) {
    final header = Row(
      children: [
        Icon(
          icon,
          size: iconSize ?? (compact ? 27 : 29),
          color: AppColors.accent,
        ),
        SizedBox(width: compact ? 6 : 8),
        Expanded(
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontFamily: 'Poppins',
              fontSize: compact ? 14 : 15,
              fontWeight: FontWeight.w700,
              color: AppColors.textPrimary,
            ),
          ),
        ),
        ?trailing,
      ],
    );

    return onTap == null
        ? header
        : InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(10),
            child: header,
          );
  }
}

Future<void> _showHomeQuickTaskComposer(
  BuildContext context,
  WidgetRef ref,
) async {
  await showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Add a new task',
    barrierColor: Colors.transparent,
    transitionDuration: const Duration(milliseconds: 70),
    pageBuilder: (_, _, _) => _HomeQuickTaskComposer(ref: ref),
    transitionBuilder: (context, animation, secondaryAnimation, child) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOutCubic,
        reverseCurve: Curves.easeInCubic,
      );
      return FadeTransition(opacity: curved, child: child);
    },
  );
}

class _HomeQuickTaskComposer extends StatefulWidget {
  const _HomeQuickTaskComposer({required this.ref});

  final WidgetRef ref;

  @override
  State<_HomeQuickTaskComposer> createState() => _HomeQuickTaskComposerState();
}

class _HomeQuickTaskComposerState extends State<_HomeQuickTaskComposer> {
  final _controller = TextEditingController();
  final _focusNode = FocusNode();
  bool _saving = false;
  bool _saved = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final title = _controller.text.trim();
    if (title.isEmpty || _saving) return;

    setState(() => _saving = true);
    final now = DateTime.now();
    await widget.ref
        .read(taskDaoProvider)
        .insertTask(
          TasksCompanion(
            title: Value(formatTodoTitle(title)),
            description: const Value(null),
            category: const Value('Personal'),
            dueDate: Value(now),
            dueTime: const Value(null),
            isCompleted: const Value(false),
            isPlannerEntry: const Value(false),
            createdAt: Value(now),
          ),
        );

    if (!mounted) return;
    setState(() {
      _saving = false;
      _saved = true;
    });
    await Future<void>.delayed(const Duration(milliseconds: 160));
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;

    return Material(
      color: Colors.transparent,
      child: Stack(
        children: [
          Positioned.fill(child: ColoredBox(color: Color(0x661C1C1E))),
          SafeArea(
            child: Padding(
              padding: EdgeInsets.fromLTRB(18, 18, 18, bottomInset + 86),
              child: Align(
                alignment: Alignment.bottomCenter,
                child: Container(
                  constraints: const BoxConstraints(maxWidth: 520),
                  padding: const EdgeInsets.fromLTRB(10, 10, 10, 10),
                  decoration: BoxDecoration(
                    color: AppColors.surface,
                    borderRadius: BorderRadius.circular(24),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x261C1C1E),
                        blurRadius: 18,
                        offset: Offset(0, 8),
                      ),
                    ],
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 42,
                        height: 42,
                        decoration: BoxDecoration(
                          color: AppColors.accentSoft,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: const Icon(
                          Icons.task_alt_rounded,
                          color: AppColors.accent,
                          size: 21,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: _controller,
                          focusNode: _focusNode,
                          maxLength: 60,
                          textInputAction: TextInputAction.done,
                          onSubmitted: (_) => _save(),
                          decoration: const InputDecoration(
                            hintText: "What's your task?",
                            counterText: '',
                            border: InputBorder.none,
                            isDense: true,
                            contentPadding: EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 10,
                            ),
                          ),
                          style: const TextStyle(
                            fontFamily: 'Poppins',
                            fontSize: 13,
                            color: AppColors.textPrimary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      IconButton(
                        onPressed: _saving || _saved ? null : _save,
                        style: IconButton.styleFrom(
                          backgroundColor: AppColors.accent,
                          foregroundColor: AppColors.surface,
                          fixedSize: const Size(42, 42),
                        ),
                        icon: _saved
                            ? const Icon(Icons.check_rounded, size: 21)
                            : _saving
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: AppColors.surface,
                                ),
                              )
                            : const Icon(Icons.send_rounded, size: 19),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _TodayTasksCard extends ConsumerWidget {
  const _TodayTasksCard({required this.tasks, this.compact = false});
  final List<Task> tasks;
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dao = ref.read(taskDaoProvider);
    final done = tasks.where((t) => t.isCompleted).length;
    // Completed items remain visible through the current day; the DAO removes
    // them from this stream after the day changes.
    final orderedTasks = tasks.asMap().entries.toList();
    orderedTasks.sort((a, b) {
      final status = (a.value.isCompleted ? 1 : 0).compareTo(
        b.value.isCompleted ? 1 : 0,
      );
      if (status != 0) return status;
      // Active tasks keep the stream's order. Completed tasks are ordered
      // by completion time so the task just ticked always becomes the last
      // item in the list.
      if (a.value.isCompleted) {
        final aCompleted =
            a.value.completedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
        final bCompleted =
            b.value.completedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
        final completedOrder = aCompleted.compareTo(bCompleted);
        if (completedOrder != 0) return completedOrder;
      }
      return a.key.compareTo(b.key);
    });
    final visibleTasks = orderedTasks.map((entry) => entry.value).toList();

    return SectionCard(
      padding: EdgeInsets.all(compact ? 8 : AppSpacing.cardPadding),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _HomeCardHeader(
            icon: Icons.check_circle_outline_rounded,
            title: "To-Do's",
            compact: compact,
            onTap: () => context.go(AppRoutes.todos),
            trailing: Text(
              '$done/${tasks.length} Done',
              style: TextStyle(
                fontFamily: 'Poppins',
                fontSize: compact ? 8 : 11,
                color: AppColors.accent,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          if (visibleTasks.isEmpty) ...[
            const SizedBox(height: 12),
            const Text(
              'All clear today 🎉',
              style: TextStyle(
                fontFamily: 'Poppins',
                fontSize: 13,
                color: AppColors.textSecondary,
              ),
            ),
          ] else ...[
            const SizedBox(height: 10),
            _FlipTaskList(tasks: visibleTasks, dao: dao, compact: compact),
          ],
          const SizedBox(height: 3),
          GestureDetector(
            onTap: () => _showHomeQuickTaskComposer(context, ref),
            child: Container(
              width: double.infinity,
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 8 : 14,
                vertical: compact ? 8 : 12,
              ),
              decoration: BoxDecoration(
                color: AppColors.background,
                borderRadius: BorderRadius.circular(24),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.add_rounded,
                    size: compact ? 16 : 20,
                    color: AppColors.textPrimary,
                  ),
                  SizedBox(width: compact ? 6 : 10),
                  Text(
                    'Add To-Do',
                    style: TextStyle(
                      fontFamily: 'Poppins',
                      fontSize: compact ? 9 : 13,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Keeps the list's layout stable while applying a FLIP-style positional move.
/// Rows are laid out at their final positions; only their Y offset is animated.
class _FlipTaskList extends StatefulWidget {
  const _FlipTaskList({
    required this.tasks,
    required this.dao,
    required this.compact,
  });
  final List<Task> tasks;
  final dynamic dao;
  final bool compact;

  @override
  State<_FlipTaskList> createState() => _FlipTaskListState();
}

class _FlipTaskListState extends State<_FlipTaskList>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 260),
  );
  final Map<int, double> _heights = {};
  Map<int, double> _from = {};
  Map<int, double> _to = {};
  List<int> _lastIds = const [];

  Map<int, double> _tops(List<Task> tasks, Map<int, double> heights) {
    var top = 0.0;
    final result = <int, double>{};
    for (final task in tasks) {
      result[task.id] = top;
      top += heights[task.id] ?? (widget.compact ? 44.0 : 50.0);
    }
    return result;
  }

  @override
  void didUpdateWidget(covariant _FlipTaskList oldWidget) {
    super.didUpdateWidget(oldWidget);
    final ids = widget.tasks.map((task) => task.id).toList();
    if (ids.join(',') == _lastIds.join(',')) return;
    final oldTasks = <Task>[];
    for (final id in _lastIds) {
      for (final task in oldWidget.tasks) {
        if (task.id == id) {
          oldTasks.add(task);
          break;
        }
      }
    }
    final oldTops = _tops(oldTasks, _heights);
    _to = _tops(widget.tasks, _heights);
    _from = {for (final id in ids) id: oldTops[id] ?? _to[id]!};
    _lastIds = ids;
    _controller.forward(from: 0);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_lastIds.isEmpty) {
      _lastIds = widget.tasks.map((task) => task.id).toList();
      _to = _tops(widget.tasks, _heights);
    }
    final totalHeight = widget.tasks.fold<double>(
      0,
      (sum, task) =>
          sum + (_heights[task.id] ?? (widget.compact ? 44.0 : 50.0)),
    );
    return SizedBox(
      height: totalHeight,
      child: AnimatedBuilder(
        animation: CurvedAnimation(
          parent: _controller,
          curve: Curves.easeOutCubic,
        ),
        builder: (context, child) {
          final value = _controller.value;
          return Stack(
            clipBehavior: Clip.none,
            children: widget.tasks.map((task) {
              final target = _to[task.id] ?? 0;
              final start = _from[task.id] ?? target;
              final top = start + (target - start) * value;
              return Positioned(
                top: top,
                left: 0,
                right: 0,
                child: _MeasuredTaskRow(
                  onSize: (height) {
                    if (_heights[task.id] != height && mounted) {
                      _heights[task.id] = height;
                      _to = _tops(widget.tasks, _heights);
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (mounted) setState(() {});
                      });
                    }
                  },
                  child: _MiniTaskRow(
                    task: task,
                    dao: widget.dao,
                    compact: widget.compact,
                  ),
                ),
              );
            }).toList(),
          );
        },
      ),
    );
  }
}

class _MeasuredTaskRow extends StatelessWidget {
  const _MeasuredTaskRow({required this.child, required this.onSize});
  final Widget child;
  final ValueChanged<double> onSize;

  @override
  Widget build(BuildContext context) =>
      _MeasureSize(onChange: onSize, child: child);
}

class _MeasureSize extends SingleChildRenderObjectWidget {
  const _MeasureSize({required this.onChange, required super.child});
  final ValueChanged<double> onChange;
  @override
  RenderObject createRenderObject(BuildContext context) =>
      _MeasureSizeRenderObject(onChange);
  @override
  void updateRenderObject(
    BuildContext context,
    covariant _MeasureSizeRenderObject renderObject,
  ) => renderObject.onChange = onChange;
}

class _MeasureSizeRenderObject extends RenderProxyBox {
  _MeasureSizeRenderObject(this.onChange);
  ValueChanged<double> onChange;
  Size? _oldSize;
  @override
  void performLayout() {
    super.performLayout();
    if (child != null && _oldSize != child!.size) {
      _oldSize = child!.size;
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => onChange(_oldSize!.height),
      );
    }
  }
}

class _MiniTaskRow extends StatelessWidget {
  const _MiniTaskRow({
    required this.task,
    required this.dao,
    this.compact = false,
  });
  final Task task;
  final dynamic dao;
  final bool compact;

  Future<void> _toggle() async {
    final completing = !task.isCompleted;
    await dao.toggleCompleted(task.id, !task.isCompleted);
    if (completing) {
      await SystemSound.play(SystemSoundType.click);
    }
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: _toggle,
      child: Container(
        padding: EdgeInsets.only(bottom: compact ? 6 : 8),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: AppColors.divider.withAlpha(150),
              width: 0.7,
            ),
          ),
        ),
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: GestureDetector(
                  onTap: _toggle,
                  child: AnimatedContainer(
                    duration: DimiMotion.fast,
                    curve: DimiMotion.curve,
                    width: compact ? 16 : 20,
                    height: compact ? 16 : 20,
                    decoration: BoxDecoration(
                      color: task.isCompleted
                          ? AppColors.accent
                          : Colors.transparent,
                      border: Border.all(
                        color: task.isCompleted
                            ? AppColors.accent
                            : AppColors.textSecondary,
                        width: 1.5,
                      ),
                      shape: BoxShape.circle,
                    ),
                    child: task.isCompleted
                        ? const Icon(
                            Icons.check_rounded,
                            key: ValueKey('home-mini-done'),
                            size: 12,
                            color: AppColors.surface,
                          )
                        : const SizedBox(key: ValueKey('home-mini-pending')),
                  ),
                ),
              ),
              SizedBox(width: compact ? 5 : 10),
              Expanded(
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: compact ? 25 : 30),
                  child: IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Container(
                          width: compact ? 3 : 4,
                          decoration: BoxDecoration(
                            color: AppColors.accent,
                            borderRadius: BorderRadius.circular(4),
                          ),
                        ),
                        SizedBox(width: compact ? 7 : 10),
                        Expanded(
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              task.title,
                              maxLines: compact ? 2 : null,
                              style: TextStyle(
                                fontFamily: 'Poppins',
                                fontSize: compact ? 12.5 : 13,
                                color: task.isCompleted
                                    ? AppColors.textSecondary
                                    : AppColors.textPrimary,
                                decoration: task.isCompleted
                                    ? TextDecoration.lineThrough
                                    : null,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                        if (!compact && task.dueTime != null)
                          Align(
                            alignment: Alignment.center,
                            child: Text(
                              formatTime12Hour(task.dueTime),
                              style: const TextStyle(
                                fontFamily: 'Poppins',
                                fontSize: 11,
                                color: AppColors.textSecondary,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Weekly spending card ──────────────────────────────────────────────────────

class _FinanceCard extends StatelessWidget {
  const _FinanceCard({
    required this.weeklyTransactions,
    required this.allTransactions,
    this.compact = false,
  });

  final List<MoneyTransaction> weeklyTransactions;
  final List<MoneyTransaction> allTransactions;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final expenses = allTransactions
        .where((t) => t.type == 'expense')
        .fold(0.0, (sum, t) => sum + _homeMajorAmount(t.amount));
    final income = allTransactions
        .where((t) => t.type == 'income')
        .fold(0.0, (sum, t) => sum + _homeMajorAmount(t.amount));
    final weeklySpent = weeklyTransactions
        .where((t) => t.type == 'expense')
        .fold(0.0, (sum, t) => sum + _homeMajorAmount(t.amount));
    final today = DateTime.now();
    final todaySpent = allTransactions
        .where(
          (t) =>
              t.type == 'expense' &&
              t.date.year == today.year &&
              t.date.month == today.month &&
              t.date.day == today.day,
        )
        .fold(0.0, (sum, t) => sum + _homeMajorAmount(t.amount));
    final dayAmounts = List.filled(7, 0.0);
    for (final transaction in weeklyTransactions) {
      if (transaction.type == 'expense') {
        dayAmounts[transaction.date.weekday - 1] += _homeMajorAmount(
          transaction.amount,
        );
      }
    }
    final maxAmount = dayAmounts.reduce((a, b) => a > b ? a : b);

    return SectionCard(
      padding: EdgeInsets.all(compact ? 8 : AppSpacing.cardPadding),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _HomeCardHeader(
            icon: Icons.account_balance_wallet_outlined,
            title: 'Finance',
            compact: compact,
            onTap: () => context.go(AppRoutes.money),
          ),
          SizedBox(height: compact ? 8 : 12),
          Text(
            'Total Balance',
            style: TextStyle(
              fontFamily: 'Poppins',
              fontSize: compact ? 10 : 12,
              color: AppColors.textSecondary,
            ),
          ),
          SizedBox(
            width: double.infinity,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                '₹${_currencyFmt.format(income - expenses)}',
                style: TextStyle(
                  fontFamily: 'Poppins',
                  fontSize: compact ? 20 : 26,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textPrimary,
                ),
              ),
            ),
          ),
          Text(
            'This week · Spending ₹${_currencyFmt.format(weeklySpent)}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontFamily: 'Poppins',
              fontSize: compact ? 9 : 11,
              color: AppColors.textSecondary,
            ),
          ),
          if (maxAmount > 0) ...[
            SizedBox(height: compact ? 3 : 8),
            SizedBox(
              height: compact ? 48 : 76,
              child: _HomeBarChart(
                dayAmounts: dayAmounts,
                maxAmt: maxAmount,
                todayIdx: DateTime.now().weekday - 1,
                compact: compact,
              ),
            ),
          ],
          SizedBox(height: compact ? 6 : 10),
          Row(
            children: [
              Expanded(
                child: _BalanceMetric(
                  value: '₹${_currencyFmt.format(expenses)}',
                  label: 'Total Expenses',
                  color: AppColors.success,
                  compact: compact,
                ),
              ),
              SizedBox(width: compact ? 5 : 8),
              Expanded(
                child: _BalanceMetric(
                  value: '₹${_currencyFmt.format(todaySpent)}',
                  label: "Today's Expenses",
                  color: AppColors.danger,
                  compact: compact,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

({DateTime? original, DateTime? updated}) _homePlannerTimes(
  Task task,
  Reminder? reminder,
) {
  final parts = task.dueTime?.split(':');
  final hour = parts?.length == 2 ? int.tryParse(parts![0]) : null;
  final minute = parts?.length == 2 ? int.tryParse(parts![1]) : null;
  if (hour == null ||
      minute == null ||
      hour < 0 ||
      hour > 23 ||
      minute < 0 ||
      minute > 59) {
    return (original: null, updated: null);
  }
  final original = DateTime(
    task.dueDate.year,
    task.dueDate.month,
    task.dueDate.day,
    hour,
    minute,
  );
  final current = reminder?.dueAt;
  final changed =
      current != null &&
      (current.year != original.year ||
          current.month != original.month ||
          current.day != original.day ||
          current.hour != original.hour ||
          current.minute != original.minute);
  return (original: original, updated: changed ? current : null);
}

class _PlannerPreviewCard extends ConsumerWidget {
  const _PlannerPreviewCard({required this.tasks, this.compact = false});
  final List<Task> tasks;
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final remindersByTaskId =
        ref.watch(plannerRemindersProvider).valueOrNull ??
        const <int, Reminder>{};
    final sorted = [...tasks]
      ..sort((a, b) {
        if (compact && a.isCompleted != b.isCompleted) {
          return a.isCompleted ? 1 : -1;
        }
        return (a.dueTime ?? '99:99').compareTo(b.dueTime ?? '99:99');
      });
    return SectionCard(
      padding: EdgeInsets.all(compact ? 8 : AppSpacing.cardPadding),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.calendar_today_outlined,
                size: compact ? 26 : 28,
                color: AppColors.accent,
              ),
              SizedBox(width: compact ? 6 : 8),
              Expanded(
                child: Text(
                  'Planner · ${DateFormat('d MMM').format(DateTime.now())}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: 'Poppins',
                    fontSize: compact ? 14 : 15,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (sorted.isEmpty)
            Text(
              'Nothing planned today',
              style: TextStyle(
                fontFamily: 'Poppins',
                fontSize: compact ? 9 : 11,
                color: AppColors.textSecondary,
              ),
            )
          else
            ...sorted.map((task) {
              final times = _homePlannerTimes(task, remindersByTaskId[task.id]);
              final currentTime = times.updated ?? times.original;
              final color = _plannerColor(task.category);
              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  children: [
                    SizedBox(
                      width: compact ? 44 : 56,
                      child: Container(
                        padding: const EdgeInsets.symmetric(vertical: 3),
                        decoration: BoxDecoration(
                          color: AppColors.background,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (currentTime != null)
                              _HomePlannerTimeLine(
                                time: currentTime,
                                compact: compact,
                              )
                            else
                              Text(
                                '—',
                                style: TextStyle(
                                  fontSize: compact ? 8 : 10,
                                  color: AppColors.textSecondary,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    SizedBox(width: compact ? 5 : 8),
                    Container(
                      width: compact ? 3 : 4,
                      height: compact ? 30 : 38,
                      decoration: BoxDecoration(
                        color: color,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                    SizedBox(width: compact ? 5 : 8),
                    Expanded(
                      child: Container(
                        padding: EdgeInsets.symmetric(
                          horizontal: compact ? 6 : 9,
                          vertical: compact ? 7 : 8,
                        ),
                        decoration: BoxDecoration(
                          color: color.withAlpha(22),
                          borderRadius: BorderRadius.circular(9),
                        ),
                        child: Text(
                          task.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: 'Poppins',
                            fontSize: compact ? 10.5 : 11,
                            fontWeight: FontWeight.w500,
                            color: task.isCompleted
                                ? AppColors.textSecondary
                                : AppColors.textPrimary,
                            decoration: task.isCompleted
                                ? TextDecoration.lineThrough
                                : null,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              );
            }),
          const SizedBox(height: 4),
          GestureDetector(
            onTap: () => showAddTaskSheet(
              context,
              initialDate: DateTime.now(),
              plannerEntry: true,
            ),
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
              decoration: BoxDecoration(
                color: AppColors.background,
                borderRadius: BorderRadius.circular(24),
              ),
              child: Row(
                children: [
                  const Icon(Icons.add_rounded, size: 16),
                  const SizedBox(width: 6),
                  const Text(
                    'Add Event',
                    style: TextStyle(
                      fontFamily: 'Poppins',
                      fontSize: 9,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Color _plannerColor(String category) => switch (category.toLowerCase()) {
    'college' => const Color(0xFF4A90D9),
    'study' => AppColors.accent,
    'health' => AppColors.danger,
    'personal' => AppColors.success,
    _ => AppColors.textSecondary,
  };
}

class _HomePlannerTimeLine extends StatelessWidget {
  const _HomePlannerTimeLine({required this.time, required this.compact});

  final DateTime time;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return RichText(
      maxLines: 1,
      softWrap: false,
      overflow: TextOverflow.clip,
      text: TextSpan(
        children: [
          TextSpan(
            text: DateFormat('h:mm').format(time),
            style: TextStyle(
              fontFamily: 'Poppins',
              fontSize: compact ? 9 : 12,
              fontWeight: FontWeight.w700,
              color: AppColors.textPrimary,
            ),
          ),
          const WidgetSpan(child: SizedBox(width: 2)),
          WidgetSpan(
            alignment: PlaceholderAlignment.baseline,
            baseline: TextBaseline.alphabetic,
            child: Text(
              DateFormat('a').format(time),
              style: TextStyle(
                fontFamily: 'Poppins',
                fontSize: compact ? 6 : 7,
                fontWeight: FontWeight.w600,
                color: AppColors.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _BalanceMetric extends StatelessWidget {
  const _BalanceMetric({
    required this.value,
    required this.label,
    required this.color,
    this.compact = false,
  });
  final String value;
  final String label;
  final Color color;
  final bool compact;

  @override
  Widget build(BuildContext context) => Container(
    padding: EdgeInsets.all(compact ? 6 : 9),
    decoration: BoxDecoration(
      color: color.withAlpha(24),
      borderRadius: BorderRadius.circular(14),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: double.infinity,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              style: TextStyle(
                fontFamily: 'Poppins',
                fontSize: compact ? 10 : 12,
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
          ),
        ),
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontFamily: 'Poppins',
            fontSize: 9,
            color: AppColors.textSecondary,
          ),
        ),
      ],
    ),
  );
}

class _HomeBarChart extends StatelessWidget {
  const _HomeBarChart({
    required this.dayAmounts,
    required this.maxAmt,
    required this.todayIdx,
    this.compact = false,
  });
  final List<double> dayAmounts;
  final double maxAmt;
  final int todayIdx;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    const labels = ['M', 'T', 'W', 'T', 'F', 'S', 'S'];
    return BarChart(
      BarChartData(
        alignment: BarChartAlignment.spaceAround,
        maxY: maxAmt * 1.35,
        gridData: FlGridData(show: false),
        borderData: FlBorderData(show: false),
        titlesData: FlTitlesData(
          leftTitles: AxisTitles(sideTitles: SideTitles(showTitles: false)),
          rightTitles: AxisTitles(sideTitles: SideTitles(showTitles: false)),
          topTitles: AxisTitles(sideTitles: SideTitles(showTitles: false)),
          bottomTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 18,
              getTitlesWidget: (v, _) {
                final i = v.toInt();
                return Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    labels[i],
                    style: TextStyle(
                      fontFamily: 'Poppins',
                      fontSize: compact ? 8 : 10,
                      fontWeight: i == todayIdx
                          ? FontWeight.w700
                          : FontWeight.w400,
                      color: i == todayIdx
                          ? AppColors.accent
                          : AppColors.textSecondary,
                    ),
                  ),
                );
              },
            ),
          ),
        ),
        barGroups: List.generate(7, (i) {
          final amt = dayAmounts[i];
          final isToday = i == todayIdx;
          return BarChartGroupData(
            x: i,
            barRods: [
              BarChartRodData(
                toY: amt <= 0 ? 1 : amt,
                color: isToday ? AppColors.accent : AppColors.accentSoft,
                width: compact ? 7 : 14,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(5),
                ),
              ),
            ],
            showingTooltipIndicators: const [],
          );
        }),
        barTouchData: BarTouchData(
          enabled: true,
          handleBuiltInTouches: true,
          touchTooltipData: BarTouchTooltipData(
            getTooltipItem: (group, groupIndex, rod, rodIndex) {
              final amount = dayAmounts[group.x.toInt()];
              return BarTooltipItem(
                '₹${_currencyFmt.format(amount)}',
                const TextStyle(
                  fontFamily: 'Poppins',
                  fontSize: 10,
                  fontWeight: FontWeight.w600,
                  color: AppColors.surface,
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

// ── Upcoming reminders card ───────────────────────────────────────────────────

class _RemindersCard extends StatelessWidget {
  const _RemindersCard({required this.reminders, this.compact = false});
  final List<Reminder> reminders;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final upcoming = reminders.where((r) => r.isEnabled).toList();

    return SectionCard(
      padding: EdgeInsets.all(compact ? 8 : AppSpacing.cardPadding),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _HomeCardHeader(
            icon: Icons.notifications_none_rounded,
            title: 'Reminders',
            compact: compact,
            iconSize: compact ? 27 : 29,
            onTap: () => context.go(AppRoutes.reminders),
            trailing: Text(
              '${upcoming.length} upcoming',
              style: TextStyle(
                fontFamily: 'Poppins',
                fontSize: compact ? 8 : 11,
                color: AppColors.textSecondary,
              ),
            ),
          ),
          if (upcoming.isEmpty) ...[
            SizedBox(height: compact ? 8 : 10),
            const Text(
              'No upcoming reminders',
              style: TextStyle(
                fontFamily: 'Poppins',
                fontSize: 13,
                color: AppColors.textSecondary,
              ),
            ),
          ] else ...[
            SizedBox(height: compact ? 8 : 10),
            ...upcoming.map(
              (r) => Padding(
                padding: EdgeInsets.only(bottom: compact ? 5 : 8),
                child: Row(
                  children: [
                    Container(
                      width: compact ? 24 : 32,
                      height: compact ? 24 : 32,
                      decoration: BoxDecoration(
                        color: AppColors.accentSoft,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.notifications_active_outlined,
                        size: compact ? 13 : 16,
                        color: AppColors.accent,
                      ),
                    ),
                    SizedBox(width: compact ? 6 : 10),
                    Expanded(
                      child: Text(
                        r.title,
                        style: TextStyle(
                          fontFamily: 'Poppins',
                          fontSize: compact ? 10 : 13,
                          fontWeight: FontWeight.w500,
                          color: AppColors.textPrimary,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    Text(
                      DateFormat('d MMM · h:mm a').format(r.dueAt),
                      style: TextStyle(
                        fontFamily: 'Poppins',
                        fontSize: compact ? 8 : 10,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
          const SizedBox(height: 2),
          GestureDetector(
            onTap: () => showAddReminderSheet(context),
            child: Container(
              width: double.infinity,
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 8 : 14,
                vertical: compact ? 8 : 11,
              ),
              decoration: BoxDecoration(
                color: AppColors.background,
                borderRadius: BorderRadius.circular(22),
              ),
              child: Row(
                children: [
                  Icon(Icons.add_rounded, size: compact ? 16 : 19),
                  SizedBox(width: compact ? 5 : 8),
                  Text(
                    'Add Reminder',
                    style: TextStyle(
                      fontFamily: 'Poppins',
                      fontSize: compact ? 9 : 12,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ── Helpers ───────────────────────────────────────────────────────────────────

class _Shimmer extends StatelessWidget {
  const _Shimmer({required this.height});
  final double height;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: height,
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(AppSpacing.cardRadius),
        border: Border.all(color: AppColors.divider),
      ),
    );
  }
}
