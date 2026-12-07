import { inflateSync } from 'node:zlib';

/** The pixels of an 8-bit, non-interlaced PNG with its dimensions and channels, or null. */
function pngPixels(bytes) {
  let offset = 8, header, data = [];
  while (offset < bytes.length) {
    const length = bytes.readUInt32BE(offset);
    const type = bytes.toString('ascii', offset + 4, offset + 8);
    const chunk = bytes.subarray(offset + 8, offset + 8 + length);
    if (type === 'IHDR') header = chunk;
    else if (type === 'IDAT') data.push(chunk);
    offset += length + 12;
  }
  if (!header || header[8] !== 8 || header[12] !== 0) return null;
  const channels = { 0: 1, 2: 3, 4: 2, 6: 4 }[header[9]];
  if (!channels) return null;
  const width = header.readUInt32BE(0), height = header.readUInt32BE(4);
  const raw = inflateSync(Buffer.concat(data)), stride = width * channels;
  const pixels = Buffer.alloc(stride * height);
  for (let y = 0; y < height; y++) {
    const filter = raw[y * (stride + 1)], row = raw.subarray(y * (stride + 1) + 1, (y + 1) * (stride + 1));
    for (let x = 0; x < stride; x++) {
      const a = x >= channels ? pixels[y * stride + x - channels] : 0;
      const b = y > 0 ? pixels[(y - 1) * stride + x] : 0;
      const c = x >= channels && y > 0 ? pixels[(y - 1) * stride + x - channels] : 0;
      const paeth = () => {
        const p = a + b - c, pa = Math.abs(p - a), pb = Math.abs(p - b), pc = Math.abs(p - c);
        return pa <= pb && pa <= pc ? a : pb <= pc ? b : c;
      };
      const predictor = [0, a, b, (a + b) >> 1, filter === 4 ? paeth() : 0][filter];
      pixels[y * stride + x] = (row[x] + predictor) & 0xff;
    }
  }
  return { pixels, width, height, channels };
}

/**
 * How two screenshots differ: the largest per-channel difference (Infinity
 * when they cannot be compared), how many pixels differ, and where.
 */
export function difference(fresh, kept) {
  const a = pngPixels(fresh), b = pngPixels(kept);
  if (!a || !b || a.width !== b.width || a.height !== b.height || a.channels !== b.channels)
    return { largest: Infinity };
  let largest = 0, count = 0, left = Infinity, top = Infinity, right = -1, bottom = -1;
  for (let pixel = 0; pixel * a.channels < a.pixels.length; pixel++) {
    let changed = false;
    for (let channel = 0; channel < a.channels; channel++) {
      const index = pixel * a.channels + channel;
      const delta = Math.abs(a.pixels[index] - b.pixels[index]);
      if (delta) changed = true;
      largest = Math.max(largest, delta);
    }
    if (!changed) continue;
    count++;
    const x = pixel % a.width, y = Math.floor(pixel / a.width);
    left = Math.min(left, x);
    top = Math.min(top, y);
    right = Math.max(right, x);
    bottom = Math.max(bottom, y);
  }
  return { largest, count, area: `x ${left}–${right}, y ${top}–${bottom}` };
}
