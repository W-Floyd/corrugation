import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';

/// The marks the server will print on one sheet, in points from its top left.
class LabelDrawing {
  LabelDrawing.fromJson(Map<String, dynamic> json)
    : _codes = [for (final code in _list(json, 'codes')) _code(code)],
      _texts = [for (final text in _list(json, 'texts')) _Text(text)],
      _outlines = [
        for (final o in _list(json, 'outlines'))
          RRect.fromRectAndRadius(
            Rect.fromLTWH(_at(o, 'x'), _at(o, 'y'), _at(o, 'w'), _at(o, 'h')),
            Radius.circular(_at(o, 'r')),
          ),
      ],
      _ticks = [
        for (final t in _list(json, 'ticks'))
          (
            Offset(_at(t, 'x1'), _at(t, 'y1')),
            Offset(_at(t, 'x2'), _at(t, 'y2')),
          ),
      ];

  final List<Path> _codes;
  final List<_Text> _texts;
  final List<RRect> _outlines;
  final List<(Offset, Offset)> _ticks;

  static List<Map<String, dynamic>> _list(
    Map<String, dynamic> json,
    String key,
  ) => (json[key] as List? ?? const []).cast();

  static double _at(Map<String, dynamic> json, String key) =>
      (json[key] as num).toDouble();

  /// One path, as separate shapes would show seams between them.
  static Path _code(Map<String, dynamic> json) {
    final columns = json['columns'] as int;
    final rows = json['rows'] as int;
    final bits = base64Decode(json['bits'] as String);
    final left = _at(json, 'x');
    final top = _at(json, 'y');
    final width = _at(json, 'w') / columns;
    final height = _at(json, 'h') / rows;
    bool black(int column, int row) {
      final i = row * columns + column;
      return bits[i >> 3] & (0x80 >> (i & 7)) != 0;
    }

    final path = Path();
    for (var row = 0; row < rows; row++) {
      for (var from = 0; from < columns; from++) {
        if (!black(from, row)) continue;
        var to = from + 1;
        while (to < columns && black(to, row)) {
          to++;
        }
        path.addRect(
          Rect.fromLTWH(
            left + from * width,
            top + row * height,
            (to - from) * width,
            height,
          ),
        );
        from = to;
      }
    }
    return path;
  }

  void _paint(Canvas canvas) {
    final ink = Paint();
    for (final code in _codes) {
      canvas.drawPath(code, ink);
    }
    for (final text in _texts) {
      text.paint(canvas);
    }
    final edge = Paint()
      ..style = PaintingStyle.stroke
      ..color = const Color(0xFF666666)
      ..strokeWidth = 0.5;
    for (final outline in _outlines) {
      canvas.drawRRect(outline, edge);
    }
    ink.strokeWidth = 0.75;
    for (final (from, to) in _ticks) {
      canvas.drawLine(from, to, ink);
    }
  }
}

class _Text {
  _Text(Map<String, dynamic> json)
    : about = Offset(
        LabelDrawing._at(json, 'cx'),
        LabelDrawing._at(json, 'cy'),
      ),
      turn = LabelDrawing._at(json, 'turn') * pi / 180,
      at = Offset(LabelDrawing._at(json, 'x'), LabelDrawing._at(json, 'y')),
      width = LabelDrawing._at(json, 'width'),
      tall = LabelDrawing._at(json, 'tall'),
      painter = TextPainter(
        text: TextSpan(
          text: json['text'] as String,
          style: TextStyle(
            fontFamily: 'Roboto',
            fontWeight: FontWeight.bold,
            fontSize: LabelDrawing._at(json, 'size'),
            color: Colors.black,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();

  final Offset about;
  final double turn;
  final Offset at;
  final double width;
  final double tall;
  final TextPainter painter;

  void paint(Canvas canvas) {
    if (painter.width == 0) return;
    canvas
      ..save()
      ..translate(about.dx, about.dy)
      ..rotate(turn)
      ..translate(at.dx, at.dy)
      // Printed in Helvetica, whose letters are of other widths.
      ..scale(width / painter.width, tall);
    painter.paint(
      canvas,
      Offset(
        0,
        -painter.computeDistanceToActualBaseline(TextBaseline.alphabetic),
      ),
    );
    canvas.restore();
  }
}

/// A sheet of paper with [drawing] on it, as wide as there is room for.
class LabelPaper extends StatelessWidget {
  const LabelPaper({super.key, required this.page, this.drawing, this.child});

  final Size page;
  final LabelDrawing? drawing;
  final Widget? child;

  @override
  Widget build(BuildContext context) => AspectRatio(
    aspectRatio: page.aspectRatio,
    child: DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(
        border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
      ),
      child: ColoredBox(
        color: Colors.white,
        child: CustomPaint(painter: _Marks(page, drawing), child: child),
      ),
    ),
  );
}

class _Marks extends CustomPainter {
  _Marks(this.page, this.drawing);

  final Size page;
  final LabelDrawing? drawing;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / page.width);
    drawing?._paint(canvas);
  }

  @override
  bool shouldRepaint(_Marks old) => old.drawing != drawing || old.page != page;
}
