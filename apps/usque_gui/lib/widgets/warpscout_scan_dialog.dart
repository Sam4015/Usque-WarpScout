import 'dart:async';
import 'dart:convert';
import 'dart:typed_data' show BytesBuilder;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../core/usque_theme.dart';
import '../services/warpscout_scan_codec.dart';
import 'tv_text_input.dart';
import 'usque_dialog.dart';

typedef WarpScoutSelection = ({String json, String? address});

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
  bool _durability = false;
  bool _profileSni = true;
  bool _longTimeout = false;
  bool _expanded = false;
  bool _running = false;
  bool _stopping = false;
  int _completed = 0;
  int _total = 0;
  String? _error;
  WarpScoutReport? _report;
  WarpScoutSort _sort = WarpScoutSort.latency;
  WarpScoutEndpoint? _selected;
  static const _pageSize = 12;
  int _page = 0;
  bool _full = false;
  bool _fallback = false;
  bool _onePerIp = false;
  int _found = 0;
  String _query = '';

  bool get _useFull => _full && _protocol == WarpScoutProtocol.h2;
  String get _sniLabel => _fallback
      ? t(
          'Profile SNI after WarpScout failed',
          'SNI профиля после неудачи с WarpScout',
        )
      : _profileSni
      ? t('Profile SNI', 'SNI профиля')
      : 'SNI WarpScout';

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

  String _failure(Object? code) => switch (code) {
    'WARPSCOUT_CONNECT' => t(
      'MASQUE connection failed. Check whether this profile connects in Usque. You can increase the timeout in Scan settings.',
      'Не удалось установить соединение MASQUE. Проверьте подключение профиля в Usque. В настройках поиска можно увеличить время ожидания.',
    ),
    'WARPSCOUT_REJECTED' => t(
      'The server rejected WARP authentication. Check the active account.',
      'Сервер отклонил авторизацию WARP. Проверьте активный аккаунт.',
    ),
    'WARPSCOUT_PIN' => t(
      'The server key did not match the WARP profile. The connection was blocked.',
      'Ключ сервера не совпал с ключом в профиле WARP. Подключение отклонено.',
    ),
    'WARPSCOUT_DNS' => t(
      'MASQUE connected, but the tunnel could not resolve the test service via DNS.',
      'Туннель MASQUE открылся, но через него не удалось получить DNS-адрес проверочного сервиса.',
    ),
    'WARPSCOUT_HTTPS' => t(
      'MASQUE connected and DNS worked, but the HTTPS check inside the tunnel failed.',
      'Туннель MASQUE открылся, DNS сработал, но проверка HTTPS через туннель не прошла.',
    ),
    'WARPSCOUT_EMPTY' => t(
      'No MASQUE tunnel responded. Try the other protocol.',
      'Ни один туннель MASQUE не ответил. Попробуйте другой протокол.',
    ),
    'WARPSCOUT_NO_IPV6' => t(
      'IPv6 is unavailable on this network. Try IPv4.',
      'В этой сети нет IPv6. Выберите IPv4.',
    ),
    'WARPSCOUT_NO_IPV4' => t(
      'IPv4 is unavailable on this network. Try IPv6.',
      'В этой сети нет IPv4. Выберите IPv6.',
    ),
    'WARPSCOUT_PROFILE' => t(
      'Cannot use the active WARP identity. Check the selected profile.',
      'Не удалось использовать данные WARP. Проверьте активный профиль.',
    ),
    'WARPSCOUT_VPN_ACTIVE' => t(
      'Check the network and disconnect VPN.',
      'Проверьте подключение к сети и отключите VPN.',
    ),
    'WARPSCOUT_BUSY' => t(
      'The previous scan is still stopping.',
      'Предыдущий поиск ещё завершается.',
    ),
    'WARPSCOUT_SETUP' => t(
      'Could not start the network check.',
      'Не удалось начать проверку сети.',
    ),
    'WARPSCOUT_REPORT_SIZE' => t(
      'Report too large. Try a standard scan.',
      'Отчёт слишком большой. Попробуйте обычный поиск.',
    ),
    'WARPSCOUT_NO_REPORT' => t(
      'WarpScout returned no report.',
      'WarpScout не вернул отчёт.',
    ),
    'WARPSCOUT_UNAVAILABLE' => t(
      'WarpScout could not load.',
      'Не удалось загрузить WarpScout.',
    ),
    _ => t(
      'WarpScout could not complete the scan.',
      'Ошибка движка WarpScout при поиске.',
    ),
  };

  Future<String?> _readReport(Map<String, Object?> state) async {
    if (state['event'] case final String event) return event;
    final count = state['parts'];
    if (count is! int || count < 1 || count > 43) {
      throw const FormatException('Invalid report length');
    }
    final bytes = BytesBuilder(copy: false);
    for (var index = 0; index < count; index++) {
      if (!mounted || _stopping || !widget.canScan()) return null;
      final data = await _channel.invokeMethod<Uint8List>('reportPart', {
        'index': index,
      });
      if (data == null ||
          data.length > 96 * 1024 ||
          bytes.length + data.length > 4 * 1024 * 1024) {
        throw const FormatException('Invalid report part');
      }
      bytes.add(data);
    }
    return utf8.decode(bytes.takeBytes());
  }

  Future<void> _beginScan() => _channel.invokeMethod<void>('start', {
    'profile_id': widget.profileId,
    ...WarpScoutScanOptions(
      protocol: _protocol,
      ipv6: _ipv6,
      checkTelegram: _telegram,
      durability: _durability || _useFull,
      profileSni: _profileSni || _fallback,
      longTimeout: _longTimeout,
      full: _useFull,
    ).toPayload(),
  });

  Future<void> _start() async {
    if (_running || !widget.canScan()) return;
    setState(() {
      _running = true;
      _stopping = false;
      _error = null;
      _report = null;
      _selected = null;
      _sort = WarpScoutSort.latency;
      _page = 0;
      _fallback = false;
      _query = '';
      _onePerIp = false;
      _found = 0;
      _expanded = false;
      _completed = 0;
      _total = 0;
    });
    try {
      final linked = await _channel.invokeMethod<bool>('available');
      if (!mounted) return;
      if (linked != true) {
        setState(() {
          _error = t(
            'Scanner is not included in this build.',
            'Сканер не включён в эту сборку.',
          );
        });
        return;
      }
      if (_stopping || !widget.canScan()) return;
      await _beginScan();
      if (!mounted || _stopping) {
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
              _found = state?['found'] as int? ?? _found;
              _completed = state?['completed'] as int? ?? 0;
              _total = state?['total'] as int? ?? 0;
            });
          case 'completed':
            if (!widget.canScan() || _stopping) return;
            final event = await _readReport(state!);
            if (!mounted || event == null || _stopping || !widget.canScan()) {
              return;
            }
            final report = warpScoutCompletedReport(event, _protocol);
            setState(() {
              _report = report;
              _selected = report.endpoints.first;
            });
            return;
          case 'cancelled':
            return;
          default:
            // No fallback on a key mismatch, authentication failure, VPN or cancellation.
            if (!_profileSni &&
                !_fallback &&
                !_stopping &&
                widget.canScan() &&
                state?['state'] == 'error' &&
                const {
                  'WARPSCOUT_EMPTY',
                  'WARPSCOUT_DNS',
                  'WARPSCOUT_HTTPS',
                  'WARPSCOUT_CONNECT',
                }.contains(state?['code'])) {
              setState(() {
                _fallback = true;
                _completed = _total = _found = 0;
              });
              await _beginScan();
              if (!mounted || _stopping) {
                await _cancel();
                return;
              }
              continue;
            }
            setState(() {
              final completed = state?['completed'] as int? ?? _completed;
              final total = state?['total'] as int? ?? _total;
              final reason = _failure(state?['code']);
              _error = total > 0
                  ? "${t('Checked', 'Проверено')} $completed / $total. $reason"
                  : reason;
            });
            return;
        }
        await Future<void>.delayed(const Duration(milliseconds: 400));
      }
    } on PlatformException catch (error) {
      if (mounted && !_stopping) {
        setState(() => _error = _failure(error.code));
      }
    } on FormatException catch (error) {
      if (mounted && !_stopping) {
        setState(
          () => _error = error is! WarpScoutEmptyReport
              ? t('Invalid WarpScout report.', 'Некорректный отчёт WarpScout.')
              : (_durability || _useFull)
              ? t(
                  'No tunnel passed the stability check. Try a standard scan.',
                  'Туннели не прошли проверку стабильности. Попробуйте обычный поиск.',
                )
              : _failure('WARPSCOUT_EMPTY'),
        );
      }
    } on Object {
      await _cancel();
      if (mounted && !_stopping) {
        setState(() {
          _error = _failure(null);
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

  void _finish({required bool apply}) {
    if (!widget.canScan()) {
      setState(() {
        _report = null;
        _error = t(
          'Profile or connection changed. Scan again.',
          'Профиль или подключение изменились. Повторите поиск.',
        );
      });
      return;
    }
    Navigator.pop<WarpScoutSelection>(context, (
      json: _report!.toImportJson(
        selected: apply ? _selected : null,
        onePerIp: _onePerIp,
      ),
      address: apply ? _selected!.address : null,
    ));
  }

  Widget _results(BuildContext context, WarpScoutReport report) {
    final theme = Theme.of(context);
    final seen = <String>{};
    final rows = report.endpoints.where((ep) {
      if (_query.isNotEmpty &&
          !('${ep.address} ${ep.locationLabel}'.toLowerCase().contains(
            _query,
          ))) {
        return false;
      }
      return !_onePerIp || seen.add(ep.ip);
    }).toList();
    final offset = _page * _pageSize;
    final pages = (rows.length + _pageSize - 1) ~/ _pageSize;
    final saveCount = report.forImport(onePerIp: _onePerIp).length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          t(
            'Working endpoints · ${report.endpoints.length}',
            'Рабочие эндпоинты · ${report.endpoints.length}',
          ),
          style: theme.textTheme.titleSmall,
        ),
        Text(
          [
            '${report.distinctIps} IP',
            if (report.tested > 0)
              t('${report.tested} checked', 'Проверено ${report.tested}'),
            _sniLabel,
          ].join(' · '),
          style: theme.textTheme.bodySmall,
        ),
        if (saveCount <
            (_onePerIp ? report.distinctIps : report.endpoints.length))
          Text(
            t(
              'One list saves up to $saveCount entries in sort order, including the applied endpoint.',
              'В список войдут до $saveCount записей в порядке сортировки, включая применённый адрес.',
            ),
          ),
        if (report.endpoints.length > _pageSize)
          tvTextField(
            decoration: InputDecoration(
              hintText: t('IP, port, COLO or city', 'IP, порт, COLO или город'),
              prefixIcon: const Icon(LucideIcons.search),
            ),
            onChanged: (value) => setState(() {
              _query = value.trim().toLowerCase();
              _page = 0;
            }),
          ),
        if (report.distinctIps < report.endpoints.length)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(t('Best port per IP', 'Лучший порт для каждого IP')),
            value: _onePerIp,
            onChanged: (v) => setState(() {
              _onePerIp = v;
              if (v && _selected != null) {
                _selected = report.endpoints.firstWhere(
                  (ep) => ep.ip == _selected!.ip,
                );
              }
              _page = 0;
            }),
          ),
        const SizedBox(height: 8),
        if (_telegram)
          Text(
            t(
              'Telegram shows how many data centers replied through the tunnel. A partial result can still work.',
              'Показано, сколько дата-центров Telegram ответили через туннель. Telegram может работать и при частичном ответе.',
            ),
            style: theme.textTheme.bodySmall,
          ),
        if (_telegram)
          Wrap(
            spacing: 8,
            children: [
              for (final order in WarpScoutSort.values)
                ChoiceChip(
                  label: Text(
                    order == WarpScoutSort.latency
                        ? t('Latency', 'Задержка')
                        : t('Telegram first', 'Сначала Telegram'),
                  ),
                  selected: _sort == order,
                  onSelected: (_) => setState(() {
                    _sort = order;
                    _page = 0;
                    report.endpoints.sort(
                      (a, b) => WarpScoutEndpoint.compare(a, b, order),
                    );
                    if (_onePerIp && _selected != null) {
                      _selected = report.endpoints.firstWhere(
                        (ep) => ep.ip == _selected!.ip,
                      );
                    }
                  }),
                ),
            ],
          ),
        if (rows.isEmpty) Text(t('No matches', 'Совпадений нет')),
        if (pages > 1)
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              IconButton(
                tooltip: t('Previous', 'Назад'),
                onPressed: _page > 0 ? () => setState(() => _page--) : null,
                icon: const Icon(Icons.chevron_left),
              ),
              Text('${_page + 1} / $pages'),
              IconButton(
                tooltip: t('Next', 'Далее'),
                onPressed: _page + 1 < pages
                    ? () => setState(() => _page++)
                    : null,
                icon: const Icon(Icons.chevron_right),
              ),
            ],
          ),
        if (_selected != null &&
            !rows.skip(offset).take(_pageSize).contains(_selected))
          Text(
            t(
              'Selected · ${_selected!.address}',
              'Выбран · ${_selected!.address}',
            ),
          ),
        for (final ep in rows.skip(offset).take(_pageSize))
          ListTile(
            key: ValueKey(ep.address),
            contentPadding: const EdgeInsets.symmetric(horizontal: 8),
            selected: ep == _selected,
            selectedTileColor: theme.colorScheme.secondaryContainer,
            selectedColor: theme.colorScheme.onSecondaryContainer,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
            title: Text(
              ep.address,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontFamily: UsqueFonts.mono,
              ),
            ),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  ep.locationLabel.isNotEmpty
                      ? ep.locationLabel
                      : t('COLO unavailable', 'Нет данных COLO'),
                  style: theme.textTheme.bodyMedium,
                ),
                Text(
                  [
                    if (ep.latency case final ms?)
                      '${ms.toStringAsFixed(1)} ${t('ms', 'мс')}'
                    else
                      t('No RTT', 'Нет замера'),
                    if (_telegram)
                      switch (ep.telegramDcCount) {
                        0 => t(
                          'Telegram 0/5 · No reply',
                          'Telegram 0/5 · Нет ответа',
                        ),
                        final int count => 'Telegram $count/$telegramDcTotal',
                        null when ep.telegram == false => t(
                          'Telegram unconfirmed',
                          'Telegram не подтверждён',
                        ),
                        null => t('Telegram untested', 'Telegram не проверен'),
                      },
                  ].join(' · '),
                ),
              ],
            ),
            trailing: ep == _selected
                ? const Icon(LucideIcons.check, size: 18)
                : null,
            onTap: () => setState(() => _selected = ep),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_running,
    child: UsqueDialog(
      icon: LucideIcons.search,
      title: 'WarpScout',
      subtitle: t('MASQUE endpoints', 'Эндпоинты MASQUE'),
      scrollable: false,
      content: SingleChildScrollView(
        key: ValueKey(
          _report != null
              ? 'results'
              : _running
              ? 'running'
              : _error != null
              ? 'error'
              : 'setup',
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_report case final report?)
              _results(context, report)
            else ...[
              if (_error case final error?)
                Semantics(
                  liveRegion: true,
                  child: Text(_fallback ? '$_sniLabel. $error' : error),
                )
              else if (_running) ...[
                Text('$_sniLabel · ${t('Found', 'Найдено')} $_found'),
                LinearProgressIndicator(
                  value: _total > 0
                      ? (_completed / _total).clamp(0.0, 1.0).toDouble()
                      : null,
                ),
                Text(
                  _stopping
                      ? t('Stopping…', 'Остановка…')
                      : _total > 0
                      ? '$_completed / $_total'
                      : t('Scanning…', 'Поиск…'),
                ),
              ] else
                Text(
                  t(
                    'Disconnect VPN before scanning.',
                    'Перед поиском отключите VPN.',
                  ),
                ),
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
                        _error = null;
                        _protocol = value.single;
                        _report = null;
                      }),
              ),
              const SizedBox(height: 8),
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: false, label: Text('IPv4')),
                  ButtonSegment(value: true, label: Text('IPv6')),
                ],
                selected: {_ipv6},
                onSelectionChanged: _running
                    ? null
                    : (value) => setState(() {
                        _ipv6 = value.single;
                        _error = null;
                      }),
              ),
              const SizedBox(height: 8),
              if (_protocol == WarpScoutProtocol.h3)
                Text(
                  _ipv6
                      ? t(
                          'H3 checks all 4 built-in IPs on 7 ports each.',
                          'H3 проверяет все 4 встроенных IP по 7 портов.',
                        )
                      : t(
                          'H3 checks both built-in IPs on 7 ports each. For a wider selection use H2.',
                          'H3 проверяет оба встроенных IP по 7 портов. Больше адресов в H2.',
                        ),
                  style: Theme.of(context).textTheme.bodySmall,
                )
              else
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    t('Full WarpScout scan', 'Полный поиск WarpScout'),
                  ),
                  subtitle: Text(
                    _full
                        ? t(
                            '3,584 checks with stability testing. May take a long time.',
                            '3 584 проверки со стабильностью. Может занять много времени.',
                          )
                        : t(
                            'Sample · 10 IPs, 70 checks',
                            'Выборка · 10 IP, 70 проверок',
                          ),
                  ),
                  value: _full,
                  onChanged: _running
                      ? null
                      : (v) => setState(() {
                          _full = v;
                          _error = null;
                        }),
                ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  t(
                    'Check Telegram through the tunnel',
                    'Проверять Telegram через туннель',
                  ),
                ),
                value: _telegram,
                onChanged: _running
                    ? null
                    : (value) => setState(() {
                        _telegram = value;
                        _error = null;
                        _report = null;
                      }),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  t(
                    'Extra stability check',
                    'Дополнительная проверка стабильности',
                  ),
                ),
                value: _durability || _useFull,
                onChanged: _running || _useFull
                    ? null
                    : (value) => setState(() {
                        _durability = value;
                        _error = null;
                      }),
              ),
              TextButton.icon(
                onPressed: _running
                    ? null
                    : () => setState(() => _expanded = !_expanded),
                icon: Icon(_expanded ? Icons.expand_less : Icons.expand_more),
                label: Text(t('Scan settings', 'Настройки поиска')),
              ),
              if (_expanded) ...[
                Text(t('TLS server name (SNI)', 'Имя сервера TLS (SNI)')),
                const SizedBox(height: 6),
                SegmentedButton<bool>(
                  showSelectedIcon: false,
                  segments: [
                    ButtonSegment(
                      value: true,
                      label: Text(t('Profile', 'Профиль')),
                    ),
                    const ButtonSegment(value: false, label: Text('WarpScout')),
                  ],
                  selected: {_profileSni},
                  onSelectionChanged: _running
                      ? null
                      : (values) => setState(() {
                          _profileSni = values.single;
                          _error = null;
                        }),
                ),
                Text(
                  t(
                    'Both options use WarpScout and your WARP account. If WarpScout SNI cannot connect, the app retries with the profile SNI.',
                    'Оба варианта используют WarpScout и ваш аккаунт WARP. Если SNI WarpScout недоступен, поиск повторится с SNI профиля.',
                  ),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    t('Wait 5 seconds instead of 2', 'Ждать 5 секунд вместо 2'),
                  ),
                  value: _longTimeout,
                  onChanged: _running
                      ? null
                      : (value) => setState(() {
                          _longTimeout = value;
                          _error = null;
                        }),
                ),
              ],
            ],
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
        else if (_report != null) ...[
          TextButton(
            onPressed: () => _finish(apply: false),
            child: Text(t('Save list', 'Сохранить список')),
          ),
          FilledButton(
            onPressed: () => _finish(apply: true),
            child: Text(t('Save and apply', 'Сохранить и применить')),
          ),
        ] else
          FilledButton(
            onPressed: widget.canScan() ? _start : null,
            child: Text(t('Start', 'Начать')),
          ),
      ],
    ),
  );
}
