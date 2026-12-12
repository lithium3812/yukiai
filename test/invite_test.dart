import 'package:flutter_test/flutter_test.dart';

import 'package:yukiai/invite.dart';
import 'package:yukiai/resorts.dart';

void main() {
  group('extractInviteToken', () {
    test('extracts a bare token', () {
      expect(extractInviteToken('Ab3dEf6hJk12'), 'Ab3dEf6hJk12');
    });

    test('extracts the token from an invite sentence', () {
      expect(
        extractInviteToken('Yukiaiのグループ招待コード：Ab3dEf6hJk12 です'),
        'Ab3dEf6hJk12',
      );
    });

    test('extracts the token from a link', () {
      expect(
        extractInviteToken('https://example.com/join/Ab3dEf6hJk12'),
        'Ab3dEf6hJk12',
      );
    });

    test('extracts the token from a link query parameter', () {
      expect(
        extractInviteToken('https://example.com/join?code=Ab3dEf6hJk12&x=1'),
        'Ab3dEf6hJk12',
      );
    });

    test('does not slice a token out of a longer word in a URL', () {
      // "supercalifragilistic" is 20 alphanumerics: without boundaries its
      // first 12 characters would be taken as the token.
      expect(
        extractInviteToken(
          'https://supercalifragilistic.example.com/join/Ab3dEf6hJk12',
        ),
        'Ab3dEf6hJk12',
      );
    });

    test('a 13+ character run is not a token', () {
      expect(extractInviteToken('Ab3dEf6hJk12X'), isNull);
      expect(
        extractInviteToken('https://example.com/abcdefghijklmnop'),
        isNull,
      );
    });

    test('a token next to Japanese text is still found', () {
      expect(extractInviteToken('コード:Ab3dEf6hJk12です'), 'Ab3dEf6hJk12');
    });

    test('trims surrounding whitespace', () {
      expect(extractInviteToken('  Ab3dEf6hJk12\n'), 'Ab3dEf6hJk12');
    });

    test('extracts the token from the copied invite text of every resort', () {
      for (final resort in kResorts) {
        final text = inviteCopyText(
          'Ab3dEf6hJk12',
          resortName: resort.shortName,
        );
        expect(extractInviteToken(text), 'Ab3dEf6hJk12', reason: resort.id);
      }
    });

    test('returns null when there is no token', () {
      expect(extractInviteToken(''), isNull);
      expect(extractInviteToken('招待コードはこちら'), isNull);
      expect(extractInviteToken('short123'), isNull);
    });
  });

  group('inviteCopyText', () {
    test('shows the resort name before the code', () {
      expect(
        inviteCopyText('Ab3dEf6hJk12', resortName: kMadarao.shortName),
        'Yukiaiのグループ招待コード（斑尾高原）：Ab3dEf6hJk12',
      );
    });

    test('without a resort name keeps the original text', () {
      expect(inviteCopyText('Ab3dEf6hJk12'), 'Yukiaiのグループ招待コード：Ab3dEf6hJk12');
      expect(
        extractInviteToken(inviteCopyText('Ab3dEf6hJk12')),
        'Ab3dEf6hJk12',
      );
    });
  });
}
