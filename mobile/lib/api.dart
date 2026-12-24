import 'dart:convert';

import 'package:http/http.dart' as http;

import 'inventory.dart';

class UnauthorizedException implements Exception {}

class Api {
  Api(this.server, {this.token, http.Client? client})
    : _client = client ?? http.Client();

  final Uri server;
  final String? token;
  final http.Client _client;

  void close() => _client.close();

  Future<List<Record>> allRecords() =>
      _records({'global': 'true'}, const Duration(seconds: 30));

  /// The site's own search: text, embeddings, and photo suggestions.
  Future<List<Record>> search(String query) => _records({
    'global': 'true',
    'search': query,
    'searchImage': 'true',
    'searchTextEmbedded': 'true',
    'searchTextSubstring': 'true',
    'searchSuggested': 'true',
  }, const Duration(seconds: 15));

  Future<List<Record>> _records(
    Map<String, String> query,
    Duration timeout,
  ) async {
    final response = await _client
        .get(
          server.replace(path: '/api/records', queryParameters: query),
          headers: {if (token != null) 'Authorization': 'Bearer $token'},
        )
        .timeout(timeout);
    if (response.statusCode == 401) throw UnauthorizedException();
    // 207: embeddings still indexing, results partial.
    if (response.statusCode != 200 && response.statusCode != 207) {
      throw http.ClientException('HTTP ${response.statusCode}');
    }
    final body = jsonDecode(utf8.decode(response.bodyBytes)) as List? ?? [];
    return [for (final r in body) Record.fromJson(r as Map<String, dynamic>)];
  }
}
