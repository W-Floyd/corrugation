import 'package:shared_preferences/shared_preferences.dart';

const _key = 'recentHomes';
const _most = 3;

/// The containers last picked to move things to, latest first. Kept on this device only.
final recentHomes = <int>[];

Future<void> loadRecentHomes() async {
  final saved = await SharedPreferencesAsync().getStringList(_key);
  recentHomes
    ..clear()
    ..addAll([...?saved?.map(int.tryParse).nonNulls]);
}

Future<void> rememberHome(int id) async {
  // The top level is always offered.
  if (id == 0) return;
  recentHomes
    ..remove(id)
    ..insert(0, id);
  if (recentHomes.length > _most) recentHomes.length = _most;
  try {
    await SharedPreferencesAsync().setStringList(_key, [
      for (final id in recentHomes) '$id',
    ]);
  } catch (_) {
    // Remembered until the app closes, then.
  }
}
