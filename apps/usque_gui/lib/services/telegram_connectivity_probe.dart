import 'dart:async';
import 'dart:collection';
import 'dart:math';
import 'dart:io';
import 'dart:typed_data';

class TelegramConnectivityResult {
  const TelegramConnectivityResult({
    required this.reachable,
    this.latencyMs,
    this.dataCenter,
  });

  final bool reachable;
  final int? latencyMs;
  final String? dataCenter;
}

/// Checks Telegram's unauthenticated MTProto transport handshake.
///
/// Call only while Usque's Android VPN tunnel is connected. These sockets are
/// intentionally not protected/bound to the physical network: Android routes
/// them through the currently active Usque TUN, so the result belongs to the
/// selected MASQUE endpoint rather than the phone's direct connection.
class TelegramConnectivityProbe {
  static const List<String> dataCenters = <String>[
    '149.154.175.50',
    '149.154.167.51',
    '149.154.175.100',
    '149.154.167.91',
    '91.108.56.130',
  ];

  static const Duration _timeout = Duration(seconds: 4);

  static Future<TelegramConnectivityResult> check() async {
    final results = await Future.wait<_TelegramDcResult?>(
      dataCenters.map(_probeDataCenter),
    );
    final reachable = results.whereType<_TelegramDcResult>().toList()
      ..sort((a, b) => a.latencyMs.compareTo(b.latencyMs));
    if (reachable.isEmpty) {
      return const TelegramConnectivityResult(reachable: false);
    }
    final fastest = reachable.first;
    return TelegramConnectivityResult(
      reachable: true,
      latencyMs: fastest.latencyMs,
      dataCenter: fastest.address,
    );
  }

  static Future<_TelegramDcResult?> _probeDataCenter(String address) async {
    final watch = Stopwatch()..start();
    Socket? socket;
    _SocketReader? reader;
    try {
      final result = await (() async {
        socket = await Socket.connect(address, 443, timeout: _timeout);
        socket!.setOption(SocketOption.tcpNoDelay, true);
        reader = _SocketReader(socket!);
        final request = _makeRequest();
        socket!.add(request);
        await socket!.flush();

        final header = await reader!.readExactly(4);
        final size = ByteData.sublistView(header).getUint32(0, Endian.little);
        if (size < 40 || size > 1 << 16) return false;
        final body = await reader!.readExactly(size);
        return _validResponse(body, request);
      })().timeout(_timeout);
      if (!result) return null;
      return _TelegramDcResult(
        address: address,
        latencyMs: watch.elapsedMilliseconds,
      );
    } on Object {
      return null;
    } finally {
      await reader?.dispose();
      socket?.destroy();
    }
  }

  static Uint8List _makeRequest() {
    final request = Uint8List(48);
    final data = ByteData.sublistView(request);
    data.setUint32(0, 0xeeeeeeee, Endian.little);
    data.setUint32(4, 40, Endian.little);
    data.setUint64(
      16,
      (DateTime.now().millisecondsSinceEpoch ~/ 1000) << 32,
      Endian.little,
    );
    data.setUint32(24, 20, Endian.little);
    data.setUint32(28, 0xbe7e8ef1, Endian.little);
    final random = Random.secure();
    for (var index = 32; index < request.length; index++) {
      request[index] = random.nextInt(256);
    }
    return request;
  }

  static bool _validResponse(Uint8List body, Uint8List request) {
    if (body.length < 40) return false;
    final data = ByteData.sublistView(body);
    final length = data.getUint32(16, Endian.little);
    if (data.getUint64(0, Endian.little) != 0 ||
        length < 20 ||
        length > body.length - 20 ||
        data.getUint32(20, Endian.little) != 0x05162463) {
      return false;
    }
    for (var index = 0; index < 16; index++) {
      if (body[24 + index] != request[32 + index]) return false;
    }
    return true;
  }
}

class _TelegramDcResult {
  const _TelegramDcResult({
    required this.address,
    required this.latencyMs,
  });

  final String address;
  final int latencyMs;
}

class _SocketReader {
  _SocketReader(Socket socket) {
    _subscription = socket.listen(
      (chunk) {
        _bytes.addAll(chunk);
        _wakeWaiters();
      },
      onError: (Object error) {
        _error = error;
        _wakeWaiters();
      },
      onDone: () {
        _closed = true;
        _wakeWaiters();
      },
      cancelOnError: true,
    );
  }

  final Queue<int> _bytes = Queue<int>();
  final List<Completer<void>> _waiters = <Completer<void>>[];
  late final StreamSubscription<List<int>> _subscription;
  bool _closed = false;
  Object? _error;

  Future<Uint8List> readExactly(int count) async {
    while (_bytes.length < count) {
      if (_error case final error?) throw SocketException(error.toString());
      if (_closed) throw const SocketException('Telegram socket closed');
      final waiter = Completer<void>();
      _waiters.add(waiter);
      await waiter.future;
    }
    return Uint8List.fromList(
      List<int>.generate(count, (_) => _bytes.removeFirst()),
    );
  }

  Future<void> dispose() => _subscription.cancel();

  void _wakeWaiters() {
    for (final waiter in _waiters) {
      if (!waiter.isCompleted) waiter.complete();
    }
    _waiters.clear();
  }
}
