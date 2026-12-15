import 'dart:convert';

/// Unique playback ranges watched by a user. Merging ranges prevents replaying
/// the same part of a lesson from inflating learning time.
class VideoWatchIntervals {
  VideoWatchIntervals(Iterable<List<num>> ranges) : ranges = _normalize(ranges);

  factory VideoWatchIntervals.empty() => VideoWatchIntervals(const []);

  factory VideoWatchIntervals.fromJson(String? source) {
    if (source == null || source.isEmpty) return VideoWatchIntervals.empty();
    try {
      final decoded = jsonDecode(source);
      if (decoded is! List) return VideoWatchIntervals.empty();
      return VideoWatchIntervals(
        decoded.whereType<List>().where((item) => item.length == 2).map((item) {
          final start = item[0];
          final end = item[1];
          if (start is! num || end is! num) return <num>[0, 0];
          return <num>[start, end];
        }),
      );
    } on FormatException {
      return VideoWatchIntervals.empty();
    }
  }

  final List<List<double>> ranges;

  double get watchedSeconds =>
      ranges.fold(0, (total, range) => total + range[1] - range[0]);

  int get roundedWatchedSeconds => watchedSeconds.round();

  VideoWatchIntervals add(double start, double end, {int? durationSeconds}) {
    final cap = durationSeconds?.toDouble();
    final from = start.clamp(0, cap ?? double.infinity).toDouble();
    final to = end.clamp(0, cap ?? double.infinity).toDouble();
    if (to <= from) return this;
    return VideoWatchIntervals([
      ...ranges,
      [from, to],
    ]);
  }

  VideoWatchIntervals merge(VideoWatchIntervals other) =>
      VideoWatchIntervals([...ranges, ...other.ranges]);

  String toJson() => jsonEncode(ranges);

  static List<List<double>> _normalize(Iterable<List<num>> input) {
    final sorted =
        input
            .where(
              (range) =>
                  range.length == 2 &&
                  range[0].isFinite &&
                  range[1].isFinite &&
                  range[1] > range[0] &&
                  range[0] >= 0,
            )
            .map((range) => [range[0].toDouble(), range[1].toDouble()])
            .toList()
          ..sort((left, right) => left[0].compareTo(right[0]));
    final merged = <List<double>>[];
    for (final range in sorted) {
      if (merged.isEmpty || range[0] > merged.last[1] + 0.25) {
        merged.add(range);
      } else if (range[1] > merged.last[1]) {
        merged.last[1] = range[1];
      }
    }
    return List.unmodifiable(merged.map(List<double>.unmodifiable));
  }
}
