import 'dart:convert';

class YouTubeVideo {
  const YouTubeVideo({
    required this.videoId,
    required this.position,
    required this.title,
    required this.thumbnailUrl,
    required this.durationISO,
    required this.durationSeconds,
    this.isCompleted = false,
    this.localId,
    this.watchedAt,
    this.lastPositionSeconds = 0,
    this.watchedIntervalsJson = '[]',
  });
  const YouTubeVideo.empty()
    : videoId = '',
      position = 0,
      title = '',
      thumbnailUrl = '',
      durationISO = '',
      durationSeconds = 0,
      isCompleted = false,
      localId = null,
      watchedAt = null,
      lastPositionSeconds = 0,
      watchedIntervalsJson = '[]';

  final int? localId;
  final DateTime? watchedAt;
  final int lastPositionSeconds;
  final String watchedIntervalsJson;
  final String videoId;
  final int position;
  final String title;
  final String thumbnailUrl;
  final String durationISO;
  final int durationSeconds;
  final bool isCompleted;
  String get id => videoId;
  String get subtitle => '';
  String get thumbnailLabel => thumbnailUrl;
  Duration get duration => Duration(seconds: durationSeconds);

  Duration get remaining => isCompleted ? Duration.zero : duration;
  double get completion => isCompleted ? 1 : 0;
  int get watchedSeconds {
    try {
      final decoded = jsonDecode(watchedIntervalsJson);
      if (decoded is! List) return 0;
      return decoded.whereType<List>().fold<double>(0, (sum, range) {
        if (range.length != 2 || range[0] is! num || range[1] is! num) {
          return sum;
        }
        return sum + ((range[1] as num) - (range[0] as num)).toDouble();
      }).round();
    } on FormatException {
      return 0;
    }
  }

  factory YouTubeVideo.fromJson(Map<String, dynamic> json) => YouTubeVideo(
    videoId: json['videoId']?.toString() ?? '',
    title: json['title']?.toString() ?? '',
    thumbnailUrl: json['thumbnail']?.toString() ?? '',
    position: (json['position'] as num?)?.toInt() ?? 0,
    durationISO: json['durationISO']?.toString() ?? '',
    durationSeconds: (json['durationSeconds'] as num?)?.toInt() ?? 0,
    lastPositionSeconds: (json['lastPositionSeconds'] as num?)?.toInt() ?? 0,
    watchedIntervalsJson: json['watchedIntervals']?.toString() ?? '[]',
  );
}
