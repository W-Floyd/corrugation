import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'api.dart';
import 'inventory.dart';
import 'uploads.dart';

/// All records, kept current by the server's live updates.
class RecordStore extends ChangeNotifier {
  RecordStore(
    this.api, {
    Uploads? uploads,
    WebSocketChannel Function(Uri)? connect,
  }) : _connect = connect ?? WebSocketChannel.connect,
       uploads = uploads ?? Uploads(api) {
    this.uploads.refresh = reload;
  }

  final Api api;
  final WebSocketChannel Function(Uri) _connect;

  /// What is still on its way to the server.
  final Uploads uploads;

  /// Null until first loaded.
  Inventory? inventory;

  /// Why the last load failed.
  String? error;

  /// The server can't index anything new, so search by meaning may miss things.
  bool indexerOffline = false;

  final _events = StreamController<String>.broadcast();

  /// The server's raw messages.
  Stream<String> get events => _events.stream;

  WebSocketChannel? _socket;
  Timer? _retry;
  int _loads = 0;
  int _listens = 0;
  Future<void>? _newest;
  bool _disposed = false;

  void start() {
    reload();
    uploads.start();
    _listen();
  }

  /// Catches up after a spell in the background, where connections die unnoticed.
  void resume() {
    reload();
    if (_socket == null) _listen();
  }

  /// Completes once what it shows is at least as new as this call.
  Future<void> reload() => _newest = _reload(++_loads);

  Future<void> _reload(int load) async {
    String? problem;
    Inventory? loaded;
    try {
      loaded = Inventory(await api.allRecords());
    } catch (e) {
      problem = '$e';
    }
    // Reloads overlap, and only the newest counts.
    if (_disposed) return;
    if (load != _loads) return _newest;
    inventory = loaded ?? inventory;
    error = problem;
    notifyListeners();
  }

  /// Follows the server to another address.
  void reconnect() {
    reload();
    _socket?.sink.close();
    _listen();
  }

  Future<void> _listen() async {
    final listen = ++_listens;
    _retry?.cancel();
    if (_disposed) return;
    final socket = _socket = _connect(api.liveUpdates);
    try {
      await socket.ready;
      if (listen != _listens) return;
      // Whatever changed while it was down.
      if (_reconnecting) reload();
      _reconnecting = true;
      await for (final message in socket.stream) {
        if (_disposed || listen != _listens) return;
        if (message is String) _onMessage(message);
      }
    } catch (_) {
      // Retried below, like a normal close.
    }
    if (_disposed || listen != _listens) return;
    _socket = null;
    _reconnecting = true;
    _retry = Timer(const Duration(seconds: 3), _listen);
  }

  bool _reconnecting = false;

  void _onMessage(String message) {
    switch (message) {
      case 'update':
        reload();
      case 'embedding_server_offline' || 'embedding_server_online':
        indexerOffline = message == 'embedding_server_offline';
        notifyListeners();
    }
    _events.add(message);
  }

  @override
  void dispose() {
    _disposed = true;
    if (uploads.refresh == reload) uploads.refresh = null;
    _retry?.cancel();
    _socket?.sink.close();
    _events.close();
    super.dispose();
  }
}
