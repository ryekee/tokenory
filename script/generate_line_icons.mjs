#!/usr/bin/env node
// [INPUT]: Kubai Line outline SVGs selected for Tokenory controls.
// [OUTPUT]: Template image assets tinted by the native foreground style.
// [POS]: Reproducible conversion of assets/line into macOS image assets.
// [PROTOCOL]: Update this header on change, then check AGENTS.md.
import { execFileSync } from 'node:child_process';
import { mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs';
import { basename, dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const sources = join(root, 'assets/line');
const files = readdirSync(sources).filter(file => file.endsWith('.svg')).sort();
const assets = join(root, 'macos/Tokenory/Resources/Assets.xcassets');
for (const file of files) {
  const name = basename(file, '.svg');
  const svg = readFileSync(join(sources, file));
  const destination = join(assets, 'Line-' + name + '.imageset');
  mkdirSync(destination, { recursive: true });
  const images = [];
  for (const scale of [1, 2, 3]) {
    const filename = 'icon@' + scale + 'x.png';
    execFileSync('rsvg-convert', [
      '--format=png', '--width=' + (24 * scale), '--height=' + (24 * scale),
      '--output=' + join(destination, filename),
    ], { input: svg });
    images.push({ filename, idiom: 'universal', scale: scale + 'x' });
  }
  writeFileSync(join(destination, 'Contents.json'), JSON.stringify({
    images,
    info: { author: 'xcode', version: 1 },
    properties: { 'template-rendering-intent': 'template' },
  }, null, 2) + '\n');
}
console.log('Generated ' + files.length + ' Kubai Line template image assets.');
