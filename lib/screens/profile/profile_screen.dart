import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../data/database.dart';
import '../../providers/profile_providers.dart';
import '../../routing/app_router.dart';
import '../../services/persistent_image_cache.dart';
import '../../theme/app_theme.dart';
import '../../widgets/dimi_hero.dart';
import '../../widgets/dimi_social_links.dart';

class ProfileScreen extends ConsumerWidget {
  const ProfileScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profileAsync = ref.watch(profileProvider);
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: profileAsync.when(
          data: (profile) => profile == null
              ? const _EmptyProfileState()
              : _ProfileBody(key: ValueKey(profile.id), profile: profile),
          loading: () => const Center(
            child: CircularProgressIndicator(color: AppColors.accent),
          ),
          error: (error, _) => Center(child: Text('Error: $error')),
        ),
      ),
    );
  }
}

class _EmptyProfileState extends StatelessWidget {
  const _EmptyProfileState();

  @override
  Widget build(BuildContext context) {
    return CustomScrollView(
      physics: const ClampingScrollPhysics(),
      slivers: [
        SliverToBoxAdapter(
          child: DimiHero(
            title: 'Profile',
            subtitle: 'Good to see you!',
            height: 200,
            leading: DimiHeroCircleButton(
              icon: Icons.arrow_back_ios_new_rounded,
              onTap: () => Navigator.of(context).maybePop(),
            ),
            trailing: DimiHeroCircleButton(
              icon: Icons.settings_outlined,
              onTap: () => context.push(AppRoutes.settings),
            ),
          ),
        ),
        const SliverFillRemaining(
          hasScrollBody: false,
          child: Center(
            child: Text(
              'Your profile will appear here once it is set up.',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.textSecondary),
            ),
          ),
        ),
      ],
    );
  }
}

class _ProfileBody extends ConsumerStatefulWidget {
  const _ProfileBody({super.key, required this.profile});

  final ProfileTableData profile;

  @override
  ConsumerState<_ProfileBody> createState() => _ProfileBodyState();
}

class _ProfileBodyState extends ConsumerState<_ProfileBody> {
  static const _educationPrefix = '__dimi_education_v1__|';

  late final Map<String, String> _values;
  late String _educationType;
  late String _academicLevel;
  final Set<String> _dirty = {};
  Timer? _saveTimer;
  bool _saving = false;
  int _draftRevision = 0;
  String? _saveMessage;

  @override
  void initState() {
    super.initState();
    _values = _profileValues(widget.profile);
    final education = _decodeEducation(widget.profile.semester);
    _educationType = education.$1;
    _academicLevel = education.$2;
  }

  @override
  void didUpdateWidget(covariant _ProfileBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.profile.id != widget.profile.id) return;
    final fresh = _profileValues(widget.profile);
    for (final entry in fresh.entries) {
      if (!_dirty.contains(entry.key)) _values[entry.key] = entry.value;
    }
    if (!_dirty.contains('education')) {
      final education = _decodeEducation(widget.profile.semester);
      _educationType = education.$1;
      _academicLevel = education.$2;
    }
  }

  Map<String, String> _profileValues(ProfileTableData profile) => {
    'name': profile.name,
    'phone': profile.phone,
    'role': profile.role,
    'college': profile.college,
  };

  (String, String) _decodeEducation(String saved) {
    if (saved.startsWith(_educationPrefix)) {
      final value = saved.substring(_educationPrefix.length);
      final separator = value.indexOf('|');
      if (separator >= 0) {
        final type = value.substring(0, separator);
        if (const {'School', 'College', 'University', 'Other'}.contains(type)) {
          return (type, value.substring(separator + 1));
        }
      }
    }

    final legacy = saved.trim();
    final classMatch = RegExp(
      r'^(?:class|grade)\s*(.*)$',
      caseSensitive: false,
    ).firstMatch(legacy);
    if (classMatch != null) {
      final grade = classMatch.group(1)?.trim() ?? '';
      return ('School', grade.isEmpty ? '' : 'Grade $grade');
    }
    return ('College', legacy);
  }

  String _encodeEducation() =>
      '$_educationPrefix$_educationType|$_academicLevel';

  void _changeText(String field, String value) {
    setState(() {
      _values[field] = value;
      _dirty.add(field);
      _draftRevision++;
      _saveMessage = null;
    });
    _scheduleSave();
  }

  void _changeEducationType(String value) {
    setState(() {
      _educationType = value;
      _academicLevel = '';
      _dirty.add('education');
      _draftRevision++;
      _saveMessage = null;
    });
    _saveDraft();
  }

  void _changeAcademicLevel(String value) {
    setState(() {
      _academicLevel = value;
      _dirty.add('education');
      _draftRevision++;
      _saveMessage = null;
    });
    _saveDraft();
  }

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 650), _saveDraft);
  }

  Future<void> _saveDraft() async {
    _saveTimer?.cancel();
    _saveTimer = null;
    if (_saving || _dirty.isEmpty) return;
    if (_values['name']!.trim().isEmpty) {
      setState(() => _saveMessage = 'Name cannot be empty');
      return;
    }
    final revision = _draftRevision;
    final profile = widget.profile;
    setState(() {
      _saving = true;
      _saveMessage = 'Saving…';
    });

    try {
      await ref
          .read(profileDaoProvider)
          .upsertProfile(
            ProfileTableCompanion(
              id: Value(profile.id),
              name: Value(_values['name']!.trim()),
              role: Value(_values['role']!.trim()),
              email: Value(profile.email),
              phone: Value(_values['phone']!.trim()),
              college: Value(_values['college']!.trim()),
              semester: Value(_encodeEducation()),
              photoPath: Value(profile.photoPath),
              points: Value(profile.points),
            ),
          );
      if (!mounted) return;
      setState(() {
        _saving = false;
        if (revision == _draftRevision) {
          _dirty.clear();
          _saveMessage = 'Saved on this device';
        } else {
          _saveMessage = 'Saving latest changes…';
        }
      });
      if (_dirty.isNotEmpty) _scheduleSave();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _saveMessage = 'Could not save — tap to retry';
      });
    }
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final profile = widget.profile;
    final displayName = _values['name']!;
    final role = _values['role']!;

    return CustomScrollView(
      physics: const ClampingScrollPhysics(),
      slivers: [
        SliverToBoxAdapter(
          child: SizedBox(
            height: 382,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: DimiHero(
                    title: 'Profile',
                    subtitle: 'Good to see you back!',
                    height: 300,
                    leading: DimiHeroCircleButton(
                      icon: Icons.arrow_back_ios_new_rounded,
                      onTap: () => Navigator.of(context).maybePop(),
                    ),
                    trailing: DimiHeroCircleButton(
                      icon: Icons.settings_outlined,
                      onTap: () => context.push(AppRoutes.settings),
                    ),
                  ),
                ),
                Positioned(
                  top: 204,
                  left: AppSpacing.screenHorizontal,
                  right: AppSpacing.screenHorizontal,
                  child: _IdentityCard(
                    profile: profile,
                    name: displayName,
                    role: role,
                    onNameChanged: (value) => _changeText('name', value),
                    onRoleChanged: (value) => _changeText('role', value),
                    onCommit: _saveDraft,
                  ),
                ),
              ],
            ),
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.screenHorizontal,
          ),
          sliver: SliverToBoxAdapter(
            child: _YourDetailsCard(
              profile: profile,
              values: _values,
              educationType: _educationType,
              academicLevel: _academicLevel,
              saveMessage: _saveMessage,
              onNameChanged: (value) => _changeText('name', value),
              onPhoneChanged: (value) => _changeText('phone', value),
              onRoleChanged: (value) => _changeText('role', value),
              onInstitutionChanged: (value) => _changeText('college', value),
              onEducationTypeChanged: _changeEducationType,
              onAcademicLevelChanged: _changeAcademicLevel,
              onRetry: _saveDraft,
            ),
          ),
        ),
        SliverFillRemaining(
          hasScrollBody: false,
          child: Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              padding: const EdgeInsets.only(top: 28, bottom: 28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: const [
                  Text(
                    'DIMI',
                    style: TextStyle(
                      fontFamily: 'Inter',
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                      color: AppColors.textSecondary,
                      letterSpacing: 3,
                    ),
                  ),
                  SizedBox(height: 4),
                  Text(
                    'Digital Interface for Monitoring and Improvement',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontFamily: 'Inter',
                      fontSize: 10,
                      color: AppColors.textSecondary,
                    ),
                  ),
                  SizedBox(height: 4),
                  Text(
                    'Created by Devraj with ❤️',
                    style: TextStyle(
                      fontFamily: 'Inter',
                      fontSize: 10,
                      color: AppColors.textSecondary,
                    ),
                  ),
                  SizedBox(height: 8),
                  DimiSocialLinks(),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _IdentityCard extends StatelessWidget {
  const _IdentityCard({
    required this.profile,
    required this.name,
    required this.role,
    required this.onNameChanged,
    required this.onRoleChanged,
    required this.onCommit,
  });

  final ProfileTableData profile;
  final String name;
  final String role;
  final ValueChanged<String> onNameChanged;
  final ValueChanged<String> onRoleChanged;
  final VoidCallback onCommit;

  @override
  Widget build(BuildContext context) {
    return _ProfileCard(
      padding: const EdgeInsets.all(18),
      child: Row(
        children: [
          _ProfileAvatar(profile: profile, size: 96),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _InlineEditor(
                  value: name,
                  hint: 'Your name',
                  style: const TextStyle(
                    fontFamily: 'Inter',
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                  ),
                  onChanged: onNameChanged,
                  onEditingComplete: onCommit,
                ),
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.background,
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(color: AppColors.divider),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.school_outlined,
                        size: 18,
                        color: AppColors.textSecondary,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: _InlineEditor(
                          value: role,
                          hint: 'Occupation / role',
                          style: const TextStyle(
                            fontFamily: 'Inter',
                            fontSize: 12,
                            color: AppColors.textPrimary,
                          ),
                          onChanged: onRoleChanged,
                          onEditingComplete: onCommit,
                        ),
                      ),
                    ],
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

class _YourDetailsCard extends StatelessWidget {
  const _YourDetailsCard({
    required this.profile,
    required this.values,
    required this.educationType,
    required this.academicLevel,
    required this.saveMessage,
    required this.onNameChanged,
    required this.onPhoneChanged,
    required this.onRoleChanged,
    required this.onInstitutionChanged,
    required this.onEducationTypeChanged,
    required this.onAcademicLevelChanged,
    required this.onRetry,
  });

  final ProfileTableData profile;
  final Map<String, String> values;
  final String educationType;
  final String academicLevel;
  final String? saveMessage;
  final ValueChanged<String> onNameChanged;
  final ValueChanged<String> onPhoneChanged;
  final ValueChanged<String> onRoleChanged;
  final ValueChanged<String> onInstitutionChanged;
  final ValueChanged<String> onEducationTypeChanged;
  final ValueChanged<String> onAcademicLevelChanged;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final isSchool = educationType == 'School';
    final isOther = educationType == 'Other';
    final institution = values['college'] ?? '';

    return _ProfileCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Your Details',
            style: TextStyle(
              fontFamily: 'Inter',
              fontSize: 20,
              fontWeight: FontWeight.w700,
              color: AppColors.textPrimary,
            ),
          ),
          const SizedBox(height: 3),
          const Text(
            'Keep your profile up to date',
            style: TextStyle(
              fontFamily: 'Inter',
              fontSize: 12,
              color: AppColors.textSecondary,
            ),
          ),
          const SizedBox(height: 14),
          _DetailRow(
            icon: Icons.person_outline_rounded,
            label: 'Name',
            child: _InlineEditor(
              value: values['name'] ?? '',
              hint: 'Your name',
              onChanged: onNameChanged,
              onEditingComplete: onRetry,
            ),
          ),
          _DetailRow(
            icon: Icons.mail_outline_rounded,
            label: 'Google account',
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    profile.email.isEmpty ? 'Not connected' : profile.email,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontFamily: 'Inter',
                      fontSize: 12,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ),
                const Icon(
                  Icons.lock_outline_rounded,
                  size: 17,
                  color: AppColors.textSecondary,
                ),
              ],
            ),
          ),
          _DetailRow(
            icon: Icons.phone_outlined,
            label: 'Phone',
            child: _InlineEditor(
              value: values['phone'] ?? '',
              hint: '+91 XXXXX XXXXX',
              keyboardType: TextInputType.phone,
              onChanged: onPhoneChanged,
              onEditingComplete: onRetry,
            ),
          ),
          _DetailRow(
            icon: Icons.school_outlined,
            label: 'Occupation / Role',
            child: _InlineEditor(
              value: values['role'] ?? '',
              hint: 'Student, Engineer…',
              onChanged: onRoleChanged,
              onEditingComplete: onRetry,
            ),
          ),
          _DetailRow(
            icon: Icons.menu_book_outlined,
            label: 'Education',
            child: _DropdownValue<String>(
              value: educationType,
              values: const ['School', 'College', 'University', 'Other'],
              onChanged: onEducationTypeChanged,
            ),
          ),
          _DetailRow(
            icon: Icons.apartment_rounded,
            label: 'Institution name',
            child: _InlineEditor(
              value: institution,
              hint: isSchool ? 'Your school name' : 'Your institution name',
              maxLines: 2,
              onChanged: onInstitutionChanged,
              onEditingComplete: onRetry,
            ),
          ),
          _DetailRow(
            icon: Icons.layers_outlined,
            label: isSchool
                ? 'Grade'
                : isOther
                ? 'Academic level'
                : 'Semester',
            child: isOther
                ? _InlineEditor(
                    value: academicLevel,
                    hint: 'Academic level',
                    onChanged: onAcademicLevelChanged,
                    onEditingComplete: onRetry,
                  )
                : _DropdownValue<String>(
                    value: academicLevel,
                    values: isSchool
                        ? List.generate(12, (index) => 'Grade ${index + 1}')
                        : List.generate(12, (index) => 'Semester ${index + 1}'),
                    onChanged: onAcademicLevelChanged,
                    emptyLabel: 'Select',
                  ),
          ),
          if (saveMessage != null) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: InkWell(
                onTap: saveMessage!.startsWith('Could not') ? onRetry : null,
                child: Text(
                  saveMessage!,
                  style: TextStyle(
                    fontFamily: 'Inter',
                    fontSize: 10,
                    color: saveMessage!.startsWith('Could not')
                        ? AppColors.danger
                        : AppColors.textSecondary,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _DetailRow extends StatelessWidget {
  const _DetailRow({
    required this.icon,
    required this.label,
    required this.child,
  });

  final IconData icon;
  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(minHeight: 56),
      margin: const EdgeInsets.only(bottom: 5),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: AppColors.surface.withAlpha(235),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.divider.withAlpha(180)),
      ),
      child: Row(
        children: [
          Icon(icon, size: 20, color: AppColors.textPrimary),
          const SizedBox(width: 10),
          SizedBox(
            width: 105,
            child: Text(
              label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontFamily: 'Inter',
                fontSize: 11,
                fontWeight: FontWeight.w500,
                color: AppColors.textPrimary,
              ),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(child: child),
        ],
      ),
    );
  }
}

class _DropdownValue<T> extends StatelessWidget {
  const _DropdownValue({
    required this.value,
    required this.values,
    required this.onChanged,
    this.emptyLabel,
  });

  final T value;
  final List<T> values;
  final ValueChanged<T> onChanged;
  final String? emptyLabel;

  @override
  Widget build(BuildContext context) {
    final selected = values.contains(value) ? value : null;
    return Container(
      height: 38,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: AppColors.accentSoft.withAlpha(150),
        borderRadius: BorderRadius.circular(14),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          value: selected,
          isExpanded: true,
          hint: Text(
            emptyLabel ?? 'Select',
            style: const TextStyle(color: AppColors.textSecondary),
          ),
          icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 20),
          style: const TextStyle(
            fontFamily: 'Inter',
            fontSize: 12,
            color: AppColors.textPrimary,
          ),
          items: values
              .map(
                (item) =>
                    DropdownMenuItem<T>(value: item, child: Text('$item')),
              )
              .toList(),
          onChanged: (next) {
            if (next != null) onChanged(next);
          },
        ),
      ),
    );
  }
}

class _InlineEditor extends StatefulWidget {
  const _InlineEditor({
    required this.value,
    required this.onChanged,
    this.hint = '',
    this.style,
    this.keyboardType,
    this.maxLines = 1,
    this.onEditingComplete,
  });

  final String value;
  final ValueChanged<String> onChanged;
  final String hint;
  final TextStyle? style;
  final TextInputType? keyboardType;
  final int maxLines;
  final VoidCallback? onEditingComplete;

  @override
  State<_InlineEditor> createState() => _InlineEditorState();
}

class _InlineEditorState extends State<_InlineEditor> {
  late final TextEditingController _controller;
  late final FocusNode _focusNode;
  bool _editing = false;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.value);
    _focusNode = FocusNode()..addListener(_onFocusChanged);
  }

  @override
  void didUpdateWidget(covariant _InlineEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_focusNode.hasFocus && _controller.text != widget.value) {
      _controller.value = TextEditingValue(
        text: widget.value,
        selection: TextSelection.collapsed(offset: widget.value.length),
      );
    }
  }

  void _onFocusChanged() {
    if (!_focusNode.hasFocus && _editing && mounted) {
      setState(() => _editing = false);
      widget.onEditingComplete?.call();
    }
  }

  void _startEditing() {
    setState(() => _editing = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _focusNode.requestFocus();
        _controller.selection = TextSelection.collapsed(
          offset: _controller.text.length,
        );
      }
    });
  }

  @override
  void dispose() {
    _focusNode.removeListener(_onFocusChanged);
    _focusNode.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_editing) {
      return TextField(
        controller: _controller,
        focusNode: _focusNode,
        keyboardType: widget.keyboardType,
        textCapitalization: widget.keyboardType == TextInputType.phone
            ? TextCapitalization.none
            : TextCapitalization.words,
        maxLines: widget.maxLines,
        style:
            widget.style ??
            const TextStyle(
              fontFamily: 'Inter',
              fontSize: 12,
              color: AppColors.textPrimary,
            ),
        decoration: InputDecoration(
          isDense: true,
          hintText: widget.hint,
          contentPadding: const EdgeInsets.symmetric(vertical: 5),
          border: InputBorder.none,
        ),
        onChanged: widget.onChanged,
        onSubmitted: (_) => _focusNode.unfocus(),
      );
    }

    return Row(
      children: [
        Expanded(
          child: Text(
            widget.value.isEmpty ? widget.hint : widget.value,
            maxLines: widget.maxLines,
            overflow: TextOverflow.ellipsis,
            style:
                (widget.style ??
                        const TextStyle(
                          fontFamily: 'Inter',
                          fontSize: 12,
                          color: AppColors.textPrimary,
                        ))
                    .copyWith(
                      color: widget.value.isEmpty
                          ? AppColors.textSecondary
                          : widget.style?.color ?? AppColors.textPrimary,
                    ),
          ),
        ),
        InkResponse(
          onTap: _startEditing,
          radius: 20,
          child: const Padding(
            padding: EdgeInsets.all(5),
            child: Icon(
              Icons.edit_outlined,
              size: 17,
              color: AppColors.textSecondary,
            ),
          ),
        ),
      ],
    );
  }
}

class _ProfileCard extends StatelessWidget {
  const _ProfileCard({required this.child, required this.padding});

  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: padding,
      decoration: BoxDecoration(
        color: AppColors.surface.withAlpha(245),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: AppColors.divider),
        boxShadow: const [
          BoxShadow(
            color: Color(0x101C1C1E),
            blurRadius: 14,
            offset: Offset(0, 5),
          ),
        ],
      ),
      child: child,
    );
  }
}

class _ProfileAvatar extends StatelessWidget {
  const _ProfileAvatar({required this.profile, required this.size});

  final ProfileTableData profile;
  final double size;

  @override
  Widget build(BuildContext context) {
    final avatarUrl = profile.photoPath;
    final hasAvatar = avatarUrl != null && avatarUrl.startsWith('http');
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: AppColors.surface, width: 3),
        boxShadow: const [
          BoxShadow(
            color: Color(0x181C1C1E),
            blurRadius: 9,
            offset: Offset(0, 3),
          ),
        ],
      ),
      child: ClipOval(
        child: hasAvatar
            ? DimiCachedImage(
                url: avatarUrl,
                refreshInBackground: true,
                fit: BoxFit.cover,
                fallback: _fallback(),
              )
            : _fallback(),
      ),
    );
  }

  Widget _fallback() => Container(
    color: AppColors.accent,
    alignment: Alignment.center,
    child: Text(
      profile.name.isNotEmpty ? profile.name[0].toUpperCase() : 'D',
      style: const TextStyle(
        fontFamily: 'Inter',
        fontSize: 32,
        fontWeight: FontWeight.w700,
        color: AppColors.surface,
      ),
    ),
  );
}
