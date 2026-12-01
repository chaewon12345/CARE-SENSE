import 'dart:math';
import 'package:flutter/material.dart';
import '../models/sensor_reading.dart';

class SignalChart extends StatelessWidget {
  const SignalChart({super.key, required this.title, required this.unit,
    required this.data, required this.valueOf, required this.color});
  final String title;
  final String unit;
  final List<SensorReading> data;
  final double? Function(SensorReading) valueOf;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final values = data.map(valueOf).whereType<double>().where((x) => x.isFinite).toList();
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(color: Colors.white,
          border: Border.all(color: const Color(0xffE6EBE9)),
          borderRadius: BorderRadius.circular(20)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
          Text(values.isEmpty ? '-- $unit' : '${values.last.toStringAsFixed(unit == 'bpm' ? 0 : 2)} $unit',
              style: TextStyle(fontWeight: FontWeight.w700, color: color)),
        ]),
        const SizedBox(height: 14),
        SizedBox(height: 94, width: double.infinity,
          child: values.length < 2
              ? const Center(child: Text('데이터 수신 대기 중',
                  style: TextStyle(color: Colors.black45)))
              : CustomPaint(painter: _LinePainter(values: values, color: color))),
        const SizedBox(height: 5),
        const Text('최근 최대 3분 · 데모 모드는 합성 데이터',
            style: TextStyle(fontSize: 11, color: Color(0xff83918B))),
      ]),
    );
  }
}

class _LinePainter extends CustomPainter {
  _LinePainter({required this.values, required this.color});
  final List<double> values;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final grid = Paint()..color = const Color(0xffECF0ED)..strokeWidth = 1;
    for (var i = 1; i < 4; i++) {
      final y = size.height * i / 4;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }
    final lowest = values.reduce(min);
    final highest = values.reduce(max);
    final span = max(highest - lowest, .5);
    final path = Path();
    for (var i = 0; i < values.length; i++) {
      final x = size.width * i / (values.length - 1);
      final y = size.height * (.85 - .7 * (values[i] - lowest) / span);
      if (i == 0) { path.moveTo(x, y); } else { path.lineTo(x, y); }
    }
    canvas.drawPath(path, Paint()..color = color..strokeWidth = 2.5
      ..style = PaintingStyle.stroke..strokeCap = StrokeCap.round);
  }
  @override
  bool shouldRepaint(covariant _LinePainter old) =>
      old.values != values || old.color != color;
}
