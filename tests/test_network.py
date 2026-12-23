import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


class NetworkTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.work = Path(tmp.name)

    def shell(self, script, inputs=''):
        return subprocess.run(['bash', '-c', 'source scripts/lib/common.sh\nsleep() { :; }\n' + script],
                              cwd=ROOT, env=dict(os.environ, FIX=str(self.work)), capture_output=True,
                              text=True, input=inputs, timeout=8, check=True)

    def test_retry_and_safe_clone(self):
        self.shell('''
MIRROR_MODE=auto
timeout() { shift 3; "$@"; }
git() {
    mkdir -p "$3"
    if [[ $2 == *gh-proxy.com* ]]; then touch "$3/partial"; return 1; fi
    [[ $2 == *gh.llkk.cc* && ! -e $3/partial ]] || return 2
    touch "$3/ok"
}
git_clone https://github.com/test/project.git "$FIX/repo"
if git_clone https://github.com/test/project.git "$FIX/repo"; then exit 3; fi
test -f "$FIX/repo/ok"
''')

    def test_resume_and_preserve_previous_download(self):
        self.shell('''
curl() {
    local args=" $* "
    while [[ $1 != -o ]]; do shift; done
    if [[ ! -e $FIX/first ]]; then touch "$FIX/first"; printf abc > "$2"; return 18; fi
    if [[ $args == *' -C - '* ]]; then printf def >> "$2"; else printf bad > "$2"; fi
    printf 200
}
hash=$(printf abcdef | sha256sum | cut -d' ' -f1)
download_file https://example.test/file "$FIX/out" part "$hash"
if download_file https://example.test/file "$FIX/out" part "$hash"; then exit 1; fi
[[ $(cat "$FIX/out") == abcdef ]]
''')

    def test_two_verified_parts_one_archive(self):
        name = 'kernel-full-source-android16-6.12-81-2026-06.tar.zst'
        parts = [b'first', b'second']
        def entry(data, filename):
            return hashlib.sha256(data).hexdigest() + '  ' + filename + '\n'
        sums = ''
        for i, data in enumerate(parts):
            part = name + f'.part{i:03d}'
            (self.work / part).write_bytes(data)
            sums += entry(data, part)
        (self.work / (name + '.parts.sha256')).write_text(sums)
        (self.work / (name + '.sha256')).write_text(entry(b''.join(parts), name))
        (self.work / 'demo').write_text(json.dumps({'assets': [{'name': p.name} for p in self.work.glob('*.sha256')]}))
        (self.work / 'fetch_kernel_source_no-extract.sh').write_text('TAG="demo"\nexit 42\n')
        result = self.shell('''
KERNEL_VERSION_KEYS=(android16-6.12)
MIRROR_MODE=manual
CUSTOM_GITHUB_MIRROR=https://mirror.test/
curl() {
    while [[ $1 != -o ]]; do shift; done
    [[ $4 == https://mirror.test/https://* ]] || return 5
    cp "$FIX/${4##*/}" "$2"; printf 200
}
mkdir "$FIX/downloads"
fetch_source_release "$FIX/downloads"
''', '1\n1\n')
        self.assertEqual(Path(result.stdout.strip()).read_bytes(), b''.join(parts))


if __name__ == '__main__':
    unittest.main()
