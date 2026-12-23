import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
import zipfile


ROOT = Path(__file__).resolve().parents[1]


class ManagerTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.tmp = Path(temp.name)
        self.apk = self.tmp / 'fixture.apk'
        with zipfile.ZipFile(self.apk, 'w') as z:
            for name in ['AndroidManifest.xml', 'classes.dex', 'lib/arm64-v8a/libksud.so']:
                z.writestr(name, b'fixture')

    def run_manager(self, variant, mode, repo, names, actions=False):
        digest = hashlib.sha256(self.apk.read_bytes()).hexdigest()
        data = {'tag_name': 'v1', 'assets': [dict(name=name, digest='sha256:' + digest,
                browser_download_url=f'https://github.com/{repo}/releases/download/v1/{name}')
                for name in names]}
        (self.tmp / 'meta').write_text(json.dumps(data))
        gh = self.tmp / 'gh'
        gh.write_text(r'''#!/bin/bash
set -eu
case "${!#}" in
    */runs\?head_sha=*) cat "$FIX/runs" ;;
    */runs/56/artifacts*) echo '{"artifacts":[{"id":72,"expired":false,"name":"Manager-release"}]}' ;;
    */artifacts/72/zip) cat "$FIX/artifact" ;;
    *) exit 1 ;;
esac
''')
        gh.chmod(0o755)
        if actions:
            run = dict(id=56, head_repository={'full_name': repo}, head_sha='a'*40, conclusion='success', event='push')
            (self.tmp / 'runs').write_text(json.dumps({'workflow_runs': [run]}))
        result = subprocess.run(['bash', '-c', '''
source scripts/lib/common.sh
source scripts/lib/features.sh
source scripts/lib/build_core.sh
source scripts/lib/manager.sh
export PATH="$FIX:$PATH"
BUILD_CFG[manager_mode]=$2
github_api() { cp "$FIX/meta" "$2"; }
download_file() { cp "$FIX/fixture.apk" "$2"; }
git() { printf 'a%.0s' {1..40}; }
handle_manager "$1" 35200 "$FIX" "$FIX/$1-$2" "$FIX"
echo "${BUILD_CFG[manager_status]}"
''', 'test', variant, mode], cwd=ROOT, capture_output=True, text=True, timeout=8, check=True,
            env=dict(os.environ, FIX=str(self.tmp), PATH=f'{self.tmp}:{os.environ["PATH"]}'))
        status = result.stdout.splitlines()[-1]
        if actions:
            self.assertEqual(status, 'actions', result.stderr)
        return status

    def test_match_exact_only(self):
        for variant, repo, name in [
            ('BakaSU', 'Baka-SU/BakaSU', 'BakaSU_v1_35200-arm64-v8a-release.apk'),
            ('Official', 'tiann/KernelSU', 'KernelSU_v3_35200-release.apk'),
            ('SukiSU-Nova', 'SukiSU-Nova/SukiSU-Nova', 'SukiSU_Nova_v3_35200-arm64-v8a-release.apk')]:
            names = [name.replace('35200', '35201'), name.replace('-release', '-debug'),
                     name.replace('-release', '-x86_64-release'), name]
            self.assertEqual(self.run_manager(variant, 'match', repo, names), 'release')
            self.assertEqual((self.tmp / 'manager' / name).read_bytes(), self.apk.read_bytes())

    def test_latest_and_corrupt_apk(self):
        name = 'KernelSU_v3_35000-release.apk'
        self.assertEqual(self.run_manager('Official', 'latest', 'tiann/KernelSU', [name]), 'release')
        self.apk.write_bytes(b'broken')
        self.assertEqual(self.run_manager('Official', 'match', 'tiann/KernelSU', [name.replace('35000', '35200')]), 'unavailable')
        self.assertEqual(len(list((self.tmp / 'manager').glob('*'))), 1)

    def test_official_action_for_same_commit(self):
        name = 'BakaSU_v1_35200-arm64-v8a-release.apk'
        with zipfile.ZipFile(self.tmp / 'artifact', 'w') as z:
            z.write(self.apk, 'nested/' + name)
            z.writestr('unrelated.txt', b'extra')
        self.assertEqual(self.run_manager('BakaSU', 'match', 'Baka-SU/BakaSU', [], True), 'actions')
        self.assertEqual([p.name for p in (self.tmp / 'manager').iterdir()], [name])


if __name__ == '__main__':
    unittest.main()
