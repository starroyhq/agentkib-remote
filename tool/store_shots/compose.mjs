// Lays raw store screenshots out with their titles and a thin frame, as the
// store screenshot plan's layout section specifies, rendered by headless
// Chrome. Reads the titles from the plan's title tables, so a changed line
// needs no change here.
//
//   node tool/store_shots/compose.mjs --titles PLAN.md [--shots DIR] [--out DIR]
//     [--chrome PATH]
//
// Reads DIR/<language>/<width>x<height>/<NN>.png from run.mjs (default
// build/store-shots/out) and writes the same layout under --out (default
// build/store-shots/composed).
import { execFileSync } from 'node:child_process';
import { existsSync } from 'node:fs';
import { mkdir, mkdtemp, readFile, readdir, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const app = resolve(dirname(fileURLToPath(import.meta.url)), '../..');
const args = process.argv.slice(2);
const option = (name, fallback) => {
  const index = args.indexOf(`--${name}`);
  return index === -1 ? fallback : args[index + 1];
};
const titlesFile = option('titles');
if (!titlesFile) throw new Error('--titles names the plan with the title tables');
const shots = resolve(option('shots', join(app, 'build/store-shots/out')));
const out = resolve(option('out', join(app, 'build/store-shots/composed')));
const chrome = option('chrome', '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome');
if (!existsSync(chrome)) throw new Error(`No Chrome at ${chrome}; pass --chrome`);

/** Pixel budget per canvas; each column adds up to the canvas height. */
const layouts = {
  '1206x2622': {
    top: 140, box: 186, pad: 88, font: 68, gap: 96,
    screen: [941, 2045], frame: 14, radius: [104, 90], side: 118.5, ids: 'P',
  },
  '1290x2796': {
    top: 150, box: 198, pad: 94, font: 72, gap: 102,
    screen: [1006, 2181], frame: 15, radius: [112, 97], side: 127, ids: 'P',
  },
  '2064x2752': {
    top: 136, box: 220, pad: 160, font: 86, gap: 84,
    screen: [1610, 2147], frame: 18, radius: [54, 36], side: 209, ids: 'T',
  },
};
/** Column of each language in the title tables, and its font stack. */
const languages = {
  'zh-Hans': { column: 0, cjk: true, fonts: '"PingFang SC", "Geist Variable", "Microsoft YaHei UI"' },
  'zh-Hant': { column: 1, cjk: true, fonts: '"PingFang TC", "Geist Variable", "Microsoft JhengHei UI"' },
  ja: { column: 2, cjk: true, fonts: '"Hiragino Sans", "Geist Variable", "Yu Gothic UI"' },
  en: { column: 3, cjk: false, fonts: '"SF Pro Display", "Geist Variable", "Segoe UI Variable Display", Inter' },
};

/** `| **P1** | zh | zh-Hant | ja | en |` rows, keyed by screen ID. */
function titleTable(markdown) {
  const titles = new Map();
  for (const line of markdown.split('\n')) {
    const match = /^\|\s*\*\*([PTW]\d)\*\*\s*\|(.*)\|\s*$/.exec(line);
    if (!match) continue;
    const cells = match[2].split('|').map((cell) => cell.trim());
    if (cells.length === 4 && !titles.has(match[1])) titles.set(match[1], cells);
  }
  return titles;
}

const escape = (text) =>
  text.replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' })[c]);

function page(width, height, layout, language, title, image) {
  const { top, box, pad, font, gap, screen, frame, radius, side } = layout;
  const { cjk, fonts } = languages[language];
  return `<!doctype html><html lang="${language}"><head><meta charset="utf-8"><style>
html, body { margin: 0; width: ${width}px; height: ${height}px; overflow: hidden; }
body {
  background:
    radial-gradient(ellipse 85% 42% at 50% 0%, rgba(255,255,255,0.72), transparent 70%),
    radial-gradient(ellipse 90% 35% at 50% 100%, rgba(46,103,255,0.08), transparent 70%),
    linear-gradient(180deg, #EEF3FA 0%, #E5ECF7 58%, #DDE7F5 100%);
}
.title {
  position: absolute; top: ${top}px; left: ${pad}px; width: ${width - 2 * pad}px; height: ${box}px;
  display: flex; align-items: center; justify-content: center; text-align: center;
  color: #0E142B; font-family: ${fonts}, system-ui, sans-serif; font-size: ${font}px;
  font-weight: 700; line-height: 1.22; letter-spacing: ${cjk ? '-0.015em' : '-0.025em'};
  text-wrap: balance;
}
.frame {
  position: absolute; top: ${top + box + gap}px; left: ${side}px;
  width: ${screen[0]}px; height: ${screen[1]}px; padding: ${frame}px;
  border-radius: ${radius[0]}px; background: linear-gradient(180deg, #282E3A, #151922);
  box-shadow: inset 0 0 0 1.5px rgba(255,255,255,0.14);
}
.frame img { display: block; width: ${screen[0]}px; height: ${screen[1]}px; border-radius: ${radius[1]}px; }
</style></head><body>
<div class="title">${escape(title)}</div>
<div class="frame"><img src="${pathToFileURL(image)}"></div>
</body></html>`;
}

const titles = titleTable(await readFile(resolve(titlesFile), 'utf8'));
const scratch = await mkdtemp(join(tmpdir(), 'agentkib-store-compose-'));
let made = 0;
try {
  for (const language of Object.keys(languages)) {
    for (const [size, layout] of Object.entries(layouts)) {
      const source = join(shots, language, size);
      if (!existsSync(source)) continue;
      const [width, height] = size.split('x').map(Number);
      const target = join(out, language, size);
      await mkdir(target, { recursive: true });
      for (const file of (await readdir(source)).filter((name) => /^\d{2}\.png$/.test(name)).sort()) {
        const id = `${layout.ids}${Number(file.slice(0, 2))}`;
        const title = titles.get(id)?.[languages[language].column];
        if (!title) throw new Error(`No ${language} title for ${id}`);
        const html = join(scratch, `${language}-${size}-${file}.html`);
        await writeFile(html, page(width, height, layout, language, title, join(source, file)));
        const png = join(target, file);
        execFileSync(chrome, [
          // A profile of its own, so a person's Chrome and its data stay untouched.
          `--user-data-dir=${join(scratch, 'chrome-profile')}`, '--no-first-run',
          '--headless=new', '--disable-gpu', '--hide-scrollbars', '--allow-file-access-from-files',
          '--force-device-scale-factor=1', `--window-size=${width},${height}`,
          `--screenshot=${png}`, pathToFileURL(html).href,
        ], { stdio: 'ignore' });
        const bytes = await readFile(png);
        const actual = [bytes.readUInt32BE(16), bytes.readUInt32BE(20)];
        if (actual[0] !== width || actual[1] !== height)
          throw new Error(`${png} is ${actual.join('x')}, expected ${size}`);
        made++;
      }
    }
  }
} finally {
  await rm(scratch, { recursive: true, force: true });
}
console.log(`${made} composed screenshots in ${out}`);
