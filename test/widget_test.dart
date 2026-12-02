import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ski_meetup/main.dart';

void main() {
  testWidgets('App without a stored session shows the home page', (
    WidgetTester tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(const SkiMeetupApp());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('グループを作る'), findsWidgets);
    expect(find.text('参加する'), findsOneWidget);
  });
}
