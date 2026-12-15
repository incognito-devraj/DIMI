import 'youtube_video.dart';

class YouTubePlayerQueue {
  const YouTubePlayerQueue({
    required this.playlistTitle,
    required this.videos,
    required this.initialIndex,
  });

  final String playlistTitle;
  final List<YouTubeVideo> videos;
  final int initialIndex;
}
