import 'dart:math' as math;

import 'package:flutter/painting.dart';

import 'label_link.dart';

/// Maps a point in a camera frame of [frame] size to a [view] it fills with [BoxFit.cover].
Offset projectToView(Offset p, Size frame, Size view) {
  final scale = math.max(view.width / frame.width, view.height / frame.height);
  return Offset(
    p.dx * scale - (frame.width * scale - view.width) / 2,
    p.dy * scale - (frame.height * scale - view.height) / 2,
  );
}

class Detection {
  const Detection(this.link, this.corners);
  final LabelLink link;
  final List<Offset> corners;
}

class TrackedLabel {
  TrackedLabel._(Detection d, this._seen)
    : link = d.link,
      corners = List.of(d.corners),
      _target = d.corners;

  final LabelLink link;

  /// Smoothed QR corners, in view coordinates.
  final List<Offset> corners;
  List<Offset> _target;
  Duration _seen;

  Offset get center => _center(corners);

  double get bottom => corners.map((p) => p.dy).reduce(math.max);

  double get radius {
    final c = center;
    return corners.map((p) => (p - c).distance).reduce(math.max);
  }
}

Offset _center(List<Offset> pts) =>
    pts.reduce((a, b) => a + b) / pts.length.toDouble();

/// Turns intermittent per-frame detections into steady on-screen labels.
///
/// Decoding misses the odd frame, so labels glide to each new position and outlive short dropouts.
class LabelTracker {
  static const hold = Duration(milliseconds: 700);
  static const _smoothingMs = 20.0;

  final List<TrackedLabel> labels = [];
  Duration _lastTick = Duration.zero;

  void detect(Iterable<Detection> detections, Duration now) {
    // One box may carry the same label on several faces: pair each sighting with the nearest
    // unclaimed track of the same link.
    final free = labels.toSet();
    final moves = <Offset>[];
    for (final d in detections) {
      if (d.corners.length != 4) continue;
      final c = _center(d.corners);
      TrackedLabel? best;
      for (final t in free) {
        if (t.link != d.link) continue;
        if (best == null ||
            (_center(t._target) - c).distance <
                (_center(best._target) - c).distance) {
          best = t;
        }
      }
      if (best == null) {
        labels.add(TrackedLabel._(d, now));
      } else {
        free.remove(best);
        moves.add(c - _center(best._target));
        best
          .._target = d.corners
          .._seen = now;
      }
    }
    // Labels missed this time most likely moved with the rest.
    if (moves.isNotEmpty) {
      double median(Iterable<double> v) => (v.toList()..sort())[v.length ~/ 2];
      final shift = Offset(
        median(moves.map((m) => m.dx)),
        median(moves.map((m) => m.dy)),
      );
      for (final t in free) {
        t._target = [for (final p in t._target) p + shift];
      }
    }
  }

  void tick(Duration now) {
    final dt = (now - _lastTick).inMicroseconds / 1000;
    _lastTick = now;
    labels.removeWhere((t) => now - t._seen > hold);
    final k = 1 - math.exp(-dt / _smoothingMs);
    for (final t in labels) {
      for (var i = 0; i < 4; i++) {
        t.corners[i] = Offset.lerp(t.corners[i], t._target[i], k)!;
      }
    }
  }

  void clear() => labels.clear();

  /// The nearest label within a fingertip of [p].
  TrackedLabel? hitTest(Offset p, {double slop = 24}) {
    final near = labels.where(
      (t) => (t.center - p).distance <= t.radius + slop,
    );
    return near.isEmpty
        ? null
        : near.reduce(
            (a, b) =>
                (a.center - p).distance <= (b.center - p).distance ? a : b,
          );
  }
}
