import 'dart:convert';
import 'dart:math';

enum MasqueScanProtocol { h3, h2 }

/// Builds bounded candidate inventories for Usque's native MASQUE probe.
///
/// These are candidate addresses, not presumed-working endpoints. The native
/// engine verifies each candidate with its current WARP identity and TLS pin.
class MasqueDiscovery {
  static const List<int> ports = <int>[443, 500, 1701, 4500, 4443, 8443, 8095];
  static const int addressesPerSubnet = 5;

  static String reportJson(
    MasqueScanProtocol protocol, {
    Random? random,
  }) {
    final candidates = endpoints(protocol, random: random);
    return jsonEncode(<String, Object>{
      'version': 1,
      'proto': protocol == MasqueScanProtocol.h3 ? 'masque' : 'masque-h2',
      'working': candidates
          .map((endpoint) {
            final address = endpoint.$1.contains(':')
                ? '[${endpoint.$1}]'
                : endpoint.$1;
            return <String, Object>{
              'endpoint': '$address:${endpoint.$2}',
              'ip': endpoint.$1,
              'port': endpoint.$2,
            };
          })
          .toList(growable: false),
    });
  }

  /// Returns (IP, port) candidates in the same MASQUE address pools used by
  /// WarpScout, but keeps sampling bounded for a mobile-device scan.
  static List<(String, int)> endpoints(
    MasqueScanProtocol protocol, {
    Random? random,
  }) {
    final addresses = protocol == MasqueScanProtocol.h3
        ? const <String>[
            '162.159.198.1',
            '162.159.198.2',
            '2606:4700:103::1',
            '2606:4700:103::2',
            '2606:4700:104::1',
            '2606:4700:104::2',
          ]
        : _sampleH2Addresses(random ?? Random.secure());

    return <(String, int)>[
      for (final address in addresses)
        for (final port in ports) (address, port),
    ];
  }

  static List<String> _sampleH2Addresses(Random random) {
    final addresses = <String>[];
    for (final prefix in const <String>[
      '162.159.198',
      '162.159.199',
    ]) {
      final octets = <int>{};
      while (octets.length < addressesPerSubnet) {
        octets.add(random.nextInt(256));
      }
      addresses.addAll(octets.map((octet) => '$prefix.$octet'));
    }

    for (final prefix in const <String>[
      '2606:4700:103',
      '2606:4700:104',
    ]) {
      for (var index = 0; index < addressesPerSubnet; index++) {
        final suffix = List<String>.generate(
          4,
          (_) => random.nextInt(0x10000).toRadixString(16),
        );
        // Keep the fourth hextet zero, matching the /48 pool expansion used
        // by WarpScout, and randomize the remaining 64 host bits.
        addresses.add('$prefix:0:${suffix.join(':')}');
      }
    }
    return addresses;
  }
}
