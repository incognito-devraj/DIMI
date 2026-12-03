import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../theme/app_theme.dart';
import '../../../widgets/dimi_action_dialog.dart';
import '../data/circle_repository.dart';
import '../providers.dart';
import '../widgets/circle_social_links.dart';

/// A privacy-aware profile opened from a search result.
class CircleOtherProfileScreen extends ConsumerStatefulWidget {
  const CircleOtherProfileScreen({super.key, required this.profile});
  final Map<String, dynamic> profile;

  @override
  ConsumerState<CircleOtherProfileScreen> createState() =>
      _CircleOtherProfileScreenState();
}

class _CircleOtherProfileScreenState
    extends ConsumerState<CircleOtherProfileScreen> {
  bool _busy = false;
  late String _circleState;
  late Future<Map<String, dynamic>?> _profileFuture;
  late Future<int> _streakFuture;

  @override
  void initState() {
    super.initState();
    _circleState = widget.profile['circle_state'] as String? ?? 'add';
    _profileFuture = _loadProfile();
    _streakFuture = _loadStreak();
  }

  Future<Map<String, dynamic>?> _loadProfile() {
    final id = widget.profile['user_id']?.toString() ?? '';
    return id.isEmpty
        ? Future.value(null)
        : ref.read(circleRepositoryProvider).profile(id);
  }

  Future<int> _loadStreak() async {
    final id = widget.profile['user_id']?.toString() ?? '';
    if (id.isEmpty) return 0;
    final summaries = await ref
        .read(circleRepositoryProvider)
        .profileSummaries(id);
    for (final summary in summaries) {
      final streak = summary['streak_days'];
      if (streak is int) return streak;
      if (streak is num) return streak.toInt();
    }
    return 0;
  }

  Future<void> _act() async {
    if (_busy) return;
    final repo = ref.read(circleRepositoryProvider);
    final id = widget.profile['user_id']?.toString() ?? '';
    if (id.isEmpty) return;
    if (_circleState == 'friend') {
      final confirmed =
          await showDimiActionDialog<bool>(
            context,
            title: 'Remove from Circle?',
            message: 'They will no longer appear in your Circle feed.',
            actions: const [
              DimiDialogAction(label: 'Cancel', value: false),
              DimiDialogAction(
                label: 'Remove',
                value: true,
                primary: true,
                destructive: true,
              ),
            ],
          ) ??
          false;
      if (!confirmed || !mounted) return;
    }
    setState(() => _busy = true);
    try {
      final state = _circleState;
      if (state == 'add') {
        await repo.sendRequest(id);
      } else if (state == 'received' || state == 'requested') {
        final requests = await repo.requests(sent: state == 'requested');
        final req = requests.firstWhere(
          (r) => (r['other_user_id'] ?? r['user_id']) == id,
          orElse: () => const {},
        );
        final requestId = req['id']?.toString();
        if (requestId == null) {
          throw const CircleException(
            'This request is no longer available. Refresh and try again.',
          );
        }
        if (state == 'received') {
          await repo.decideRequest(requestId, accept: true);
        } else {
          await repo.cancelRequest(requestId);
        }
      } else {
        await repo.removeFriend(id);
      }
      ref.invalidate(circleFriendsProvider);
      ref.invalidate(circleRequestsProvider(false));
      ref.invalidate(circleRequestsProvider(true));
      if (mounted) {
        setState(() {
          _circleState = switch (state) {
            'add' => 'requested',
            'received' => 'friend',
            'requested' => 'add',
            _ => 'add',
          };
        });
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.toString())));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final row = widget.profile;
    final username = row['username']?.toString() ?? '';
    final displayName = row['display_name']?.toString() ?? '';
    final avatar = row['avatar_url']?.toString();
    final state = _circleState;
    final action = switch (state) {
      'friend' => 'Remove from Circle',
      'requested' => 'Cancel request',
      'received' => 'Accept request',
      _ => 'Add to Circle',
    };
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.background,
        title: const Text('Profile'),
        leading: IconButton(
          onPressed: () => context.pop(),
          icon: const Icon(Icons.arrow_back_rounded),
        ),
      ),
      body: FutureBuilder<Map<String, dynamic>?>(
        future: _profileFuture,
        builder: (context, snapshot) {
          final profile = snapshot.data ?? row;
          final canSeeStreak =
              profile['share_streak'] == true || profile['share_streak'] == 1;
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 24, 24, 16),
              child: Column(
                children: [
                  CircleAvatar(
                    radius: 48,
                    backgroundColor: AppColors.accentSoft,
                    backgroundImage: avatar == null || avatar.isEmpty
                        ? null
                        : NetworkImage(avatar),
                    child: avatar == null || avatar.isEmpty
                        ? const Icon(
                            Icons.person_rounded,
                            size: 46,
                            color: AppColors.accent,
                          )
                        : null,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    displayName.isEmpty ? '@$username' : displayName,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    '@$username',
                    style: const TextStyle(color: AppColors.textSecondary),
                  ),
                  const SizedBox(height: 22),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    decoration: BoxDecoration(
                      color: AppColors.surface,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: AppColors.divider),
                    ),
                    child: Column(
                      children: [
                        const Icon(
                          Icons.local_fire_department_rounded,
                          color: AppColors.accent,
                          size: 27,
                        ),
                        const SizedBox(height: 4),
                        if (!canSeeStreak)
                          const Text(
                            'Streak is private',
                            style: TextStyle(color: AppColors.textSecondary),
                          )
                        else
                          FutureBuilder<int>(
                            future: _streakFuture,
                            builder: (context, streakSnapshot) => Text(
                              '${streakSnapshot.data ?? 0} day${streakSnapshot.data == 1 ? '' : 's'}',
                              style: const TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        const Text(
                          'Current streak',
                          style: TextStyle(color: AppColors.textSecondary),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                  CircleSocialLinks(
                    profile: profile,
                    center: true,
                    showConnectionTick: false,
                    showLabels: false,
                  ),
                  const Spacer(),
                  if (snapshot.hasError)
                    const Padding(
                      padding: EdgeInsets.only(bottom: 12),
                      child: Text(
                        'Profile details are temporarily unavailable.',
                        style: TextStyle(color: AppColors.textSecondary),
                      ),
                    ),
                  if (state == 'friend')
                    FilledButton.icon(
                      onPressed: _busy ? null : _act,
                      icon: _busy
                          ? const SizedBox(
                              width: 15,
                              height: 15,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.person_remove_outlined, size: 17),
                      label: const Text('Remove from Circle'),
                      style: FilledButton.styleFrom(
                        backgroundColor: AppColors.danger,
                        foregroundColor: Colors.white,
                        minimumSize: const Size.fromHeight(48),
                        visualDensity: VisualDensity.compact,
                      ),
                    )
                  else
                    FilledButton(
                      onPressed: _busy ? null : _act,
                      style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(48),
                        backgroundColor: state == 'received'
                            ? AppColors.success
                            : state == 'requested'
                            ? AppColors.textSecondary
                            : AppColors.success,
                        foregroundColor: Colors.white,
                      ),
                      child: _busy
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : Text(action),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
