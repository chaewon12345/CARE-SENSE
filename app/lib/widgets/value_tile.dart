import 'package:flutter/material.dart';

class ValueTile extends StatelessWidget {
  const ValueTile({super.key, required this.label, required this.value,
      required this.unit, required this.icon, required this.tint,
      required this.subtext});
  final String label, value, unit, subtext;
  final IconData icon;
  final Color tint;
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(18),
          border: Border.all(color: const Color(0xffE6EBE9))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(icon, size: 19, color: tint),
          const SizedBox(width: 8),
          Expanded(child: Text(label, style: const TextStyle(fontSize: 12,
              fontWeight: FontWeight.w600, color: Color(0xff55635F)))),
        ]),
        const SizedBox(height: 12),
        Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Text(value, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800)),
          const SizedBox(width: 4),
          Padding(padding: const EdgeInsets.only(bottom: 4),
            child: Text(unit, style: const TextStyle(fontSize: 11,
                color: Color(0xff73827C)))),
        ]),
        const SizedBox(height: 3),
        Text(subtext, style: const TextStyle(fontSize: 10, color: Color(0xff86958F))),
      ]),
    );
  }
}
