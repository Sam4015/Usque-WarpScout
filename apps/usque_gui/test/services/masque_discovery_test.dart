import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:usque/services/masque_discovery.dart';

void main() {
  group('MasqueDiscovery', () {
    test('builds the bounded H3 pool across all MASQUE ports', () {
      final report = jsonDecode(
        MasqueDiscovery.reportJson(MasqueScanProtocol.h3),
      ) as Map<String, Object?>;
      final working = report['working']! as List<Object?>;

      expect(report['proto'], 'masque');
      expect(working, hasLength(6 * MasqueDiscovery.ports.length));
      expect(
        working.map((row) => (row! as Map<String, Object?>)['port']).toSet(),
        containsAll(MasqueDiscovery.ports),
      );
    });

    test('samples H2 candidates from both IPv4 and IPv6 /48 pools', () {
      final report = jsonDecode(
        MasqueDiscovery.reportJson(
          MasqueScanProtocol.h2,
          random: Random(42),
        ),
      ) as Map<String, Object?>;
      final working = report['working']! as List<Object?>;
      final addresses = working
          .map((row) => (row! as Map<String, Object?>)['ip'] as String)
          .toSet();

      expect(report['proto'], 'masque-h2');
      expect(working, hasLength(20 * MasqueDiscovery.ports.length));
      for (final row in working) {
        final value = row! as Map<String, Object?>;
        final ip = value['ip']! as String;
        final endpoint = value['endpoint']! as String;
        if (ip.contains(':')) expect(endpoint, startsWith('[$ip]:'));
      }
      expect(addresses.where((ip) => ip.startsWith('162.159.198.')), hasLength(5));
      expect(addresses.where((ip) => ip.startsWith('162.159.199.')), hasLength(5));
      expect(addresses.where((ip) => ip.startsWith('2606:4700:103:0:')), hasLength(5));
      expect(addresses.where((ip) => ip.startsWith('2606:4700:104:0:')), hasLength(5));
    });
  });
}
