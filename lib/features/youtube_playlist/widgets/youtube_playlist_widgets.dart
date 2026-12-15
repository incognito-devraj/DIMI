import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../theme/app_theme.dart';
import '../../../services/persistent_image_cache.dart';
import '../../../widgets/dimi_progress_bar.dart';
import '../models/youtube_video.dart';

Future<bool?> showYoutubePlaylistConfirmationSheet(
  BuildContext context, {
  required String title,
  required String message,
  required String confirmLabel,
  bool destructive = false,
}) {
  return showModalBottomSheet<bool>(
    context: context,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black54,
    isScrollControlled: true,
    sheetAnimationStyle: const AnimationStyle(
      duration: Duration(milliseconds: 220),
      reverseDuration: Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    ),
    builder: (sheetContext) => SafeArea(
      minimum: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: Container(
        padding: const EdgeInsets.fromLTRB(18, 10, 18, 18),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(32),
          border: Border.all(color: AppColors.divider),
          boxShadow: [
            BoxShadow(
              color: AppColors.textPrimary.withAlpha(20),
              blurRadius: 28,
              offset: const Offset(0, 12),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 42,
                height: 5,
                decoration: BoxDecoration(
                  color: AppColors.divider,
                  borderRadius: BorderRadius.circular(5),
                ),
              ),
            ),
            const SizedBox(height: 20),
            Text(
              title,
              style: const TextStyle(
                fontFamily: 'Poppins',
                fontSize: 19,
                fontWeight: FontWeight.w700,
                color: AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: 7),
            Text(
              message,
              style: const TextStyle(
                fontFamily: 'Poppins',
                fontSize: 13,
                height: 1.35,
                color: AppColors.textSecondary,
              ),
            ),
            const SizedBox(height: 20),
            Row(
              children: [
                Expanded(
                  child: _PlaylistSheetButton(
                    label: 'Cancel',
                    onPressed: () => Navigator.pop(sheetContext, false),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _PlaylistSheetButton(
                    label: confirmLabel,
                    primary: true,
                    destructive: destructive,
                    onPressed: () => Navigator.pop(sheetContext, true),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}

class _PlaylistSheetButton extends StatelessWidget {
  const _PlaylistSheetButton({
    required this.label,
    required this.onPressed,
    this.primary = false,
    this.destructive = false,
  });
  final String label;
  final VoidCallback onPressed;
  final bool primary;
  final bool destructive;
  @override
  Widget build(BuildContext context) => FilledButton(
    onPressed: onPressed,
    style: FilledButton.styleFrom(
      backgroundColor: destructive
          ? AppColors.danger
          : primary
          ? AppColors.accent
          : AppColors.accentSoft,
      foregroundColor: destructive || primary
          ? AppColors.surface
          : AppColors.textPrimary,
      elevation: 0,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 13),
      shape: const StadiumBorder(),
      textStyle: const TextStyle(
        fontFamily: 'Poppins',
        fontSize: 13,
        fontWeight: FontWeight.w600,
      ),
    ),
    child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
  );
}

class YouTubePlaylistVideoRow extends StatefulWidget {
  const YouTubePlaylistVideoRow({
    super.key,
    required this.video,
    required this.effectiveCompleted,
    required this.showDivider,
    required this.onToggle,
    required this.onOpen,
    this.selected = false,
    this.heroEnabled = true,
  });

  final YouTubeVideo video;
  final bool effectiveCompleted;
  final bool showDivider;
  final VoidCallback onToggle;
  final VoidCallback onOpen;
  final bool selected;
  final bool heroEnabled;

  @override
  State<YouTubePlaylistVideoRow> createState() =>
      _YouTubePlaylistVideoRowState();
}

class _YouTubePlaylistVideoRowState extends State<YouTubePlaylistVideoRow> {
  // Press-highlight — flips true on tapDown, false on tapUp/cancel
  bool _pressing = false;

  static const _watchedBg = Color(0xFFFFF3E0); // amber tint when watched
  static const _defaultBg = Color(0xFFFFFFFF); // clean white when unwatched
  static const _pressedBg = Color(0xFFF5EFE4); // subtle press feedback

  Color get _bgColor {
    if (_pressing) return _pressedBg;
    if (widget.selected) return AppColors.accentSoft;
    return widget.effectiveCompleted ? _watchedBg : _defaultBg;
  }

  @override
  Widget build(BuildContext context) {
    final completed = widget.effectiveCompleted;
    final video = widget.video;

    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: widget.onOpen,
        onHighlightChanged: (pressed) => setState(() => _pressing = pressed),
        splashColor: AppColors.accentSoft.withAlpha(90),
        highlightColor: AppColors.accentSoft.withAlpha(45),
        child: Ink(
          decoration: BoxDecoration(color: _bgColor),
          // onTapDown fires before onTap — gives instant visual response
          /* onTapDown: (_) => setState(() => _pressing = true),
      onTapUp: (_) {
        setState(() => _pressing = false);
        widget.onToggle();
      },
      onTapCancel: () => setState(() => _pressing = false), */
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            curve: Curves.easeOut,
            decoration: BoxDecoration(
              color: _bgColor,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: 8,
                    horizontal: 6,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      // Position number
                      SizedBox(
                        width: 20,
                        child: Text(
                          '${video.position + 1}',
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.labelSmall,
                        ),
                      ),
                      const SizedBox(width: 6),

                      // Thumbnail
                      HeroMode(
                        enabled: widget.heroEnabled,
                        child: Hero(
                          tag: 'youtube-video-${video.videoId}',
                          flightShuttleBuilder:
                              (
                                flightContext,
                                animation,
                                flightDirection,
                                fromHeroContext,
                                toHeroContext,
                              ) => AnimatedBuilder(
                                animation: animation,
                                builder: (context, child) => ClipRRect(
                                  borderRadius: BorderRadius.circular(12),
                                  child: const ColoredBox(color: Colors.black),
                                ),
                              ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(10),
                            child: SizedBox(
                              width: 96,
                              height: 54,
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  // Slightly dim when watched
                                  ColorFiltered(
                                    colorFilter: completed
                                        ? const ColorFilter.matrix([
                                            0.72,
                                            0,
                                            0,
                                            0,
                                            0,
                                            0,
                                            0.72,
                                            0,
                                            0,
                                            0,
                                            0,
                                            0,
                                            0.72,
                                            0,
                                            0,
                                            0,
                                            0,
                                            0,
                                            1,
                                            0,
                                          ])
                                        : const ColorFilter.matrix([
                                            1,
                                            0,
                                            0,
                                            0,
                                            0,
                                            0,
                                            1,
                                            0,
                                            0,
                                            0,
                                            0,
                                            0,
                                            1,
                                            0,
                                            0,
                                            0,
                                            0,
                                            0,
                                            1,
                                            0,
                                          ]),
                                    child: PlaylistThumbnail(
                                      label: video.thumbnailUrl,
                                    ),
                                  ),

                                  // Duration badge
                                  Positioned(
                                    right: 3,
                                    bottom: 3,
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 4,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        color: Colors.black87,
                                        borderRadius: BorderRadius.circular(4),
                                      ),
                                      child: Text(
                                        formatDuration(video.duration),
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 8,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),

                      // Title + sub-line
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              video.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.titleSmall
                                  ?.copyWith(
                                    color: completed
                                        ? AppColors.textSecondary
                                        : AppColors.textPrimary,
                                  ),
                            ),
                            const SizedBox(height: 3),
                            // Preserve the completion date without repeating
                            // the duration already visible on the thumbnail.
                            if (completed && video.watchedAt != null)
                              Text(
                                DateFormat('MMM d, yyyy')
                                    .format(video.watchedAt!),
                                style: Theme.of(context).textTheme.labelSmall
                                    ?.copyWith(
                                      color: AppColors.accent.withAlpha(200),
                                      fontWeight: FontWeight.w600,
                                    ),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),

                      // Tick circle — purely visual, GestureDetector owns the tap
                      InkWell(
                        onTap: widget.onToggle,
                        customBorder: const CircleBorder(),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 160),
                          width: 28,
                          height: 28,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: completed
                                ? AppColors.accent
                                : Colors.transparent,
                            border: Border.all(
                              color: completed
                                  ? AppColors.accent
                                  : const Color(0xFFCCCCCC),
                              width: 2,
                            ),
                          ),
                          child: completed
                              ? const Icon(
                                  Icons.check_rounded,
                                  size: 16,
                                  color: Colors.white,
                                )
                              : const SizedBox.shrink(),
                        ),
                      ),
                    ],
                  ),
                ),

                if (widget.showDivider)
                  Divider(
                    height: 1,
                    thickness: 0.5,
                    color: completed
                        ? AppColors.accent.withAlpha(55)
                        : AppColors.divider,
                    indent: 32,
                    endIndent: 0,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ── Thumbnail placeholder ─────────────────────────────────────────────────────

class PlaylistThumbnail extends StatelessWidget {
  const PlaylistThumbnail({super.key, required this.label, this.large = false});
  final String label;
  final bool large;

  @override
  Widget build(BuildContext context) {
    final imageUrl = _normalizedThumbnailUrl(label);
    if (imageUrl.startsWith('http')) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(large ? 16 : 10),
        child: DimiCachedImage(
          url: imageUrl,
          fallback: _fallback(context),
          fit: BoxFit.cover,
        ),
      );
    }
    return _fallback(context);
  }

  String _normalizedThumbnailUrl(String value) =>
      value.replaceFirst('/hqdefault.jpg', '/mqdefault.jpg');

  Widget _fallback(BuildContext context) {
    return PlaylistThumbnailSkeleton(large: large);
  }
}

class PlaylistThumbnailSkeleton extends StatelessWidget {
  const PlaylistThumbnailSkeleton({super.key, this.large = false});

  final bool large;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(large ? 16 : 10),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFEAE7DF), Color(0xFFF4F1EA), Color(0xFFEAE7DF)],
          stops: [0, 0.5, 1],
        ),
      ),
    );
  }
}

// ── Primary action button ─────────────────────────────────────────────────────

class PlaylistPrimaryButton extends StatelessWidget {
  const PlaylistPrimaryButton({
    super.key,
    required this.label,
    required this.icon,
    required this.onPressed,
  });
  final String label;
  final IconData icon;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 48,
      width: double.infinity,
      child: ElevatedButton.icon(
        onPressed: onPressed,
        icon: Icon(icon, size: 18),
        label: Text(label),
        style: ElevatedButton.styleFrom(
          backgroundColor: AppColors.accent,
          foregroundColor: AppColors.textPrimary,
        ),
      ),
    );
  }
}

// ── Stat chip ─────────────────────────────────────────────────────────────────

class PlaylistStat extends StatelessWidget {
  const PlaylistStat({
    super.key,
    required this.icon,
    required this.value,
    required this.label,
  });
  final IconData icon;
  final String value;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppColors.divider),
        ),
        child: Row(
          children: [
            Icon(icon, size: 16, color: AppColors.accent),
            const SizedBox(width: 7),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(value, style: Theme.of(context).textTheme.labelLarge),
                  Text(
                    label,
                    style: Theme.of(context).textTheme.labelSmall,
                    maxLines: 1,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ── Video list tile ───────────────────────────────────────────────────────────

class VideoListTile extends StatelessWidget {
  const VideoListTile({super.key, required this.video, required this.onTap});
  final YouTubeVideo video;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            SizedBox(
              width: 20,
              child: Text(
                '${video.position + 1}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
            SizedBox(
              width: 76,
              height: 43,
              child: Stack(
                children: [
                  Positioned.fill(
                    child: PlaylistThumbnail(label: video.thumbnailLabel),
                  ),
                  Positioned(
                    right: 4,
                    bottom: 3,
                    child: Container(
                      color: Colors.black87,
                      padding: const EdgeInsets.symmetric(horizontal: 3),
                      child: Text(
                        formatDuration(video.duration),
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 8,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    video.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  const SizedBox(height: 3),
                  Text(
                    video.subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelSmall,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Icon(
              video.isCompleted
                  ? Icons.check_circle
                  : Icons.radio_button_unchecked,
              size: 20,
              color: video.isCompleted
                  ? AppColors.accent
                  : AppColors.textSecondary,
            ),
          ],
        ),
      ),
    );
  }
}

// ── Compact now-playing bar ───────────────────────────────────────────────────

class CompactNowPlaying extends StatelessWidget {
  const CompactNowPlaying({
    super.key,
    required this.video,
    required this.onTap,
  });
  final YouTubeVideo video;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Container(
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppColors.divider),
          boxShadow: const [
            BoxShadow(
              color: Color(0x10000000),
              blurRadius: 12,
              offset: Offset(0, 3),
            ),
          ],
        ),
        child: Row(
          children: [
            SizedBox(
              width: 54,
              height: 30,
              child: PlaylistThumbnail(label: video.thumbnailLabel),
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Up next',
                    style: Theme.of(context).textTheme.labelSmall,
                  ),
                  Text(
                    video.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelLarge,
                  ),
                ],
              ),
            ),
            IconButton(
              onPressed: onTap,
              icon: const Icon(
                Icons.play_circle_fill_rounded,
                color: AppColors.accent,
                size: 30,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ── Helpers ───────────────────────────────────────────────────────────────────

String formatDuration(Duration value) {
  final minutes = value.inMinutes.remainder(60).toString().padLeft(2, '0');
  final seconds = value.inSeconds.remainder(60).toString().padLeft(2, '0');
  return value.inHours > 0
      ? '${value.inHours}:$minutes:$seconds'
      : '${value.inMinutes}:$seconds';
}

Widget progressLine(double value) => DimiProgressBar(value: value, height: 7);
