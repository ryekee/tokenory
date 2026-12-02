#!/usr/bin/env node
// [INPUT]: Approved Kubai and Tokenory Duo Tone SVGs.
// [OUTPUT]: Appearance-aware native image assets in the desktop accent colors.
// [POS]: Reproducible generation for macOS functional icons.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import { execFileSync } from 'node:child_process';
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const icons = JSON.parse(readFileSync(join(root, 'assets/duotone/icons.json'), 'utf8'));
const assets = join(root, 'macos/Tokenory/Resources/Assets.xcassets');
const palettes = [
  { name: 'light', primary: '2E579E' },
  { name: 'dark', primary: '7899CE' },
];

function supportColor(primary) {
  return primary.match(/../g).map(channel =>
    Math.round(255 + (parseInt(channel, 16) - 255) * 0.4)
      .toString(16).padStart(2, '0')
  ).join('').toUpperCase();
}

for (const [name, svg] of Object.entries(icons)) {
  const destination = join(assets, 'Duo-' + name + '.imageset');
  mkdirSync(destination, { recursive: true });
  const images = [];
  for (const palette of palettes) {
    const markup = svg
      .replace(/var\(--duo-primary, [^)]+\)/g, '#' + palette.primary)
      .replace(/var\(--duo-support, [^)]+\)/g, '#' + supportColor(palette.primary));
    if (markup.includes('var(--duo-')) throw new Error('Unresolved color in ' + name);
    for (const scale of [1, 2]) {
      const filename = palette.name + '@' + scale + 'x.png';
      execFileSync('rsvg-convert', [
        '--format=png', '--width=' + (24 * scale), '--height=' + (24 * scale),
        '--output=' + join(destination, filename),
      ], { input: markup });
      const image = { filename, idiom: 'universal', scale: scale + 'x' };
      if (palette.name === 'dark') image.appearances = [{ appearance: 'luminosity', value: 'dark' }];
      images.push(image);
    }
  }
  writeFileSync(join(destination, 'Contents.json'), JSON.stringify({
    images,
    info: { author: 'xcode', version: 1 },
    properties: { 'template-rendering-intent': 'original' },
  }, null, 2) + '\n');
}
console.log('Generated ' + Object.keys(icons).length + ' Duo Tone image assets.');
