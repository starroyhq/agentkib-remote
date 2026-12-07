import assert from 'node:assert/strict';
import test from 'node:test';
import { difference } from './png-difference.mjs';

test('rejects swapped PNG dimensions even when all six pixels are identical', () => {
  // Uniform grayscale pixels, in a 2×3 portrait and a 3×2 landscape.
  const portrait = Buffer.from(
    'iVBORw0KGgoAAAANSUhEUgAAAAIAAAADCAAAAACcgYFdAAAADUlEQVR4nGOor2cAIwANbgL7cB1wdAAAAABJRU5ErkJggg==',
    'base64',
  );
  const landscape = Buffer.from(
    'iVBORw0KGgoAAAANSUhEUgAAAAMAAAACCAAAAAC4HznGAAAADklEQVR4nGOor69nAGIAC/AC+0p71yQAAAAASUVORK5CYII=',
    'base64',
  );

  assert.deepEqual(difference(portrait, landscape), { largest: Infinity });
});
