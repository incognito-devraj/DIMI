import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../theme/app_theme.dart';
import '../core/motion/dimi_motion.dart';

/// Shared shell — 4-tab bottom navigation.
///
/// Tabs:
///   0  Home       /home
///   1  Planner    /planner
///   2  Expense    /money
///   3  Reminders  /reminders
class AppScaffold extends StatelessWidget {
  const AppScaffold({
    super.key,
    required this.child,
    required this.currentIndex,
  });

  final Widget child;
  final int currentIndex;

  static const List<_NavItem> _items = [
    _NavItem(
      label: 'Home',
      icon: Icons.home_outlined,
      activeIcon: Icons.home_rounded,
      route: '/home',
    ),
    _NavItem(
      label: "To-Do's",
      icon: Icons.checklist_outlined,
      activeIcon: Icons.checklist_rounded,
      route: '/todos',
    ),
    _NavItem(
      label: 'Circle',
      icon: Icons.people_outline_rounded,
      activeIcon: Icons.people_rounded,
      route: '/circle',
    ),
    _NavItem(
      label: 'Planner',
      icon: Icons.calendar_today_outlined,
      activeIcon: Icons.calendar_today_rounded,
      route: '/planner',
    ),
    _NavItem(
      label: 'Finance',
      icon: Icons.account_balance_wallet_outlined,
      activeIcon: Icons.account_balance_wallet_rounded,
      route: '/money',
    ),
    _NavItem(
      label: 'Reminders',
      icon: Icons.notifications_outlined,
      activeIcon: Icons.notifications_rounded,
      route: '/reminders',
    ),
  ];

  void _onTap(BuildContext context, int index) {
    if (index == currentIndex) return;
    context.go(_items[index].route);
  }

  @override
  Widget build(BuildContext context) {
    final keyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 0;
    return PopScope<void>(
      // The tab routes use context.go(), so they do not create a browser/
      // Navigator history entry. Intercept back on non-home tabs and return
      // to Home; allow the platform to exit when Home is already active.
      canPop: currentIndex == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && currentIndex != 0) {
          context.go('/home');
        }
      },
      child: Scaffold(
        backgroundColor: AppColors.background,
        resizeToAvoidBottomInset: true,
        body: child,
        // Let the current screen use the space reclaimed by the keyboard.
        // Keeping the fixed bottom bar here caused a large empty band above
        // the keyboard on search and other text-entry screens.
        bottomNavigationBar: keyboardOpen
            ? null
            : _DimiBottomNav(
                currentIndex: currentIndex,
                onTap: (i) => _onTap(context, i),
              ),
      ),
    );
  }
}

// ── Custom bottom nav ─────────────────────────────────────────────────────────

const _kOrange = AppColors.accent;

class _DimiBottomNav extends StatefulWidget {
  const _DimiBottomNav({required this.currentIndex, required this.onTap});
  final int currentIndex;
  final ValueChanged<int> onTap;
  @override
  State<_DimiBottomNav> createState() => _DimiBottomNavState();
}

class _DimiBottomNavState extends State<_DimiBottomNav>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late Animation<double> _slideAnim;
  int _prev = 0;

  @override
  void initState() {
    super.initState();
    _prev = widget.currentIndex;
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 200),
    );
    _slideAnim = Tween<double>(
      begin: widget.currentIndex.toDouble(),
      end: widget.currentIndex.toDouble(),
    ).animate(CurvedAnimation(parent: _ctrl, curve: Curves.easeOut));
  }

  @override
  void didUpdateWidget(_DimiBottomNav old) {
    super.didUpdateWidget(old);
    if (old.currentIndex != widget.currentIndex) {
      _slideAnim = Tween<double>(
        begin: _prev.toDouble(),
        end: widget.currentIndex.toDouble(),
      ).animate(CurvedAnimation(parent: _ctrl, curve: Curves.easeOut));
      _prev = widget.currentIndex;
      _ctrl.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final count = AppScaffold._items.length;
    final screenW = MediaQuery.of(context).size.width;
    final tileW = screenW / count;

    return ClipRRect(
      borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
        child: Container(
          decoration: BoxDecoration(
            color: const Color(0xFFFEFCF8).withValues(alpha: 0.92),
            borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
            border: Border(
              top: BorderSide(
                color: Colors.white.withValues(alpha: 0.80),
                width: 1.0,
              ),
            ),
            boxShadow: [
              BoxShadow(
                color: _kOrange.withValues(alpha: 0.10),
                blurRadius: 28,
                spreadRadius: 0,
                offset: const Offset(0, -6),
              ),
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.07),
                blurRadius: 10,
                spreadRadius: 0,
                offset: const Offset(0, -2),
              ),
            ],
          ),
          child: SafeArea(
            top: false,
            child: SizedBox(
              height: 72,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  // Sliding circle indicator
                  AnimatedBuilder(
                    animation: _slideAnim,
                    builder: (_, __) {
                      final centerX = _slideAnim.value * tileW + (tileW / 2);
                      return Positioned(
                        top: 8,
                        left: centerX - 24,
                        child: Container(
                          width: 48,
                          height: 48,
                          decoration: BoxDecoration(
                            gradient: const LinearGradient(
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                              colors: [
                                Color(0xFFFFC947),
                                Color(0xFFF5A623),
                              ],
                            ),
                            shape: BoxShape.circle,
                            boxShadow: [
                              BoxShadow(
                                color: _kOrange.withValues(alpha: 0.45),
                                blurRadius: 16,
                                spreadRadius: 0,
                                offset: const Offset(0, 4),
                              ),
                              BoxShadow(
                                color: _kOrange.withValues(alpha: 0.20),
                                blurRadius: 6,
                                spreadRadius: 2,
                                offset: const Offset(0, 1),
                              ),
                            ],
                          ),
                          child: Container(
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              gradient: LinearGradient(
                                begin: Alignment.topLeft,
                                end: Alignment.center,
                                colors: [
                                  Colors.white.withValues(alpha: 0.28),
                                  Colors.transparent,
                                ],
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                  // Navigation tiles
                  Row(
                    children: List.generate(
                      count,
                      (i) => _NavTile(
                        item: AppScaffold._items[i],
                        isActive: i == widget.currentIndex,
                        onTap: () => widget.onTap(i),
                      ),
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

class _NavTile extends StatelessWidget {
  const _NavTile({
    required this.item,
    required this.isActive,
    required this.onTap,
  });

  final _NavItem item;
  final bool isActive;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            SizedBox(
              width: 48,
              height: 48,
              child: Center(
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 200),
                  switchInCurve: Curves.easeOut,
                  switchOutCurve: Curves.easeIn,
                  transitionBuilder: (child, anim) => FadeTransition(
                    opacity: anim,
                    child: ScaleTransition(scale: anim, child: child),
                  ),
                  child: Icon(
                    isActive ? item.activeIcon : item.icon,
                    key: ValueKey(isActive),
                    size: 24,
                    color: isActive ? Colors.white : AppColors.textSecondary,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 2),
            AnimatedDefaultTextStyle(
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOut,
              style: TextStyle(
                fontFamily: 'Poppins',
                fontSize: 10,
                fontWeight: isActive ? FontWeight.w600 : FontWeight.w400,
                color: isActive ? _kOrange : AppColors.textSecondary,
              ),
              child: Text(item.label),
            ),
          ],
        ),
      ),
    );
  }
}

class _NavItem {
  const _NavItem({
    required this.label,
    required this.icon,
    required this.activeIcon,
    required this.route,
  });

  final String label;
  final IconData icon;
  final IconData activeIcon;
  final String route;
}
