import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import '../core/motion/dimi_motion.dart';

/// Dark-active-pill segmented control used throughout DIMI
/// ("All / Today / Upcoming / Completed", "Day / Week / Month", etc.)
class PillSegmentedControl extends StatelessWidget {
  const PillSegmentedControl({
    super.key,
    required this.options,
    required this.selected,
    required this.onSelected,
    this.pageController,
  });

  final List<String> options;
  final int selected;
  final ValueChanged<int> onSelected;
  final PageController? pageController;

  @override
  Widget build(BuildContext context) {
    return PillSwipeRegion(
      tabCount: options.length,
      selected: selected,
      onSelected: onSelected,
      child: SizedBox(
        height: 50,
        child: Container(
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            color: AppColors.accentSoft,
            borderRadius: BorderRadius.circular(30),
          ),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final bounded = constraints.hasBoundedWidth;
              final children = List.generate(options.length, (i) {
                final isActive = i == selected;
                final segment = GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => onSelected(i),
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: bounded ? 8 : 16,
                      vertical: 12,
                    ),
                    child: Center(
                      child: AnimatedDefaultTextStyle(
                        duration: DimiMotion.fast,
                        curve: DimiMotion.curve,
                        style: Theme.of(context).textTheme.titleSmall!.copyWith(
                          fontFamily: 'Poppins',
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: isActive
                              ? AppColors.surface
                              : AppColors.textSecondary,
                        ),
                        child: Text(options[i]),
                      ),
                    ),
                  ),
                );
                return bounded ? Expanded(child: segment) : segment;
              });

              if (!bounded) {
                return Row(mainAxisSize: MainAxisSize.min, children: children);
              }

              return AnimatedBuilder(
                animation: pageController ?? const AlwaysStoppedAnimation(0),
                builder: (context, _) => LayoutBuilder(
                  builder: (context, stackConstraints) => Stack(
                    children: [
                      Positioned(
                        left:
                            stackConstraints.maxWidth *
                            _pagePosition /
                            options.length,
                        top: 0,
                        bottom: 0,
                        width: stackConstraints.maxWidth / options.length,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: AppColors.surfaceDark,
                            borderRadius: BorderRadius.circular(26),
                          ),
                        ),
                      ),
                      Row(children: children),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  double get _pagePosition {
    final controller = pageController;
    if (controller == null || !controller.hasClients) {
      return selected.toDouble();
    }
    return (controller.page ?? selected.toDouble()).clamp(
      0.0,
      (options.length - 1).toDouble(),
    );
  }
}

/// Lets content associated with a segmented control switch by horizontal
/// swipes as well as by tapping the pills.
class PillSwipeRegion extends StatelessWidget {
  const PillSwipeRegion({
    super.key,
    required this.tabCount,
    required this.selected,
    required this.onSelected,
    required this.child,
  });

  final int tabCount;
  final int selected;
  final ValueChanged<int> onSelected;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    var dragDistance = 0.0;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragStart: (_) => dragDistance = 0,
      onHorizontalDragUpdate: (details) => dragDistance += details.delta.dx,
      onHorizontalDragEnd: (details) {
        final didDrag = dragDistance.abs() >= 32;
        final velocity = details.primaryVelocity ?? 0;
        if (!didDrag && velocity.abs() < 180) return;
        final movement = didDrag ? dragDistance : velocity;
        final next = selected + (movement < 0 ? 1 : -1);
        if (next >= 0 && next < tabCount && next != selected) {
          onSelected(next);
        }
      },
      child: child,
    );
  }
}

/// Slides tab content with the selected pill, matching the swipe direction.
class PillTabContent extends StatelessWidget {
  const PillTabContent({
    super.key,
    required this.controller,
    required this.children,
    required this.onPageChanged,
  });

  final PageController controller;
  final List<Widget> children;
  final ValueChanged<int> onPageChanged;

  @override
  Widget build(BuildContext context) => PageView(
    controller: controller,
    physics: const PageScrollPhysics(parent: BouncingScrollPhysics()),
    onPageChanged: onPageChanged,
    children: children,
  );
}
