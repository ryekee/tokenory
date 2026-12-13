#!/usr/bin/env python3
"""Generate the macOS app icon, color status icon and knockout template from brand originals."""
import json
import pathlib
import shutil
import subprocess
import xml.etree.ElementTree as ET
root = pathlib.Path(__file__).resolve().parent.parent
assets = root / 'macos/Tokenory/Resources/Assets.xcassets'
assets.mkdir(parents=True, exist_ok=True)
def manifest(path, data):
    (path / 'Contents.json').write_text(json.dumps({**data, 'info': {'author': 'xcode', 'version': 1}}, indent=2) + '\n')
manifest(assets, {})
brand = root / 'assets/brand'
flat = brand / 'tokenory-counter-flat'
shutil.copyfile(flat / 'tokenory-counter-flat.png', brand / 'app-icon.png')
# Icon Composer supplies the orange housing; both icon formats use the same window and drums.
native_layers = assets.parent / 'AppIcon.icon' / 'Assets'
for index, layer in enumerate(('recessed-square-aperture', 'three-parallel-drums',
                               'changing-register', 'thumbwheel-and-units-index'), start=1):
    shutil.copyfile(flat / 'layers' / f'{index + 1:02}-{layer}.svg',
                    native_layers / f'{index:02}-{layer}.svg')
app_icon = assets / 'AppIcon.appiconset'
app_icon.mkdir(exist_ok=True)
images = []
for size in (16, 32, 128, 256, 512):
    for scale in (1, 2):
        pixels = str(size * scale)
        filename = f'icon-{size}@{scale}x.png'
        subprocess.run(['sips', '-z', pixels, pixels, str(brand / 'app-icon.png'),
                        '--out', str(app_icon / filename)], check=True, stdout=subprocess.DEVNULL)
        images.append({'filename': filename, 'idiom': 'mac', 'scale': f'{scale}x', 'size': f'{size}x{size}'})
manifest(app_icon, {'images': images})

# Both status icons share the same case and drum shapes. For the system
# template, cut the counter digits out of the case to leave transparent ink.
source = brand / 'menu-icon.svg'
paths = ET.parse(source).getroot().findall('{http://www.w3.org/2000/svg}path')
case, _, _, tens, units, next_digit = paths
cutouts = ' '.join(path.attrib['d'] for path in (case, tens, units, next_digit))
for name, intent in [('MenuBarIcon', 'original'), ('MenuBarIconTemplate', 'template')]:
    folder = assets / (name + '.imageset')
    folder.mkdir(exist_ok=True)
    if intent == 'original':
        shutil.copyfile(source, folder / 'icon.svg')
    else:
        (folder / 'icon.svg').write_text(
            '<svg width="18" height="18" viewBox="0 0 18 18" xmlns="http://www.w3.org/2000/svg">\n'
            f'  <path fill="#000" fill-rule="evenodd" d="{cutouts}"/>\n</svg>\n'
        )
    manifest(folder, {
        'images': [{'filename': 'icon.svg', 'idiom': 'mac'}],
        'properties': {'preserves-vector-representation': True, 'template-rendering-intent': intent},
    })
