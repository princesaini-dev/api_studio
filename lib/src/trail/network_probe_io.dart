import 'dart:async';
import 'dart:io';

/// Whether any of [targets] (host, port) accepts a connection. Nothing is
/// sent; the connection is closed at once. Generous timeout: a slow mobile
/// network is not "no internet".
Future<bool?> canReachAny(List<(String, int)> targets) {
  final result = Completer<bool?>();
  var pending = targets.length;
  for (final (host, port) in targets) {
    Socket.connect(host, port, timeout: const Duration(seconds: 5)).then(
      (socket) {
        socket.destroy();
        if (!result.isCompleted) result.complete(true);
      },
      onError: (Object _) {
        if (--pending == 0 && !result.isCompleted) result.complete(false);
      },
    );
  }
  return result.future;
}

/// `Wi-Fi`, `mobile data`, `ethernet`, `other`, or `none` when the device
/// has no network at all. Read from the interface names without any
/// network traffic; `null` if it cannot be told.
Future<String?> connectionType() async {
  try {
    final names = [
      for (final i in await NetworkInterface.list()) i.name.toLowerCase(),
    ];
    if (names.isEmpty) return 'none';
    bool has(List<String> prefixes) =>
        names.any((n) => prefixes.any(n.startsWith));
    if (Platform.isAndroid) {
      // Mobile interfaces can stay up for calls while on Wi-Fi.
      if (has(const ['wlan'])) return 'Wi-Fi';
      if (has(const ['rmnet', 'ccmni', 'pdp', 'wwan'])) return 'mobile data';
      if (has(const ['eth'])) return 'ethernet';
    } else if (Platform.isIOS) {
      if (has(const ['en'])) return 'Wi-Fi';
      if (has(const ['pdp_ip'])) return 'mobile data';
    }
    return 'other';
  } catch (_) {
    return null;
  }
}
