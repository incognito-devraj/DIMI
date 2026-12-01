import 'package:flutter/material.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../theme/app_theme.dart';

enum CircleSocialPlatform { whatsapp, instagram, linkedin, github, youtube }

extension CircleSocialPlatformData on CircleSocialPlatform {
  String get label => switch (this) {
    CircleSocialPlatform.whatsapp => 'WhatsApp',
    CircleSocialPlatform.instagram => 'Instagram',
    CircleSocialPlatform.linkedin => 'LinkedIn',
    CircleSocialPlatform.github => 'GitHub',
    CircleSocialPlatform.youtube => 'YouTube',
  };

  String get idKey => '${name}_id';
  String get urlKey => '${name}_url';

  Widget get icon => switch (this) {
    CircleSocialPlatform.whatsapp => const FaIcon(FontAwesomeIcons.whatsapp),
    CircleSocialPlatform.instagram => const FaIcon(FontAwesomeIcons.instagram),
    CircleSocialPlatform.linkedin => const FaIcon(FontAwesomeIcons.linkedin),
    CircleSocialPlatform.github => const FaIcon(FontAwesomeIcons.github),
    CircleSocialPlatform.youtube => const FaIcon(FontAwesomeIcons.youtube),
  };

  String? normalize(String raw) {
    final value = raw.trim();
    switch (this) {
      case CircleSocialPlatform.whatsapp:
        final digits = value.replaceAll(RegExp(r'[^0-9]'), '');
        if (!value.startsWith('+') || digits.length < 8 || digits.length > 15) {
          return null;
        }
        return digits;
      case CircleSocialPlatform.instagram:
        final username = value.startsWith('@') ? value.substring(1) : value;
        return RegExp(r'^[A-Za-z0-9._]{1,30}$').hasMatch(username)
            ? username.toLowerCase()
            : null;
      case CircleSocialPlatform.linkedin:
        final id = value.startsWith('@') ? value.substring(1) : value;
        return RegExp(r'^[A-Za-z0-9-]{3,100}$').hasMatch(id)
            ? id.toLowerCase()
            : null;
      case CircleSocialPlatform.github:
        final username = value.startsWith('@') ? value.substring(1) : value;
        return RegExp(r'^(?!-)[A-Za-z0-9-]{1,39}(?<!-)$').hasMatch(username)
            ? username.toLowerCase()
            : null;
      case CircleSocialPlatform.youtube:
        return _youtubeChannelId(value);
    }
  }

  String? generatedUrl(String normalizedId) => switch (this) {
    CircleSocialPlatform.whatsapp => 'https://wa.me/$normalizedId',
    CircleSocialPlatform.instagram => 'https://instagram.com/$normalizedId',
    CircleSocialPlatform.linkedin => 'https://linkedin.com/in/$normalizedId',
    CircleSocialPlatform.github => 'https://github.com/$normalizedId',
    CircleSocialPlatform.youtube => _youtubeChannelUrl(normalizedId),
  };

  bool hasValidSavedPair(Map<String, dynamic> profile) {
    final id = profile[idKey]?.toString() ?? '';
    final url = profile[urlKey]?.toString() ?? '';
    if (id.isEmpty || url.isEmpty) return false;
    final expectedId = this == CircleSocialPlatform.youtube
        ? normalize(url)
        : this == CircleSocialPlatform.whatsapp
        ? (RegExp(r'^[0-9]{8,15}$').hasMatch(id) ? id : null)
        : normalize(id);
    return expectedId == id && generatedUrl(id) == url;
  }

  String get hint => switch (this) {
    CircleSocialPlatform.whatsapp => '+country code and phone number',
    CircleSocialPlatform.instagram => 'Instagram username',
    CircleSocialPlatform.linkedin => 'LinkedIn profile username or ID',
    CircleSocialPlatform.github => 'GitHub username',
    CircleSocialPlatform.youtube => 'Paste your YouTube channel URL',
  };

  static String? _youtubeChannelId(String raw) {
    final uri = Uri.tryParse(raw.trim());
    if (uri == null ||
        uri.scheme != 'https' ||
        !const {
          'youtube.com',
          'www.youtube.com',
        }.contains(uri.host.toLowerCase())) {
      return null;
    }
    final segments = uri.pathSegments;
    if (segments.isEmpty) return null;
    final first = segments.first;
    final valid = first.startsWith('@')
        ? RegExp(r'^@[A-Za-z0-9._-]{3,100}$').hasMatch(first)
        : segments.length >= 2 &&
              const {'channel', 'c', 'user'}.contains(first) &&
              RegExp(r'^[A-Za-z0-9_-]{3,100}$').hasMatch(segments[1]);
    if (!valid) return null;
    return segments.join('/');
  }

  static String? _youtubeChannelUrl(String id) {
    final normalized = _youtubeChannelId('https://www.youtube.com/$id');
    return normalized == id
        ? Uri.https('www.youtube.com', '/$id').toString()
        : null;
  }
}

class CircleSocialLinks extends StatelessWidget {
  const CircleSocialLinks({
    super.key,
    required this.profile,
    this.onPlatformTap,
    this.center = false,
    this.showUnconnected = false,
    this.showConnectionTick = true,
    this.showLabels = true,
  });

  final Map<String, dynamic> profile;
  final ValueChanged<CircleSocialPlatform>? onPlatformTap;
  final bool center;
  final bool showUnconnected;
  final bool showConnectionTick;
  final bool showLabels;

  @override
  Widget build(BuildContext context) {
    final connected = CircleSocialPlatform.values
        .where((platform) => platform.hasValidSavedPair(profile))
        .toList();
    final platforms = showUnconnected ? CircleSocialPlatform.values : connected;
    if (platforms.isEmpty && !showUnconnected) {
      return const Text(
        'No connected social accounts yet',
        style: TextStyle(color: AppColors.textSecondary, fontSize: 13),
      );
    }
    return Wrap(
      alignment: center ? WrapAlignment.center : WrapAlignment.start,
      spacing: 4,
      runSpacing: 8,
      children: [
        for (final platform in platforms)
          _PlatformButton(
            platform: platform,
            connected: platform.hasValidSavedPair(profile),
            showConnectionTick: showConnectionTick,
            showLabel: showLabels,
            onTap: onPlatformTap == null
                ? (platform.hasValidSavedPair(profile)
                      ? () => launchUrl(
                          Uri.parse(profile[platform.urlKey] as String),
                          mode: LaunchMode.externalApplication,
                        )
                      : null)
                : () => onPlatformTap!(platform),
          ),
      ],
    );
  }
}

class _PlatformButton extends StatelessWidget {
  const _PlatformButton({
    required this.platform,
    required this.connected,
    required this.onTap,
    required this.showConnectionTick,
    required this.showLabel,
  });

  final CircleSocialPlatform platform;
  final bool connected;
  final VoidCallback? onTap;
  final bool showConnectionTick;
  final bool showLabel;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: '${platform.label}${connected ? ', connected' : ', not connected'}',
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: SizedBox(
        width: 52,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                Container(
                  width: 46,
                  height: 46,
                  decoration: BoxDecoration(
                    color: AppColors.background,
                    borderRadius: BorderRadius.circular(15),
                  ),
                  alignment: Alignment.center,
                  child: IconTheme(
                    data: IconThemeData(
                      size: 30,
                      color: onTap == null
                          ? AppColors.textSecondary
                          : AppColors.textPrimary,
                    ),
                    child: platform.icon,
                  ),
                ),
                if (connected && showConnectionTick)
                  const Positioned(
                    right: -3,
                    top: -3,
                    child: CircleAvatar(
                      radius: 10,
                      backgroundColor: AppColors.success,
                      child: Icon(Icons.check, size: 13, color: Colors.white),
                    ),
                  ),
              ],
            ),
            if (showLabel) ...[
              const SizedBox(height: 5),
              Text(
                platform.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 10,
                  color: AppColors.textSecondary,
                ),
              ),
            ],
          ],
        ),
      ),
    ),
  );
}
