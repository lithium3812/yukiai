import 'package:flutter_test/flutter_test.dart';

import 'package:ski_meetup/invite.dart';

void main() {
  group('extractInviteToken', () {
    test('extracts a bare token', () {
      expect(extractInviteToken('Ab3dEf6hJk12'), 'Ab3dEf6hJk12');
    });

    test('extracts the token from an invite sentence', () {
      expect(
        extractInviteToken('Ski Meetupのグループ招待コード：Ab3dEf6hJk12 です'),
        'Ab3dEf6hJk12',
      );
    });

    test('extracts the token from a link', () {
      expect(
        extractInviteToken('https://example.com/join/Ab3dEf6hJk12'),
        'Ab3dEf6hJk12',
      );
    });

    test('trims surrounding whitespace', () {
      expect(extractInviteToken('  Ab3dEf6hJk12\n'), 'Ab3dEf6hJk12');
    });

    test('returns null when there is no token', () {
      expect(extractInviteToken(''), isNull);
      expect(extractInviteToken('招待コードはこちら'), isNull);
      expect(extractInviteToken('short123'), isNull);
    });
  });
}
