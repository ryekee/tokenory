// [INPUT]: Tokenory's Kubai Line assets and an installed Kubai Line kit.
// [OUTPUT]: Twenty transparent frames in each horizontal 2x template strip.
// [POS]: Run manually when the glyph set changes. No browser or script runs in the app.
import { readdirSync, readFileSync, writeFileSync, mkdirSync } from 'node:fs';
import { homedir } from 'node:os';
import { join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const root = fileURLToPath(new URL('../', import.meta.url));
const kit = resolve(process.env.KUBAI_LINE_DIR || join(homedir(), '.agents/skills/kubai-icons/styles/line'));
const load = file => import(pathToFileURL(join(kit, file)));
const [{ ALL }, { render }, { evaluate }] = await Promise.all(['icons.mjs', 'kit.mjs', 'chrome.mjs'].map(load));
const source = join(root, 'assets/line');
const jobs = readdirSync(source).filter(file => file.endsWith('.svg')).map(file => {
  const name = file.slice(0, -4);
  if (name === 'airdrop') {
    const svg = readFileSync(join(source, file), 'utf8')
      .replace('<path ', '<path data-l="inner" ').replace('/><path ', '/><path data-l="outer" ');
    return { name, svg, fx: { t: 'variable', on: ['inner','outer'], mode: 'cumulative' } };
  }
  const icon = ALL[name];
  if (!icon?.fx) throw Error('Missing Kubai motion for ' + name);
  return { name, svg: render(icon, { motion: true, id: name, size: 48, stroke: 2, color: '#000000' }), fx: icon.fx };
});

async function rasterize(jobs, attach) {
  const output = {};
  for (const {name, svg, fx} of jobs) {
    const host = document.createElement('div');
    document.body.append(host);
    host.innerHTML = svg;
    const node = host.firstElementChild;
    node.setAttribute('width', 48);
    node.setAttribute('height', 48);
    const motion = attach(node, fx);
    const canvas = document.createElement('canvas');
    canvas.width = 960;
    canvas.height = 48;
    const context = canvas.getContext('2d');
    for (let i = 0; i < 20; i++) {
      if (i) motion.at(motion.length * i / 19);
      const image = new Image();
      image.src = 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(node.outerHTML);
      await image.decode();
      context.drawImage(image, i * 48, 0);
    }
    output[name] = canvas.toDataURL().split(',')[1];
    host.remove();
  }
  return output;
}

const runtime = readFileSync(join(kit, 'motion.mjs'), 'base64');
const result = evaluate(`<pre id="out"></pre><script type="module">
import {attach} from "data:text/javascript;base64,${runtime}";
const out = document.getElementById('out');
try { out.textContent = JSON.stringify(await (${rasterize})(${JSON.stringify(jobs)}, attach)); }
catch (error) { out.textContent = JSON.stringify({error:String(error)}); }
</script>`);
if (result.error) throw Error(result.error);
for (const {name} of jobs) {
  const dir = join(root, 'macos/Tokenory/Resources/Assets.xcassets', 'Motion-Line-' + name + '.imageset');
  mkdirSync(dir, {recursive:true});
  writeFileSync(join(dir,'frames.png'), Buffer.from(result[name], 'base64'));
  writeFileSync(join(dir,'Contents.json'), JSON.stringify({
    images: [{idiom:'mac', scale:'2x', filename:'frames.png'}], info:{author:'xcode',version:1}
  },null,2)+'\n');
}
