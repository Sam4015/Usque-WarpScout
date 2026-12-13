import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:usque/services/warpscout_scan_codec.dart';

void main() {
  test('scan payload uses native H2 identifier and Telegram flag', () {
    final payload = const WarpScoutScanOptions(
      protocol: WarpScoutProtocol.h2,
      ipv6: true,
    ).toPayload();
    expect(payload['protocol'], 'masque-h2');
    expect(payload['ipv6'], true);
    expect(payload['checkTelegram'], true);
    expect(payload.containsKey('accountJson'), false);
  });

  String completed(String protocol, List<Object> results) => jsonEncode({
    'schemaVersion': 1,
    'type': 'completed',
    'operation': 'scan',
    'payload': {'protocol': protocol, 'results': results},
  });

  test('keeps only working unique IPv4 and IPv6 endpoints', () {
    final input = completed('masque-h2', [
      {
        'endpoint': '162.159.193.10:443',
        'working': true,
        'telegram': false,
        'tunnelPingMs': 12.5,
      },
      {'endpoint': '[2606:4700:103::2]:443', 'working': true},
      {'endpoint': '162.159.193.10:443', 'working': true},
      {'endpoint': '162.159.193.11:443', 'working': false},
      {'endpoint': 'not-an-ip:443', 'working': true},
    ]);
    final report =
        jsonDecode(warpScoutCompletedReport(input, WarpScoutProtocol.h2))
            as Map<String, dynamic>;
    expect(report['proto'], 'masque-h2');
    final rows = report['working'] as List;
    expect(rows, hasLength(2));
    expect(rows[0]['telegram'], false);
    expect(rows[0]['tun_ping_ms'], 12.5);
    expect(rows[1]['ip'], '2606:4700:103::2');
    expect(rows[1].containsKey('telegram'), false);
  });

  test('rejects protocol mismatch, non-completion and empty results', () {
    expect(
      () => warpScoutCompletedReport(
        completed('masque-h2', []),
        WarpScoutProtocol.h3,
      ),
      throwsFormatException,
    );
    expect(
      () => warpScoutCompletedReport(
        '{"schemaVersion":1,"type":"progress"}',
        WarpScoutProtocol.h3,
      ),
      throwsFormatException,
    );
    expect(
      () => warpScoutCompletedReport(
        completed('masque', []),
        WarpScoutProtocol.h3,
      ),
      throwsFormatException,
    );
  });
}
