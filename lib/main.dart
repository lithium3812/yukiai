import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';

import 'freshness.dart';

void main() {
  runApp(const SkiMeetupApp());
}

class SkiMeetupApp extends StatelessWidget {
  const SkiMeetupApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Ski Meetup',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.blue),
        useMaterial3: true,
      ),
      home: const MeetupMapPage(),
    );
  }
}

/// A friend's last known position, as shared within a day group.
class FriendPin {
  const FriendPin({
    required this.name,
    required this.position,
    required this.updatedAt,
  });

  final String name;
  final LatLng position;
  final DateTime updatedAt;
}

class MeetupMapPage extends StatelessWidget {
  const MeetupMapPage({super.key});

  /// Hakuba Happo-One area — placeholder centre until resort selection lands.
  static const _initialCenter = LatLng(36.7029, 137.8377);

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    // Placeholder pins so the freshness display can be eyeballed.
    // Real pins arrive from the group backend in a later step.
    final friends = <FriendPin>[
      FriendPin(
        name: '自分',
        position: _initialCenter,
        updatedAt: now.subtract(const Duration(seconds: 30)),
      ),
      FriendPin(
        name: '友達A',
        position: const LatLng(36.7055, 137.8420),
        updatedAt: now.subtract(const Duration(minutes: 4)),
      ),
      FriendPin(
        name: '友達B',
        position: const LatLng(36.6980, 137.8300),
        updatedAt: now.subtract(const Duration(minutes: 15)),
      ),
    ];

    return Scaffold(
      appBar: AppBar(title: const Text('合流マップ（仮）')),
      body: FlutterMap(
        options: const MapOptions(
          initialCenter: _initialCenter,
          initialZoom: 14,
        ),
        children: [
          TileLayer(
            urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
            userAgentPackageName: 'app.maeken.ski_meetup',
          ),
          MarkerLayer(
            markers: [
              for (final friend in friends)
                Marker(
                  point: friend.position,
                  width: 110,
                  height: 64,
                  alignment: Alignment.topCenter,
                  child: _PinLabel(friend: friend, now: now),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _PinLabel extends StatelessWidget {
  const _PinLabel({required this.friend, required this.now});

  final FriendPin friend;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final tier = freshnessTier(friend.updatedAt, now);
    final color = switch (tier) {
      FreshnessTier.fresh => Colors.blue,
      FreshnessTier.fading => Colors.blue.withValues(alpha: 0.45),
      FreshnessTier.stale => Colors.grey,
    };
    final label = tier == FreshnessTier.stale
        ? staleLabel(friend.updatedAt, now)
        : freshnessLabel(friend.updatedAt, now);

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.9),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            '${friend.name}・$label',
            style: const TextStyle(fontSize: 11),
            overflow: TextOverflow.ellipsis,
          ),
        ),
        Icon(Icons.location_pin, color: color, size: 32),
      ],
    );
  }
}
