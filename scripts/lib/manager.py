"""Filter public release metadata and inspect APKs without extracting arbitrary ZIP paths."""
import json
from pathlib import Path, PurePosixPath
import re
import shutil
import sys
from zipfile import BadZipFile, ZipFile


# repo -> official filename prefix, normal manager artifact (never debug/gradle/wear)
MANAGERS = {
    'tiann/KernelSU': ('KernelSU', 'manager'),
    'Baka-SU/BakaSU': ('BakaSU', 'Manager-release'),
    'SukiSU-Nova/SukiSU-Nova': ('SukiSU_Nova', 'Manager'),
}


def version(repo, name):
    prefix = MANAGERS[repo][0]
    abi = r'(?:-arm64-v8a)?' if prefix == 'KernelSU' else '-arm64-v8a'
    match = re.fullmatch(prefix + r'_[A-Za-z0-9._-]+_(\d+)' + abi + r'-release\.apk', name)
    if match and 'debug' not in name.lower() and 'spoof' not in name.lower():
        return match[1]


def select_release(repo, mode, code, data):
    releases = [data] if isinstance(data, dict) else data
    for release in releases:
        if release.get('draft') or (mode == 'latest' and release.get('prerelease')):
            continue
        tag = release['tag_name']
        if not re.fullmatch(r'[a-zA-Z0-9][a-zA-Z0-9._+-]*', tag):
            continue
        for asset in release['assets']:
            name = asset['name']
            apk_code = version(repo, name)
            if not apk_code or (mode == 'match' and apk_code != code):
                continue
            url = f'https://github.com/{repo}/releases/download/{tag}/{name}'
            if asset.get('browser_download_url') != url:
                continue
            digest = asset.get('digest') or ''
            if digest and not re.fullmatch(r'sha256:[a-f0-9]{64}', digest):
                continue
            print(name, apk_code, url, digest[7:] or '-', sep='\t')
            return
    raise SystemExit(1)


def validate(path):
    with ZipFile(path) as apk:
        files = apk.namelist()
        if not {'AndroidManifest.xml', 'classes.dex'} <= set(files):
            raise ValueError('Not a manager APK')
        libs = [p for p in files if p.startswith('lib/') and p.endswith('.so')]
        if not any(p.startswith('lib/arm64-v8a/') for p in libs):
            raise ValueError('No arm64-v8a native libraries')
        if sum(f.file_size for f in apk.infolist()) > 1024**3 or apk.testzip():
            raise ValueError('APK integrity check failed')


def extract(repo, code, path):
    with ZipFile(path) as artifact:
        candidates = [item for item in artifact.infolist()
                      if version(repo, PurePosixPath(item.filename).name) == code]
        if len(candidates) != 1 or candidates[0].file_size > 512 * 1024**2:
            raise ValueError('Expected a single matching ARM64 release APK')
        item = candidates[0]
        name = PurePosixPath(item.filename).name
        with artifact.open(item) as src, (path.parent / name).open('wb') as dst:
            shutil.copyfileobj(src, dst)
        print(name)


def main():
    action, repo, code, arg, path = sys.argv[1:]
    path = Path(path)
    if action == 'validate':
        validate(path)
    elif action == 'extract':
        extract(repo, code, path)
    elif action == 'release':
        select_release(repo, arg, code, json.loads(path.read_text()))
    elif action == 'run':
        for run in json.loads(path.read_text())['workflow_runs']:
            if (run['head_sha'] == arg and run['conclusion'] == 'success'
                    and run['event'] in ('push', 'workflow_dispatch') and run['head_repository']['full_name'] == repo):
                print(int(run['id']))
                return
        raise SystemExit(1)
    elif action == 'artifact':
        for asset in json.loads(path.read_text())['artifacts']:
            if not asset['expired'] and asset['name'] == MANAGERS[repo][1]:
                print(int(asset['id']))
                return
        raise SystemExit(1)


if __name__ == '__main__':
    try:
        main()
    except (BadZipFile, KeyError, TypeError, ValueError, OSError, RuntimeError) as exc:
        sys.exit(str(exc))
