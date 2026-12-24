import 'dart:math' as math;

import 'package:flutter/painting.dart';

/// A place on screen that looks like the item sought.
class Glow {
  Glow._(this.at) : _target = at;

  /// Smoothed, in view coordinates.
  Offset at;
  Offset _target;

  /// From 0 to 1, as it fades in and out.
  double opacity = 0;
  bool _going = false;
}

/// Turns each frame's look-alikes into spots that glide and fade rather than jump about.
class LookAlikes {
  static const _glideMs = 60.0;
  static const _fadeMs = 150.0;

  /// How far a spot can move and still be the same one.
  static const _near = 72.0;

  /// Best first.
  List<Glow> spots = [];
  Duration _lastTick = Duration.zero;

  bool get any => spots.any((s) => !s._going);

  /// Takes the places now found, best first.
  void show(Iterable<Offset> places) {
    final free = [...spots];
    final now = <Glow>[];
    for (final place in places) {
      double distance(Glow s) => (s._target - place).distance;
      final near = free.where((s) => distance(s) < _near);
      if (near.isEmpty) {
        now.add(Glow._(place));
      } else {
        final same = near.reduce((a, b) => distance(a) <= distance(b) ? a : b);
        free.remove(same);
        now.add(
          same
            .._target = place
            .._going = false,
        );
      }
    }
    for (final s in free) {
      s._going = true;
    }
    spots = [...now, ...free];
  }

  void tick(Duration now) {
    final dt = (now - _lastTick).inMicroseconds / 1000;
    _lastTick = now;
    final k = 1 - math.exp(-dt / _glideMs);
    for (final s in spots) {
      s
        ..at = Offset.lerp(s.at, s._target, k)!
        ..opacity = (s.opacity + (s._going ? -dt : dt) / _fadeMs).clamp(0, 1);
    }
    spots.removeWhere((s) => s._going && s.opacity == 0);
  }

  void clear() => spots.clear();
}
