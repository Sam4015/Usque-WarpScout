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
  });

  final WarpScoutProtocol protocol;
  final bool ipv6;
  final bool checkTelegram;

  Map<String, Object> toPayload() => {
    'protocol': protocol.wireName,
    'ipv6': ipv6,
    'checkTelegram': checkTelegram,
    'port': 443,
    'timeoutSec': 5,
    'jobs': 8,
    'samplePerSubnet': 4,
    'tunnelPingCount': 3,
    'masqueAttempts': 2,
    'mtu': 1280,
    'bestBy': 'ping',
  };
}

/// Converts a completed mobileapi scan event to the existing v1 local
/// endpoint-import format. Failed candidates never become selectable.
String warpScoutCompletedReport(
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

  final working = <Map<String, Object>>[];
  final seen = <String>{};
  for (final item in report['results'] as List) {
    if (item is! Map || item['working'] != true) continue;
    final endpoint = item['endpoint'];
    if (endpoint is! String || endpoint.length > 128) continue;
    final split = endpoint.lastIndexOf(':');
    if (split <= 0) continue;
    var host = endpoint.substring(0, split);
    if (host.startsWith('[') && host.endsWith(']')) {
      host = host.substring(1, host.length - 1);
    }
    final ip = InternetAddress.tryParse(host);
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
    for (final entry in const {
      'endpointPingMs': 'ping_ms',
      'tunnelPingMs': 'tun_ping_ms',
      'lossPercent': 'loss_pct',
      'speedMbps': 'speed_mbps',
    }.entries) {
      final value = item[entry.key];
      if (value is num && value.isFinite && value >= 0) {
        row[entry.value] = value;
      }
    }
    if (item['telegram'] case final bool available) {
      row['telegram'] = available;
    }
    working.add(row);
    if (working.length == 256) break;
  }
  if (working.isEmpty) {
    throw const FormatException('No working MASQUE endpoints');
  }
  return jsonEncode({
    'version': 1,
    'proto': expectedProtocol.wireName,
    'working': working,
  });
}
