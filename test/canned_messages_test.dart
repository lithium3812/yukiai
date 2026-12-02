import 'package:flutter_test/flutter_test.dart';

import 'package:ski_meetup/models.dart';

void main() {
  group('cannedMessageText', () {
    test('maps all six codes to the fixed labels', () {
      expect(cannedMessageText(1), 'ここで待ってる');
      expect(cannedMessageText(2), '先に下りてる');
      expect(cannedMessageText(3), 'リフトで上がるね');
      expect(cannedMessageText(4), '休憩中（レストハウス）');
      expect(cannedMessageText(5), 'もうすぐ着く');
      expect(cannedMessageText(6), '来てほしい');
    });

    test('the fixed set has exactly six entries', () {
      expect(kCannedMessages, hasLength(6));
    });

    test('unknown codes fall back to a generic label', () {
      expect(cannedMessageText(99), contains('99'));
    });
  });
}
