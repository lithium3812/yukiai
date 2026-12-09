/// A real get_state response captured from the live database
/// (snow-along, 2026-12-09, throwaway group since ended), with the
/// display names replaced. Note the server's actual shapes: uuid strings
/// for every id (including messages[].id), UTC timestamps with
/// microseconds and a `+00:00` offset, and an integral accuracy encoded
/// as a JSON int.
Map<String, dynamic> getStateFixture() => {
  'me': {'is_host': true, 'member_id': 'f3548610-cc42-451c-a829-e3b27d582015'},
  'members': [
    {
      'lat': 36.8536,
      'lng': 138.285,
      'name': 'ゆき',
      'is_host': true,
      'accuracy': 12,
      'member_id': 'f3548610-cc42-451c-a829-e3b27d582015',
      'updated_at': '2026-12-08T16:53:57.590584+00:00',
    },
    {
      'lat': null,
      'lng': null,
      'name': 'あい',
      'is_host': false,
      'accuracy': null,
      'member_id': '3ab1929a-1fe9-44b0-bc63-39555076695c',
      'updated_at': null,
    },
  ],
  'group_id': '11692740-ba9e-4161-a5c3-0b2fac458d38',
  'messages': [
    {
      'id': '4401b7bb-a7ea-4e20-86b1-83e5f3559a4c',
      'code': 6,
      'name': 'あい',
      'member_id': '3ab1929a-1fe9-44b0-bc63-39555076695c',
      'created_at': '2026-12-08T16:53:57.590584+00:00',
    },
  ],
  'expires_at': '2026-12-09T20:00:00+00:00',
  'group_token': '2RBDY5AQGR5C',
  'meeting_pin': {
    'lat': 36.85,
    'lng': 138.28,
    'set_by': '3ab1929a-1fe9-44b0-bc63-39555076695c',
    'updated_at': '2026-12-08T16:53:57.590584+00:00',
  },
};
