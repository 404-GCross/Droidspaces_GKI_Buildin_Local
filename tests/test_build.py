"""Offline CLI regression tests. Only the external compiler and downloads are stubbed."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tarfile
import tempfile
import unittest
import zipfile


ROOT = Path(__file__).resolve().parents[1]


def executable(path, script):
    path.parent.mkdir(exist_ok=True, parents=True)
    path.write_text('#!/usr/bin/env bash\nset -eu\n' + script)
    path.chmod(0o755)


class BuildTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name)
        self.env = dict(os.environ, HOME=temp.name, TMPDIR=temp.name,
                        PATH=f'{temp.name}/bin:{os.environ["PATH"]}')
        shutil.copy(ROOT / 'build_kernel.sh', self.home)
        shutil.copytree(ROOT / 'scripts', self.home / 'scripts')
        self.out = self.home / 'output dir'
        (self.out / 'AnyKernel3').mkdir(parents=True)
        (self.out / 'AnyKernel3/Image').write_bytes(b'stale')
        for f in ['Image', 'Image.other', 'personal.zip']:
            (self.out / f).write_bytes(b'original')
        self.src = self.home / 'src'
        self.config = self.home / '.build_config'
        self.defconfig = self.src / 'common/arch/arm64/configs/gki_defconfig'
        self.defconfig.parent.mkdir(parents=True)
        self.defconfig.write_text('CONFIG_RUST=y\n')
        (self.src / 'common/Makefile').write_text('SUBLEVEL = 81\n')
        (self.src / 'common/BUILD.bazel').touch()
        self.options = dict(APP_LANG='en', ANDROID_VERSION='android16', KERNEL_VERSION='6.12',
                            SUB_LEVEL='81', KERNEL_SOURCE=self.src, OUTPUT_DIR='output dir')
        executable(self.home / 'bin/git', '''
if [[ $1 == clone && $2 == *AnyKernel3.git ]]; then
    mkdir -p "$3/META-INF"
    echo template > "$3/anykernel.sh"
elif [[ $1 == clone && $2 == *Droidspaces-OSS.git ]]; then
    mkdir -p "$3/Documentation/resources/kernel-patches/GKI/kernel-6.12"
    echo invalid > "$3/Documentation/resources/kernel-patches/GKI/kernel-6.12/001.GKI-6.12-or-above-fix_sysvipc_kabi.patch"
else
    exit 1
fi
''')
        executable(self.home / 'bin/curl', 'exit 1\n')
        executable(self.src / 'tools/bazel', '''
touch "$HOME/build-called"
dist=${!#}
dist=${dist#--dist_dir=}
case ${RESULT:-ok} in
    fail) echo rejection > common/failure.rej; exit 2 ;;
    absent) exit 0 ;;
    bad) echo invalid > "$dist/Image" ;;
    ok) cp "$HOME/test-image" "$dist/Image" ;;
esac
''')
        self.image = bytes(56) + b'ARM\x64' + bytes(128)
        (self.home / 'test-image').write_bytes(self.image)

    def cli(self, inputs='y\n', result='ok', quick=True, success=True):
        self.config.write_text(''.join(f'{k}="{v}"\n' for k, v in self.options.items()))
        args = ['bash', 'build_kernel.sh'] + (['--quick'] if quick else [])
        run = subprocess.run(args, cwd=self.home, input=inputs, text=True, timeout=10,
                             env=dict(self.env, RESULT=result), stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT)
        self.assertEqual(run.returncode == 0, success, run.stdout)
        self.assertEqual(self.defconfig.read_text(), 'CONFIG_RUST=y\n')
        self.assertFalse(list(self.out.glob('logs/*/work.*')))
        return run.stdout

    def assert_originals(self):
        for f in ['Image', 'Image.other', 'personal.zip']:
            self.assertEqual((self.out / f).read_bytes(), b'original')
        self.assertFalse(list(self.out.glob('*AnyKernel3.zip')))

    def test_cancel_or_missing_image_preserves_output(self):
        self.cli('n\n')
        self.assert_originals()
        self.assertFalse((self.home / 'build-called').exists())
        for result in ['absent', 'bad']:
            self.assertIn('ARM64 Image', self.cli(result=result, success=False))
            self.assert_originals()

    def test_ksu_and_patch_failure_stop_before_compiler(self):
        self.options.update(KSU_VARIANT='ReSukiSU', KSU_BRANCH='Dev')
        self.assertIn('Baka-SU/BakaSU (dev)', self.cli(success=False))
        self.options.update(KSU_VARIANT='None', DROIDSPACES='on')
        self.assertIn('Patch conflict', self.cli(success=False))
        self.assertTrue(list(self.out.glob('logs/*/patch-rejects/*.patch')))
        reports = [json.loads(p.read_text()) for p in self.out.glob('logs/*/build-info.json')]
        self.assertEqual({r['phase'] for r in reports}, {'kernelsu', 'droidspaces'})
        self.assertTrue(any('conflict' in r['patches'].values() for r in reports))
        self.assertFalse((self.home / 'build-called').exists())
        self.assert_originals()

    def test_archive_failure_keeps_diagnostics(self):
        archive = self.home / 'kernel-source-android16-6.12-81.tar.gz'
        with tarfile.open(archive, 'w:gz') as tar:
            tar.add(self.src, arcname='wrapped')
        self.options.update(KERNEL_SOURCE_TARBALL=archive)
        Path(str(archive) + '.sha256').write_text(hashlib.sha256(archive.read_bytes()).hexdigest() + '  ' + archive.name + '\n')
        self.cli(result='fail', success=False)
        log, = self.out.glob('logs/*/build.log')
        self.assertIn('Bazel build failed', log.read_text())
        self.assertEqual((log.parent / 'patch-rejects/common/failure.rej').read_text(), 'rejection\n')
        report = json.loads((log.parent / 'build-info.json').read_text())
        self.assertEqual((report['phase'], report['source']['checksum']), ('compile', 'verified'))
        self.assertEqual(report['error'], 'Bazel build failed')
        self.assertEqual(report['artifacts'], [])
        self.assertTrue(archive.exists())
        self.assertFalse(list((self.home / 'kernel-sources').glob('.gki-build.*')))
        self.assert_originals()

    def test_publishes_only_fresh_artifacts(self):
        self.cli()
        package, = self.out.glob('*AnyKernel3.zip')
        with zipfile.ZipFile(package) as z:
            self.assertEqual(z.read('Image'), self.image)
        self.assertEqual((self.out / 'Image').read_bytes(), self.image)
        self.assertEqual((self.out / 'personal.zip').read_bytes(), b'original')
        self.assertEqual((self.out / 'AnyKernel3/Image').read_bytes(), b'stale')

    def test_package_failure_does_not_publish(self):
        executable(self.home / 'bin/zip', 'exit 2\n')
        self.cli(success=False)
        self.assert_originals()

    def test_reports_are_scoped_to_one_build(self):
        self.cli()
        success = (self.out / 'build-info.json').read_text()
        report = json.loads(success)
        self.assertEqual((report['status'], report['phase']), ('success', 'complete'))
        self.assertEqual(len(report['artifacts']), 2)
        self.assertTrue((self.out / 'build-info.txt').is_file())
        subprocess.run(['sha256sum', '-c', '--quiet', 'SHA256SUMS'], cwd=self.out, check=True)
        self.cli(result='fail', success=False)
        self.assertEqual((self.out / 'build-info.json').read_text(), success)
        self.assertEqual(len(list(self.out.glob('logs/*/config.diff'))), 2)

    def test_legacy_build_image_only(self):
        (self.src / 'tools/bazel').unlink()
        (self.src / 'common/Makefile').write_text('VERSION = 5\nPATCHLEVEL = 15\nSUBLEVEL = 194\n')
        (self.src / 'common/scripts').mkdir()
        (self.src / 'common/scripts/setlocalversion').touch()
        executable(self.src / 'build/build.sh', 'cp "$HOME/test-image" "$DIST_DIR/Image"\n')
        self.options.update(ANDROID_VERSION='android13', KERNEL_VERSION='5.15', SUB_LEVEL='194',
                            PACKAGE_BOOT='false')
        self.cli()
        self.assertEqual((self.out / 'Image').read_bytes(), self.image)
        self.assertFalse(list(self.out.glob('*AnyKernel3.zip')))

    def test_version_switch_and_independent_ntsync(self):
        archives = self.home / 'kernel-sources'
        archives.mkdir()
        (archives / 'kernel-source-android15-6.6-139.tar.gz').touch()
        self.options.update(DROIDSPACES='on', USE_ZRAM='true', USE_KPM='enabled',
                            KSU_VARIANT='Official', DROIDSPACES_NTSYNC='false')
        self.cli('5\n1\nq\ny\n', quick=False)
        for expected in ['DROIDSPACES="678"', 'USE_ZRAM="false"', 'USE_KPM="disabled"']:
            self.assertIn(expected, self.config.read_text())
        self.options.update(DROIDSPACES='off', KSU_VARIANT='None')
        self.cli('n\ny\nq\ny\n', quick=False)
        self.assertIn('DROIDSPACES_NTSYNC="true"', self.config.read_text())
        self.options.update(DROIDSPACES_NTSYNC='true')
        self.assertIn('Integrate NTSync', self.cli(success=False))

    def test_old_lts_config_and_explicit_date(self):
        self.options.update(SUB_LEVEL='92', OS_PATCH_LEVEL='lts',
                            KERNEL_SOURCE_TARBALL='kernel-source-android16-6.12-92.tar.gz')
        self.cli('q\ny\n', quick=False)
        self.assertIn('OS_PATCH_LEVEL="lts"', self.config.read_text())
        self.options.update(KERNEL_SOURCE_TARBALL='kernel-full-source-android16-6.12-92-2026-09.tar.zst')
        self.cli('q\ny\n', quick=False)
        self.assertIn('OS_PATCH_LEVEL="2026-09"', self.config.read_text())

    def test_release_checked_before_build_and_after_compile(self):
        self.options['CUSTOM_VERSION'] = '测' * 22
        self.cli(success=False)
        self.assertFalse((self.home / 'build-called').exists())
        self.options['CUSTOM_VERSION'] = '-test'
        script = self.src / 'common/scripts/setlocalversion'
        script.parent.mkdir()
        original = '#!/bin/sh\necho "$res"\n'
        script.write_text(original)
        self.assertIn('Kernel release mismatch', self.cli(success=False))
        self.assert_originals()
        self.assertEqual(script.read_text(), original)
        (self.home / 'test-image').write_bytes(self.image + b'Linux version 6.12.81-test (builder)')
        self.cli()
        self.assertEqual(script.read_text(), original)

    def test_nova_dev_uses_main_count_and_build_version(self):
        self.options.update(KSU_VARIANT='SukiSU-Ultra', KSU_BRANCH='Dev', USE_KPM='disabled')
        drivers = self.src / 'common/drivers'
        drivers.mkdir()
        (drivers / 'Kconfig').write_text('menu "Device Drivers"\nendmenu\n')
        (drivers / 'Makefile').touch()
        nova = self.src / 'KernelSU'
        (nova / '.git').mkdir(parents=True)
        (nova / 'kernel/kbuild-config').mkdir(parents=True)
        (nova / 'kernel/Kbuild').write_text('include kbuild-config/version.mk\n')
        (nova / 'kernel/kbuild-config/version.mk').write_text(
            'VERSION_BASE := 30000\nVERSION_OFFSET := 996\n'
            'KSU_VERSION := $(shell expr $(VERSION_BASE) + $(LOCAL_COUNT) + $(VERSION_OFFSET))\n')
        (nova / 'kernel/Kconfig').write_text('config KSU\nconfig KPM\n    default y\n')
        git = self.home / 'bin/git'
        git.write_text(git.read_text().replace('if [[ $1 == clone', '''
if [[ $1 == -C ]]; then
    case "$3" in
        remote) echo https://github.com/SukiSU-Nova/SukiSU-Nova.git ;;
        branch) echo dev ;;
        rev-parse) echo false ;;
        show-ref) exit 1 ;;
        rev-list) test "$5" = origin/main; echo 4202 ;;
    esac
elif [[ $1 == clone''', 1))
        with (self.src / 'tools/bazel').open('a') as f:
            f.write('echo "-- SukiSU version: 35200 [v3.0.0]"\n')
        self.assertIn('35198', self.cli())
        report = json.loads((self.out / 'build-info.json').read_text())
        self.assertEqual(report['ksu']['calculated'], '35198')
        self.assertEqual(report['ksu']['version'], '35200')
        self.assertTrue((self.out / 'android16-6.12.81-SukiSU-Nova(35200)-AnyKernel3.zip').exists())
        fragment = self.defconfig.with_name('ksu.fragment')
        self.assertIn('CONFIG_KPM=n', fragment.read_text())
        self.options['USE_KPM'] = 'enabled'
        self.cli()
        self.assertIn('CONFIG_KPM=y', fragment.read_text())

    def test_bilingual_menu_and_saved_modes(self):
        for lang, label in [('en', 'Match kernel version'), ('zh', '匹配内核版本')]:
            self.options['APP_LANG'] = lang
            out = self.cli('2\n3\n8\n3\n2\ny\n1\nq\ny\n', quick=False)
            self.assertIn(label, out)
            self.assertIn('MIRROR_MODE=auto', (self.home / '.mirrors.conf').read_text())
            config = self.config.read_text()
            self.assertIn('MANAGER_MODE="match"', config)
            self.assertIn('KSU_VARIANT="SukiSU-Nova"', config)
            self.assertIn('KSU_BRANCH="Dev(开发)"', config)


if __name__ == '__main__':
    unittest.main()
