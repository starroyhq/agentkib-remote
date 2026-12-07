// Store screenshots on isolated simulators from a synthetic host. Never signs
// in, pairs with a real computer or uploads anything.
//
//   node tool/store_shots/run.mjs [--out DIR] [--locales zh-Hans,zh-Hant,en,ja]
//     [--devices iphone-6.3,iphone-6.7,ipad-13] [--runtime IDENTIFIER] [--check]
//
// Writes DIR/<language>/<width>x<height>/<NN>.png, the raw screens without
// titles or frames (DIR defaults to build/store-shots/out); compose.mjs lays
// them out. One simulator runs at a time and is shut down before the next;
// the build runs under `nice -n 15`. With --check it captures into a scratch
// directory and compares every file byte for byte with DIR instead.
import { spawn, execFileSync } from 'node:child_process';
import { existsSync, rmSync } from 'node:fs';
import { copyFile, mkdir, mkdtemp, readFile, readdir, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { inflateSync } from 'node:zlib';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const app = resolve(dirname(fileURLToPath(import.meta.url)), '../..');
const bundleId = 'ai.agentkib.remote.dev';
const devices = {
  'iphone-6.3': {
    type: 'com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro',
    size: [1206, 2622],
    set: 'iphone',
  },
  'iphone-6.7': {
    type: 'com.apple.CoreSimulator.SimDeviceType.iPhone-16-Plus',
    size: [1290, 2796],
    set: 'iphone',
  },
  'ipad-13': {
    type: 'com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M4-8GB',
    size: [2064, 2752],
    set: 'ipad',
  },
};
const args = process.argv.slice(2);
const option = (name, fallback) => {
  const index = args.indexOf(`--${name}`);
  return index === -1 ? fallback : args[index + 1];
};
const out = resolve(option('out', join(app, 'build/store-shots/out')));
const locales = option('locales', 'zh-Hans,zh-Hant,en,ja').split(',');
const chosen = option('devices', Object.keys(devices).join(',')).split(',');
const check = args.includes('--check');
for (const name of chosen) if (!devices[name]) throw new Error(`Unknown device ${name}`);
for (const language of locales)
  if (!['zh-Hans', 'zh-Hant', 'en', 'ja'].includes(language))
    throw new Error(`Unknown language ${language}`);

const simctl = (...values) =>
  execFileSync('xcrun', ['simctl', ...values], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] }).trim();
const runtimes = JSON.parse(simctl('list', 'runtimes', '-j')).runtimes.filter(
  (value) => value.platform === 'iOS' && value.isAvailable,
);
/** The newest iOS runtime that offers the device, unless --runtime names one. */
function runtimeFor(type) {
  const identifier =
    option('runtime') ??
    runtimes
      .filter((value) => value.supportedDeviceTypes?.some((device) => device.identifier === type))
      .at(-1)?.identifier;
  if (!identifier) throw new Error(`No available iOS runtime for ${type}`);
  return identifier;
}

/** A fixed 9:41 on a fixed day in this computer's time zone, so the status bar repeats. */
function statusBarTime() {
  return new Date(2026, 0, 9, 9, 41).toISOString();
}

/** A simulator of our own per device, so a person's simulators keep their state. */
function simulator(name) {
  const label = `AgentKib Store Shots ${name}`;
  const existing = Object.values(JSON.parse(simctl('list', 'devices', '-j')).devices)
    .flat()
    .find((value) => value.name === label && value.isAvailable);
  return existing?.udid ?? simctl('create', label, devices[name].type, runtimeFor(devices[name].type));
}

/** Boots [udid] in light appearance. */
function boot(udid) {
  try {
    simctl('boot', udid);
  } catch {
    // Already booted.
  }
  simctl('bootstatus', udid, '-b');
  simctl('ui', udid, 'appearance', 'light');
}

/**
 * Fixed values: 9:41 on a fixed day (an iPad shows the date too; the simulator
 * writes an overridden date in English), a full battery without the charging
 * mark, full signal. Set again before every shot: right after booting the
 * simulator applies only part of it.
 */
function fixStatusBar(udid) {
  simctl(
    'status_bar', udid, 'override', '--time', statusBarTime(), '--dataNetwork', 'wifi',
    '--wifiMode', 'active', '--wifiBars', '3', '--cellularMode', 'active', '--cellularBars', '4',
    '--operatorName', '', '--batteryState', 'discharging', '--batteryLevel', '100',
  );
}

const pause = (ms) => new Promise((wait) => setTimeout(wait, ms));

function pngSize(bytes) {
  return [bytes.readUInt32BE(16), bytes.readUInt32BE(20)];
}

/** The pixels of an 8-bit, non-interlaced PNG with its width and channels, or null. */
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
  return { pixels, width, channels };
}

/**
 * How two screenshots differ: the largest per-channel difference (Infinity
 * when they cannot be compared), how many pixels differ, and where.
 */
function difference(fresh, kept) {
  const a = pngPixels(fresh), b = pngPixels(kept);
  if (!a || !b || a.pixels.length !== b.pixels.length || a.channels !== b.channels)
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

/** The running `flutter drive` and booted simulator, for stopping on Ctrl-C. */
let running, booted, scratch;

/** Lets go of the simulator: clears the status bar and shuts it down. */
function release(udid) {
  for (const values of [['status_bar', udid, 'clear'], ['shutdown', udid]]) {
    try {
      simctl(...values);
    } catch {
      // Already cleared, or never booted.
    }
  }
}

// A --check stopped by Ctrl-C or an error leaves no scratch directory behind.
process.on('exit', () => {
  if (scratch) rmSync(scratch, { recursive: true, force: true });
});
for (const signal of ['SIGINT', 'SIGTERM']) {
  process.on(signal, () => {
    running?.kill('SIGTERM');
    if (booted) release(booted);
    process.exit(130);
  });
}

async function capture(udid, name, language, target) {
  const [width, height] = devices[name].size;
  const directory = join(target, language, `${width}x${height}`);
  await mkdir(directory, { recursive: true });
  // A run stopped midway leaves its requests in the app's data; a fresh
  // install starts without them.
  try {
    simctl('uninstall', udid, bundleId);
  } catch {
    // Not installed.
  }
  const drive = (running = spawn(
    'nice',
    [
      '-n', '15', 'flutter',
      'drive', '--no-pub', '--driver=integration_test/store_shots_driver.dart',
      '--target=integration_test/store_shots_test.dart', '--flavor', 'dev',
      '--dart-define-from-file=tool/beta/compile-only-defines.json',
      `--dart-define=STORE_SHOTS_LOCALE=${language}`,
      `--dart-define=STORE_SHOTS_SET=${devices[name].set}`,
      '-d', udid,
    ],
    { cwd: app, stdio: ['ignore', 'inherit', 'inherit'] },
  ));
  const finished = new Promise((resolveExit) => drive.on('exit', resolveExit));
  let exitCode;
  void finished.then((code) => (exitCode = code));
  const taken = new Set();
  let container;
  while (exitCode === undefined) {
    await pause(1000);
    try {
      container ??= simctl('get_app_container', udid, bundleId, 'data');
    } catch {
      continue; // Not installed yet.
    }
    const shots = join(container, 'Documents/store-shots');
    if (!existsSync(shots)) continue;
    for (const file of (await readdir(shots)).sort()) {
      const match = /^request-(\d{2})-[a-z-]+$/.exec(file);
      if (!match || taken.has(match[1])) continue;
      const path = join(directory, `${match[1]}.png`);
      fixStatusBar(udid);
      await pause(1000);
      simctl('io', udid, 'screenshot', '--type=png', path);
      const size = pngSize(await readFile(path));
      if (size[0] !== width || size[1] !== height)
        throw new Error(`${path} is ${size.join('x')}, expected ${width}x${height}`);
      taken.add(match[1]);
      await rm(join(shots, file));
      await writeFile(join(shots, `ack-${match[1]}`), '');
    }
  }
  running = undefined;
  if ((await finished) !== 0) throw new Error(`flutter drive failed for ${name} ${language}`);
  return taken.size;
}

const target = check ? (scratch = await mkdtemp(join(tmpdir(), 'agentkib-store-shots-'))) : out;
const screenshots = async (directory) =>
  (await readdir(directory).catch(() => [])).filter((file) => file.endsWith('.png'));
let differences = 0, nearly = 0;
for (const name of chosen) {
  const udid = simulator(name);
  try {
    booted = udid;
    boot(udid);
    for (const language of locales) {
      const count = await capture(udid, name, language, target);
      console.log(`${name} ${language}: ${count} screens`);
    }
  } finally {
    release(udid);
    booted = undefined;
  }
}
if (check) {
  for (const language of locales)
    for (const name of chosen) {
      const size = devices[name].size.join('x');
      // Only screenshots: Finder's .DS_Store and the like are not compared.
      const files = new Set([
        ...(await screenshots(join(target, language, size))),
        ...(await screenshots(join(out, language, size))),
      ]);
      for (const file of [...files].sort()) {
        const fresh = await readFile(join(target, language, size, file)).catch(() => null);
        const kept = await readFile(join(out, language, size, file)).catch(() => null);
        if (!fresh) {
          differences++;
          console.log(`not taken again: ${language}/${size}/${file}`);
          continue;
        }
        if (kept && fresh.equals(kept)) continue;
        // Native glass can dither a level apart between runs: said, not failed.
        const { largest, count, area } = kept ? difference(fresh, kept) : { largest: Infinity };
        if (!largest) continue;
        if (largest <= 1) {
          nearly++;
          console.log(`within one level: ${language}/${size}/${file} (${count} pixels, ${area})`);
          continue;
        }
        differences++;
        console.log(`differs by up to ${largest}: ${language}/${size}/${file}`);
        await mkdir(join(out, '..', 'check', language, size), { recursive: true });
        await copyFile(join(target, language, size, file), join(out, '..', 'check', language, size, file));
      }
    }
  await rm(target, { recursive: true, force: true });
  scratch = undefined;
  console.log(
    differences
      ? `${differences} screenshots differ`
      : nearly
        ? `All screenshots repeat; ${nearly} within one colour level`
        : 'All screenshots are identical',
  );
  process.exitCode = differences ? 1 : 0;
}
