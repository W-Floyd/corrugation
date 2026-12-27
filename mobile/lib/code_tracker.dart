import 'dart:math' as math;
import 'dart:ui';

import 'label_camera.dart';

class _Track {
  _Track(this.code, [this.missed = 0]);
  final ScannedCode code;
  final int missed;
}

/// Follows known codes from frame to frame by having only the places where each should be read, which
/// is quick enough for every frame. As CodeTracker.kt, for browsers.
class CodeTracker {
  static const _maxMissed = 15;

  var _tracks = <_Track>[];

  /// How far the view has moved in all, so late scan results can catch up.
  Offset drift = Offset.zero;
  Offset _speed = Offset.zero;

  /// Where to look for the known codes in the next frame, of [size], in whole pixels.
  List<Rect> windows(Size size) => [
    for (final t in _tracks) _window(_moved(t.code, _speed), size),
  ];

  /// Takes the codes [found] in the [windows]. Returns them without repeats, as windows overlap.
  List<ScannedCode> follow(List<ScannedCode> found) {
    final seen = <ScannedCode>[];
    for (final code in found) {
      if (!seen.any((c) => _near(c, code))) seen.add(code);
    }
    final moves = <Offset>[];
    final next = <_Track>[];
    final lost = <_Track>[];
    for (final t in _tracks) {
      final expected = _moved(t.code, _speed);
      final code = seen.where((c) => _near(c, expected)).firstOrNull;
      if (code == null) {
        lost.add(t);
      } else {
        moves.add(_center(code) - _center(t.code));
        next.add(_Track(code));
      }
    }
    double median(Iterable<double> v) => (v.toList()..sort())[v.length ~/ 2];
    _speed = moves.isEmpty
        ? Offset.zero
        : Offset(
            median(moves.map((m) => m.dx)),
            median(moves.map((m) => m.dy)),
          );
    drift += _speed;
    // The rest most likely moved the same way.
    for (final t in lost) {
      if (t.missed < _maxMissed) {
        next.add(_Track(_moved(t.code, _speed), t.missed + 1));
      }
    }
    _tracks = [];
    for (final t in next) {
      if (!_tracks.any((o) => _near(o.code, t.code))) _tracks.add(t);
    }
    return seen;
  }

  /// Adds codes from a scan of the frame in which the drift was [at].
  void add(List<ScannedCode> found, Offset at) {
    for (final code in found) {
      final now = _moved(code, drift - at);
      if (!_tracks.any((t) => _near(t.code, now))) _tracks.add(_Track(now));
    }
  }

  void clear() {
    _tracks = [];
    _speed = Offset.zero;
  }

  static ScannedCode _moved(ScannedCode c, Offset by) =>
      (text: c.text, corners: [for (final p in c.corners) p + by]);

  static Offset _center(ScannedCode c) =>
      c.corners.reduce((a, b) => a + b) / c.corners.length.toDouble();

  static double _size(ScannedCode c) => (c.corners[2] - c.corners[0]).distance;

  /// The same code in about the same place: one label may appear on several faces of a box.
  static bool _near(ScannedCode a, ScannedCode b) =>
      a.text == b.text &&
      (_center(a) - _center(b)).distance < math.max(_size(a), _size(b));

  static Rect _window(ScannedCode code, Size size) {
    final xs = code.corners.map((p) => p.dx);
    final ys = code.corners.map((p) => p.dy);
    final margin = _size(code) * 0.7;
    // Never empty, even for a code that has left the frame.
    (double, double) span(Iterable<double> v, double most) {
      final from = (v.reduce(math.min) - margin)
          .floorToDouble()
          .clamp(0, most - 16)
          .toDouble();
      final to = (v.reduce(math.max) + margin)
          .ceilToDouble()
          .clamp(from + 16, most)
          .toDouble();
      return (from, to);
    }

    final (left, right) = span(xs, size.width);
    final (top, bottom) = span(ys, size.height);
    return Rect.fromLTRB(left, top, right, bottom);
  }
}
