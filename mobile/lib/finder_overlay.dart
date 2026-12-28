import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'inventory.dart';
import 'label_link.dart';
import 'label_tracker.dart';
import 'look_alikes.dart';

const hitColor = Color(0xFF22C55E);
const _maybeColor = Color(0xFFFBBF24);
const _boxColor = Color(0xFF60A5FA);
const _mutedColor = Color(0xB3D1D5DB);

/// Draws every tracked label; with a search active, those holding a match stand out.
class FinderOverlay extends CustomPainter {
  FinderOverlay({
    required this.tracker,
    required this.inventory,
    required this.holders,
    this.pickable,
    required this.lookAlikes,
    required this.sought,
    required this.elapsed,
    required super.repaint,
  });

  final LabelTracker tracker;
  final Inventory inventory;

  /// Matches by the record holding them; null when not searching.
  final Map<int, List<Record>>? holders;

  /// Whether a label can be picked, if that is what for; those that can't are muted. The record is
  /// the one it leads to.
  final bool Function(LabelLink, Record?)? pickable;

  final LookAlikes lookAlikes;

  /// The name of what the look-alikes look like.
  final String? sought;
  final Duration Function() elapsed;

  @override
  void paint(Canvas canvas, Size size) {
    // Guesses first, under what is known.
    for (final (i, spot) in lookAlikes.spots.indexed) {
      _paintMaybe(canvas, size, spot, caption: i == 0 ? sought : null);
    }
    // Matches last, so nothing covers them.
    final hits = <(TrackedLabel, Record, List<Record>)>[];
    for (final label in tracker.labels) {
      final record = inventory.resolve(label.link);
      final matches = holders?[record?.id];
      if (record != null && matches != null) {
        hits.add((label, record, matches));
      } else {
        _paintLabel(canvas, size, label, record);
      }
    }
    for (final (label, record, matches) in hits) {
      _paintHit(canvas, size, label, record, matches);
    }
  }

  void _paintLabel(Canvas canvas, Size size, TrackedLabel label, Record? r) {
    final muted =
        holders != null || !(pickable?.call(label.link, r) ?? r != null);
    final color = muted ? _mutedColor : _boxColor;
    canvas.drawPath(
      Path()..addPolygon(label.corners, true),
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
    final text = r == null
        ? muted
              ? '${label.link} – unknown'
              : '${label.link}'
        : muted
        ? r.ref ?? r.name
        : r.name;
    _paintPill(
      canvas,
      size,
      Offset(label.center.dx, label.bottom + 4),
      text,
      background: Colors.black54,
      foreground: muted ? _mutedColor : Colors.white,
      fontSize: 12,
    );
  }

  /// Nothing like a match, which is certain.
  void _paintMaybe(Canvas canvas, Size size, Glow spot, {String? caption}) {
    const radius = 40.0;
    const dashes = 12;
    final circle = Rect.fromCircle(center: spot.at, radius: radius);
    canvas.drawCircle(
      spot.at,
      radius,
      Paint()..color = _maybeColor.withValues(alpha: 0.18 * spot.opacity),
    );
    final dash = Paint()
      ..color = _maybeColor.withValues(alpha: 0.9 * spot.opacity)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3;
    for (var i = 0; i < dashes; i++) {
      canvas.drawArc(
        circle,
        i * 2 * math.pi / dashes,
        math.pi / dashes,
        false,
        dash,
      );
    }
    if (caption == null || spot.opacity < 1) return;
    _paintPill(
      canvas,
      size,
      spot.at + const Offset(0, radius + 6),
      'Looks like $caption?',
      background: Colors.black54,
      foreground: _maybeColor,
      fontSize: 12,
    );
  }

  void _paintHit(
    Canvas canvas,
    Size size,
    TrackedLabel label,
    Record r,
    List<Record> matches,
  ) {
    // A distant QR is tiny; keep the marker big enough to spot.
    final radius = math.max(label.radius * 1.3, 32.0);
    final pulse = elapsed().inMilliseconds % 1200 / 1200;
    canvas
      ..drawPath(
        Path()..addPolygon(label.corners, true),
        Paint()..color = hitColor.withValues(alpha: 0.35),
      )
      ..drawCircle(
        label.center,
        radius,
        Paint()
          ..color = hitColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = 5,
      )
      ..drawCircle(
        label.center,
        radius * (1 + pulse * 0.6),
        Paint()
          ..color = hitColor.withValues(alpha: 1 - pulse)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3,
      );
    final more = matches.length > 1 ? ' +${matches.length - 1}' : '';
    final text = matches.first.id == r.id
        ? '${r.name}$more'
        : '${matches.first.name}$more\nin ${r.name}';
    _paintPill(
      canvas,
      size,
      label.center + Offset(0, radius + 8),
      text,
      background: hitColor,
      foreground: Colors.black,
      fontSize: 16,
      ticked: true,
    );
  }

  /// Centres a caption under [anchor], nudged to stay on screen.
  void _paintPill(
    Canvas canvas,
    Size size,
    Offset anchor,
    String text, {
    required Color background,
    required Color foreground,
    required double fontSize,
    bool ticked = false,
  }) {
    final painter = TextPainter(
      text: TextSpan(
        children: [
          // The icon, as browsers would have to fetch another font for a plain ✓.
          if (ticked)
            TextSpan(
              text: String.fromCharCode(Icons.check.codePoint),
              style: const TextStyle(fontFamily: 'MaterialIcons'),
            ),
          TextSpan(text: ticked ? ' $text' : text),
        ],
        style: TextStyle(
          color: foreground,
          fontSize: fontSize,
          fontWeight: FontWeight.w600,
          fontFamily: 'Roboto',
        ),
      ),
      textAlign: TextAlign.center,
      textDirection: TextDirection.ltr,
      maxLines: 2,
      ellipsis: '…',
    )..layout(maxWidth: math.min<double>(220, size.width * 0.6));
    final w = painter.width + 16;
    final h = painter.height + 8;
    final left = math.max(0.0, math.min(anchor.dx - w / 2, size.width - w));
    final rect = Rect.fromLTWH(left, anchor.dy, w, h);
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(8)),
      Paint()..color = background,
    );
    painter
      ..paint(canvas, rect.topLeft + const Offset(8, 4))
      ..dispose();
  }

  @override
  bool shouldRepaint(FinderOverlay old) => true;
}
