import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:usque/core/usque_theme.dart';
import 'package:usque/widgets/warpscout_scan_dialog.dart';

void main() {
  const channel = MethodChannel('io.github.georgexie2333.usque/warpscout');
  late List<MethodCall> calls;
  late bool allowed;
  late bool complete;
  String? failure;
  bool retrySuccess = false;
  List<Uint8List>? parts;
  WarpScoutSelection? selection;

  Future<void> open(WidgetTester tester, {bool russian = false}) async {
    calls = [];
    allowed = true;
    complete = false;
    failure = null;
    retrySuccess = false;
    parts = null;
    selection = null;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'available') return true;
      if (call.method == 'reportPart') {
        return parts![call.arguments['index'] as int];
      }
      if (call.method != 'status') return null;
      if (parts != null) return {'state': 'completed', 'parts': parts!.length};
      if (retrySuccess && calls.where((c) => c.method == 'start').length == 2) {
        failure = null;
        complete = true;
      }
      if (calls.any((c) => c.method == 'cancel')) {
        return {'state': 'cancelled'};
      }
      if (failure != null) {
        return {'state': 'error', 'code': failure, 'completed': 7, 'total': 7};
      }
      if (!complete) return {'state': 'running', 'completed': 2, 'total': 8};
      return {
        'state': 'completed',
        'event': jsonEncode({
          'schemaVersion': 1,
          'type': 'completed',
          'operation': 'scan',
          'payload': {
            'protocol': 'masque-h2',
            'results': [
              for (final i in [1, 2])
                {
                  'endpoint': '[2606:4700:103::$i]:443',
                  'working': true,
                  'durable': true,
                  'node': 'SVO',
                  'country': 'RU',
                  'nodeLocation': 'Moscow, RU',
                  'tunnelPingMs': 10 * i,
                  'telegram': false,
                  'telegramDcCount': i == 2 ? 4 : 0,
                },
            ],
          },
        }),
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(
      MaterialApp(
        theme: UsqueTheme.light(),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              child: const Text('Open'),
              onPressed: () async {
                selection = await showDialog<WarpScoutSelection>(
                  context: context,
                  builder: (_) => WarpScoutScanDialog(
                    profileId: 'active',
                    russian: russian,
                    canScan: () => allowed,
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }

  testWidgets('H2 IPv6 scan shows progress, Telegram and a selectable result', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(find.text('H2'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('IPv6'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Start'));
    await tester.pump();
    await tester.pump();
    expect(calls.firstWhere((call) => call.method == 'start').arguments, {
      'profile_id': 'active',
      'protocol': 'masque-h2',
      'ipv6': true,
      'checkTelegram': true,
      'durability': false,
      'profileSni': true,
      'timeoutSec': 2,
      'full': false,
    });
    expect(find.text('2 / 8'), findsOneWidget);
    complete = true;
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pumpAndSettle();
    expect(find.textContaining('10.0 ms'), findsOneWidget);
    expect(find.textContaining('Telegram 0/5 · No reply'), findsOneWidget);
    expect(find.textContaining('Telegram 4/5'), findsOneWidget);
    expect(find.textContaining('Telegram unavailable'), findsNothing);
    await tester.tap(find.text('Telegram first'));
    await tester.pumpAndSettle();
    expect(
      tester.widgetList<ListTile>(find.byType(ListTile)).first.key,
      const ValueKey('[2606:4700:103::2]:443'),
    );
    await tester.tap(find.text('[2606:4700:103::2]:443'));
    await tester.pump();
    await tester.tap(find.text('Save and apply'));
    await tester.pumpAndSettle();
    expect(selection?.address, '[2606:4700:103::2]:443');
    expect(jsonDecode(selection!.json)['proto'], 'masque-h2');
  });

  testWidgets(
    'Russian Telegram results distinguish no response from partial success',
    (tester) async {
      await open(tester, russian: true);
      await tester.tap(find.text('H2'));
      await tester.pumpAndSettle();
      complete = true;
      await tester.tap(find.text('Начать'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Telegram 0/5 · Нет ответа'), findsOneWidget);
      expect(find.textContaining('Telegram 4/5'), findsOneWidget);
      expect(find.textContaining('Telegram недоступен'), findsNothing);
    },
  );

  testWidgets('Russian stop cancels, retains no results and allows retry', (
    tester,
  ) async {
    await open(tester, russian: true);
    await tester.tap(find.text('Начать'));
    await tester.pump();
    await tester.pump();
    await tester.tap(find.text('Остановить'));
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pumpAndSettle();
    expect(calls.where((c) => c.method == 'cancel'), hasLength(1));
    expect(find.text('Начать'), findsOneWidget);
    expect(selection, isNull);
  });

  testWidgets('losing the active disconnected profile cancels the scan', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(find.text('Start'));
    await tester.pump();
    allowed = false;
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pumpAndSettle();
    expect(calls.where((c) => c.method == 'cancel'), hasLength(1));
    expect(selection, isNull);
  });

  testWidgets('stability check is opt-in and empty tunnel error allows retry', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(find.text('Extra stability check'));
    await tester.pumpAndSettle();
    failure = 'WARPSCOUT_EMPTY';
    await tester.tap(find.text('Start'));
    await tester.pumpAndSettle();
    expect(
      calls
          .firstWhere((call) => call.method == 'start')
          .arguments['durability'],
      true,
    );
    expect(find.textContaining('No MASQUE tunnel'), findsOneWidget);
    expect(find.text('Start'), findsOneWidget);
    expect(selection, isNull);
  });
  testWidgets('profile and IPv6 errors are distinct from an empty scan', (
    tester,
  ) async {
    await open(tester, russian: true);
    await tester.tap(find.text('IPv6'));
    await tester.pumpAndSettle();
    failure = 'WARPSCOUT_NO_IPV6';
    await tester.tap(find.text('Начать'));
    await tester.pumpAndSettle();
    expect(find.textContaining('нет IPv6'), findsOneWidget);
    failure = 'WARPSCOUT_PROFILE';
    await tester.tap(find.text('Начать'));
    await tester.pumpAndSettle();
    expect(find.textContaining('активный профиль'), findsOneWidget);
    expect(find.textContaining('нет IPv6'), findsNothing);
    expect(selection, isNull);
  });

  testWidgets('phone shows tunnel DNS failure and preserves H2 IPv4 choices', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await open(tester, russian: true);
    await tester.tap(find.text('H2'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Проверять Telegram через туннель'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Дополнительная проверка стабильности'));
    await tester.pumpAndSettle();
    failure = 'WARPSCOUT_DNS';
    await tester.tap(find.text('Начать'));
    await tester.pumpAndSettle();
    expect(find.textContaining('DNS-адрес'), findsOneWidget);
    expect(find.textContaining('Проверено 7 / 7'), findsOneWidget);
    expect(calls.firstWhere((call) => call.method == 'start').arguments, {
      'profile_id': 'active',
      'protocol': 'masque-h2',
      'ipv6': false,
      'checkTelegram': false,
      'durability': true,
      'profileSni': true,
      'timeoutSec': 2,
      'full': false,
    });
    expect(find.textContaining('Ни один туннель'), findsNothing);
    expect(selection, isNull);
  });
  testWidgets('WarpScout defaults and longer timeout are selectable', (
    tester,
  ) async {
    await open(tester);
    final settings = find.text('Scan settings');
    await tester.ensureVisible(settings);
    await tester.tap(settings);
    await tester.pumpAndSettle();
    final engine = find.text('WarpScout').last;
    await tester.ensureVisible(engine);
    await tester.tap(engine);
    await tester.pumpAndSettle();
    final timeout = find.text('Wait 5 seconds instead of 2');
    await tester.ensureVisible(timeout);
    await tester.tap(timeout);
    await tester.pumpAndSettle();
    failure = 'WARPSCOUT_PIN';
    await tester.tap(find.text('Start'));
    await tester.pumpAndSettle();
    final args =
        calls.firstWhere((call) => call.method == 'start').arguments as Map;
    expect(args['profileSni'], false);
    expect(args['timeoutSec'], 5);
    expect(find.textContaining('server key'), findsOneWidget);
    expect(calls.where((c) => c.method == 'start'), hasLength(1));
    expect(selection, isNull);
  });

  testWidgets(
    'WarpScout SNI has one visible fallback after a connection failure',
    (tester) async {
      await open(tester);
      await tester.tap(find.text('H2'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('IPv6'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Scan settings'));
      await tester.tap(find.text('Scan settings'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('WarpScout').last);
      await tester.tap(find.text('WarpScout').last);
      await tester.pumpAndSettle();
      retrySuccess = true;
      failure = 'WARPSCOUT_CONNECT';
      await tester.tap(find.text('Start'));
      await tester.pumpAndSettle();
      expect(
        calls
            .where((c) => c.method == 'start')
            .map((c) => c.arguments['profileSni']),
        [false, true],
      );
      expect(
        find.textContaining('Profile SNI after WarpScout failed'),
        findsOneWidget,
      );
      expect(
        find.textContaining('🇷🇺 COLO SVO · Moscow, RU'),
        findsNWidgets(2),
      );
    },
  );
  testWidgets('full scan reports failed stability checks', (tester) async {
    await open(tester);
    await tester.tap(find.text('H2'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Full WarpScout scan'));
    await tester.pumpAndSettle();
    parts = [
      utf8.encode(
        jsonEncode({
          'schemaVersion': 1,
          'operation': 'scan',
          'type': 'completed',
          'payload': {'protocol': 'masque-h2', 'results': <Object>[]},
        }),
      ),
    ];
    await tester.tap(find.text('Start'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('No tunnel passed the stability check'),
      findsOneWidget,
    );
    expect(find.text('Start'), findsOneWidget);
    expect(selection, isNull);
  });

  testWidgets('full scan decodes chunks and paginates without hiding a port', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(find.text('H2'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Full WarpScout scan'));
    await tester.pumpAndSettle();
    final bytes = utf8.encode(
      jsonEncode({
        'schemaVersion': 1,
        'operation': 'scan',
        'type': 'completed',
        'payload': {
          'testedCount': 3584,
          'protocol': 'masque-h2',
          'results': [
            for (int i = 1; i <= 13; i++)
              {
                'endpoint': '192.0.2.1:$i',
                'durable': true,
                'working': true,
                'node': 'AMS',
                'country': 'NL',
                'nodeLocation': 'Amsterdam, NL',
                'tunnelPingMs': i,
              },
          ],
        },
      }),
    );
    parts = [bytes.sublist(0, 20), bytes.sublist(20)];
    await tester.tap(find.text('Start'));
    await tester.pumpAndSettle();
    final args =
        calls.firstWhere((call) => call.method == 'start').arguments as Map;
    expect(args['full'], true);
    expect(args['durability'], true);
    expect(find.text('1 / 2'), findsOneWidget);
    await tester.ensureVisible(find.byTooltip('Next'));
    await tester.tap(find.byTooltip('Next'));
    await tester.pumpAndSettle();
    expect(find.text('192.0.2.1:13'), findsOneWidget);
    await tester.ensureVisible(find.text('Best port per IP'));
    await tester.tap(find.text('Best port per IP'));
    await tester.pumpAndSettle();
    expect(find.text('192.0.2.1:1'), findsOneWidget);
    expect(find.text('192.0.2.1:13'), findsNothing);
    await tester.tap(find.text('Save list'));
    await tester.pumpAndSettle();
    expect(jsonDecode(selection!.json)['working'], hasLength(1));
  });
}
