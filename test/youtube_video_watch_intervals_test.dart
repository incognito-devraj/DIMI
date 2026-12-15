import 'package:flutter_test/flutter_test.dart';
import 'package:dimi_app/features/youtube_playlist/models/video_watch_intervals.dart';

void main() {
  group('VideoWatchIntervals', () {
    test('counts unique ranges and does not inflate repeated playback', () {
      final progress = VideoWatchIntervals.empty()
          .add(0, 20)
          .add(10, 30)
          .add(0, 30);

      expect(progress.ranges, [
        [0, 30],
      ]);
      expect(progress.watchedSeconds, 30);
    });

    test('does not bridge a seek or count invalid ranges', () {
      final progress = VideoWatchIntervals.empty()
          .add(0, 8)
          .add(40, 41)
          .add(41, 41)
          .add(-5, -1);

      expect(progress.ranges, [
        [0, 8],
        [40, 41],
      ]);
      expect(progress.watchedSeconds, 9);
    });

    test('caps watched time to known duration and round trips JSON', () {
      final progress = VideoWatchIntervals.empty().add(
        8,
        25,
        durationSeconds: 20,
      );
      final restored = VideoWatchIntervals.fromJson(progress.toJson());

      expect(restored.ranges, [
        [8, 20],
      ]);
      expect(restored.roundedWatchedSeconds, 12);
    });

    test('ignores malformed persisted JSON', () {
      expect(VideoWatchIntervals.fromJson('{bad json}').ranges, isEmpty);
    });
  });
}
