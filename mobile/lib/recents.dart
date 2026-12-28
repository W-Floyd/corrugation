import 'package:shared_preferences/shared_preferences.dart';

const _homesKey = 'recentHomes';
const _placesKey = 'recentPlaces';
const _most = 3;

/// The containers last picked to move things to, latest first. Kept on this device only.
final recentHomes = <int>[];

/// The containers last spent time in, latest first. Kept on this device only.
final recentPlaces = <int>[];

Future<void> loadRecents() => Future.wait([
  _load(_homesKey, recentHomes),
  _load(_placesKey, recentPlaces),
]);

Future<void> rememberHome(int id) => _remember(_homesKey, recentHomes, id);
Future<void> rememberPlace(int id) => _remember(_placesKey, recentPlaces, id);

/// For another server, where the same IDs are other records.
Future<void> forgetRecents() async {
  recentHomes.clear();
  recentPlaces.clear();
  await _save(_homesKey, recentHomes);
  await _save(_placesKey, recentPlaces);
}

Future<void> _load(String key, List<int> recent) async {
  final saved = await SharedPreferencesAsync().getStringList(key);
  recent
    ..clear()
    ..addAll([...?saved?.map(int.tryParse).nonNulls]);
}

Future<void> _remember(String key, List<int> recent, int id) async {
  // The top level is always offered.
  if (id == 0 || recent.firstOrNull == id) return;
  recent
    ..remove(id)
    ..insert(0, id);
  if (recent.length > _most) recent.length = _most;
  await _save(key, recent);
}

Future<void> _save(String key, List<int> recent) async {
  try {
    await SharedPreferencesAsync().setStringList(key, [
      for (final id in recent) '$id',
    ]);
  } catch (_) {
    // Remembered until the app closes, then.
  }
}
