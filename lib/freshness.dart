/// Freshness display logic for friend pins (MVP spec).
///
/// Rules decided in the MVP definition:
/// - A pin always shows how old its position is ("○分前").
/// - Up to 3 minutes old: shown normally.
/// - Over 3 minutes: faded.
/// - Over 10 minutes: greyed out, with the absolute time of the last fix
///   ("最後に確認できたのは○時○分") so an old position never looks new.
enum FreshnessTier { fresh, fading, stale }

FreshnessTier freshnessTier(DateTime updatedAt, DateTime now) {
  final age = now.difference(updatedAt);
  if (age <= const Duration(minutes: 3)) return FreshnessTier.fresh;
  if (age <= const Duration(minutes: 10)) return FreshnessTier.fading;
  return FreshnessTier.stale;
}

/// Short relative label, e.g. "たった今", "3分前".
String freshnessLabel(DateTime updatedAt, DateTime now) {
  final age = now.difference(updatedAt);
  if (age.inMinutes < 1) return 'たった今';
  return '${age.inMinutes}分前';
}

/// Label for stale pins: relative plus the absolute time of the last fix.
/// The clock time is shown in the device's local zone (get_state returns
/// UTC timestamps).
String staleLabel(DateTime updatedAt, DateTime now) {
  final local = updatedAt.toLocal();
  final hh = local.hour.toString().padLeft(2, '0');
  final mm = local.minute.toString().padLeft(2, '0');
  return '${freshnessLabel(updatedAt, now)}（最終確認 $hh:$mm）';
}
