#!/usr/bin/env node
// [INPUT]: Kubai Duotone geometry and poses (including the quota ring), rsvg-convert and Tokenory's desktop palettes.
// [OUTPUT]: Light and dark 20-frame strips for AppKit controls and update notice hover effects.
// [POS]: Offline asset generation only. The app does not load the icon kit or run JavaScript.
import { execFileSync } from 'node:child_process';
import { mkdirSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const kit = process.env.KUBAI_DUOTONE_DIR ?? join(homedir(), '.agents/skills/kubai-icons/styles/duotone');
const [{ render, secondary }, { ICONS }, { MOTION }, { withMotion, values, transform }] =
  await Promise.all(['kit', 'icons', 'motions', 'motion'].map(name => import(pathToFileURL(join(kit, name + '.mjs')))));
const assets = fileURLToPath(new URL('../macos/Tokenory/Resources/Assets.xcassets/', import.meta.url));
const names = ['smartphone', 'layout-dashboard', 'messages-square', 'file-text', 'gauge', 'chart-donut', 'settings',
  'app-window', 'sliders', 'inbox', 'tag', 'hard-drive', 'cloud', 'folders',
  'workflow', 'menu', 'layers', 'mouse-pointer-click', 'hourglass', 'bell', 'sync', 'sparkles'];
// librsvg ignores SVG pathLength. Convert normalized stroke reveals to source units:
// menu bars, two short straights joined by a quarter-circle, and 130° sync arcs.
const strokeLengths = { menu: 12, workflow: 1.75 + Math.PI, sync: 6 * 130 * Math.PI / 180 };
const frames = 20;

// Sample Kubai's hover and release once per click. Poses that already finish at rest
// use the entire strip, leaving the full duration for the gauge sweep and text reveal.
function strip(name, primary) {
  const spec = MOTION[name];
  const icon = withMotion(ICONS[name], spec);
  const moves = Object.entries(spec.moves);
  const returns = moves.every(([, pose]) => {
    const end = values(pose, 1);
    return Object.entries(values(pose, 0)).every(([key, v]) => Math.abs(v - end[key]) < 1e-6);
  });
  const peak = returns ? frames - 1 : 12;
  const drawings = Array.from({ length: frames }, (_, i) => {
    // Give each frame local mask IDs, and move mask and artwork together.
    const svg = render(icon, { motion: true, size: 48, id: 'frame' + i, a: primary, b: secondary(primary) });
    const content = svg.replace(/<g data-l="([^"]+)">/g, (_, key) => {
      const pose = spec.moves[key];
      if (!pose) return '<g>';
      const v = i <= peak ? values(pose, i / peak)
        : values(pose, (i - peak) / (frames - 1 - peak), values(pose, 1), false);
      let dash = '';
      if (v.w !== undefined && v.w < 1) {
        const length = strokeLengths[name];
        if (!length) throw new Error('Missing reveal length for ' + name);
        // Keep stroke-only glyphs visible even at the start of a reveal.
        const fraction = Math.max(name === 'workflow' ? 0 : 0.15, v.w);
        dash = fraction < 0.01 ? ' stroke-opacity="0"' : ` stroke-dasharray="${length * fraction} ${2 * length}"`;
      }
      return `<g transform="${transform(pose, v)}" opacity="${Math.min(1, Math.max(0, v.a ?? 1))}"${dash}>`;
    });
    return `<g transform="translate(${i * 48} 0)">${content}</g>`;
  });
  return `<svg xmlns="http://www.w3.org/2000/svg" width="${frames * 48}" height="48">${drawings.join('')}</svg>`;
}

for (const name of names) {
  const dir = resolve(assets, 'Motion-Duo-' + name + '.imageset');
  mkdirSync(dir, { recursive: true });
  const images = [];
  for (const [theme, color] of [['light', '#2E579E'], ['dark', '#7899CE']]) {
    const filename = theme + '@2x.png';
    execFileSync('rsvg-convert', ['--output', join(dir, filename)], { input: strip(name, color) });
    const image = { filename, idiom: 'mac', scale: '2x' };
    if (theme === 'dark') image.appearances = [{ appearance: 'luminosity', value: 'dark' }];
    images.push(image);
  }
  writeFileSync(join(dir, 'Contents.json'), JSON.stringify({ images, info: { author: 'xcode', version: 1 },
    properties: { 'template-rendering-intent': 'original' } }, null, 2) + '\n');
}
console.log('Generated ' + names.length + ' Kubai Duotone motion assets.');
