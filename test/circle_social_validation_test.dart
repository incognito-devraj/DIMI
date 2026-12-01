import 'package:flutter_test/flutter_test.dart';
import 'package:dimi_app/features/circle/widgets/circle_social_links.dart';

void main() {
  group('Circle social account validation', () {
    test('WhatsApp requires a country code and normalizes to digits', () {
      const platform = CircleSocialPlatform.whatsapp;
      expect(platform.normalize('+1 (415) 555-2671'), '14155552671');
      expect(platform.normalize('4155552671'), isNull);
      expect(platform.generatedUrl('14155552671'), 'https://wa.me/14155552671');
    });

    test('Instagram accepts usernames but not arbitrary URLs', () {
      const platform = CircleSocialPlatform.instagram;
      expect(platform.normalize('@Some.Name_1'), 'some.name_1');
      expect(platform.normalize('https://evil.example/name'), isNull);
      expect(
        platform.generatedUrl('some.name_1'),
        'https://instagram.com/some.name_1',
      );
    });

    test('LinkedIn and GitHub normalize only account identifiers', () {
      expect(CircleSocialPlatform.linkedin.normalize('Dev-Raj'), 'dev-raj');
      expect(
        CircleSocialPlatform.linkedin.normalize('https://evil.example/x'),
        isNull,
      );
      expect(CircleSocialPlatform.github.normalize('Dev-Raj'), 'dev-raj');
      expect(CircleSocialPlatform.github.normalize('-bad-name'), isNull);
    });

    test('YouTube accepts channel URLs and rejects video or external URLs', () {
      const platform = CircleSocialPlatform.youtube;
      expect(
        platform.normalize('https://www.youtube.com/@dimi.dev'),
        '@dimi.dev',
      );
      expect(
        platform.normalize('https://youtube.com/channel/UC12345'),
        'channel/UC12345',
      );
      expect(platform.normalize('https://youtube.com/watch?v=12345'), isNull);
      expect(platform.normalize('https://evil.example/@dimi.dev'), isNull);
    });

    test(
      'connected status requires a valid saved identifier and generated URL',
      () {
        const platform = CircleSocialPlatform.github;
        expect(
          platform.hasValidSavedPair({
            'github_id': 'dimi-dev',
            'github_url': 'https://github.com/dimi-dev',
          }),
          isTrue,
        );
        expect(
          platform.hasValidSavedPair({
            'github_id': 'dimi-dev',
            'github_url': 'https://evil.example/dimi-dev',
          }),
          isFalse,
        );
      },
    );
  });
}
