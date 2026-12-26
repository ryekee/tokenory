#!/usr/bin/env python3
"""Publish the notarized ZIP and DMG, package checksums, bilingual notes and Sparkle feeds."""
import argparse
import hashlib
import json
import pathlib
import plistlib
import re
import subprocess
import xml.etree.ElementTree as ET

from release_notes import SPARKLE, appcast_item, github_markdown, load_notes, localized_feeds, verify_notes

REPO = 'ryekee/tokenory'
FEED_BRANCH = 'updates'


def gh(*args, payload=None):
    result = subprocess.run(['gh', *args], input=json.dumps(payload) if payload is not None else None,
                            text=True, capture_output=True, check=True)
    return result.stdout


def api(path, payload=None, method=None):
    args = ['api', f'repos/{REPO}/{path}']
    if method:
        args += ['--method', method]
    if payload is not None:
        args += ['--input', '-']
    return json.loads(gh(*args, payload=payload))


def package_digests(archive, dmg, feed, sums):
    """Keep the exact checksum manifest produced after signing and stapling."""
    digests = {p: hashlib.sha256(p.read_bytes()).hexdigest() for p in (archive, dmg, feed)}
    manifest = sums.read_bytes()
    if manifest != ''.join(f'{digest}  {p.name}\n' for p, digest in digests.items()).encode():
        raise ValueError('SHA256SUMS.txt does not match the packaged ZIP, DMG and appcast')
    digests[sums] = hashlib.sha256(manifest).hexdigest()
    return digests


def verify_assets(release, digests, *, allow_missing=False):
    assets = {a['name']: a for a in release['assets']}
    for path, digest in digests.items():
        asset = assets.get(path.name)
        if asset is None and allow_missing:
            continue
        if (asset is None or asset.get('state') != 'uploaded' or asset.get('size') != path.stat().st_size
                or asset.get('digest') != 'sha256:' + digest):
            raise ValueError(f'Missing or mismatched release asset {path.name}, refusing to overwrite')
    return assets


def finalize_feed(feed, asset, version, build, *, draft=False):
    """Bind the generated enclosure to the exact uploaded, signed archive."""
    root = ET.fromstring(feed)
    item = appcast_item(root)
    enclosure = item.find('enclosure')
    if (item.findtext(f'{{{SPARKLE}}}shortVersionString') != version
            or item.findtext(f'{{{SPARKLE}}}version') != build
            or enclosure is None
            or not enclosure.get(f'{{{SPARKLE}}}edSignature')):
        raise ValueError('Feed version or update signature does not match the release')
    expected_name = f'Tokenory-{version}-macOS-arm64.zip'
    asset_id = asset.get('id')
    expected_url = f'https://api.github.com/repos/{REPO}/releases/assets/{asset_id}'
    if (type(asset_id) is not int or asset_id <= 0 or asset.get('url') != expected_url
            or asset.get('name') != expected_name or asset.get('state') != 'uploaded'
            or asset.get('size') != int(enclosure.get('length', '0'))):
        raise ValueError('Uploaded asset does not match the signed enclosure')
    # The EdDSA signature covers archive bytes, so changing the download URL preserves it.
    download_url = f'https://github.com/{REPO}/releases/download/v{version}/{expected_name}'
    asset_url = asset.get('browser_download_url', '')
    draft_url_pattern = (
        rf'https://github\.com/{re.escape(REPO)}/releases/download/'
        rf'untagged-[0-9a-f]+/{re.escape(expected_name)}'
    )
    if asset_url != download_url and not (draft and re.fullmatch(draft_url_pattern, asset_url)):
        raise ValueError('Public download URL does not match the release')
    # App downloads must not depend on the anonymous REST API rate limit.
    enclosure.set('url', download_url)
    return ET.tostring(root, encoding='utf-8', xml_declaration=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('directory', type=pathlib.Path)
    parser.add_argument('--target', required=True, help='Full commit SHA of the built source')
    args = parser.parse_args()
    folder = args.directory.resolve()
    with (folder / 'Tokenory.app/Contents/Info.plist').open('rb') as f:
        info = plistlib.load(f)
    version, build = info['CFBundleShortVersionString'], info['CFBundleVersion']
    tag = f'v{version}'
    archive = folder / f'Tokenory-{version}-macOS-arm64.zip'
    dmg = archive.with_suffix('.dmg')
    feed = folder / 'appcast.xml'
    packaged_feed = feed.read_bytes()
    notes = load_notes(folder / 'release-notes.json')
    verify_notes(appcast_item(ET.fromstring(packaged_feed)), notes)
    body = github_markdown(notes)
    body_file = folder / 'release-notes.md'
    body_file.write_text(body, encoding='utf-8')
    for result in ('notarization.json', 'notarization-dmg.json'):
        if json.loads((folder / result).read_text()).get('status') != 'Accepted':
            raise ValueError(f'Notarization has not succeeded in {result}')
    digests = package_digests(archive, dmg, feed, folder / 'SHA256SUMS.txt')
    subprocess.run(['codesign', '--verify', '--deep', '--strict', str(folder / 'Tokenory.app')], check=True)
    subprocess.run(['codesign', '--verify', '--strict', str(dmg)], check=True)
    # Draft uploads cannot become the latest feed before all artifacts are ready.
    releases = api('releases?per_page=100')
    release = next((r for r in releases if r['tag_name'] == tag), None)
    if release is None:
        gh('release', 'create', tag, *map(str, digests), '--repo', REPO, '--target', args.target,
           '--draft', '--title', f'Tokenory {tag}', '--notes-file', str(body_file))
        releases = api('releases?per_page=100')
        release = next(r for r in releases if r['tag_name'] == tag)
    if release['target_commitish'] != args.target:
        raise ValueError('Existing release targets different source')
    # A failed upload can leave a partial draft. Never replace an existing asset.
    assets = verify_assets(release, digests, allow_missing=release['draft'])
    missing = [str(p) for p in digests if p.name not in assets]
    if missing:
        gh('release', 'upload', tag, *missing, '--repo', REPO)
        release = api(f"releases/{release['id']}")
        if not release['draft'] or release['target_commitish'] != args.target or release['tag_name'] != tag:
            raise ValueError('Release changed during draft upload')
        assets = verify_assets(release, digests)
    asset = assets[archive.name]
    # Both old and current clients use the public Release download route.
    # The REST API remains authenticated publishing infrastructure only.
    public_feed = finalize_feed(packaged_feed, asset, version, build, draft=release['draft'])
    (folder / "appcast-public.xml").write_bytes(public_feed)
    if release['draft']:
        gh('release', 'edit', tag, '--notes-file', str(body_file), '--draft=false', '--latest', '--repo', REPO)
    latest = api('releases/latest')
    if latest['id'] != release['id']:
        raise ValueError('This release is not latest; refusing to move the update feed backwards')
    if (latest.get('body') or '').strip() != body.strip():
        raise ValueError('Published release notes do not match release-notes.json')
    published = verify_assets(latest, digests)
    if any(published[p.name]['id'] != assets[p.name]['id'] for p in (archive, dmg)):
        raise ValueError('Published ZIP or DMG changed during release')
    published_asset = published[archive.name]
    public_feed = finalize_feed(packaged_feed, published_asset, version, build)
    # A dedicated generated branch avoids committing a mutable feed into app source.
    refs = api(f'git/matching-refs/heads/{FEED_BRANCH}')
    ref = next((r for r in refs if r['ref'] == f'refs/heads/{FEED_BRANCH}'), None)
    parent = ref['object']['sha'] if ref else None
    feeds = [('appcast.xml', public_feed), *localized_feeds(public_feed)]
    tree_args = {'tree': [{'path': name, 'mode': '100644', 'type': 'blob', 'content': xml.decode('utf-8')}
                          for name, xml in feeds]}
    if parent:
        tree_args['base_tree'] = api(f'git/commits/{parent}')['tree']['sha']
    tree = api('git/trees', tree_args)
    if tree['sha'] != tree_args.get('base_tree'):
        commit = api('git/commits', {'message': f'Publish update feed for {tag}', 'tree': tree['sha'],
                                    'parents': [parent] if parent else []})
        if ref:
            api(f'git/refs/heads/{FEED_BRANCH}', {'sha': commit['sha'], 'force': False}, 'PATCH')
        else:
            api('git/refs', {'ref': f'refs/heads/{FEED_BRANCH}', 'sha': commit['sha']})
    print(f'https://github.com/{REPO}/releases/tag/{tag}')
    print(f'https://raw.githubusercontent.com/{REPO}/{FEED_BRANCH}/appcast.xml')


if __name__ == '__main__':
    main()
