import 'dart:convert';

/// Small newline-delimited JSON frame buffer for chunked BLE UART notifications.
/// Firmware protocol is ASCII JSON; non-ASCII bytes should be escaped by JSON.
class NdjsonDecoder {
  final int maxPendingChars;
  NdjsonDecoder({this.maxPendingChars = 16384});
  String _buffer = '';
  int discardedFrames = 0;

  List<String> feed(List<int> bytes) {
    _buffer += utf8.decode(bytes, allowMalformed: true);
    final lines = <String>[];
    while (true) {
      final index = _buffer.indexOf('\n');
      if (index < 0) break;
      final line = _buffer.substring(0, index).trim();
      _buffer = _buffer.substring(index + 1);
      if (line.isNotEmpty) lines.add(line);
    }
    if (_buffer.length > maxPendingChars) {
      _buffer = '';
      discardedFrames++;
    }
    return lines;
  }

  void reset() => _buffer = '';
}
