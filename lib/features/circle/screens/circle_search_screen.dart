import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../theme/app_theme.dart';
import '../data/circle_repository.dart';
import '../providers.dart';

class CircleSearchScreen extends ConsumerStatefulWidget {
  const CircleSearchScreen({super.key});

  @override
  ConsumerState<CircleSearchScreen> createState() => _CircleSearchScreenState();
}

class _CircleSearchScreenState extends ConsumerState<CircleSearchScreen> {
  final _searchCtrl = TextEditingController();
  final _focus = FocusNode();
  bool _searching = false;
  List<Map<String, dynamic>> _results = const [];
  String? _error;
  Timer? _debounce;
  int _gen = 0;
  Map<String, bool> _loadingMap = {};

  CircleRepository get _repo => ref.read(circleRepositoryProvider);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _focus.requestFocus());
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onChanged(String val) {
    _debounce?.cancel();
    // Invalidate an in-flight response immediately, including when the user
    // clears the field or drops below the minimum query length.
    _gen++;
    final q = val.trim().replaceFirst(RegExp(r'^@'), '').toLowerCase();
    if (q.length < 4) {
      setState(() {
        _searching = false;
        _results = const [];
        _error = null;
      });
      return;
    }
    setState(() {
      _searching = true;
      _results = const [];
      _error = null;
    });
    _debounce = Timer(const Duration(milliseconds: 180), () => _search(q));
  }

  Future<void> _search(String q) async {
    final gen = ++_gen;
    setState(() {
      _searching = true;
      _error = null;
    });
    try {
      final rows = await _repo.search(q);
      if (!mounted || gen != _gen) return;
      setState(() => _results = rows);
    } catch (e) {
      if (!mounted || gen != _gen) return;
      setState(() => _error = e.toString());
    } finally {
      if (mounted && gen == _gen) setState(() => _searching = false);
    }
  }

  Future<void> _act(Map<String, dynamic> user) async {
    final target = user['user_id'] as String;
    final state = user['circle_state'] as String? ?? 'add';
    setState(() => _loadingMap = {..._loadingMap, target: true});
    try {
      switch (state) {
        case 'add':
          await _repo.sendRequest(target);
        case 'received':
          final reqs = await _repo.requests(sent: false);
          final req = reqs.firstWhere(
            (r) => (r['user_id'] ?? r['other_user_id']) == target,
            orElse: () => const {},
          );
          final id = req['id'] as String?;
          if (id != null) await _repo.decideRequest(id, accept: true);
        case 'requested':
          final reqs = await _repo.requests(sent: true);
          final req = reqs.firstWhere(
            (r) => (r['user_id'] ?? r['other_user_id']) == target,
            orElse: () => const {},
          );
          final id = req['id'] as String?;
          if (id != null) await _repo.cancelRequest(id);
        case 'friend':
          await _repo.removeFriend(target);
      }
      final q = _searchCtrl.text
          .trim()
          .replaceFirst(RegExp(r'^@'), '')
          .toLowerCase();
      if (q.length >= 4) await _search(q);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) {
        setState(() {
          final m = Map<String, bool>.from(_loadingMap);
          m.remove(target);
          _loadingMap = m;
        });
      }
    }
  }

  Future<void> _openProfile(Map<String, dynamic> user) async {
    await context.push('/circle/profile', extra: user);
    if (!mounted) return;
    final q = _searchCtrl.text
        .trim()
        .replaceFirst(RegExp(r'^@'), '')
        .toLowerCase();
    if (q.length >= 4) await _search(q);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ── Header ──────────────────────────────────────────────────
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 16, 0),
              child: Row(
                children: [
                  IconButton(
                    icon: const Icon(
                      Icons.arrow_back_rounded,
                      color: AppColors.textPrimary,
                    ),
                    onPressed: () => context.pop(),
                  ),
                  const Expanded(
                    child: Text(
                      'Search in Circle',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),

            // ── Search field ─────────────────────────────────────────────
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: TextField(
                controller: _searchCtrl,
                focusNode: _focus,
                onChanged: _onChanged,
                decoration: InputDecoration(
                  hintText: '@username (4–24 characters)',
                  prefixIcon: const Icon(
                    Icons.search_rounded,
                    color: AppColors.textSecondary,
                  ),
                  suffixIcon: _searchCtrl.text.isNotEmpty
                      ? IconButton(
                          icon: const Icon(
                            Icons.close_rounded,
                            color: AppColors.textSecondary,
                            size: 18,
                          ),
                          onPressed: () {
                            _searchCtrl.clear();
                            _onChanged('');
                          },
                        )
                      : null,
                  filled: true,
                  fillColor: AppColors.surface,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 14,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(16),
                    borderSide: const BorderSide(color: AppColors.divider),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(16),
                    borderSide: const BorderSide(color: AppColors.divider),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(16),
                    borderSide: const BorderSide(
                      color: AppColors.accent,
                      width: 2,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),

            if (_error != null)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 4,
                ),
                child: Text(
                  _error!,
                  style: const TextStyle(fontSize: 13, color: AppColors.danger),
                ),
              ),

            // ── Results ──────────────────────────────────────────────────
            Expanded(
              child: _searching
                  ? const Center(
                      child: CircularProgressIndicator(
                        color: AppColors.accent,
                        strokeWidth: 2.5,
                      ),
                    )
                  : _results.isEmpty
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.person_search_rounded,
                            size: 48,
                            color: AppColors.textSecondary.withValues(
                              alpha: .4,
                            ),
                          ),
                          const SizedBox(height: 12),
                          Text(
                            _searchCtrl.text
                                        .trim()
                                        .replaceFirst(RegExp(r'^@'), '')
                                        .length <
                                    4
                                ? 'Type at least 4 username characters\nto search Circle'
                                : 'No users found',
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 15,
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                      itemCount: _results.length,
                      separatorBuilder: (_, sep) =>
                          const Divider(height: 1, indent: 60),
                      itemBuilder: (ctx, i) {
                        final user = _results[i];
                        final target = user['user_id'] as String? ?? '';
                        final state = user['circle_state'] as String? ?? 'add';
                        final loading = _loadingMap[target] ?? false;
                        return _UserTile(
                          user: user,
                          state: state,
                          loading: loading,
                          onAct: loading ? null : () => _act(user),
                          onProfileTap: () => _openProfile(user),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

// ── User Tile ─────────────────────────────────────────────────────────────────

class _UserTile extends StatelessWidget {
  const _UserTile({
    required this.user,
    required this.state,
    required this.loading,
    this.onAct,
    this.onProfileTap,
  });
  final Map<String, dynamic> user;
  final String state;
  final bool loading;
  final VoidCallback? onAct;
  final VoidCallback? onProfileTap;

  @override
  Widget build(BuildContext context) {
    final avatarUrl = user['avatar_url'] as String?;
    final username = user['username'] as String? ?? '';
    final displayName = user['display_name'] as String? ?? '';

    // Button properties
    final Color btnBg;
    final Color btnBorder;
    final Widget btnChild;

    switch (state) {
      case 'friend':
        btnBg = AppColors.success.withValues(alpha: .1);
        btnBorder = AppColors.success.withValues(alpha: .4);
        btnChild = Row(
          mainAxisSize: MainAxisSize.min,
          children: const [
            Icon(Icons.check_rounded, size: 14, color: AppColors.success),
            SizedBox(width: 4),
            Text(
              'In Circle',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: AppColors.success,
              ),
            ),
          ],
        );
      case 'requested':
        btnBg = AppColors.background;
        btnBorder = AppColors.divider;
        btnChild = const Text(
          'Request Sent',
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: AppColors.textSecondary,
          ),
        );
      case 'received':
        btnBg = AppColors.success.withValues(alpha: .1);
        btnBorder = AppColors.success.withValues(alpha: .4);
        btnChild = const Text(
          'Accept',
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: AppColors.success,
          ),
        );
      default:
        btnBg = AppColors.success.withValues(alpha: .1);
        btnBorder = AppColors.success.withValues(alpha: .4);
        btnChild = Row(
          mainAxisSize: MainAxisSize.min,
          children: const [
            Icon(
              Icons.person_add_alt_1_rounded,
              size: 14,
              color: AppColors.success,
            ),
            SizedBox(width: 4),
            Text(
              'Add to Circle',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: AppColors.success,
              ),
            ),
          ],
        );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          // Tappable avatar
          GestureDetector(
            onTap: onProfileTap,
            child: CircleAvatar(
              radius: 22,
              backgroundColor: AppColors.accentSoft,
              backgroundImage: (avatarUrl != null && avatarUrl.isNotEmpty)
                  ? NetworkImage(avatarUrl)
                  : null,
              child: (avatarUrl == null || avatarUrl.isEmpty)
                  ? const Icon(
                      Icons.person_rounded,
                      size: 22,
                      color: AppColors.accent,
                    )
                  : null,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: GestureDetector(
              onTap: onProfileTap,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '@$username',
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  if (displayName.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      displayName,
                      style: const TextStyle(
                        fontSize: 13,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(width: 8),
          // Action button — always rendered, tappable only when onAct != null
          if (loading)
            const SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: AppColors.accent,
              ),
            )
          else
            Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: onAct,
                borderRadius: BorderRadius.circular(20),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: btnBg,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: btnBorder),
                  ),
                  child: btnChild,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
