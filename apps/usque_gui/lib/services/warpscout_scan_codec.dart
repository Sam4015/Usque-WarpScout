import 'dart:convert';
import 'dart:io';

/// Protocol identifiers defined by the WarpScout mobile API.
enum WarpScoutProtocol {
  h3('masque'),
  h2('masque-h2');

  const WarpScoutProtocol(this.wireName);
  final String wireName;
}

/// Builds the scan payload consumed by the native WarpScout Go bridge.
/// Account credentials are deliberately not part of this UI-side model.
class WarpScoutScanOptions {
  const WarpScoutScanOptions({
    required this.protocol,
    this.ipv6 = false,
    this.checkTelegram = true,
    this.durability = false,
    this.profileSni = true,
    this.longTimeout = false,
    this.full = false,
  });

  final WarpScoutProtocol protocol;
  final bool ipv6;
  final bool checkTelegram;
  final bool durability;
  final bool profileSni;
  final bool longTimeout;
  final bool full;

  Map<String, Object> toPayload() => {
    'protocol': protocol.wireName,
    'ipv6': ipv6,
    'checkTelegram': checkTelegram,
    'durability': durability,
    'profileSni': profileSni,
    'timeoutSec': longTimeout ? 5 : 2,
    'full': full && protocol == WarpScoutProtocol.h2,
  };
}

String _code(Object? raw, int size) =>
    raw is String && raw.length == size && RegExp(r'^[a-zA-Z]+$').hasMatch(raw)
    ? raw.toUpperCase()
    : '';

String _flag(String country) => String.fromCharCodes(
  country.codeUnits.map((letter) => letter - 65 + 0x1f1e6),
);

// Usque stores imported subscription metadata as a text note. The COLO
// country is the ISO suffix of the location, not the separate Exit region.
String warpScoutNoteLabel(String note, {bool russian = false}) {
  // Older saved notes do not distinguish zero replies from a partial result.
  note = note
      .replaceFirst(
        RegExp(r'Telegram unavailable$'),
        russian ? 'Telegram не подтверждён' : 'Telegram unconfirmed',
      )
      .replaceFirst(
        RegExp(r'Telegram OK$'),
        russian ? 'Telegram ответил' : 'Telegram responded',
      );
  final location = RegExp(r'(?:^| · |, )([A-Z]{2})(?= · |$)').firstMatch(note);
  return location == null ? note : '${_flag(location[1]!)} $note';
}

// WarpScout's aggregate flag is true only when ALL five DCs respond.
// A false flag on its own does not tell us how many replied.
const telegramDcTotal = 5;

int? _telegramCount(Map<dynamic, dynamic> item) {
  final count = item['telegramDcCount'];
  if (count is int && count >= 0 && count <= telegramDcTotal) return count;
  final replies = item['telegramDcReplies'];
  if (replies is List &&
      replies.length == telegramDcTotal &&
      replies.every((value) => value is bool)) {
    return replies.where((reply) => reply == true).length;
  }
  return item['telegram'] == true ? telegramDcTotal : null;
}

enum WarpScoutSort { latency, telegram }

class WarpScoutEndpoint {
  WarpScoutEndpoint._(this._row);

  final Map<String, Object> _row;
  late final int _importBytes =
      utf8.encode(jsonEncode(jsonEncode(_row))).length + 1;
  String get address => _row['endpoint']! as String;
  String get ip => _row['ip']! as String;
  String get colo => _row['node'] as String? ?? '';
  String get country => _row['node_country'] as String? ?? '';
  String get city => _row['node_city'] as String? ?? '';
  late final String locationLabel = [
    if (country.isNotEmpty) _flag(country),
    [
      if (colo.isNotEmpty) 'COLO $colo',
      [city, country].where((s) => s.isNotEmpty).join(', '),
    ].where((s) => s.isNotEmpty).join(' · '),
  ].where((s) => s.isNotEmpty).join(' ');
  int? get telegramDcCount => _row['telegram_dc_count'] as int?;
  bool? get telegram => _row['telegram'] as bool?;
  num? get latency => (_row['tun_ping_ms'] ?? _row['ping_ms']) as num?;

  static int compare(
    WarpScoutEndpoint a,
    WarpScoutEndpoint b,
    WarpScoutSort sort,
  ) {
    if (sort == WarpScoutSort.telegram) {
      final comparison = (b.telegramDcCount ?? -1).compareTo(
        a.telegramDcCount ?? -1,
      );
      if (comparison != 0) return comparison;
    }
    final comparison = (a.latency ?? double.infinity).compareTo(
      b.latency ?? double.infinity,
    );
    return comparison != 0 ? comparison : a.address.compareTo(b.address);
  }
}

class WarpScoutReport {
  WarpScoutReport(this.protocol, this.endpoints, {this.tested = 0});

  final WarpScoutProtocol protocol;
  final List<WarpScoutEndpoint> endpoints;
  final int tested;
  late final int distinctIps = endpoints.map((e) => e.ip).toSet().length;

  // Preserve the Android request and subscription bounds independently of
  // the number of working results visible in the scanner.
  static const maxSaved = 512;
  List<WarpScoutEndpoint> forImport({
    WarpScoutEndpoint? selected,
    bool onePerIp = false,
  }) {
    final ips = <String>{};
    final rows = <WarpScoutEndpoint>[];
    var remaining = 224 * 1024;
    for (final ep in [?selected, ...endpoints]) {
      if (rows.isNotEmpty && ep == selected) continue;
      if (rows.length >= maxSaved) break;
      if (onePerIp && !ips.add(ep.ip)) continue;
      // report_json is itself a string in the Android command envelope.
      remaining -= ep._importBytes;
      if (remaining < 0) break;
      rows.add(ep);
    }
    return rows;
  }

  String toImportJson({WarpScoutEndpoint? selected, bool onePerIp = false}) =>
      jsonEncode({
        'version': 1,
        'proto': protocol.wireName,
        'working': forImport(
          selected: selected,
          onePerIp: onePerIp,
        ).map((ep) => ep._row).toList(),
      });
}

class WarpScoutEmptyReport extends FormatException {
  const WarpScoutEmptyReport() : super('No working MASQUE endpoints');
}

/// Converts a completed mobileapi scan event to the existing v1 local
/// endpoint-import format. Failed candidates never become selectable.
WarpScoutReport warpScoutCompletedReport(
  String eventJson,
  WarpScoutProtocol expectedProtocol,
) {
  final event = jsonDecode(eventJson);
  if (event is! Map ||
      event['schemaVersion'] != 1 ||
      event['type'] != 'completed' ||
      event['operation'] != 'scan') {
    throw const FormatException('Expected a completed WarpScout scan');
  }
  final report = event['payload'];
  if (report is! Map ||
      report['protocol'] != expectedProtocol.wireName ||
      report['results'] is! List) {
    throw const FormatException('Invalid WarpScout scan report');
  }

  final working = <WarpScoutEndpoint>[];
  final seen = <String>{};
  for (final item in report['results'] as List) {
    if (item is! Map || item['working'] != true || item['durable'] != true) {
      continue;
    }
    final endpoint = item['endpoint'];
    if (endpoint is! String || endpoint.length > 128) continue;
    final split = endpoint.lastIndexOf(':');
    if (split <= 0) continue;
    var host = endpoint.substring(0, split);
    if (host.startsWith('[') && host.endsWith(']')) {
      host = host.substring(1, host.length - 1);
    }
    if (host.contains('%')) continue;
    final parsed = InternetAddress.tryParse(host);
    final ip = parsed == null
        ? null
        : InternetAddress.fromRawAddress(parsed.rawAddress);
    final port = int.tryParse(endpoint.substring(split + 1));
    if (ip == null || port == null || port < 1 || port > 65535) {
      continue;
    }
    final address = ip.type == InternetAddressType.IPv6
        ? '[${ip.address}]:$port'
        : '${ip.address}:$port';
    if (!seen.add(address)) continue;
    final row = <String, Object>{
      'endpoint': address,
      'ip': ip.address,
      'port': port,
      'torn': false,
    };
    final node = _code(item['node'], 3);
    final country = _code(item['country'], 2);
    final region = _code(item['region'], 2);
    if (node.isNotEmpty) row['node'] = node;
    if (country.isNotEmpty) row['node_country'] = country;
    if (region.isNotEmpty) row['seen_as'] = region;
    if (item['nodeLocation'] case final String location) {
      var city = location.trim();
      if (country.isNotEmpty) {
        if (city.toUpperCase() == country) {
          city = '';
        } else if (city.toUpperCase().endsWith(', $country')) {
          city = city.substring(0, city.length - 4).trim();
        }
      }
      if (city.isNotEmpty &&
          city.length <= 64 &&
          RegExp(r"^[\p{L}\p{M} .’'()-]+$", unicode: true).hasMatch(city)) {
        row['node_city'] = city;
      }
    }
    for (final entry in const {
      'endpointPingMs': 'ping_ms',
      'tunnelPingMs': 'tun_ping_ms',
      'lossPercent': 'loss_pct',
      'speedMbps': 'speed_mbps',
    }.entries) {
      final value = item[entry.key];
      if (value is num &&
          value.isFinite &&
          value >= 0 &&
          (entry.key != 'lossPercent' || value <= 100) &&
          (!entry.key.endsWith('PingMs') || value > 0)) {
        row[entry.value] = value;
      }
    }
    final count = _telegramCount(item);
    if (count != null) {
      row['telegram_dc_count'] = count;
      // Usque stores a single response indicator in the local subscription note.
      row['telegram'] = count > 0;
    } else if (item['telegram'] == false) {
      row['telegram'] = false;
    }
    working.add(WarpScoutEndpoint._(row));
  }
  if (working.isEmpty) {
    throw const WarpScoutEmptyReport();
  }
  working.sort(
    (a, b) => WarpScoutEndpoint.compare(a, b, WarpScoutSort.latency),
  );
  final tested = report['testedCount'];
  return WarpScoutReport(
    expectedProtocol,
    working,
    tested: tested is int && tested >= working.length ? tested : 0,
  );
}
