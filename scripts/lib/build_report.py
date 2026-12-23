"""Write per-run diagnostics; only successful runs update the published reports."""
from datetime import datetime, timezone
import hashlib
import json
import mmap
import os
from pathlib import Path
import platform
import re
import subprocess
import sys
import tempfile
import time


def git_head(root):
    if not (root / '.git').exists():
        return None
    result = subprocess.run(['git', '-C', str(root), 'rev-parse', 'HEAD'],
                            capture_output=True, text=True)
    return result.stdout.strip() if result.returncode == 0 else None


def artifact(root, name):
    path = root / name
    digest = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(block)
    return {'path': name, 'bytes': path.stat().st_size, 'sha256': digest.hexdigest()}


def banner(image):
    with image.open('rb') as f, mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ) as data:
        match = re.search(rb'Linux version \d+\.\d+\.\d+[^\0\n]{0,1024}', data)
        return match[0].decode('utf-8', 'replace') if match else None


def atomic_write(path, text):
    with tempfile.NamedTemporaryFile(mode='w', encoding='utf-8', dir=path.parent, delete=False) as tmp:
        tmp.write(text)
    try:
        os.replace(tmp.name, path)
    finally:
        if os.path.exists(tmp.name):
            os.unlink(tmp.name)


def report(cfg, rc, stage):
    events = {'features': {}, 'patches': {}, 'dependencies': {}}
    event_file = stage / 'events.tsv'
    if event_file.exists():
        for line in event_file.read_text().splitlines():
            group, name, status = line.split('\t', 2)
            events[group][name] = status
    start = int(cfg['started'])
    output = Path(cfg['output_dir'])
    src = Path(cfg['source'])
    archive = bool(cfg['kernel_source_tarball'])
    os_info = {}
    if hasattr(platform, 'freedesktop_os_release'):
        try:
            os_info = platform.freedesktop_os_release()
        except OSError:
            pass
    names = ['Image', cfg.get('zip_file'), cfg.get('manager_file')] if rc == 0 else []
    # Do not inspect other builds' files or serialize arbitrary environment variables.
    return {
        'status': 'failed' if rc else 'success', 'phase': cfg['phase'], 'exit_code': rc,
        'error': (stage / 'last-error').read_text().strip() if rc and (stage / 'last-error').is_file() else None,
        'started_utc': datetime.fromtimestamp(start, timezone.utc).isoformat(),
        'duration_seconds': max(0, int(time.time()) - start),
        'project_commit': git_head(Path(__file__).resolve().parents[2]),
        'source': {'type': 'archive' if archive else 'directory', 'name': src.name,
                   'commit': None if archive else git_head(src / 'common') or git_head(src),
                   'checksum': cfg.get('source_check', 'not_checked'), 'sha256': cfg.get('source_sha256')},
        'kernel': {k: cfg.get(k) for k in ('android_version', 'kernel_version', 'sub_level',
                                         'actual_sub', 'os_patch_level', 'revision', 'release', 'custom_version')},
        'environment': {'distribution': os_info.get('PRETTY_NAME', platform.system()),
                        'machine': platform.machine(), 'build_system': cfg.get('build_system'),
                        'compiler_banner': banner(output / 'Image') if not rc else None},
        'ksu': {key: cfg.get('ksu_' + key) for key in ('variant', 'branch', 'commit', 'calculated', 'version')},
        'options': {k: cfg[k] for k in ('droidspaces', 'droidspaces_ntsync', 'use_zram', 'use_rekernel',
                                        'use_kpm', 'cve_2026_43499_patch', 'package_boot')},
        'manager': {'mode': cfg['manager_mode'], 'status': cfg.get('manager_status', 'skipped'),
                    'version': cfg.get('manager_version'), 'file': cfg.get('manager_file')},
        **events, 'artifacts': [artifact(output, name) for name in names if name],
    }


def text_report(data):
    lines = []
    for key, value in data.items():
        if isinstance(value, dict):
            lines.append(f'\n[{key}]')
            lines.extend(f'  {k}: {v}' for k, v in value.items() if v not in ('', None))
        elif key == 'artifacts':
            lines.append('\n[artifacts]')
            for item in value:
                lines.append(f"  {item['path']} ({item['bytes']} bytes)\n  SHA256: {item['sha256']}")
        elif value is not None:
            lines.append(f'{key}: {value}')
    return '\n'.join(lines) + '\n'


def main():
    rc, log_dir, stage = sys.argv[1:]
    fields = sys.stdin.buffer.read().decode('utf-8', 'replace').split('\0')
    cfg = dict(zip(fields[::2], fields[1::2]))
    data = report(cfg, int(rc), Path(stage))
    documents = {
        'build-info.json': json.dumps(data, ensure_ascii=False, indent=2) + '\n',
        'build-info.txt': text_report(data),
    }
    if data['artifacts']:
        documents['SHA256SUMS'] = ''.join(f"{a['sha256']}  {a['path']}\n" for a in data['artifacts'])
    for name, text in documents.items():
        atomic_write(Path(log_dir) / name, text)
        if not int(rc):
            atomic_write(Path(cfg['output_dir']) / name, text)


if __name__ == '__main__':
    main()
