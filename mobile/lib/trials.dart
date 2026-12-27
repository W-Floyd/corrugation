import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'platform.dart';

const _key = 'findInBrowser';

/// Whether to offer Find where it is still on trial. Kept on this device only.
final findOnTrial = ValueNotifier(false);

bool get canFindByCamera =>
    hasLabelCamera && (!labelCameraOnTrial || findOnTrial.value);

Future<void> loadTrials() async =>
    findOnTrial.value = await SharedPreferencesAsync().getBool(_key) ?? false;

Future<void> setFindOnTrial(bool on) async {
  findOnTrial.value = on;
  await SharedPreferencesAsync().setBool(_key, on);
}
