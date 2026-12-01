import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../theme/app_theme.dart';
import '../providers.dart';
import '../widgets/circle_social_links.dart';

/// Settings and public-facing profile details for the active Circle account.
class CircleProfileScreen extends ConsumerWidget {
  const CircleProfileScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final repo = ref.read(circleRepositoryProvider);
    final asyncProfile = ref.watch(circleMyProfileProvider);
    final profile = <String, dynamic>{
      ...repo.signedInFeedProfile(),
      ...?asyncProfile.valueOrNull,
    };
    // Google auth metadata is the source of truth for the read-only photo.
    final googleProfile = repo.signedInFeedProfile();
    final avatar = googleProfile['avatar_url']?.toString();
    final friends = ref.watch(circleFriendsProvider);
    final streak = ref.watch(circleCurrentStreakProvider);

    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        bottom: false,
        child: ScrollConfiguration(
          behavior: const MaterialScrollBehavior().copyWith(overscroll: false),
          child: CustomScrollView(
            physics: const ClampingScrollPhysics(),
            slivers: [
              SliverToBoxAdapter(
                child: Column(
                  children: [
                    _CircleHeader(onBack: () => context.pop()),
                    _IdentityHero(
                      avatarUrl: avatar,
                      displayName: profile['display_name']?.toString() ?? '',
                      username: profile['username']?.toString() ?? '',
                      onEditUsername: () =>
                          _showUsernameEditor(context, ref, profile),
                    ),
                  ],
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
                sliver: SliverList.list(
                  children: [
                    _StatisticsCard(
                      memberCount: friends.valueOrNull?.length,
                      streak: streak,
                    ),
                    const SizedBox(height: 8),
                    _ProfileActionCard(
                      icon: Icons.person_outline_rounded,
                      title: 'Personal Info',
                      subtitle: 'Edit your display name',
                      onTap: () => _showPersonalInfo(context, ref, profile),
                    ),
                    const SizedBox(height: 8),
                    _SocialsCard(
                      profile: profile,
                      onTap: (platform) =>
                          _showSocialEditor(context, ref, profile, platform),
                    ),
                    const SizedBox(height: 8),
                    _ProfileActionCard(
                      icon: Icons.tune_rounded,
                      title: 'Circle Settings',
                      subtitle: 'Choose what friends can see',
                      onTap: () => _showCircleSettings(context, ref, profile),
                    ),
                    const SizedBox(height: 12),
                    if (asyncProfile.hasError)
                      const Padding(
                        padding: EdgeInsets.only(top: 12),
                        child: Text(
                          'Showing saved profile details. They will sync when youâ€™re online.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: AppColors.textSecondary,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    if (asyncProfile.isLoading && profile.isEmpty)
                      const Padding(
                        padding: EdgeInsets.only(top: 16),
                        child: LinearProgressIndicator(color: AppColors.accent),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CircleHeader extends StatelessWidget {
  const _CircleHeader({required this.onBack});
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 2, 16, 0),
    child: SizedBox(
      height: 48,
      child: Row(
        children: [
          IconButton(
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints.tightFor(width: 44, height: 44),
            onPressed: onBack,
            icon: const Icon(Icons.arrow_back_rounded),
            tooltip: 'Back',
          ),
          const SizedBox(width: 2),
          const Text(
            'Circle Profile',
            style: TextStyle(
              fontSize: 21,
              fontWeight: FontWeight.w700,
              color: AppColors.textPrimary,
            ),
          ),
        ],
      ),
    ),
  );
}

class _IdentityHero extends StatelessWidget {
  const _IdentityHero({
    required this.avatarUrl,
    required this.displayName,
    required this.username,
    required this.onEditUsername,
  });

  final String? avatarUrl;
  final String displayName;
  final String username;
  final VoidCallback onEditUsername;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: double.infinity,
    child: Stack(
      alignment: Alignment.topCenter,
      children: [
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          height: 130,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Image.asset(
                'assets/illustrations/circle_profile_hero.jpg',
                fit: BoxFit.cover,
                alignment: Alignment.center,
              ),
              const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.center,
                    end: Alignment.bottomCenter,
                    colors: [Colors.transparent, AppColors.background],
                    stops: [0.48, 1],
                  ),
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 40, 20, 8),
          child: Column(
            children: [
              Container(
                padding: const EdgeInsets.all(5),
                decoration: const BoxDecoration(
                  color: AppColors.surface,
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(
                      color: Color(0x16000000),
                      blurRadius: 14,
                      offset: Offset(0, 5),
                    ),
                  ],
                ),
                child: CircleAvatar(
                  radius: 44,
                  backgroundColor: AppColors.accentSoft,
                  backgroundImage: avatarUrl == null || avatarUrl!.isEmpty
                      ? null
                      : NetworkImage(avatarUrl!),
                  child: avatarUrl == null || avatarUrl!.isEmpty
                      ? const Icon(
                          Icons.person_rounded,
                          size: 48,
                          color: AppColors.accent,
                        )
                      : null,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                displayName.isEmpty ? username : displayName,
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 3),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      '@$username',
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: onEditUsername,
                    tooltip: 'Edit Circle username',
                    visualDensity: VisualDensity.compact,
                    constraints: const BoxConstraints.tightFor(
                      width: 34,
                      height: 34,
                    ),
                    icon: const Icon(Icons.edit_rounded, size: 16),
                    color: AppColors.textSecondary,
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

class _StatisticsCard extends StatelessWidget {
  const _StatisticsCard({required this.memberCount, required this.streak});
  final int? memberCount;
  final int streak;

  @override
  Widget build(BuildContext context) => _Card(
    child: Row(
      children: [
        Expanded(
          child: _Stat(
            icon: Icons.groups_rounded,
            value: memberCount == null ? '-- members' : '$memberCount members',
            label: 'in Circle',
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: Container(width: 1, height: 52, color: AppColors.divider),
        ),
        Expanded(
          child: _Stat(
            icon: Icons.local_fire_department_rounded,
            value: '$streak days',
            label: 'Current streak',
            iconColor: const Color(0xFFFF6B35),
          ),
        ),
      ],
    ),
  );
}

class _Stat extends StatelessWidget {
  const _Stat({
    required this.icon,
    required this.value,
    required this.label,
    this.iconColor = AppColors.accent,
  });
  final IconData icon;
  final String value;
  final String label;
  final Color iconColor;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Container(
        width: 50,
        height: 50,
        decoration: const BoxDecoration(
          color: AppColors.accentSoft,
          shape: BoxShape.circle,
        ),
        child: Icon(icon, color: iconColor),
      ),
      const SizedBox(width: 8),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: AppColors.textPrimary,
              ),
            ),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 11,
                color: AppColors.textSecondary,
              ),
            ),
          ],
        ),
      ),
    ],
  );
}

class _SocialsCard extends StatelessWidget {
  const _SocialsCard({required this.profile, required this.onTap});
  final Map<String, dynamic> profile;
  final ValueChanged<CircleSocialPlatform> onTap;

  @override
  Widget build(BuildContext context) => _Card(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _SectionTitle(
          icon: Icons.link_rounded,
          title: 'Socials',
          subtitle: 'Connect your verified accounts (shown in Circle)',
        ),
        const SizedBox(height: 14),
        Center(
          child: CircleSocialLinks(
            profile: profile,
            showUnconnected: true,
            onPlatformTap: onTap,
          ),
        ),
      ],
    ),
  );
}

class _ProfileActionCard extends StatelessWidget {
  const _ProfileActionCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => _Card(
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(20),
      child: Row(
        children: [
          _RoundIcon(icon: icon),
          const SizedBox(width: 13),
          Expanded(
            child: _SectionTitle(title: title, subtitle: subtitle),
          ),
          const Icon(
            Icons.chevron_right_rounded,
            color: AppColors.textSecondary,
          ),
        ],
      ),
    ),
  );
}

class _Card extends StatelessWidget {
  const _Card({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(20),
      border: Border.all(color: AppColors.divider.withValues(alpha: .7)),
      boxShadow: const [
        BoxShadow(
          color: Color(0x08000000),
          blurRadius: 12,
          offset: Offset(0, 3),
        ),
      ],
    ),
    child: child,
  );
}

class _RoundIcon extends StatelessWidget {
  const _RoundIcon({required this.icon});
  final IconData icon;

  @override
  Widget build(BuildContext context) => Container(
    width: 44,
    height: 44,
    decoration: const BoxDecoration(
      color: AppColors.accentSoft,
      shape: BoxShape.circle,
    ),
    child: Icon(icon, color: AppColors.accent, size: 22),
  );
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle({this.icon, required this.title, required this.subtitle});
  final IconData? icon;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      if (icon != null) ...[_RoundIcon(icon: icon!), const SizedBox(width: 12)],
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              subtitle,
              style: const TextStyle(
                fontSize: 12,
                color: AppColors.textSecondary,
              ),
            ),
          ],
        ),
      ),
    ],
  );
}

Future<void> _showPersonalInfo(
  BuildContext context,
  WidgetRef ref,
  Map<String, dynamic> current,
) async {
  final displayName = TextEditingController(
    text: current['display_name']?.toString() ?? '',
  );
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (sheetContext) => _EditSheet(
      title: 'Personal Info',
      onSave: () async {
        final name = displayName.text.trim();
        if (name.isEmpty) {
          throw const FormatException('Enter a display name.');
        }
        await _saveProfile(ref, current, {'display_name': name});
      },
      children: [_InputField(label: 'Display name', controller: displayName)],
    ),
  );
  displayName.dispose();
}

Future<void> _showUsernameEditor(
  BuildContext context,
  WidgetRef ref,
  Map<String, dynamic> current,
) async {
  final username = TextEditingController(
    text: current['username']?.toString() ?? '',
  );
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (sheetContext) => _EditSheet(
      title: 'Circle username',
      onSave: () async {
        final handle = username.text
            .trim()
            .replaceFirst(RegExp(r'^@'), '')
            .toLowerCase();
        if (!RegExp(r'^[a-z0-9._]{4,24}$').hasMatch(handle)) {
          throw const FormatException(
            'Use 4–24 lowercase letters, numbers, dots, or underscores.',
          );
        }
        if (handle != current['username']?.toString()) {
          final available = await ref
              .read(circleRepositoryProvider)
              .usernameAvailable(handle);
          if (available == false) {
            throw const FormatException(
              'That username is already taken. Choose another.',
            );
          }
        }
        await _saveProfile(ref, current, {'username': handle});
      },
      children: [
        _InputField(label: 'Username', controller: username, prefixText: '@'),
        const SizedBox(height: 8),
        const Text(
          'Your username is unique and is used to find you in Circle.',
          style: TextStyle(fontSize: 12, color: AppColors.textSecondary),
        ),
      ],
    ),
  );
  username.dispose();
}

Future<void> _showSocialEditor(
  BuildContext context,
  WidgetRef ref,
  Map<String, dynamic> current,
  CircleSocialPlatform platform,
) async {
  final controller = TextEditingController(
    text: current[platform.idKey]?.toString() ?? '',
  );
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (sheetContext) => _EditSheet(
      title: platform.label,
      saveLabel: 'Save account',
      onSave: () async {
        final normalized = platform.normalize(controller.text);
        if (normalized == null) {
          throw FormatException(_validationMessage(platform));
        }
        final url = platform.generatedUrl(normalized);
        if (url == null) throw FormatException(_validationMessage(platform));
        await _saveProfile(ref, current, {
          platform.idKey: normalized,
          platform.urlKey: url,
          'social_profile_updated': true,
        });
      },
      onDisconnect: platform.hasValidSavedPair(current)
          ? () async => _saveProfile(ref, current, {
              platform.idKey: '',
              platform.urlKey: '',
              'social_profile_updated': true,
            })
          : null,
      children: [
        _InputField(
          label: platform.label,
          hint: platform.hint,
          controller: controller,
          autofocus: true,
          keyboardType: platform == CircleSocialPlatform.whatsapp
              ? TextInputType.phone
              : TextInputType.url,
        ),
        const SizedBox(height: 8),
        Text(
          platform == CircleSocialPlatform.youtube
              ? 'Only a valid YouTube channel URL is accepted.'
              : 'Weâ€™ll create and store the official ${platform.label} link.',
          style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
        ),
      ],
    ),
  );
  controller.dispose();
}

String _validationMessage(CircleSocialPlatform platform) => switch (platform) {
  CircleSocialPlatform.whatsapp =>
    'Enter a phone number with a + country code (8â€“15 digits).',
  CircleSocialPlatform.instagram =>
    'Enter a valid Instagram username (letters, numbers, dots or underscores).',
  CircleSocialPlatform.linkedin =>
    'Enter a valid LinkedIn profile username or ID.',
  CircleSocialPlatform.github => 'Enter a valid GitHub username.',
  CircleSocialPlatform.youtube => 'Enter a valid HTTPS YouTube channel URL.',
};

Future<void> _showCircleSettings(
  BuildContext context,
  WidgetRef ref,
  Map<String, dynamic> current,
) async {
  bool enabled(String key) => current[key] == true || current[key] == 1;
  var streak = enabled('share_streak');
  var heatmap = enabled('share_heatmap');
  var planner = enabled('share_planner');
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (sheetContext) => StatefulBuilder(
      builder: (context, setState) => _EditSheet(
        title: 'Circle Settings',
        saveLabel: 'Save preferences',
        onSave: () async {
          await _saveProfile(ref, current, {
            'share_progress': false,
            'share_streak': streak,
            'share_heatmap': heatmap,
            'share_planner': planner,
          });
          if (streak || heatmap) {
            await ref
                .read(circleRepositoryProvider)
                .publishLocalSummaryIfEnabled(force: true);
          }
        },
        children: [
          _PreferenceToggle(
            title: 'Streak',
            subtitle: 'Share consecutive fully completed planner days',
            value: streak,
            onChanged: (value) => setState(() => streak = value),
          ),
          _PreferenceToggle(
            title: 'Activity heatmap',
            subtitle: 'Share your yearly activity grid',
            value: heatmap,
            onChanged: (value) => setState(() => heatmap = value),
          ),
          _PreferenceToggle(
            title: 'Planner events',
            subtitle: 'Share todayâ€™s planner events with Circle friends',
            value: planner,
            onChanged: (value) => setState(() => planner = value),
          ),
        ],
      ),
    ),
  );
}

Future<void> _saveProfile(
  WidgetRef ref,
  Map<String, dynamic> fallback,
  Map<String, dynamic> changes,
) async {
  final repo = ref.read(circleRepositoryProvider);
  final latest = await repo.myProfile();
  final merged = <String, dynamic>{
    ...repo.signedInFeedProfile(),
    ...fallback,
    ...?latest,
    ...changes,
    'x_url': '',
    'other_social_label': '',
    'other_social_url': '',
  };
  await repo.saveProfile(merged);
  ref.invalidate(circleMyProfileProvider);
  ref.invalidate(circleFriendsProvider);
}

class _EditSheet extends StatefulWidget {
  const _EditSheet({
    required this.title,
    required this.onSave,
    required this.children,
    this.saveLabel = 'Save',
    this.onDisconnect,
  });
  final String title;
  final String saveLabel;
  final Future<void> Function() onSave;
  final Future<void> Function()? onDisconnect;
  final List<Widget> children;

  @override
  State<_EditSheet> createState() => _EditSheetState();
}

class _EditSheetState extends State<_EditSheet> {
  bool busy = false;
  String? error;

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await action();
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        setState(
          () => error = e.toString().replaceFirst('FormatException: ', ''),
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    child: Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * .82,
      ),
      decoration: const BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
      ),
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          20,
          18,
          20,
          MediaQuery.viewInsetsOf(context).bottom + 20,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Center(
              child: Container(
                width: 38,
                height: 4,
                decoration: BoxDecoration(
                  color: AppColors.divider,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
            ),
            const SizedBox(height: 18),
            Text(
              widget.title,
              style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 16),
            ...widget.children,
            if (error != null) ...[
              const SizedBox(height: 10),
              Text(
                error!,
                style: const TextStyle(color: AppColors.danger, fontSize: 13),
              ),
            ],
            const SizedBox(height: 18),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: busy ? null : () => _run(widget.onSave),
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.accent,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(15),
                  ),
                ),
                child: busy
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : Text(widget.saveLabel),
              ),
            ),
            if (widget.onDisconnect != null) ...[
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: TextButton(
                  onPressed: busy ? null : () => _run(widget.onDisconnect!),
                  child: const Text(
                    'Disconnect account',
                    style: TextStyle(color: AppColors.danger),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    ),
  );
}

class _InputField extends StatelessWidget {
  const _InputField({
    required this.label,
    required this.controller,
    this.hint,
    this.prefixText,
    this.keyboardType,
    this.autofocus = false,
  });
  final String label;
  final String? hint;
  final String? prefixText;
  final TextInputType? keyboardType;
  final bool autofocus;
  final TextEditingController controller;

  @override
  Widget build(BuildContext context) => TextField(
    controller: controller,
    keyboardType: keyboardType,
    autofocus: autofocus,
    autocorrect: false,
    decoration: InputDecoration(
      labelText: label,
      hintText: hint,
      prefixText: prefixText,
      filled: true,
      fillColor: AppColors.background,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide.none,
      ),
    ),
  );
}

class _PreferenceToggle extends StatelessWidget {
  const _PreferenceToggle({
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => SwitchListTile.adaptive(
    contentPadding: EdgeInsets.zero,
    activeTrackColor: AppColors.accent,
    title: Text(
      title,
      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
    ),
    subtitle: Text(
      subtitle,
      style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
    ),
    value: value,
    onChanged: onChanged,
  );
}
