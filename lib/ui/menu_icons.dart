import 'dart:io' show zlib;
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Color;

final Map<int, Uint8List> _riskyIconCache = {};

/// Synchronously renders a crisp anti-aliased warning triangle PNG tinted in
/// [color] for native UIKit (`UIImage.RenderingMode.alwaysOriginal`) and
/// Flutter fallback menu items.
Uint8List riskyMenuIconPng(Color color) =>
    _riskyIconCache.putIfAbsent(color.toARGB32(), () => _buildWarningPng(color));

Uint8List _buildWarningPng(Color color) {
  const size = 66; // 22pt @3x
  const logical = 22.0;
  const scale = size / logical;
  final r = (color.r * 255.0).round().clamp(0, 255);
  final g = (color.g * 255.0).round().clamp(0, 255);
  final b = (color.b * 255.0).round().clamp(0, 255);
  final baseAlpha = color.a;

  // Rounded triangle vertices in 22x22 logical coordinates.
  const ax = 11.0, ay = 4.6;
  const bx = 18.2, by = 17.0;
  const cx = 3.8, cy = 17.0;
  const cornerRadius = 1.5;
  const halfStroke = 0.85;
  const aa = 0.45;

  const stride = 1 + size * 4;
  final scanlines = Uint8List(size * stride);
  for (var y = 0; y < size; y++) {
    final rowStart = y * stride;
    scanlines[rowStart] = 0; // PNG filter type: None
    final py = (y + 0.5) / scale;
    for (var x = 0; x < size; x++) {
      final px = (x + 0.5) / scale;
      final tri = _sdTriangle(px, py, ax, ay, bx, by, cx, cy) - cornerRadius;
      final outline = tri.abs() - halfStroke;
      final stem = _sdSegment(px, py, 11.0, 8.6, 11.0, 12.7) - 0.85;
      final dot = _hypot(px - 11.0, py - 15.25) - 0.95;
      final d = math.min(outline, math.min(stem, dot));
      final coverage = ((0.5 - d / aa)).clamp(0.0, 1.0);
      if (coverage > 0) {
        final offset = rowStart + 1 + x * 4;
        scanlines[offset] = r;
        scanlines[offset + 1] = g;
        scanlines[offset + 2] = b;
        scanlines[offset + 3] = (coverage * baseAlpha * 255.0).round().clamp(
          0,
          255,
        );
      }
    }
  }

  return _encodeRgbaPng(size, size, scanlines);
}

double _hypot(double dx, double dy) => math.sqrt(dx * dx + dy * dy);

double _sdSegment(
  double px,
  double py,
  double ax,
  double ay,
  double bx,
  double by,
) {
  final pax = px - ax, pay = py - ay;
  final bax = bx - ax, bay = by - ay;
  final h = ((pax * bax + pay * bay) / (bax * bax + bay * bay)).clamp(0.0, 1.0);
  return _hypot(pax - bax * h, pay - bay * h);
}

double _sdTriangle(
  double px,
  double py,
  double ax,
  double ay,
  double bx,
  double by,
  double cx,
  double cy,
) {
  final e0x = bx - ax, e0y = by - ay;
  final e1x = cx - bx, e1y = cy - by;
  final e2x = ax - cx, e2y = ay - cy;

  final v0x = px - ax, v0y = py - ay;
  final v1x = px - bx, v1y = py - by;
  final v2x = px - cx, v2y = py - cy;

  final t0 = ((v0x * e0x + v0y * e0y) / (e0x * e0x + e0y * e0y)).clamp(0.0, 1.0);
  final t1 = ((v1x * e1x + v1y * e1y) / (e1x * e1x + e1y * e1y)).clamp(0.0, 1.0);
  final t2 = ((v2x * e2x + v2y * e2y) / (e2x * e2x + e2y * e2y)).clamp(0.0, 1.0);

  final pq0x = v0x - e0x * t0, pq0y = v0y - e0y * t0;
  final pq1x = v1x - e1x * t1, pq1y = v1y - e1y * t1;
  final pq2x = v2x - e2x * t2, pq2y = v2y - e2y * t2;

  final s = (e0x * e2y - e0y * e2x) >= 0 ? 1.0 : -1.0;
  final d0 = pq0x * pq0x + pq0y * pq0y;
  final d1 = pq1x * pq1x + pq1y * pq1y;
  final d2 = pq2x * pq2x + pq2y * pq2y;
  final minDist = math.sqrt(math.min(d0, math.min(d1, d2)));

  final s0 = s * (v0x * e0y - v0y * e0x);
  final s1 = s * (v1x * e1y - v1y * e1x);
  final s2 = s * (v2x * e2y - v2y * e2x);
  final inside = math.min(s0, math.min(s1, s2)) >= 0;
  return inside ? -minDist : minDist;
}

Uint8List _encodeRgbaPng(int width, int height, Uint8List scanlines) {
  final out = BytesBuilder(copy: false);
  out.add(const [137, 80, 78, 71, 13, 10, 26, 10]);

  final ihdr = ByteData(13)
    ..setUint32(0, width)
    ..setUint32(4, height)
    ..setUint8(8, 8) // bit depth
    ..setUint8(9, 6) // color type: RGBA
    ..setUint8(10, 0)
    ..setUint8(11, 0)
    ..setUint8(12, 0);
  _writeChunk(out, 'IHDR', ihdr.buffer.asUint8List());
  _writeChunk(out, 'IDAT', Uint8List.fromList(zlib.encode(scanlines)));
  _writeChunk(out, 'IEND', Uint8List(0));
  return out.takeBytes();
}

void _writeChunk(BytesBuilder out, String type, Uint8List data) {
  final header = ByteData(4)..setUint32(0, data.length);
  out.add(header.buffer.asUint8List());
  final typeBytes = Uint8List.fromList(type.codeUnits);
  out.add(typeBytes);
  out.add(data);
  final crc = _crc32(typeBytes, data);
  final footer = ByteData(4)..setUint32(0, crc);
  out.add(footer.buffer.asUint8List());
}

final Uint32List _crcTable = () {
  final table = Uint32List(256);
  for (var n = 0; n < 256; n++) {
    var c = n;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? (0xedb88320 ^ (c >>> 1)) : (c >>> 1);
    }
    table[n] = c;
  }
  return table;
}();

int _crc32(Uint8List typeBytes, Uint8List data) {
  var c = 0xffffffff;
  for (final byte in typeBytes) {
    c = _crcTable[(c ^ byte) & 0xff] ^ (c >>> 8);
  }
  for (final byte in data) {
    c = _crcTable[(c ^ byte) & 0xff] ^ (c >>> 8);
  }
  return (c ^ 0xffffffff) & 0xffffffff;
}
