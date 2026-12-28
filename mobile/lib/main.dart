import 'package:flutter/material.dart';

import 'app_router.dart';
import 'home_page.dart';
import 'lan_switch.dart';
import 'platform.dart';
import 'server_page.dart';
import 'session.dart';
import 'settings.dart';
import 'sign_in_page.dart';
import 'recents.dart';
import 'trials.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  initPlatform();
  if (labelCameraOnTrial) await loadTrials();
  await loadRecents();
  final server = fixedServer;
  final settings = server == null
      ? await Settings.load()
      : Settings(server: server);
  runApp(
    CorrugationApp(
      initial: settings == null
          ? null
          : (settings: settings, token: await readToken(settings.server)),
    ),
  );
}

class CorrugationApp extends StatefulWidget {
  const CorrugationApp({super.key, this.initial});

  /// Null until a server has been chosen.
  final ({Settings settings, String? token})? initial;

  @override
  State<CorrugationApp> createState() => _CorrugationAppState();
}

class _CorrugationAppState extends State<CorrugationApp> {
  late Settings? _settings = widget.initial?.settings;
  Session? _session;
  LanSwitch? _lan;
  late final AppLifecycleListener _lifecycle;
  late final _router = AppRouter(
    pageBuilder: () => MaterialPage(child: Builder(builder: _page)),
  );

  @override
  void initState() {
    super.initState();
    if (widget.initial case (:final settings, :final token)?) {
      _connect(settings, token);
      _followWifi(settings);
    }
    _lifecycle = AppLifecycleListener(
      onHide: () => _lan?.stop(),
      onShow: () => _lan?.start(),
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _lan?.stop();
    _session?.dispose();
    _router.dispose();
    super.dispose();
  }

  void _connect(Settings settings, String? token) {
    _session?.dispose();
    _session = Session(
      settings.server,
      token: token,
      saveToken: (token) => writeToken(settings.server, token),
      files: uploadFiles(settings.server),
    )..addListener(_onSession);
    _session!.start();
  }

  void _followWifi(Settings settings) {
    _lan?.stop();
    _lan = LanSwitch(_session!, settings, wifiNames: wifiNames)..start();
  }

  void _onSession() {
    // Nothing opened over the home page outlives being signed in.
    if (_session!.state == SessionState.signedOut) {
      _router.navigatorKey.currentState?.popUntil((r) => r.isFirst);
    }
  }

  Future<void> _save(Settings settings) async {
    await settings.save();
    final moved = settings.server != _settings?.server;
    final token = moved ? await readToken(settings.server) : null;
    if (moved) {
      await forgetRecents();
      _connect(settings, token);
    }
    _followWifi(settings);
    _settings = settings;
    // A record on one server is some other record on the next.
    moved ? _router.reset() : _router.refresh();
  }

  Widget _page(BuildContext context) {
    final settings = _settings;
    final session = _session;
    if (settings == null || session == null) {
      return ServerPage(onSave: _save);
    }
    return ListenableBuilder(
      key: ObjectKey(session),
      listenable: session,
      builder: (context, _) => session.state == SessionState.ready
          ? HomePage(
              settings: settings,
              onSettings: _save,
              session: session,
              router: _router,
            )
          : SignInPage(
              session: session,
              onChangeServer: fixedServer != null
                  ? null
                  : () => Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => ServerPage(
                          current: settings,
                          address: session.address,
                          onSave: _save,
                        ),
                      ),
                    ),
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ThemeData theme(Brightness b) => ThemeData(
      fontFamily: 'Roboto',
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xFF3B82F6),
        brightness: b,
      ),
    );
    return MaterialApp.router(
      title: 'Corrugation',
      theme: theme(Brightness.light),
      darkTheme: theme(Brightness.dark),
      routerDelegate: _router,
      routeInformationParser: const QueryParser(),
    );
  }
}
