import 'dart:async';

import 'session.dart';
import 'settings.dart';

/// Has [session] use the server's LAN address while on the Wi-Fi [settings] names, and only then:
/// elsewhere, some other machine may have that address, and would be sent the token.
class LanSwitch {
  LanSwitch(this.session, this.settings, {required this.wifiNames});

  final Session session;
  final Settings settings;

  /// The name of the Wi-Fi now and as it changes; null when on none.
  final Stream<String?> Function() wifiNames;

  static const _recheck = Duration(seconds: 30);

  StreamSubscription<String?>? _names;
  Timer? _timer;
  int _checks = 0;

  void start() {
    stop();
    if (settings.lan == null) return;
    // Without a name, the normal address will do.
    _names = wifiNames().listen(_onName, onError: (_) => _onName(null));
  }

  /// Until started again; there is no telling what network that will be on.
  void stop() {
    _names?.cancel();
    _onName(null);
  }

  void _onName(String? name) {
    _timer?.cancel();
    _checks++;
    final lan = settings.lan;
    if (lan == null || name != lan.wifi) {
      session.useAddress(session.server);
      return;
    }
    _check(lan.server);
    // The server may come and go while the Wi-Fi stays.
    _timer = Timer.periodic(_recheck, (_) => _check(lan.server));
  }

  Future<void> _check(Uri lan) async {
    final check = ++_checks;
    final there = await session.api.answersAt(lan);
    if (check == _checks) session.useAddress(there ? lan : session.server);
  }
}
