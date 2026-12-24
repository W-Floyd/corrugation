import 'package:shared_preferences/shared_preferences.dart';

import 'label_link.dart';

/// Another address for the server, for use only on the Wi-Fi named.
typedef Lan = ({String wifi, Uri server});

class Settings {
  const Settings({required this.server, this.labelSite, this.lan});

  final Uri server;

  /// Address printed on the labels, when it differs from [server] (e.g. LAN access).
  final Uri? labelSite;

  final Lan? lan;

  Set<String> get labelSites => {
    siteKey(server),
    if (labelSite != null) siteKey(labelSite!),
    if (lan != null) siteKey(lan!.server),
  };

  static const _serverKey = 'server';
  static const _labelSiteKey = 'labelSite';
  static const _lanWifiKey = 'lanWifi';
  static const _lanServerKey = 'lanServer';

  static Future<Settings?> load() async {
    final prefs = SharedPreferencesAsync();
    final server = parseSite(await prefs.getString(_serverKey) ?? '');
    if (server == null) return null;
    final wifi = await prefs.getString(_lanWifiKey) ?? '';
    final lan = parseSite(await prefs.getString(_lanServerKey) ?? '');
    return Settings(
      server: server,
      labelSite: parseSite(await prefs.getString(_labelSiteKey) ?? ''),
      lan: wifi.isEmpty || lan == null ? null : (wifi: wifi, server: lan),
    );
  }

  Future<void> save() async {
    final prefs = SharedPreferencesAsync();
    await prefs.setString(_serverKey, '$server');
    await prefs.setString(_labelSiteKey, '${labelSite ?? ''}');
    await prefs.setString(_lanWifiKey, lan?.wifi ?? '');
    await prefs.setString(_lanServerKey, '${lan?.server ?? ''}');
  }
}

/// Reduces typed input to an origin, assuming https; null if it isn't one.
Uri? parseSite(String input) {
  var s = input.trim();
  if (s.isEmpty) return null;
  if (!s.contains('://')) s = 'https://$s';
  final uri = Uri.tryParse(s);
  if (uri == null ||
      uri.host.isEmpty ||
      uri.host.contains(RegExp(r'[\s%]')) ||
      !(uri.isScheme('http') || uri.isScheme('https'))) {
    return null;
  }
  return Uri.parse(uri.origin);
}
