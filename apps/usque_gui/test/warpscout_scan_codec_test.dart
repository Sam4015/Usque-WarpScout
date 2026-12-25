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

  test('rejects packet loss outside the percentage range', () {
    final report = warpScoutCompletedReport(
      completed('masque', [
        for (final (i, loss) in [-1, 0, 100, 101].indexed)
          {
            'endpoint': '192.0.2.1:${i + 1}',
            'working': true,
            'durable': true,
            'lossPercent': loss,
          },
      ]),
      WarpScoutProtocol.h3,
    );
    final rows = jsonDecode(report.toImportJson())['working'] as List;
    expect(rows.map((row) => row['loss_pct']), [null, 0, 100, null]);
  });

  test(
    'Telegram counts partial replies, ranks DCs, and imports usable routes',
    () {
      final results = [
        {'telegram': false, 'telegramDcCount': 0},
        {
          'telegram': false,
          'telegramDcCount': 4,
          'telegramDcReplies': [true, true, true, false, true],
        },
        {
          'telegram': false,
          'telegramDcReplies': [false, false, true, false, false],
        },
        {'telegram': true},
        {'telegram': false},
        {
          'telegramDcCount': 6,
          'telegramDcReplies': [true, 0, true, true, true],
        },
        <String, Object>{},
      ];
      final report = warpScoutCompletedReport(
        completed('masque', [
          for (final (i, item) in results.indexed)
            {
              'endpoint': '192.0.2.1:${i + 1}',
              'working': true,
              'durable': true,
              'tunnelPingMs': i + 1,
              ...item,
            },
        ]),
        WarpScoutProtocol.h3,
      );
      expect(report.endpoints.map((ep) => ep.telegramDcCount), [
        0,
        4,
        1,
        5,
        null,
        null,
        null,
      ]);
      expect(report.endpoints.map((ep) => ep.telegram), [
        false,
        true,
        true,
        true,
        false,
        null,
        null,
      ]);
      report.endpoints.sort(
        (a, b) => WarpScoutEndpoint.compare(a, b, WarpScoutSort.telegram),
      );
      expect(report.endpoints.map((ep) => ep.telegramDcCount), [
        5,
        4,
        1,
        0,
        null,
        null,
        null,
      ]);
      final saved = jsonDecode(report.toImportJson())['working'] as List;
      expect(saved[1]['telegram'], true);
      expect(saved[1]['telegram_dc_count'], 4);
      expect(saved[2]['telegram'], true);
      expect(saved[3]['telegram'], false);
      expect(saved.last.containsKey('telegram'), false);
    },
  );

  test('saved flags and ambiguous legacy Telegram status are localized', () {
    expect(
      warpScoutNoteLabel(
        'AMS · Amsterdam, NL · Telegram unavailable',
        russian: true,
      ),
      '🇳🇱 AMS · Amsterdam, NL · Telegram не подтверждён',
    );
    expect(
      warpScoutNoteLabel('Telegram OK', russian: true),
      'Telegram ответил',
    );
    expect(warpScoutNoteLabel('Telegram unavailable'), 'Telegram unconfirmed');
  });

  test('keeps only working unique IPv4 and IPv6 endpoints', () {
    final input = completed('masque-h2', [
      {
        'endpoint': '162.159.193.10:443',
        'durable': true,
        'working': true,
        'telegram': false,
        'tunnelPingMs': 12.5,
      },
      {'endpoint': '[2606:4700:103::2]:443', 'durable': true, 'working': true},
      {'endpoint': '162.159.193.10:443', 'durable': true, 'working': true},
      {'endpoint': '162.159.193.11:443', 'working': false},
      {'endpoint': 'not-an-ip:443', 'durable': true, 'working': true},
    ]);
    final report =
        jsonDecode(
              warpScoutCompletedReport(
                input,
                WarpScoutProtocol.h2,
              ).toImportJson(),
            )
            as Map<String, dynamic>;
    expect(report['proto'], 'masque-h2');
    final rows = report['working'] as List;
    expect(rows, hasLength(2));
    expect(rows[0]['telegram'], false);
    expect(rows[0]['tun_ping_ms'], 12.5);
    expect(rows[1]['ip'], '2606:4700:103::2');
    expect(rows[1].containsKey('telegram'), false);
  });

  test('rejects torn tunnels and sorts stable results by tunnel latency', () {
    final report = warpScoutCompletedReport(
      completed('masque', [
        for (final (host, stable, ms) in [
          (1, false, 1),
          (2, true, 80),
          (3, true, 25),
        ])
          {
            'endpoint': '162.159.193.$host:443',
            'working': true,
            'durable': stable,
            'tunnelPingMs': ms,
            'telegram': host == 2,
          },
      ]),
      WarpScoutProtocol.h3,
    );
    expect(report.endpoints.map((e) => e.latency), [25, 80]);
    report.endpoints.sort(
      (a, b) => WarpScoutEndpoint.compare(a, b, WarpScoutSort.telegram),
    );
    expect(report.endpoints.first.address, '162.159.193.2:443');
    expect(report.toImportJson(), isNot(contains('162.159.193.1:443')));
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

  test('COLO country is distinct from exit and survives local import', () {
    final report = warpScoutCompletedReport(
      completed('masque', [
        {
          'endpoint': '192.0.2.1:443',
          'working': true,
          'durable': true,
          'node': 'fra',
          'country': 'de',
          'nodeLocation': 'Frankfurt, DE',
          'region': 'NL',
        },
        {'endpoint': '192.0.2.1:443', 'working': true, 'durable': true},
        {
          'endpoint': '192.0.2.1:8443',
          'working': true,
          'durable': true,
          'region': 'NL',
          'country': 'XX\n',
          'nodeLocation': 'bad\nname',
        },
      ]),
      WarpScoutProtocol.h3,
    );
    expect(report.endpoints, hasLength(2));
    expect(report.distinctIps, 1);
    expect(
      report.endpoints.first.locationLabel,
      '🇩🇪 COLO FRA · Frankfurt, DE',
    );
    expect(report.endpoints.last.locationLabel, isEmpty);
    final rows = jsonDecode(report.toImportJson())['working'] as List;
    expect(rows.first['node'], 'FRA');
    expect(rows.first['node_city'], 'Frankfurt');
    expect(rows.first['node_country'], 'DE');
    expect(rows.first['seen_as'], 'NL');
    expect(
      warpScoutNoteLabel('FRA · Exit NL · Frankfurt, DE · 5 ms'),
      '🇩🇪 FRA · Exit NL · Frankfurt, DE · 5 ms',
    );
    expect(warpScoutNoteLabel('Exit NL · 5 ms'), 'Exit NL · 5 ms');
    expect(report.forImport(onePerIp: true), hasLength(1));
    expect(
      report
          .forImport(onePerIp: true, selected: report.endpoints.last)
          .single
          .address,
      '192.0.2.1:8443',
    );
  });
  test(
    'full report remains visible and the final selection fits one subscription',
    () {
      final entries = [
        for (var i = 0; i < 512; i++)
          for (var port = 1; port <= 7; port++)
            {
              'endpoint': '[2001:db8::${(i + 1).toRadixString(16)}]:$port',
              'working': true,
              'durable': true,
              'node': 'AMS',
              'nodeLocation': 'Amsterdam, NL',
              'country': 'NL',
            },
      ];
      final report = warpScoutCompletedReport(
        completed('masque-h2', entries),
        WarpScoutProtocol.h2,
      );
      expect(report.endpoints, hasLength(3584));
      expect(report.distinctIps, 512);
      final selected = report.endpoints.last;
      final json = report.toImportJson(selected: selected);
      final rows = jsonDecode(json)['working'] as List;
      expect(rows, hasLength(512));
      expect(rows.first['endpoint'], selected.address);
      expect(
        rows.where((row) => row['endpoint'] == selected.address),
        hasLength(1),
      );
      expect(utf8.encode(jsonEncode(json)).length, lessThan(256 * 1024));
      expect(
        report.forImport(onePerIp: true).map((ep) => ep.ip).toSet(),
        hasLength(512),
      );
    },
  );
  test('standard and full presets respect the selected transport', () {
    expect(
      const WarpScoutScanOptions(
        protocol: WarpScoutProtocol.h3,
        full: true,
      ).toPayload()['full'],
      false,
    );
    expect(
      const WarpScoutScanOptions(
        protocol: WarpScoutProtocol.h2,
        full: true,
      ).toPayload()['full'],
      true,
    );
  });
}
