import 'dart:math' as math;

import 'package:flutter/rendering.dart' show OverflowBoxFit;
import 'package:material_ui/material_ui.dart';

import 'freshness.dart';

/// Map markers for group members (user decision 2026-12-13): yourself
/// and your friends are different objects, not one pin in two colours.
///
/// - Self: an orange navigation arrow in a white disc with an orange
///   halo, rotated to the direction of travel when the local GPS fix
///   has one ([validHeading]); otherwise it points up (or keeps the last
///   valid heading the map page remembered).
/// - Friend: a coloured dot with a white border and a soft halo.
///
/// Both carry the same name + freshness chip above the symbol (only the
/// name is ever ellipsized). The marker box is laid out symmetrically around the symbol, so with
/// [Alignment.center] (flutter_map's default) the symbol's centre sits
/// exactly on the member's coordinate and the chip floats above it.

/// Diameter of the symbol (self disc or friend dot slot), logical px.
const double kMemberSymbolSize = 28;

/// Space reserved above the symbol for the name + freshness chip.
const double kMemberLabelSlot = 22;

/// Marker box size. The height mirrors the label slot below the symbol
/// so the symbol is the box's centre.
const double kMemberMarkerWidth = 120;
const double kMemberMarkerHeight = kMemberSymbolSize + 2 * kMemberLabelSlot;

/// Below this ground speed (m/s) the platform's course over ground is
/// noise (or a 0.0 placeholder), so it is not used as a heading.
const double kMinHeadingSpeed = 0.5;

/// Self colours: orange while fresh or fading, grey once stale.
final Color kSelfColor = Colors.orange.shade800;

/// Friend dot colour per freshness tier (same scheme as the old pins).
Color friendColor(FreshnessTier tier) => switch (tier) {
  FreshnessTier.fresh => Colors.blue,
  FreshnessTier.fading => Colors.blue.withValues(alpha: 0.45),
  FreshnessTier.stale => Colors.grey,
};

/// The course over ground in degrees clockwise from north (0 <= h < 360)
/// if this fix has a usable one, else null.
///
/// geolocator's `Position.heading` is course over ground; it reads 0.0
/// when unavailable (Android, stationary devices) and iOS reports a
/// negative course when invalid. A fix slower than [kMinHeadingSpeed]
/// is treated as having no heading, which also rejects the 0.0
/// placeholder of a device standing still.
double? validHeading({required double heading, required double speed}) {
  if (!heading.isFinite || heading < 0 || heading > 360) return null;
  if (!speed.isFinite || speed < kMinHeadingSpeed) return null;
  return heading == 360 ? 0 : heading;
}

/// Smallest heading change (degrees) worth redrawing the self arrow for.
/// GPS course jitters by a degree or two between fixes; each update
/// rebuilds the map page, so smaller changes are ignored.
const double kHeadingUpdateThreshold = 3;

/// Whether [next] differs enough from the shown [previous] heading to
/// update the arrow. Compares the shortest angle, so 359 -> 1 is 2 deg.
/// No previous heading (arrow still points up) always updates.
bool headingChanged(double? previous, double next) {
  if (previous == null) return true;
  final diff = (next - previous).abs() % 360;
  return math.min(diff, 360 - diff) >= kHeadingUpdateThreshold;
}

/// Widest the name part of a chip may be at text scale 1.0 (scaled with
/// the user's text size). Longer names are ellipsized; the freshness
/// part after the name is never truncated.
const double kMemberNameMaxWidth = 64;

String _freshnessText(DateTime updatedAt, DateTime now) =>
    freshnessTier(updatedAt, now) == FreshnessTier.stale
    ? staleLabel(updatedAt, now)
    : freshnessLabel(updatedAt, now);

/// Name + freshness chip. Only the name can be ellipsized; the
/// freshness ("・15分前（最終確認 12:00）") always shows in full, so an
/// old position can never look new because its age was cut off.
class _Chip extends StatelessWidget {
  const _Chip({required this.name, required this.freshness});

  final String name;
  final String freshness;

  @override
  Widget build(BuildContext context) {
    const style = TextStyle(fontSize: 11);
    final nameMax = MediaQuery.textScalerOf(context).scale(kMemberNameMaxWidth);
    return Container(
      key: const ValueKey('member-marker-chip'),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.9),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: nameMax),
            child: Text(
              name,
              key: const ValueKey('member-marker-name'),
              style: style,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Text(
            '・$freshness',
            key: const ValueKey('member-marker-freshness'),
            style: style,
            maxLines: 1,
            softWrap: false,
          ),
        ],
      ),
    );
  }
}

/// Symbol centred in the marker box, chip directly above it.
///
/// The box size is fixed (flutter_map needs it) and symmetric around the
/// symbol, but the chip is not confined to it: it is anchored by its
/// bottom edge to the top of the symbol and may grow upwards (large text
/// scale) and sideways (long stale label) past the box without being
/// clipped. It is painted after the symbol, so it sits above the halo.
class _MarkerFrame extends StatelessWidget {
  const _MarkerFrame({
    required this.name,
    required this.freshness,
    required this.symbol,
  });

  final String name;
  final String freshness;
  final Widget symbol;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: kMemberMarkerWidth,
      height: kMemberMarkerHeight,
      child: Stack(
        alignment: Alignment.center,
        clipBehavior: Clip.none,
        children: [
          SizedBox.square(dimension: kMemberSymbolSize, child: symbol),
          Positioned(
            left: 0,
            right: 0,
            // Bottom of the chip = top of the symbol.
            bottom: kMemberLabelSlot + kMemberSymbolSize,
            child: OverflowBox(
              minWidth: 0,
              maxWidth: double.infinity,
              fit: OverflowBoxFit.deferToChild,
              alignment: Alignment.bottomCenter,
              child: _Chip(name: name, freshness: freshness),
            ),
          ),
        ],
      ),
    );
  }
}

/// Your own position: heading arrow, not a dot.
class SelfMarker extends StatelessWidget {
  const SelfMarker({
    super.key,
    required this.name,
    required this.updatedAt,
    required this.now,
    this.headingDegrees,
  });

  final String name;
  final DateTime updatedAt;
  final DateTime now;

  /// Direction of travel, degrees clockwise from north. Null: point up.
  final double? headingDegrees;

  @override
  Widget build(BuildContext context) {
    final stale = freshnessTier(updatedAt, now) == FreshnessTier.stale;
    final color = stale ? Colors.grey : kSelfColor;
    return _MarkerFrame(
      name: name,
      freshness: _freshnessText(updatedAt, now),
      symbol: DecoratedBox(
        key: const ValueKey('self-marker'),
        decoration: BoxDecoration(
          color: Colors.white,
          shape: BoxShape.circle,
          border: Border.all(color: color, width: 2),
          boxShadow: [
            BoxShadow(
              color: color.withValues(alpha: 0.45),
              blurRadius: 6,
              spreadRadius: 2,
            ),
          ],
        ),
        child: Center(
          child: Transform.rotate(
            key: const ValueKey('self-marker-heading'),
            angle: (headingDegrees ?? 0) * math.pi / 180,
            child: Icon(Icons.navigation, color: color, size: 20),
          ),
        ),
      ),
    );
  }
}

/// A friend's position: coloured dot with white border and halo.
class FriendMarker extends StatelessWidget {
  const FriendMarker({
    super.key,
    required this.name,
    required this.updatedAt,
    required this.now,
  });

  final String name;
  final DateTime updatedAt;
  final DateTime now;

  /// Dot diameter including the white border.
  static const double dotSize = 18;

  @override
  Widget build(BuildContext context) {
    final color = friendColor(freshnessTier(updatedAt, now));
    return _MarkerFrame(
      name: name,
      freshness: _freshnessText(updatedAt, now),
      symbol: Center(
        child: Container(
          key: const ValueKey('friend-marker-dot'),
          width: dotSize,
          height: dotSize,
          decoration: BoxDecoration(
            color: color,
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white, width: 3),
            boxShadow: [
              BoxShadow(
                color: color.withValues(alpha: 0.35),
                blurRadius: 6,
                spreadRadius: 3,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
