import 'package:flutter_test/flutter_test.dart';

import 'package:ski_meetup/main.dart';

void main() {
  testWidgets('App shows the meetup map page', (WidgetTester tester) async {
    await tester.pumpWidget(const SkiMeetupApp());
    await tester.pump();

    expect(find.text('合流マップ（仮）'), findsOneWidget);
  });
}
