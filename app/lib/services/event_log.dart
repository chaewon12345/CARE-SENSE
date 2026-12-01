import 'package:flutter/foundation.dart';

/// v0.8.1 app event log.
///
/// Every baseline / alert / GSR-quality decision is recorded with the phone
/// time AND the ESP32 uptime (`t_ms`) of the reading that caused it, so it can
/// be lined up with the PlatformIO `device-monitor-*.log` serial capture.
/// Optionally the controller also sends `E<code>` to the firmware so the code
/// lands in the serial CSV `event` column (see [deviceCodes]).
class EventLogEntry {
  const EventLogEntry({required this.time, required this.kind,
    this.detail = '', this.deviceTms});
  final DateTime time;
  final String kind;
  final String detail;
  final int? deviceTms;

  String toCsv() {
    final d = detail.replaceAll('"', "'");
    return '${time.toIso8601String()},${deviceTms ?? ''},$kind,"$d"';
  }
}

class EventLog {
  EventLog({this.capacity = 5000});
  final int capacity;
  final List<EventLogEntry> entries = [];

  static const csvHeader = 'phone_time,device_t_ms,kind,detail';

  /// Codes sent to the firmware as `E<code>` (serial CSV `event` column).
  /// 1 = BOOT button (firmware), 2 = manual app marker (existing `E2`).
  static const deviceCodes = <String, int>{
    'BASELINE_START': 3,
    'BASELINE_OK': 4,
    'BASELINE_FAIL': 5,
    'ALERT_LIVE': 6,
    'ALERT_PREDICT': 7,
    'EDA_JUMP': 8,
    'EDA_STEP_CONFIRMED': 9,
    'EDA_RECOVERED': 10,
    'EDA_SATURATED': 11,
  };

  EventLogEntry add(String kind, {String detail = '', int? deviceTms, DateTime? time}) {
    final e = EventLogEntry(time: time ?? DateTime.now(), kind: kind,
        detail: detail, deviceTms: deviceTms);
    entries.add(e);
    if (entries.length > capacity) entries.removeAt(0);
    // Visible in `flutter run` / Chrome DevTools console, same style as firmware '#'.
    debugPrint('#EVT,${e.toCsv()}');
    return e;
  }

  void clear() => entries.clear();

  String toCsv() => ([csvHeader, for (final e in entries) e.toCsv()]).join('\n');
}
