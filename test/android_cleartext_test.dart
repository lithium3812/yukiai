import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The UI tests (.maestro/) talk to a local Supabase stack over plain
/// HTTP, which Android allows only through a network security config.
/// That exception must exist in debug builds only and only for the
/// local test hosts; release builds keep Android's HTTPS-only default.
void main() {
  const debugConfig =
      'android/app/src/debug/res/xml/network_security_config.xml';
  const allowedHosts = {'10.0.2.2', '127.0.0.1', 'localhost'};

  // Source sets that go into release or profile builds.
  const shippedSourceSets = [
    'android/app/src/main',
    'android/app/src/release',
    'android/app/src/profile',
  ];

  test('release and profile source sets allow no cleartext traffic', () {
    for (final dir in shippedSourceSets) {
      final root = Directory(dir);
      if (!root.existsSync()) continue;
      for (final entity in root.listSync(recursive: true)) {
        if (entity is! File) continue;
        final name = entity.uri.pathSegments.last;
        expect(
          name,
          isNot('network_security_config.xml'),
          reason: '${entity.path} would apply to a shipped build',
        );
        if (name != 'AndroidManifest.xml') continue;
        final manifest = entity.readAsStringSync();
        expect(
          manifest,
          isNot(contains('networkSecurityConfig')),
          reason: entity.path,
        );
        expect(
          manifest,
          isNot(contains('usesCleartextTraffic')),
          reason: entity.path,
        );
      }
    }
  });

  test('debug config permits cleartext only to the local test hosts', () {
    final xml = File(debugConfig).readAsStringSync();
    // No app-wide cleartext switch.
    expect(xml, isNot(contains('<base-config')));
    final hosts = RegExp(r'<domain[^>]*>\s*([^<\s]+)\s*</domain>')
        .allMatches(xml)
        .map((m) => m.group(1))
        .toSet();
    expect(hosts, isNotEmpty);
    expect(allowedHosts.containsAll(hosts), isTrue, reason: '$hosts');
    expect(xml, isNot(contains('includeSubdomains="true"')));
  });
}
