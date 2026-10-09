import 'dart:convert';

class SseFrame {
  const SseFrame({required this.event, required this.data, this.id});
  final String event, data;
  final String? id;
}

/// Incremental parser, with bounded memory and no rescanning of a large prefix.
class SseParser {
  SseParser(this.emit, {this.maxBytes = 4 * 1024 * 1024 + 1024});
  final void Function(SseFrame) emit;
  final int maxBytes;
  final List<String> _line = [];
  final List<String> _data = [];
  int _lineBytes = 0, _dataBytes = 0, _lastCodeUnit = 0;
  String _event = 'message';
  String? _id;
  bool _first = true;
  void add(String chunk) {
    if (_first && chunk.isNotEmpty) {
      _first = false;
      if (chunk.startsWith('\uFEFF')) chunk = chunk.substring(1);
    }
    var start = 0;
    while (start < chunk.length) {
      final end = chunk.indexOf('\n', start);
      final part = chunk.substring(start, end < 0 ? chunk.length : end);
      if (part.isNotEmpty) {
        _line.add(part);
        _lineBytes += utf8.encode(part).length;
        if (_lastCodeUnit >= 0xd800 &&
            _lastCodeUnit <= 0xdbff &&
            part.codeUnitAt(0) >= 0xdc00 &&
            part.codeUnitAt(0) <= 0xdfff) {
          _lineBytes -= 2;
        }
        _lastCodeUnit = part.codeUnitAt(part.length - 1);
      }
      if (_lineBytes + _dataBytes > maxBytes) {
        throw const FormatException('stream_too_large');
      }
      if (end < 0) return;
      var line = _line.join();
      if (line.endsWith('\r')) line = line.substring(0, line.length - 1);
      _line.clear();
      _lineBytes = 0;
      _lastCodeUnit = 0;
      start = end + 1;
      if (line.isEmpty) {
        if (_data.isNotEmpty) {
          emit(SseFrame(event: _event, data: _data.join('\n'), id: _id));
        }
        _event = 'message';
        _data.clear();
        _dataBytes = 0;
      } else if (!line.startsWith(':')) {
        final colon = line.indexOf(':');
        final field = colon < 0 ? line : line.substring(0, colon);
        var value = colon < 0 ? '' : line.substring(colon + 1);
        if (value.startsWith(' ')) value = value.substring(1);
        switch (field) {
          case 'event':
            if (line.length > 128) {
              throw const FormatException('stream_too_large');
            }
            _event = value;
          case 'id':
            if (value.length > 4096) {
              throw const FormatException('stream_cursor_too_large');
            }
            if (!value.contains('\u0000')) _id = value.isEmpty ? null : value;
          case 'data':
            _dataBytes += utf8.encode(value).length + (_data.isEmpty ? 0 : 1);
            if (_dataBytes > maxBytes - 1024 && maxBytes >= 1024) {
              throw const FormatException('stream_too_large');
            }
            _data.add(value);
        }
      }
    }
  }
}
