import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:drift/drift.dart' show Value;
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../data/database.dart';
import '../../data/daos/task_dao.dart';
import '../../providers/task_providers.dart';
import '../../providers/reminder_providers.dart';
import '../../providers/profile_providers.dart';
import '../../theme/app_theme.dart';
import '../../widgets/empty_state.dart';
import '../../core/motion/dimi_motion.dart';
import '../../widgets/dimi_add_action_button.dart';
import '../../widgets/pill_segmented_control.dart';
import '../../widgets/dimi_page_header.dart';
import '../../widgets_modals/add_task_sheet.dart';
import '../../widgets/dimi_activity_heatmap.dart';
import '../../widgets/dimi_action_dialog.dart';
import '../../services/notification_service.dart';
import '../../services/planner_share_service.dart';

double _averageCompletionRateForTasks(Iterable<Task> tasks) {
  final dailyRates = <DateTime, (int completed, int total)>{};
  for (final task in tasks) {
    final day = _dateOnly(task.dueDate);
    final counts = dailyRates[day] ?? (0, 0);
    dailyRates[day] = (counts.$1 + (task.isCompleted ? 1 : 0), counts.$2 + 1);
  }
  if (dailyRates.isEmpty) return 0;
  final totalRate = dailyRates.values.fold<double>(
    0,
    (sum, counts) => sum + counts.$1 / counts.$2,
  );
  return totalRate / dailyRates.length;
}

const _kViews = ['Day', 'Week', 'Month'];

// ─── Date helpers ─────────────────────────────────────────────────────────────

bool _sameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

Future<void> _setPlannerEventCompleted(
  WidgetRef ref,
  Task task,
  bool completed,
) async {
  await ref.read(taskDaoProvider).toggleCompleted(task.id, completed);
  final reminder = await ref.read(reminderDaoProvider).getByTaskId(task.id);
  if (reminder == null) return;
  if (completed || !reminder.isEnabled) {
    await NotificationService.instance.cancelReminder(reminder.notificationId);
  } else {
    await NotificationService.instance.scheduleReminder(reminder);
  }
}

DateTime _dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

DateTime _addCalendarDays(DateTime date, int days) =>
    DateTime(date.year, date.month, date.day + days);

// ─── Screen ───────────────────────────────────────────────────────────────────

class PlannerScreen extends ConsumerStatefulWidget {
  /// When provided (from a notification deep-link), the planner jumps to this
  /// date and stays in Day view so the event is immediately visible.
  final DateTime? focusDate;

  /// When provided alongside [focusDate], the matching task row is briefly
  /// highlighted so the user can immediately see which event fired.
  final int? highlightTaskId;

  const PlannerScreen({super.key, this.focusDate, this.highlightTaskId});

  @override
  ConsumerState<PlannerScreen> createState() => _PlannerScreenState();
}

class _PlannerScreenState extends ConsumerState<PlannerScreen> {
  static DateTime? _lastSelected;
  static int _lastView = 0;

  late DateTime _selected;
  late int _view; // 0=Day, 1=Week, 2=Month
  late PageController _pages;
  bool _showAddButton = true;
  bool _showLongPressHint = false;

  static const _plannerDateKey = 'dimi_planner_selected_date_v1';
  static const _longPressHintKey = 'dimi_planner_long_press_hint_dismissed_v1';

  @override
  void initState() {
    super.initState();
    if (widget.focusDate != null) {
      // Notification deep-link: go straight to Day view on the event date.
      _selected = widget.focusDate!;
      _view = 0;
      _rememberPlannerPosition();
    } else {
      _selected = _lastSelected ?? DateTime.now();
      _view = _lastView;
      if (_lastSelected == null) _restorePlannerPosition();
    }
    _pages = PageController(initialPage: _view);
    unawaited(_loadLongPressHint());
  }

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  Future<void> _restorePlannerPosition() async {
    final prefs = await SharedPreferences.getInstance();
    final savedMillis = prefs.getInt(_plannerDateKey);
    final savedView = prefs.getInt('${_plannerDateKey}_view');
    if (!mounted || _lastSelected != null || savedMillis == null) return;
    final saved = DateTime.fromMillisecondsSinceEpoch(savedMillis);
    setState(() {
      _selected = DateTime(saved.year, saved.month, saved.day);
      _view = savedView != null && savedView >= 0 && savedView < _kViews.length
          ? savedView
          : 0;
      _rememberPlannerPosition();
    });
    if (_pages.hasClients) _pages.jumpToPage(_view);
  }

  Future<void> _loadLongPressHint() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted || prefs.getBool(_longPressHintKey) == true) return;
    setState(() => _showLongPressHint = true);
  }

  Future<void> _dismissLongPressHint() async {
    setState(() => _showLongPressHint = false);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_longPressHintKey, true);
  }

  void _rememberPlannerPosition() {
    _lastSelected = _selected;
    _lastView = _view;
    unawaited(_persistPlannerPosition());
  }

  Future<void> _persistPlannerPosition() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(
        _plannerDateKey,
        DateTime(
          _selected.year,
          _selected.month,
          _selected.day,
        ).millisecondsSinceEpoch,
      );
      await prefs.setInt('${_plannerDateKey}_view', _view);
    } catch (_) {
      // The current process still retains the selected planner date.
    }
  }

  // ── Nav helpers ─────────────────────────────────────────────────────────

  void _prev() {
    setState(() {
      _selected = switch (_view) {
        1 => _selected.subtract(const Duration(days: 7)),
        2 => DateTime(_selected.year, _selected.month - 1, 1),
        _ => _selected.subtract(const Duration(days: 1)),
      };
      _rememberPlannerPosition();
    });
  }

  void _next() {
    setState(() {
      _selected = switch (_view) {
        1 => _selected.add(const Duration(days: 7)),
        2 => DateTime(_selected.year, _selected.month + 1, 1),
        _ => _selected.add(const Duration(days: 1)),
      };
      _rememberPlannerPosition();
    });
  }

  // ── Header label ────────────────────────────────────────────────────────

  String _headerLabel() {
    return switch (_view) {
      1 => _weekLabel(_selected),
      2 => DateFormat('MMMM yyyy').format(_selected),
      _ => _dayLabel(_selected),
    };
  }

  String _dayLabel(DateTime d) {
    if (_sameDay(d, DateTime.now())) {
      return 'Today, ${DateFormat('d MMM yyyy').format(d)}';
    }
    if (_sameDay(d, DateTime.now().add(const Duration(days: 1)))) {
      return 'Tomorrow, ${DateFormat('d MMM yyyy').format(d)}';
    }
    if (_sameDay(d, DateTime.now().subtract(const Duration(days: 1)))) {
      return 'Yesterday, ${DateFormat('d MMM yyyy').format(d)}';
    }
    return DateFormat('EEE, d MMM yyyy').format(d);
  }

  String _weekLabel(DateTime d) {
    final mon = d.subtract(Duration(days: d.weekday - 1));
    final sun = mon.add(const Duration(days: 6));
    return '${DateFormat('d MMM').format(mon)} – ${DateFormat('d MMM').format(sun)}';
  }

  // ── Date pick ────────────────────────────────────────────────────────────

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _selected,
      firstDate: DateTime.now().subtract(const Duration(days: 365)),
      lastDate: DateTime.now().add(const Duration(days: 365 * 2)),
      builder: (ctx, child) => Theme(
        data: Theme.of(ctx).copyWith(
          colorScheme: Theme.of(ctx).colorScheme.copyWith(
            primary: AppColors.accent,
            onPrimary: AppColors.surface,
          ),
        ),
        child: child!,
      ),
    );
    if (picked != null) {
      setState(() {
        _selected = picked;
        _rememberPlannerPosition();
      });
    }
  }

  Future<List<Task>> _tasksForShare() {
    final dao = ref.read(taskDaoProvider);
    if (_view == 0) return dao.watchTasksForDate(_dateOnly(_selected)).first;
    if (_view == 1) {
      final monday = _selected.subtract(Duration(days: _selected.weekday - 1));
      return dao.watchTasksForWeek(_dateOnly(monday)).first;
    }
    final start = DateTime(_selected.year, _selected.month, 1);
    final end = DateTime(_selected.year, _selected.month + 1, 1);
    return dao.watchPlannerEntriesInRange(start, end).first;
  }

  Future<void> _sharePlanner() async {
    final format = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
      ),
      builder: (sheetContext) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 38,
              height: 4,
              decoration: BoxDecoration(
                color: AppColors.divider,
                borderRadius: BorderRadius.circular(4),
              ),
            ),
            const SizedBox(height: 18),
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Share Planner',
                    style: TextStyle(
                      fontFamily: 'Poppins',
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      color: AppColors.textPrimary,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Close',
                  onPressed: () => Navigator.pop(sheetContext),
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
            const SizedBox(height: 8),
            _PlannerShareOption(
              icon: Icons.image_outlined,
              title: 'Share as Image',
              subtitle: 'A visual summary of every event in this view',
              highlighted: true,
              onTap: () => Navigator.pop(sheetContext, 'image'),
            ),
            const SizedBox(height: 8),
            _PlannerShareOption(
              icon: Icons.description_outlined,
              title: 'Share as Text',
              subtitle: 'A complete list with dates and times',
              onTap: () => Navigator.pop(sheetContext, 'text'),
            ),
          ],
        ),
      ),
    );
    if (format == null || !mounted) return;
    try {
      final tasks = await _tasksForShare();
      tasks.sort((a, b) {
        final date = a.dueDate.compareTo(b.dueDate);
        if (date != 0) return date;
        return (a.dueTime ?? '99:99').compareTo(b.dueTime ?? '99:99');
      });
      final reminders = await ref
          .read(reminderDaoProvider)
          .watchPlannerReminders()
          .first;
      final remindersByTaskId = {
        for (final reminder in reminders)
          if (reminder.taskId != null) reminder.taskId!: reminder,
      };
      final events = tasks
          .map(
            (task) =>
                PlannerShareEvent.fromTask(task, remindersByTaskId[task.id]),
          )
          .toList(growable: false);
      if (format == 'image') {
        final profile = ref.read(profileProvider).valueOrNull;
        await PlannerShareService.shareImage(
          dateLabel: _headerLabel(),
          events: events,
          profileName: profile?.name ?? 'DIMI user',
          profileImagePath: profile?.photoPath,
        );
      } else {
        final profile = ref.read(profileProvider).valueOrNull;
        await PlannerShareService.shareText(
          dateLabel: _headerLabel(),
          events: events,
          profileName: profile?.name ?? 'My',
        );
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not share Planner: $error')),
      );
    }
  }

  // ── Build ────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final selectedDateIsPast = _dateOnly(_selected)
        .isBefore(_dateOnly(DateTime.now()));
    final showDayFab = _showAddButton && _view == 0 && !selectedDateIsPast;
    final shareTasks = switch (_view) {
      0 => ref.watch(tasksForDateProvider(_dateOnly(_selected))).valueOrNull,
      1 =>
        ref
            .watch(
              tasksForWeekProvider(
                _dateOnly(
                  _selected.subtract(Duration(days: _selected.weekday - 1)),
                ),
              ),
            )
            .valueOrNull,
      _ =>
        ref
            .watch(plannerTasksForMonthProvider(_dateOnly(_selected)))
            .valueOrNull,
    };
    final canSharePlanner = shareTasks?.isNotEmpty ?? false;
    return Scaffold(
      backgroundColor: AppColors.background,
      body: NotificationListener<UserScrollNotification>(
        onNotification: (notification) {
          if (notification.metrics.axis != Axis.vertical) return false;
          final visible = switch (notification.direction) {
            ScrollDirection.reverse => false,
            ScrollDirection.forward => true,
            ScrollDirection.idle => _showAddButton,
          };
          if (visible != _showAddButton && mounted) {
            setState(() => _showAddButton = visible);
          }
          return false;
        },
        child: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // ── App bar ─────────────────────────────────────────────────
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.screenHorizontal,
                  20,
                  AppSpacing.screenHorizontal,
                  0,
                ),
                child: DimiPageHeader(
                  title: 'Planner',
                  trailing: IconButton(
                    tooltip: 'Share Planner',
                    onPressed: canSharePlanner ? _sharePlanner : null,
                    color: canSharePlanner
                        ? AppColors.success
                        : AppColors.textSecondary,
                    visualDensity: VisualDensity.compact,
                    constraints: const BoxConstraints.tightFor(
                      width: 32,
                      height: 32,
                    ),
                    padding: EdgeInsets.zero,
                    icon: const Icon(Icons.ios_share_rounded, size: 19),
                  ),
                ),
              ),
              const SizedBox(height: 14),

              // ── View selector (Day / Week / Month) ───────────────────────
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.screenHorizontal,
                ),
                child: SizedBox(
                  width: double.infinity,
                  child: PillSegmentedControl(
                    options: _kViews,
                    selected: _view,
                    pageController: _pages,
                    onSelected: (i) {
                      if (i != _view) {
                        _pages.animateToPage(
                          i,
                          duration: DimiMotion.smooth,
                          curve: DimiMotion.transitionCurve,
                        );
                      }
                    },
                  ),
                ),
              ),
              const SizedBox(height: 12),

              // ── Date navigation ──────────────────────────────────────────
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.screenHorizontal,
                ),
                child: Row(
                  children: [
                    _NavArrow(icon: Icons.chevron_left_rounded, onTap: _prev),
                    const SizedBox(width: 8),
                    Expanded(
                      child: GestureDetector(
                        onTap: _pickDate,
                        child: AnimatedSwitcher(
                          duration: DimiMotion.fast,
                          switchInCurve: DimiMotion.curve,
                          switchOutCurve: DimiMotion.transitionCurve,
                          transitionBuilder: (child, animation) =>
                              FadeTransition(
                                opacity: animation,
                                child: SlideTransition(
                                  position: Tween<Offset>(
                                    begin: const Offset(0, .08),
                                    end: Offset.zero,
                                  ).animate(animation),
                                  child: child,
                                ),
                              ),
                          child: Row(
                            key: ValueKey(_headerLabel()),
                            mainAxisAlignment: MainAxisAlignment.center,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                _headerLabel(),
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  fontFamily: 'Poppins',
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.textPrimary,
                                ),
                              ),
                              const SizedBox(width: 4),
                              const Icon(
                                Icons.keyboard_arrow_down_rounded,
                                size: 20,
                                color: AppColors.textSecondary,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    _NavArrow(icon: Icons.chevron_right_rounded, onTap: _next),
                  ],
                ),
              ),
              const SizedBox(height: 14),

              // ── Content ──────────────────────────────────────────────────
              if (_showLongPressHint && _view == 0)
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.screenHorizontal,
                    0,
                    AppSpacing.screenHorizontal,
                    8,
                  ),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.surfaceDark,
                      borderRadius: BorderRadius.circular(24),
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.touch_app_outlined,
                          size: 18,
                          color: AppColors.accent,
                        ),
                        const SizedBox(width: 8),
                        const Expanded(
                          child: Text(
                            'Hold any task to see more options.',
                            style: TextStyle(
                              fontFamily: 'Poppins',
                              fontSize: 11,
                              color: AppColors.surface,
                            ),
                          ),
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          constraints: const BoxConstraints.tightFor(
                            width: 28,
                            height: 28,
                          ),
                          padding: EdgeInsets.zero,
                          onPressed: _dismissLongPressHint,
                          icon: const Icon(
                            Icons.close_rounded,
                            size: 17,
                            color: AppColors.surface,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              Expanded(
                child: PillTabContent(
                  controller: _pages,
                  onPageChanged: (index) {
                    if (index == _view) return;
                    setState(() {
                      _view = index;
                      _rememberPlannerPosition();
                    });
                  },
                  children: [
                    _DayView(
                      date: _selected,
                      fabVisible: showDayFab,
                      highlightTaskId: widget.highlightTaskId,
                    ),
                    _WeekView(
                      anchorDate: _selected,
                      fabVisible: showDayFab,
                      onDayTap: (d) {
                        setState(() {
                          _selected = d;
                          _rememberPlannerPosition();
                        });
                      },
                    ),
                    _PremiumMonthView(
                      anchorDate: _selected,
                      fabVisible: showDayFab,
                      onDayTap: (d) => setState(() {
                        _selected = d;
                        _rememberPlannerPosition();
                      }),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      floatingActionButton: IgnorePointer(
        ignoring: !showDayFab,
        child: AnimatedSlide(
          offset: showDayFab ? Offset.zero : const Offset(0, 1.4),
          duration: DimiMotion.normal,
          curve: DimiMotion.curve,
          child: AnimatedOpacity(
            opacity: showDayFab ? 1 : 0,
            duration: DimiMotion.fast,
            child: DimiAddActionButton(
              label: 'Add Event',
              onPressed: () => showAddTaskSheet(
                context,
                initialDate: _selected,
                plannerEntry: true,
              ),
            ),
          ),
        ),
      ),
      floatingActionButtonLocation: FloatingActionButtonLocation.centerFloat,
    );
  }
}

// ─── Day View ─────────────────────────────────────────────────────────────────

class _DayView extends ConsumerStatefulWidget {
  const _DayView({
    required this.date,
    required this.fabVisible,
    this.highlightTaskId,
  });
  final DateTime date;
  final bool fabVisible;
  final int? highlightTaskId;

  @override
  ConsumerState<_DayView> createState() => _DayViewState();
}

class _DayViewState extends ConsumerState<_DayView> {
  @override
  Widget build(BuildContext context) {
    final tasksAsync = ref.watch(tasksForDateProvider(_dateOnly(widget.date)));

    return tasksAsync.when(
      loading: () => const Center(
        child: CircularProgressIndicator(
          color: AppColors.accent,
          strokeWidth: 2,
        ),
      ),
      error: (e, _) => Center(child: Text('Error: $e')),
      data: (tasks) {
        final sorted = [...tasks]
          ..sort((a, b) {
            final aMin = _timeToMinutes(a.dueTime);
            final bMin = _timeToMinutes(b.dueTime);
            return aMin.compareTo(bMin);
          });

        return sorted.isEmpty
            ? const EmptyState(
                icon: Icons.calendar_today_outlined,
                title: 'Nothing scheduled',
                subtitle: 'Tap Add event to schedule your first event.',
                asset: 'assets/illustrations/Planner.png',
              )
            : _ReferenceDaySchedule(
                tasks: sorted,
                bottomPadding: widget.fabVisible ? 96 : 0,
                highlightTaskId: widget.highlightTaskId,
              );
      },
    );
  }
}

class _ReferenceDaySchedule extends ConsumerWidget {
  const _ReferenceDaySchedule({
    required this.tasks,
    required this.bottomPadding,
    this.highlightTaskId,
  });
  final List<Task> tasks;
  final double bottomPadding;
  final int? highlightTaskId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.screenHorizontal,
      ),
      child: Container(
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(24),
        ),
        clipBehavior: Clip.antiAlias,
        child: ListView.builder(
          padding: EdgeInsets.fromLTRB(0, 8, 0, bottomPadding),
          itemCount: tasks.length,
          itemBuilder: (context, index) {
            final task = tasks[index];
            return _ReferenceTaskRow(
              task: task,
              highlighted:
                  highlightTaskId != null && task.id == highlightTaskId,
            );
          },
        ),
      ),
    );
  }
}

class _ReferenceTaskRow extends ConsumerWidget {
  const _ReferenceTaskRow({required this.task, this.highlighted = false});
  final Task task;
  final bool highlighted;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final done = task.isCompleted;
    final isFuture = _isFuturePlannerTask(task);
    final isPast = _isPastPlannerTask(task);
    final category = task.category.toLowerCase();
    final color = switch (category) {
      'study' => AppColors.info,
      'health' => AppColors.danger,
      'college' => const Color(0xFF8A4FFF),
      'personal' => AppColors.accent,
      _ => AppColors.textSecondary,
    };
    final icon = switch (category) {
      'study' => Icons.menu_book_rounded,
      'personal' => Icons.person_rounded,
      'college' => Icons.school_rounded,
      'health' => Icons.favorite_rounded,
      'finance' => Icons.account_balance_wallet_rounded,
      _ => Icons.more_horiz_rounded,
    };

    return Material(
      color: Colors.transparent,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        splashColor: AppColors.accentSoft.withAlpha(85),
        highlightColor: AppColors.accentSoft.withAlpha(45),
        onLongPress: isPast
            ? null
            : () => _TaskTile(task: task)._showOptions(context, ref),
        onTap: isFuture || isPast
            ? null
            : () => _setPlannerEventCompleted(ref, task, !done),
        child: Ink(
          height: 112,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: highlighted ? AppColors.accentSoft : null,
            border: const Border(bottom: BorderSide(color: AppColors.divider)),
          ),
          child: Row(
            children: [
              SizedBox(
                width: 84,
                child: _PlannerTimeDisplay(task: task, compact: false),
              ),
              Container(width: 2, height: 64, color: color),
              const SizedBox(width: 12),
              SizedBox(
                width: 50,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Container(
                      width: 46,
                      height: 46,
                      decoration: BoxDecoration(
                        color: color.withAlpha(28),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(icon, size: 22, color: color),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      task.category,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontFamily: 'Poppins',
                        fontSize: 8,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      task.title,
                      maxLines: 3,
                      softWrap: true,
                      style: TextStyle(
                        fontFamily: 'Poppins',
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: done
                            ? AppColors.textSecondary
                            : AppColors.textPrimary,
                        decoration: done ? TextDecoration.lineThrough : null,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              GestureDetector(
                onTap: isFuture || isPast
                    ? null
                    : () => _setPlannerEventCompleted(ref, task, !done),
                child: Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    color: done ? AppColors.accent : Colors.transparent,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: done ? AppColors.accent : const Color(0xFFD7D0C3),
                      width: 2,
                    ),
                  ),
                  child: done
                      ? const Icon(
                          Icons.check_rounded,
                          color: AppColors.surface,
                          size: 18,
                        )
                      : null,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ─── Week View ────────────────────────────────────────────────────────────────

class _WeekView extends ConsumerWidget {
  const _WeekView({
    required this.anchorDate,
    required this.onDayTap,
    required this.fabVisible,
  });
  final DateTime anchorDate;
  final ValueChanged<DateTime> onDayTap;
  final bool fabVisible;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final monday = _dateOnly(
      anchorDate.subtract(Duration(days: anchorDate.weekday - 1)),
    );
    final days = List.generate(
      7,
      (index) => _dateOnly(monday.add(Duration(days: index))),
    );
    final selectedDate = _dateOnly(anchorDate);
    final plannerAsync = ref.watch(tasksForWeekProvider(monday));
    final weekTasks = plannerAsync.valueOrNull ?? const <Task>[];
    final allPlannerTasks =
        ref.watch(allPlannerEntriesProvider).valueOrNull ?? weekTasks;
    final tasksByDay = <DateTime, List<Task>>{
      for (final day in days)
        day: weekTasks.where((task) => _sameDay(task.dueDate, day)).toList()
          ..sort(
            (a, b) =>
                _timeToMinutes(a.dueTime).compareTo(_timeToMinutes(b.dueTime)),
          ),
    };
    final selectedTasks = tasksByDay[selectedDate] ?? const <Task>[];
    final plannedDays = tasksByDay.values
        .where((tasks) => tasks.isNotEmpty)
        .length;
    final average = _averageCompletionRateForTasks(weekTasks);

    return ListView(
      padding: EdgeInsets.fromLTRB(
        AppSpacing.screenHorizontal,
        0,
        AppSpacing.screenHorizontal,
        fabVisible ? 96 : 16,
      ),
      children: [
        _WeekDateStrip(
          days: days,
          tasksByDay: tasksByDay,
          selectedDate: selectedDate,
          onDayTap: onDayTap,
        ),
        const SizedBox(height: 12),
        _SelectedWeekDayCard(
          date: selectedDate,
          tasks: selectedTasks,
          loading: plannerAsync.isLoading,
        ),
        const SizedBox(height: 14),
        _PlannerStats(
          streak: _currentPlannerStreak(allPlannerTasks),
          daysPlanned: plannedDays,
          average: average,
        ),
      ],
    );
  }
}

class _WeekDateStrip extends StatelessWidget {
  const _WeekDateStrip({
    required this.days,
    required this.tasksByDay,
    required this.selectedDate,
    required this.onDayTap,
  });
  final List<DateTime> days;
  final Map<DateTime, List<Task>> tasksByDay;
  final DateTime selectedDate;
  final ValueChanged<DateTime> onDayTap;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
    decoration: BoxDecoration(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(20),
      border: Border.all(color: AppColors.divider.withValues(alpha: .7)),
    ),
    child: Row(
      children: [
        for (final day in days)
          Expanded(
            child: _WeekDateCell(
              date: day,
              tasks: tasksByDay[day] ?? const [],
              selected: _sameDay(day, selectedDate),
              onTap: () => onDayTap(day),
            ),
          ),
      ],
    ),
  );
}

class _WeekDateCell extends StatelessWidget {
  const _WeekDateCell({
    required this.date,
    required this.tasks,
    required this.selected,
    required this.onTap,
  });
  final DateTime date;
  final List<Task> tasks;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final complete =
        tasks.isNotEmpty && tasks.every((task) => task.isCompleted);
    return InkWell(
      borderRadius: BorderRadius.circular(15),
      onTap: onTap,
      child: AnimatedContainer(
        duration: DimiMotion.fast,
        margin: const EdgeInsets.symmetric(horizontal: 2),
        padding: const EdgeInsets.symmetric(vertical: 8),
        decoration: BoxDecoration(
          color: selected ? AppColors.surfaceDark : Colors.transparent,
          borderRadius: BorderRadius.circular(15),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              DateFormat('EEE').format(date),
              style: TextStyle(
                fontSize: 10,
                color: selected ? AppColors.surface : AppColors.textSecondary,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '${date.day}',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: selected ? AppColors.surface : AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: 5),
            SizedBox(
              height: 5,
              child: tasks.isEmpty
                  ? const SizedBox.shrink()
                  : DecoratedBox(
                      decoration: BoxDecoration(
                        color: complete ? AppColors.success : AppColors.accent,
                        shape: BoxShape.circle,
                      ),
                      child: const SizedBox(width: 5, height: 5),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SelectedWeekDayCard extends StatelessWidget {
  const _SelectedWeekDayCard({
    required this.date,
    required this.tasks,
    required this.loading,
  });
  final DateTime date;
  final List<Task> tasks;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final completed = tasks.where((task) => task.isCompleted).length;
    final rate = tasks.isEmpty ? 0.0 : completed / tasks.length;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 10),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: AppColors.divider.withValues(alpha: .7)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.calendar_today_rounded, size: 17),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  DateFormat('EEE, d MMM yyyy').format(date),
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (!loading && tasks.isNotEmpty)
                Text(
                  '$completed/${tasks.length}',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
            ],
          ),
          if (loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 28),
              child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
            )
          else if (tasks.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 22),
              child: Center(
                child: Text(
                  'No tasks planned for this day.',
                  style: TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 13,
                  ),
                ),
              ),
            )
          else ...[
            const SizedBox(height: 12),
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: LinearProgressIndicator(
                value: rate,
                minHeight: 7,
                backgroundColor: AppColors.divider,
                color: AppColors.success,
              ),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '${(rate * 100).round()}%',
                  style: const TextStyle(
                    fontSize: 11,
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 5),
            for (final task in tasks)
              Padding(
                padding: const EdgeInsets.only(bottom: 5),
                child: _TaskTile(task: task, compact: true, tapToToggle: true),
              ),
          ],
        ],
      ),
    );
  }
}

int _currentPlannerStreak(List<Task> tasks) {
  final byDay = <DateTime, List<Task>>{};
  for (final task in tasks) {
    byDay.putIfAbsent(_dateOnly(task.dueDate), () => []).add(task);
  }
  bool isFullyComplete(DateTime date) {
    final dayTasks = byDay[_dateOnly(date)];
    return dayTasks != null &&
        dayTasks.isNotEmpty &&
        dayTasks.every((task) => task.isCompleted);
  }

  var cursor = _dateOnly(DateTime.now());
  if (!isFullyComplete(cursor)) {
    cursor = cursor.subtract(const Duration(days: 1));
  }
  var streak = 0;
  while (isFullyComplete(cursor)) {
    streak++;
    cursor = cursor.subtract(const Duration(days: 1));
  }
  return streak;
}

// ─── Month View ───────────────────────────────────────────────────────────────

class _DayPlan {
  const _DayPlan(this.date, this.tasks);
  final DateTime date;
  final List<Task> tasks;

  int get plannedMinutes => tasks.length * 60;
  int get completedMinutes => completedTasks * 60;
  int get completedTasks => tasks.where((task) => task.isCompleted).length;
  bool get hasPlan => tasks.isNotEmpty;
  double get score => hasPlan ? completedTasks / tasks.length : 0;
}

class _PremiumMonthView extends ConsumerStatefulWidget {
  const _PremiumMonthView({
    required this.anchorDate,
    required this.onDayTap,
    required this.fabVisible,
  });
  final DateTime anchorDate;
  final ValueChanged<DateTime> onDayTap;
  final bool fabVisible;

  @override
  ConsumerState<_PremiumMonthView> createState() => _PremiumMonthViewState();
}

class _PremiumMonthViewState extends ConsumerState<_PremiumMonthView> {
  @override
  Widget build(BuildContext context) {
    final ref = this.ref;
    final allPlannerTasks = ref.watch(allPlannerEntriesProvider).valueOrNull;
    final async = ref.watch(
      plannerTasksForMonthProvider(
        DateTime(widget.anchorDate.year, widget.anchorDate.month, 1),
      ),
    );
    return async.when(
      loading: () =>
          const Center(child: CircularProgressIndicator(strokeWidth: 2)),
      error: (error, _) =>
          Center(child: Text('Unable to load planner data: $error')),
      data: (tasks) {
        final grouped = <DateTime, List<Task>>{};
        for (final task in tasks) {
          grouped.putIfAbsent(_dateOnly(task.dueDate), () => []).add(task);
        }
        _DayPlan planFor(DateTime date) => _DayPlan(
          _dateOnly(date),
          grouped[_dateOnly(date)] ?? const <Task>[],
        );
        final monthStart = DateTime(
          widget.anchorDate.year,
          widget.anchorDate.month,
          1,
        );
        final monthEnd = DateTime(
          widget.anchorDate.year,
          widget.anchorDate.month + 1,
          0,
        );
        final today = _dateOnly(DateTime.now());
        final monthPlans = List.generate(
          monthEnd.day,
          (i) => planFor(
            DateTime(widget.anchorDate.year, widget.anchorDate.month, i + 1),
          ),
        );
        final plannedDays = monthPlans.where((p) => p.hasPlan).length;
        final average = _averageCompletionRateForTasks(tasks);
        final streak = _currentPlannerStreak(allPlannerTasks ?? tasks);
        final cells = <DateTime?>[
          ...List<DateTime?>.filled(monthStart.weekday - 1, null),
          ...monthPlans.map((p) => p.date),
        ];
        return ListView(
          padding: EdgeInsets.only(bottom: widget.fabVisible ? 96 : 0),
          children: [
            _PlannerStats(
              daysPlanned: plannedDays,
              average: average,
              streak: streak,
            ),
            const SizedBox(height: 12),
            AnimatedSwitcher(
              duration: DimiMotion.normal,
              switchInCurve: DimiMotion.curve,
              transitionBuilder: (child, animation) => FadeTransition(
                opacity: animation,
                child: SlideTransition(
                  position: Tween<Offset>(
                    begin: const Offset(.018, 0),
                    end: Offset.zero,
                  ).animate(animation),
                  child: child,
                ),
              ),
              layoutBuilder: (currentChild, previousChildren) =>
                  currentChild ?? const SizedBox.shrink(),
              child: RepaintBoundary(
                child: _CalendarCard(
                  key: ValueKey(
                    '${widget.anchorDate.year}-${widget.anchorDate.month}',
                  ),
                  month: widget.anchorDate,
                  cells: cells,
                  planFor: planFor,
                  today: today,
                  selected: widget.anchorDate,
                  onTap: (date) {
                    widget.onDayTap(date);
                    _showDateTasksDialog(context, planFor(date));
                  },
                ),
              ),
            ),
            const SizedBox(height: 8),
            const Padding(
              padding: EdgeInsets.symmetric(
                horizontal: AppSpacing.screenHorizontal,
              ),
              child: Text(
                'Tap a date to view its tasks. To plan a future event, switch to Day and choose the date above; Add Event will appear there.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontFamily: 'Poppins',
                  fontSize: 10,
                  color: AppColors.textSecondary,
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Future<void> _showDateTasksDialog(BuildContext context, _DayPlan plan) {
    final percent = (plan.score * 100).round();
    return showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppSpacing.cardRadius),
        ),
        title: Text(
          'Tasks on ${DateFormat('d MMM yyyy').format(plan.date)}',
          style: const TextStyle(
            fontFamily: 'Poppins',
            fontSize: 18,
            fontWeight: FontWeight.w700,
          ),
        ),
        content: SizedBox(
          width: double.maxFinite,
          child: plan.tasks.isEmpty
              ? const Text(
                  'No tasks planned for this date.',
                  style: TextStyle(
                    fontFamily: 'Poppins',
                    color: AppColors.textSecondary,
                  ),
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '$percent% complete · ${plan.completedTasks} of ${plan.tasks.length} done',
                      style: const TextStyle(
                        fontFamily: 'Poppins',
                        fontSize: 12,
                        color: AppColors.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Flexible(
                      child: ListView.separated(
                        shrinkWrap: true,
                        itemCount: plan.tasks.length,
                        separatorBuilder: (_, _) => const Divider(height: 1),
                        itemBuilder: (_, index) {
                          final task = plan.tasks[index];
                          return ListTile(
                            contentPadding: EdgeInsets.zero,
                            dense: true,
                            leading: Icon(
                              task.isCompleted
                                  ? Icons.check_circle_rounded
                                  : Icons.radio_button_unchecked_rounded,
                              color: task.isCompleted
                                  ? AppColors.success
                                  : AppColors.textSecondary,
                            ),
                            title: Text(
                              task.title,
                              style: TextStyle(
                                fontFamily: 'Poppins',
                                fontSize: 13,
                                decoration: task.isCompleted
                                    ? TextDecoration.lineThrough
                                    : null,
                              ),
                            ),
                            subtitle: Text(
                              task.isCompleted ? 'Completed' : 'Not completed',
                              style: const TextStyle(
                                fontFamily: 'Poppins',
                                fontSize: 11,
                                color: AppColors.textSecondary,
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }
}

class _HeatmapCard extends StatelessWidget {
  const _HeatmapCard({required this.planFor, required this.onTap});
  final _DayPlan Function(DateTime) planFor;
  final ValueChanged<DateTime> onTap;
  @override
  Widget build(BuildContext context) {
    final today = _dateOnly(DateTime.now());
    // Choose the number of weeks from the available width. This keeps the
    // GitHub-style grid readable on phones while showing a full year on
    // wider layouts.
    final availableGridWidth = MediaQuery.sizeOf(context).width - 14 * 2 - 29;
    final weekCount = (availableGridWidth / 15).floor().clamp(13, 53).toInt();
    final firstMonday = today.subtract(
      Duration(days: today.weekday - 1 + (weekCount - 1) * 7),
    );
    final days = List.generate(
      weekCount * 7,
      (i) => firstMonday.add(Duration(days: i)),
    );
    final scoredDays = days
        .where((day) => !day.isAfter(today) && planFor(day).hasPlan)
        .map(planFor)
        .toList();
    final average = scoredDays.isEmpty
        ? 0
        : (scoredDays.fold(0.0, (sum, plan) => sum + plan.score) /
                  scoredDays.length *
                  100)
              .round();
    return _PlannerCard(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 11),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: const BoxDecoration(
                  color: AppColors.background,
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.bar_chart_rounded, size: 22),
              ),
              const SizedBox(width: 10),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Completion Heatmap',
                      style: TextStyle(
                        fontFamily: 'Poppins',
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      'How much of your plan you completed',
                      style: TextStyle(
                        fontFamily: 'Poppins',
                        fontSize: 10,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: AppColors.background,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: const Text(
                  'Adaptive history',
                  style: TextStyle(fontFamily: 'Poppins', fontSize: 9),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              const SizedBox(width: 29),
              Expanded(
                child: Row(
                  children: List.generate(
                    days.length ~/ 7,
                    (week) => Expanded(
                      child: Text(
                        days[week * 7].day <= 7
                            ? DateFormat('MMM').format(days[week * 7])
                            : '',
                        style: const TextStyle(
                          fontFamily: 'Poppins',
                          fontSize: 8,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(
                width: 24,
                height: 86,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.spaceAround,
                  children: [
                    Text(
                      'Mon',
                      style: TextStyle(
                        fontFamily: 'Poppins',
                        fontSize: 9,
                        color: AppColors.textSecondary,
                      ),
                    ),
                    Text(
                      'Wed',
                      style: TextStyle(
                        fontFamily: 'Poppins',
                        fontSize: 9,
                        color: AppColors.textSecondary,
                      ),
                    ),
                    Text(
                      'Fri',
                      style: TextStyle(
                        fontFamily: 'Poppins',
                        fontSize: 9,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 5),
              Expanded(
                child: SizedBox(
                  height: 86,
                  child: GridView.builder(
                    physics: const NeverScrollableScrollPhysics(),
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: days.length ~/ 7,
                      mainAxisSpacing: 4,
                      crossAxisSpacing: 4,
                    ),
                    itemCount: days.length,
                    itemBuilder: (_, index) {
                      final day =
                          days[(index % 7) * (days.length ~/ 7) + index ~/ 7];
                      final plan = planFor(day);
                      final future = day.isAfter(today);
                      return GestureDetector(
                        onTap: () => onTap(day),
                        child: AnimatedContainer(
                          duration: DimiMotion.normal,
                          curve: DimiMotion.curve,
                          decoration: BoxDecoration(
                            color: _heatColor(plan, future),
                            borderRadius: BorderRadius.circular(3),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              const Text(
                'Less',
                style: TextStyle(
                  fontFamily: 'Poppins',
                  fontSize: 9,
                  color: AppColors.textSecondary,
                ),
              ),
              const SizedBox(width: 5),
              ...List.generate(
                5,
                (i) => Container(
                  width: 10,
                  height: 10,
                  margin: const EdgeInsets.only(left: 3),
                  decoration: BoxDecoration(
                    color: _legendColor(i),
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
              ),
              const SizedBox(width: 5),
              const Text(
                'More',
                style: TextStyle(
                  fontFamily: 'Poppins',
                  fontSize: 9,
                  color: AppColors.textSecondary,
                ),
              ),
              const Spacer(),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    '$average%',
                    style: const TextStyle(
                      fontFamily: 'Poppins',
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const Text(
                    'Average',
                    style: TextStyle(
                      fontFamily: 'Poppins',
                      fontSize: 9,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }

  static Color _heatColor(_DayPlan plan, bool future) => future || !plan.hasPlan
      ? AppColors.background
      : _legendColor((plan.score * 5).ceil().clamp(1, 5) - 1);
  static Color _legendColor(int level) => [
    AppColors.accentSoft,
    const Color(0xFFFFD98A),
    const Color(0xFFFFB52E),
    const Color(0xFFE48113),
    const Color(0xFF9C3F0C),
  ][level];
}

class _PlannerStats extends StatelessWidget {
  const _PlannerStats({
    required this.daysPlanned,
    required this.average,
    required this.streak,
  });
  final int daysPlanned;
  final double average;
  final int streak;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 8),
    decoration: BoxDecoration(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(20),
      border: Border.all(color: AppColors.divider.withValues(alpha: .65)),
    ),
    child: Row(
      children: [
        Expanded(
          child: _PlannerStat(
            icon: Icons.local_fire_department_rounded,
            color: AppColors.accent,
            value: '$streak',
            label: 'Streak',
          ),
        ),
        const _PlannerStatDivider(),
        Expanded(
          child: _PlannerStat(
            icon: Icons.calendar_today_rounded,
            color: AppColors.textSecondary,
            value: '$daysPlanned',
            label: 'Days Planned',
          ),
        ),
        const _PlannerStatDivider(),
        Expanded(
          child: _PlannerStat(
            icon: Icons.donut_large_rounded,
            color: AppColors.accent,
            value: '${(average * 100).round()}%',
            label: 'ACR',
          ),
        ),
      ],
    ),
  );
}

class _PlannerStat extends StatelessWidget {
  const _PlannerStat({
    required this.icon,
    required this.color,
    required this.value,
    required this.label,
  });
  final IconData icon;
  final Color color;
  final String value;
  final String label;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon, size: 16, color: color),
      const SizedBox(height: 3),
      Text(
        value,
        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
      ),
      const SizedBox(height: 1),
      Text(
        label,
        style: const TextStyle(fontSize: 10, color: AppColors.textSecondary),
      ),
    ],
  );
}

class _PlannerStatDivider extends StatelessWidget {
  const _PlannerStatDivider();

  @override
  Widget build(BuildContext context) => Container(
    width: 1,
    height: 40,
    color: AppColors.divider.withValues(alpha: .8),
  );
}

class _CalendarCard extends StatelessWidget {
  const _CalendarCard({
    super.key,
    required this.month,
    required this.cells,
    required this.planFor,
    required this.today,
    required this.selected,
    required this.onTap,
  });
  final DateTime month, today, selected;
  final List<DateTime?> cells;
  final _DayPlan Function(DateTime) planFor;
  final ValueChanged<DateTime> onTap;
  @override
  Widget build(BuildContext context) => _PlannerCard(
    child: Column(
      children: [
        Row(
          children: [
            const Icon(Icons.calendar_month_outlined, size: 20),
            const SizedBox(width: 8),
            Text(
              DateFormat('MMMM yyyy').format(month),
              style: const TextStyle(
                fontFamily: 'Poppins',
                fontSize: 16,
                fontWeight: FontWeight.w700,
              ),
            ),
            const Spacer(),
            const Text(
              'Today',
              style: TextStyle(
                fontFamily: 'Poppins',
                fontSize: 11,
                color: AppColors.accent,
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        Row(
          children: ['M', 'T', 'W', 'T', 'F', 'S', 'S']
              .map(
                (d) => Expanded(
                  child: Center(
                    child: Text(
                      d,
                      style: const TextStyle(
                        fontFamily: 'Poppins',
                        fontSize: 10,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ),
                ),
              )
              .toList(),
        ),
        const SizedBox(height: 7),
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 7,
            mainAxisSpacing: 5,
            crossAxisSpacing: 5,
          ),
          itemCount: ((cells.length + 6) ~/ 7) * 7,
          itemBuilder: (_, index) {
            final day = index < cells.length ? cells[index] : null;
            if (day == null) return const SizedBox.shrink();
            final plan = planFor(day);
            final isToday = _sameDay(day, today);
            final isSelected = _sameDay(day, selected);
            final future = day.isAfter(today);
            return GestureDetector(
              onTap: () => onTap(day),
              child: Container(
                decoration: BoxDecoration(
                  color: isToday
                      ? Colors.black
                      : _HeatmapCard._heatColor(plan, future).withAlpha(115),
                  borderRadius: BorderRadius.circular(11),
                  border: isSelected && !isToday
                      ? Border.all(color: AppColors.accent)
                      : null,
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      '${day.day}',
                      style: TextStyle(
                        fontFamily: 'Poppins',
                        fontSize: 12,
                        fontWeight: isToday || isSelected
                            ? FontWeight.w700
                            : FontWeight.w400,
                        color: isToday ? Colors.white : AppColors.textPrimary,
                      ),
                    ),
                    if (plan.hasPlan)
                      Container(
                        width: 4,
                        height: 4,
                        margin: const EdgeInsets.only(top: 3),
                        decoration: BoxDecoration(
                          color: isToday ? AppColors.surface : AppColors.accent,
                          shape: BoxShape.circle,
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        ),
        const SizedBox(height: 12),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            const Text(
              'Less',
              style: TextStyle(
                fontFamily: 'Poppins',
                fontSize: 9,
                color: AppColors.textSecondary,
              ),
            ),
            const SizedBox(width: 5),
            ...List.generate(
              heatmapColors.length,
              (level) => Padding(
                padding: const EdgeInsets.only(left: 3),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: heatmapColors[level],
                    borderRadius: BorderRadius.circular(2),
                  ),
                  child: const SizedBox(width: 10, height: 10),
                ),
              ),
            ),
            const SizedBox(width: 5),
            const Text(
              'More',
              style: TextStyle(
                fontFamily: 'Poppins',
                fontSize: 9,
                color: AppColors.textSecondary,
              ),
            ),
          ],
        ),
      ],
    ),
  );
}

class _PlannerCard extends StatelessWidget {
  const _PlannerCard({
    required this.child,
    this.padding = const EdgeInsets.all(14),
  });
  final Widget child;
  final EdgeInsets padding;
  @override
  Widget build(BuildContext context) => Container(
    padding: padding,
    decoration: BoxDecoration(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(22),
      border: Border.all(color: AppColors.divider),
    ),
    child: child,
  );
}

Future<String?> _showPlannerTaskOptions(
  BuildContext context,
  String taskTitle,
) {
  return showDialog<String>(
    context: context,
    barrierDismissible: true,
    builder: (dialogContext) {
      Widget option({
        required String label,
        required String value,
        required IconData icon,
        bool highlighted = false,
        bool destructive = false,
      }) {
        final color = destructive
            ? AppColors.danger
            : highlighted
            ? AppColors.accent
            : AppColors.textPrimary;
        return Material(
          color: highlighted ? AppColors.accentSoft : Colors.transparent,
          borderRadius: BorderRadius.circular(14),
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: () => Navigator.of(dialogContext).pop(value),
            child: SizedBox(
              height: 46,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  children: [
                    Icon(icon, size: 19, color: color),
                    const SizedBox(width: 12),
                    Text(
                      label,
                      style: TextStyle(
                        fontFamily: 'Poppins',
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: color,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      }

      return Center(
        child: Material(
          color: Colors.transparent,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: MediaQuery.sizeOf(dialogContext).width - 48,
            ),
            child: Container(
              width: 330,
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
              decoration: BoxDecoration(
                color: AppColors.surface,
                borderRadius: BorderRadius.circular(24),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.16),
                    blurRadius: 28,
                    offset: const Offset(0, 12),
                  ),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    taskTitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontFamily: 'Poppins',
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 12),
                  option(
                    label: 'Edit Task',
                    value: 'edit',
                    icon: Icons.edit_outlined,
                  ),
                  option(
                    label: 'Set Recurrence',
                    value: 'recurrence',
                    icon: Icons.repeat_rounded,
                    highlighted: true,
                  ),
                  option(
                    label: 'Move to Date',
                    value: 'move',
                    icon: Icons.event_available_outlined,
                  ),
                  option(
                    label: 'Delete',
                    value: 'delete',
                    icon: Icons.delete_outline_rounded,
                    destructive: true,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}

class _TaskTile extends ConsumerWidget {
  const _TaskTile({
    required this.task,
    this.compact = false,
    this.tapToToggle = false,
  });
  final Task task;
  final bool compact;
  final bool tapToToggle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final done = task.isCompleted;
    final isFuture = _isFuturePlannerTask(task);
    final isPast = _isPastPlannerTask(task);
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(AppSpacing.cardRadius),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        splashColor: AppColors.accentSoft.withAlpha(85),
        highlightColor: AppColors.accentSoft.withAlpha(45),
        onLongPress: isPast ? null : () => _showOptions(context, ref),
        onTap: tapToToggle && !isFuture && !isPast
            ? () => _setPlannerEventCompleted(ref, task, !done)
            : null,
        child: Ink(
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 10 : 14,
            vertical: compact ? 10 : 13,
          ),
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(AppSpacing.cardRadius),
            border: Border.all(
              color: done ? AppColors.success.withAlpha(80) : AppColors.divider,
            ),
          ),
          child: Row(
            children: [
              // Left color bar
              Container(
                width: 4,
                height: compact ? 36 : 44,
                decoration: BoxDecoration(
                  color: _categoryColor(task.category),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(width: 10),
              // Time column
              if (task.dueTime != null)
                SizedBox(
                  width: 48,
                  child: _PlannerTimeDisplay(task: task, compact: true),
                ),
              if (task.dueTime != null)
                Container(
                  width: 1,
                  height: 28,
                  color: AppColors.divider,
                  margin: const EdgeInsets.only(right: 10),
                ),
              // Title + category
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      task.title,
                      style: TextStyle(
                        fontFamily: 'Poppins',
                        fontSize: compact ? 12 : 13,
                        fontWeight: FontWeight.w600,
                        color: done
                            ? AppColors.textSecondary
                            : AppColors.textPrimary,
                        decoration: done ? TextDecoration.lineThrough : null,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (!compact)
                      Text(
                        task.category,
                        style: const TextStyle(
                          fontFamily: 'Poppins',
                          fontSize: 11,
                          color: AppColors.textSecondary,
                        ),
                      ),
                  ],
                ),
              ),
              // Checkbox
              GestureDetector(
                onTap: isFuture || isPast
                    ? null
                    : tapToToggle
                    ? null
                    : () => _setPlannerEventCompleted(ref, task, !done),
                child: AnimatedContainer(
                  duration: DimiMotion.fast,
                  curve: DimiMotion.curve,
                  width: 22,
                  height: 22,
                  decoration: BoxDecoration(
                    color: done ? AppColors.accent : Colors.transparent,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: done ? AppColors.accent : AppColors.textSecondary,
                      width: 1.5,
                    ),
                  ),
                  child: AnimatedSwitcher(
                    duration: DimiMotion.fast,
                    transitionBuilder: (child, animation) => ScaleTransition(
                      scale: animation,
                      child: FadeTransition(opacity: animation, child: child),
                    ),
                    child: done
                        ? const Icon(
                            Icons.check_rounded,
                            key: ValueKey('planner-done'),
                            size: 13,
                            color: AppColors.surface,
                          )
                        : const SizedBox(key: ValueKey('planner-pending')),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Color _categoryColor(String cat) => switch (cat.toLowerCase()) {
    'study' => AppColors.info,
    'personal' => AppColors.success,
    'health' => AppColors.danger,
    'finance' => AppColors.accent,
    'college' => const Color(0xFF8A4FFF),
    _ => AppColors.textSecondary,
  };

  Future<void> _showOptions(BuildContext context, WidgetRef ref) async {
    final isFuture = _isFuturePlannerTask(task);
    if (_isPastPlannerTask(task)) return;
    final action = await _showPlannerTaskOptions(context, task.title);
    if (!context.mounted) return;
    final dao = ref.read(taskDaoProvider);
    switch (action) {
      case 'edit':
        await showAddTaskSheet(context, existingTask: task, plannerEntry: true);
        break;
      case 'recurrence':
        await _setRecurrence(context, ref, dao);
        break;
      case 'move':
        await _moveToDate(context, ref, dao);
        break;
      case 'delete':
        final ok = await showDimiActionDialog<bool>(
          context,
          title: isFuture ? 'Delete future event?' : 'Delete task?',
          message: isFuture
              ? 'This event is planned for ${DateFormat('d MMM yyyy').format(task.dueDate)}. Remove "${task.title}"?'
              : 'Remove "${task.title}"?',
          actions: const [
            DimiDialogAction(label: 'Cancel', value: false),
            DimiDialogAction(
              label: 'Delete',
              value: true,
              primary: true,
              destructive: true,
            ),
          ],
        );
        if (ok == true) {
          final notificationId = await dao.deleteTaskWithReminder(task.id);
          if (notificationId != null) {
            await NotificationService.instance.cancelReminder(notificationId);
          }
        }
        break;
    }
  }

  Future<void> _moveToDate(
    BuildContext context,
    WidgetRef ref,
    TaskDao dao,
  ) async {
    final today = _dateOnly(DateTime.now());
    final lastDate = DateTime(today.year + 10);
    final initialDate = task.dueDate.isBefore(today)
        ? today
        : task.dueDate.isAfter(lastDate)
        ? lastDate
        : task.dueDate;
    final picked = await showDatePicker(
      context: context,
      initialDate: initialDate,
      firstDate: today,
      lastDate: lastDate,
      builder: (context, child) => Theme(
        data: Theme.of(context).copyWith(
          colorScheme: Theme.of(context).colorScheme
              .copyWith(primary: AppColors.accent, surface: AppColors.surface),
        ),
        child: child!,
      ),
    );
    if (picked == null || !context.mounted) return;
    final movedDate = _dateOnly(picked);
    final changed = await dao.updateTask(
      TasksCompanion(id: Value(task.id), dueDate: Value(movedDate)),
    );
    if (!changed) return;

    final reminderDao = ref.read(reminderDaoProvider);
    final reminder = await reminderDao.getByTaskId(task.id);
    if (reminder != null) {
      final movedReminderAt = DateTime(
        movedDate.year,
        movedDate.month,
        movedDate.day,
        reminder.dueAt.hour,
        reminder.dueAt.minute,
      );
      await reminderDao.updateReminder(
        RemindersCompanion(
          id: Value(reminder.id),
          dueAt: Value(movedReminderAt),
        ),
      );
      final updatedReminder = await reminderDao.getById(reminder.id);
      if (updatedReminder != null && updatedReminder.isEnabled) {
        await NotificationService.instance.scheduleReminder(updatedReminder);
      }
    }
  }

  Future<void> _setRecurrence(
    BuildContext context,
    WidgetRef ref,
    TaskDao dao,
  ) async {
    final selection = await showModalBottomSheet<_RecurrenceSelection>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _SetRecurrenceSheet(startDate: task.dueDate),
    );
    if (selection == null || !context.mounted) return;
    final created = await dao.createPlannerRecurrences(
      source: task,
      sameWeekday: selection.sameWeekday,
      repeatUntil: selection.repeatUntil,
    );
    final reminderDao = ref.read(reminderDaoProvider);
    for (final occurrence in created) {
      final reminder = await reminderDao.getByTaskId(occurrence.id);
      if (reminder != null && reminder.isEnabled) {
        await NotificationService.instance.scheduleReminder(reminder);
      }
    }
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            created.isEmpty
                ? 'No new recurrence dates were available.'
                : '${created.length} ${created.length == 1 ? 'task' : 'tasks'} added to your Planner.',
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
  }
}

enum _RepeatEnd { nextWeek, nextMonth, nextYear, custom }

class _RecurrenceSelection {
  const _RecurrenceSelection({
    required this.sameWeekday,
    required this.repeatUntil,
  });

  final bool sameWeekday;
  final DateTime repeatUntil;
}

class _SetRecurrenceSheet extends StatefulWidget {
  const _SetRecurrenceSheet({required this.startDate});
  final DateTime startDate;

  @override
  State<_SetRecurrenceSheet> createState() => _SetRecurrenceSheetState();
}

class _SetRecurrenceSheetState extends State<_SetRecurrenceSheet> {
  bool _sameWeekday = true;
  _RepeatEnd _repeatEnd = _RepeatEnd.nextMonth;
  DateTime? _customEnd;

  DateTime get _endDate {
    final start = _dateOnly(widget.startDate);
    return switch (_repeatEnd) {
      _RepeatEnd.nextWeek => _addCalendarDays(start, 7),
      _RepeatEnd.nextMonth => _addCalendarMonths(start, 1),
      _RepeatEnd.nextYear => _addCalendarMonths(start, 12),
      _RepeatEnd.custom => _customEnd ?? _addCalendarMonths(start, 1),
    };
  }

  Future<void> _pickCustomEnd() async {
    final start = _dateOnly(widget.startDate);
    final picked = await showDatePicker(
      context: context,
      initialDate: _customEnd ?? _addCalendarMonths(start, 1),
      firstDate: _addCalendarDays(start, 1),
      lastDate: DateTime(start.year + 10),
      builder: (context, child) => Theme(
        data: Theme.of(context).copyWith(
          colorScheme: Theme.of(context).colorScheme
              .copyWith(primary: AppColors.accent, surface: AppColors.surface),
        ),
        child: child!,
      ),
    );
    if (picked != null) setState(() => _customEnd = _dateOnly(picked));
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: media.size.height * 0.82),
          child: SingleChildScrollView(
            child: Container(
              padding: const EdgeInsets.fromLTRB(18, 10, 18, 16),
              decoration: const BoxDecoration(
                color: AppColors.surface,
                borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 38,
                      height: 4,
                      decoration: BoxDecoration(
                        color: AppColors.divider,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: const BoxDecoration(
                          color: AppColors.accentSoft,
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(
                          Icons.repeat_rounded,
                          color: AppColors.accent,
                          size: 21,
                        ),
                      ),
                      const SizedBox(width: 10),
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Set Recurrence',
                              style: TextStyle(
                                fontFamily: 'Poppins',
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                                color: AppColors.textPrimary,
                              ),
                            ),
                            Text(
                              'Repeat this task automatically',
                              style: TextStyle(
                                fontFamily: 'Poppins',
                                fontSize: 10,
                                color: AppColors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(Icons.close_rounded, size: 20),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: _RecurrenceChoice(
                          selected: _sameWeekday,
                          icon: Icons.calendar_view_week_rounded,
                          title: 'Same Weekday',
                          subtitle:
                              'Every ${DateFormat('EEEE').format(widget.startDate)}',
                          onTap: () => setState(() => _sameWeekday = true),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _RecurrenceChoice(
                          selected: !_sameWeekday,
                          icon: Icons.event_repeat_rounded,
                          title: 'Same Date',
                          subtitle:
                              'Monthly on the ${widget.startDate.day}${_ordinalSuffix(widget.startDate.day)}',
                          onTap: () => setState(() => _sameWeekday = false),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'Repeat Until',
                          style: TextStyle(
                            fontFamily: 'Poppins',
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: AppColors.textPrimary,
                          ),
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.only(left: 10, right: 4),
                        decoration: BoxDecoration(
                          color: AppColors.background,
                          borderRadius: BorderRadius.circular(18),
                        ),
                        child: DropdownButton<_RepeatEnd>(
                          value: _repeatEnd,
                          underline: const SizedBox.shrink(),
                          borderRadius: BorderRadius.circular(14),
                          isDense: true,
                          items: const [
                            DropdownMenuItem(
                              value: _RepeatEnd.nextWeek,
                              child: Text('Next Week'),
                            ),
                            DropdownMenuItem(
                              value: _RepeatEnd.nextMonth,
                              child: Text('Next Month'),
                            ),
                            DropdownMenuItem(
                              value: _RepeatEnd.nextYear,
                              child: Text('Next Year'),
                            ),
                            DropdownMenuItem(
                              value: _RepeatEnd.custom,
                              child: Text('Custom Date'),
                            ),
                          ],
                          onChanged: (value) async {
                            if (value == null) return;
                            setState(() => _repeatEnd = value);
                            if (value == _RepeatEnd.custom) {
                              await _pickCustomEnd();
                            }
                          },
                        ),
                      ),
                    ],
                  ),
                  if (_repeatEnd == _RepeatEnd.custom)
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton.icon(
                        onPressed: _pickCustomEnd,
                        icon: const Icon(Icons.event_outlined, size: 17),
                        label: Text(DateFormat('d MMM yyyy').format(_endDate)),
                      ),
                    ),
                  const SizedBox(height: 10),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: AppColors.surfaceDark,
                        foregroundColor: AppColors.surface,
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: const StadiumBorder(),
                        textStyle: const TextStyle(
                          fontFamily: 'Poppins',
                          fontWeight: FontWeight.w600,
                          fontSize: 13,
                        ),
                      ),
                      onPressed:
                          _repeatEnd == _RepeatEnd.custom && _customEnd == null
                          ? null
                          : () => Navigator.of(context).pop(
                              _RecurrenceSelection(
                                sameWeekday: _sameWeekday,
                                repeatUntil: _endDate,
                              ),
                            ),
                      child: const Text('Save Recurrence'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RecurrenceChoice extends StatelessWidget {
  const _RecurrenceChoice({
    required this.selected,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final bool selected;
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: selected ? AppColors.accentSoft : AppColors.background,
    borderRadius: BorderRadius.circular(16),
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
        child: Column(
          children: [
            Icon(icon, color: AppColors.accent, size: 21),
            const SizedBox(height: 6),
            Text(
              title,
              textAlign: TextAlign.center,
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
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontFamily: 'Poppins',
                fontSize: 9,
                color: AppColors.textSecondary,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

DateTime _addCalendarMonths(DateTime date, int count) {
  final index = date.year * 12 + date.month - 1 + count;
  final year = index ~/ 12;
  final month = index % 12 + 1;
  final lastDay = DateTime(year, month + 1, 0).day;
  return DateTime(year, month, date.day.clamp(1, lastDay));
}

String _ordinalSuffix(int day) {
  if (day >= 11 && day <= 13) return 'th';
  return switch (day % 10) {
    1 => 'st',
    2 => 'nd',
    3 => 'rd',
    _ => 'th',
  };
}

class _PlannerShareOption extends StatelessWidget {
  const _PlannerShareOption({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.highlighted = false,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final bool highlighted;

  @override
  Widget build(BuildContext context) => Material(
    color: highlighted ? AppColors.accentSoft : AppColors.surface,
    borderRadius: BorderRadius.circular(16),
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 13),
        child: Row(
          children: [
            Container(
              width: 42,
              height: 42,
              decoration: const BoxDecoration(
                color: AppColors.surface,
                shape: BoxShape.circle,
              ),
              child: Icon(icon, color: AppColors.accent),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontFamily: 'Poppins',
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  Text(
                    subtitle,
                    style: const TextStyle(
                      fontFamily: 'Poppins',
                      fontSize: 10,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            const Icon(Icons.chevron_right_rounded),
          ],
        ),
      ),
    ),
  );
}

class _PlannerTimeDisplay extends ConsumerWidget {
  const _PlannerTimeDisplay({required this.task, required this.compact});
  final Task task;
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final reminder = ref.watch(plannerRemindersProvider).valueOrNull?[task.id];
    final originalTime = task.dueTime;
    final originalDate = task.dueDate;
    DateTime? original;
    if (originalTime != null) {
      final parts = originalTime.split(':');
      if (parts.length == 2) {
        final hour = int.tryParse(parts[0]);
        final minute = int.tryParse(parts[1]);
        if (hour != null && minute != null) {
          original = DateTime(
            originalDate.year,
            originalDate.month,
            originalDate.day,
            hour,
            minute,
          );
        }
      }
    }
    final updated = reminder?.dueAt;
    final wasSnoozed =
        updated != null &&
        original != null &&
        (updated.year != original.year ||
            updated.month != original.month ||
            updated.day != original.day ||
            updated.hour != original.hour ||
            updated.minute != original.minute);
    final display = wasSnoozed ? updated : original;
    if (display == null) return const SizedBox.shrink();
    Widget timeLine(DateTime value, {required bool old}) => RichText(
      maxLines: 1,
      overflow: TextOverflow.clip,
      textAlign: TextAlign.left,
      text: TextSpan(
        children: [
          TextSpan(
            text: DateFormat('h:mm').format(value),
            style: TextStyle(
              fontFamily: 'Poppins',
              fontSize: compact
                  ? 10
                  : old
                  ? 12
                  : 22,
              fontWeight: old ? FontWeight.w400 : FontWeight.w700,
              color: old ? AppColors.textSecondary : AppColors.textPrimary,
              decoration: old ? TextDecoration.lineThrough : null,
            ),
          ),
          const WidgetSpan(child: SizedBox(width: 2)),
          WidgetSpan(
            alignment: PlaceholderAlignment.baseline,
            baseline: TextBaseline.alphabetic,
            child: Text(
              DateFormat('a').format(value),
              style: TextStyle(
                fontFamily: 'Poppins',
                fontSize: compact
                    ? 6
                    : old
                    ? 8
                    : 12,
                fontWeight: FontWeight.w600,
                color: AppColors.textSecondary,
                decoration: old ? TextDecoration.lineThrough : null,
              ),
            ),
          ),
        ],
      ),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (wasSnoozed) timeLine(original, old: true),
        timeLine(display, old: false),
      ],
    );
  }
}

// ─── Shared helpers ───────────────────────────────────────────────────────────

bool _isFuturePlannerTask(Task task) {
  final due = _dateOnly(task.dueDate);
  final today = _dateOnly(DateTime.now());
  return due.isAfter(today);
}

bool _isPastPlannerTask(Task task) {
  final due = _dateOnly(task.dueDate);
  final today = _dateOnly(DateTime.now());
  return due.isBefore(today);
}

int _timeToMinutes(String? time) {
  if (time == null || time.isEmpty) return 1440;
  final p = time.split(':');
  if (p.length < 2) return 1440;
  return int.parse(p[0]) * 60 + int.parse(p[1]);
}

class _NavArrow extends StatelessWidget {
  const _NavArrow({required this.icon, required this.onTap});
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 32,
        height: 32,
        decoration: BoxDecoration(
          color: AppColors.surface,
          shape: BoxShape.circle,
          border: Border.all(color: AppColors.divider),
        ),
        child: Icon(icon, size: 28, color: AppColors.textPrimary),
      ),
    );
  }
}
