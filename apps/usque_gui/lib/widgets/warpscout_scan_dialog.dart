import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/warpscout_scan_codec.dart';

/// A foreground scan using the optional Android Go engine. Only results and
/// progress cross the method channel, never account credentials.
class WarpScoutScanDialog extends StatefulWidget {
  const WarpScoutScanDialog({
    required this.profileId,
    required this.russian,
    required this.canScan,
    super.key,
  });

  final String profileId;
  final bool russian;
  final bool Function() canScan;

  @override
  State<WarpScoutScanDialog> createState() => _WarpScoutScanDialogState();
}

class _WarpScoutScanDialogState extends State<WarpScoutScanDialog> {
  static const _channel = MethodChannel(
    'io.github.georgexie2333.usque/warpscout',
  );

  WarpScoutProtocol _protocol = WarpScoutProtocol.h3;
  bool _ipv6 = false;
  bool _telegram = true;
  bool _running = false;
  bool _stopping = false;
  int _completed = 0;
  int _total = 0;
  String? _error;
  String? _report;

  String t(String en, String ru) => widget.russian ? ru : en;

  Future<void> _cancel() async {
    try {
      await _channel.invokeMethod<void>('cancel');
    } on PlatformException {
      // The Activity also cancels its own scan on destruction.
    } on MissingPluginException {
      // Optional module not present.
    }
  }

  @override
  void dispose() {
    if (_running) unawaited(_cancel());
    super.dispose();
  }

  Future<void> _start() async {
    if (_running || !widget.canScan()) return;
    setState(() {
      _running = true;
      _stopping = false;
      _error = null;
      _report = null;
      _completed = 0;
      _total = 0;
    });
    try {
      final linked = await _channel.invokeMethod<bool>('available');
      if (!mounted) return;
      if (linked != true) {
        setState(() {
          _error = t('Scanner is not included in this build.', 'Сканер не включён в эту сборку.');
        });
        return;
      }
      if (!widget.canScan()) return;
      await _channel.invokeMethod<void>('start', {
        'profile_id': widget.profileId,
        ...WarpScoutScanOptions(
          protocol: _protocol,
          ipv6: _ipv6,
          checkTelegram: _telegram,
        ).toPayload(),
      });
      if (!mounted) {
        await _cancel();
        return;
      }
      while (mounted) {
        if (!widget.canScan() && !_stopping) {
          setState(() => _stopping = true);
          await _cancel();
        }
        final state = await _channel.invokeMapMethod<String, Object?>('status');
        if (!mounted) return;
        switch (state?['state']) {
          case 'running':
            setState(() {
              _completed = state?['completed'] as int? ?? 0;
              _total = state?['total'] as int? ?? 0;
            });
          case 'completed':
            final report = warpScoutCompletedReport(
              state!['event'] as String,
              _protocol,
            );
            if (!widget.canScan() || _stopping) return;
            setState(() => _report = report);
            return;
          case 'cancelled':
            return;
          default:
            setState(() {
              _error = t('Scan failed or no endpoints found.', 'Ошибка поиска или нет рабочих эндпоинтов.');
            });
            return;
        }
        await Future<void>.delayed(const Duration(milliseconds: 400));
      }
    } on Object {
      if (mounted) {
        setState(() {
          _error = t('Unable to complete scan. Disconnect VPN and try again.', 'Не удалось завершить поиск. Отключите VPN и повторите.');
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _running = false;
          _stopping = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_running,
    child: AlertDialog(
      title: Text(t('Find MASQUE endpoints', 'Поиск эндпоинтов MASQUE')),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(t('Disconnect VPN before scanning.', 'Перед поиском отключите VPN.')),
            const SizedBox(height: 12),
            SegmentedButton<WarpScoutProtocol>(
              segments: const [
                ButtonSegment(value: WarpScoutProtocol.h3, label: Text('H3')),
                ButtonSegment(value: WarpScoutProtocol.h2, label: Text('H2')),
              ],
              selected: {_protocol},
              onSelectionChanged: _running
                  ? null
                  : (value) => setState(() {
                      _protocol = value.single;
                      _report = null;
                    }),
            ),
            SwitchListTile(
              title: const Text('IPv6'),
              value: _ipv6,
              onChanged: _running
                  ? null
                  : (value) => setState(() {
                      _ipv6 = value;
                      _report = null;
                    }),
            ),
            SwitchListTile(
              title: Text(t('Check Telegram', 'Проверять Telegram')),
              value: _telegram,
              onChanged: _running
                  ? null
                  : (value) => setState(() {
                      _telegram = value;
                      _report = null;
                    }),
            ),
            if (_running) ...[
              LinearProgressIndicator(
                value: _total > 0 ? (_completed / _total).clamp(0.0, 1.0).toDouble() : null,
              ),
              Text('$_completed / $_total'),
            ],
            if (_error case final error?) Text(error),
            if (_report != null)
              Text(t('Results ready to import.', 'Результаты готовы к добавлению.')),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _running ? null : () => Navigator.pop(context),
          child: Text(t('Close', 'Закрыть')),
        ),
        if (_running)
          FilledButton(
            onPressed: _stopping
                ? null
                : () {
                    setState(() => _stopping = true);
                    unawaited(_cancel());
                  },
            child: Text(t('Stop', 'Остановить')),
          )
        else if (_report != null)
          FilledButton(
            onPressed: () => Navigator.pop(context, _report),
            child: Text(t('Add endpoints', 'Добавить эндпоинты')),
          )
        else
          FilledButton(
            onPressed: widget.canScan() ? _start : null,
            child: Text(t('Start', 'Начать')),
          ),
      ],
    ),
  );
}
