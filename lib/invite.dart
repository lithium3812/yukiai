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
