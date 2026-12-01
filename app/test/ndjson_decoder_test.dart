import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:care_sense/services/ndjson_decoder.dart';

void main() {
  test('Combines fragmented BLE notifications into one JSON frame', () {
    final d = NdjsonDecoder();
    expect(d.feed(utf8.encode('{"seq":1,"hr_b')), isEmpty);
    expect(d.feed(utf8.encode('pm":83}\n')), ['{"seq":1,"hr_bpm":83}']);
  });
  test('Separates multiple packets in one BLE notification', () {
    final d = NdjsonDecoder();
    expect(d.feed(utf8.encode('{"seq":1}\n{"seq":2}\n')), [
      '{"seq":1}', '{"seq":2}'
    ]);
  });
  test('Rejects unbounded fragment buffering', () {
    final d = NdjsonDecoder(maxPendingChars: 20);
    expect(d.feed(utf8.encode('01234567890123456789012')), isEmpty);
    expect(d.discardedFrames, 1);
  });
}
