/// Invite tokens are 12-character alphanumeric codes. Users may paste
/// the bare token, an invite sentence containing it, or a link whose
/// path/query contains it; this extracts the token in all those cases.
final RegExp _tokenPattern = RegExp(r'[A-Za-z0-9]{12}');

/// Returns the first 12-character invite token found in [input],
/// or null when there is none.
String? extractInviteToken(String input) {
  final match = _tokenPattern.firstMatch(input.trim());
  return match?.group(0);
}

/// The text copied by the "copy invite code" button. With a
/// [resortName] it reads `Yukiaiのグループ招待コード（斑尾高原）：CODE`.
///
/// Everything before the code must stay free of 12+ character ASCII
/// alphanumeric runs, because [extractInviteToken] takes the first one
/// (test/invite_test.dart pins this for every registry resort).
String inviteCopyText(String token, {String? resortName}) {
  final resort = resortName == null ? '' : '（$resortName）';
  return 'Yukiaiのグループ招待コード$resort：$token';
}
