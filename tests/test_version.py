import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


def shell(code, *args):
    return subprocess.run(['bash', '-c', 'source scripts/lib/common.sh\nsource scripts/lib/version.sh\n' + code,
                           'test', *args], cwd=ROOT, text=True, capture_output=True)


class VersionTests(unittest.TestCase):
    def test_byte_limit_and_utf8_truncation(self):
        def release(text, mode='check'):
            return shell('kernel_release_name 6.12.81 "$1" "$2"', text, mode)
        self.assertEqual(release('6.12.81-' + 'a' * 56).returncode, 0)
        self.assertEqual(release('-' + 'a' * 57).returncode, 2)
        self.assertEqual(release('测' * 20, 'truncate').stdout.strip(), '6.12.81' + '测' * 19)
        self.assertNotEqual(release('$(exit 0)').returncode, 0)

    def test_version_script_formats(self):
        with tempfile.TemporaryDirectory() as tmp:
            script = Path(tmp) / 'scripts/setlocalversion'
            script.parent.mkdir()
            for last, expected in [('echo "$res"', '-本地+@'),
                                   ('echo "${KERNELVERSION}${file_localversion}${config_localversion}${LOCALVERSION}${scm_version}"', '6.12.81-本地+@')]:
                script.write_text('#!/bin/sh\n' + last + '\n')
                run = shell('apply_kernel_name "$1" 6.12.81 6.12.81-本地+@ "$1"\n'
                            'KERNELVERSION=6.12.81 sh "$1/scripts/setlocalversion"', tmp)
                self.assertEqual(run.stdout.strip(), expected, run.stderr)


if __name__ == '__main__':
    unittest.main()
