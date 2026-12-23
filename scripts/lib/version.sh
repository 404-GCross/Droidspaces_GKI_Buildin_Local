#!/usr/bin/env bash
# UTS_RELEASE 的限制是 64 字节，不是 64 个字符。
kernel_release_name() {
    python3 - "$1" "$2" "${3:-check}" "${APP_LANG:-zh}" <<'PY'
import re, sys
base, name, mode, lang = sys.argv[1:]
suffix = re.sub(r'^\d+\.\d+\.\d+', '', name)
if not re.fullmatch(r'[\w.+@-]*', suffix):
    sys.exit('仅支持字母、数字、中文和 _ . + @ -' if lang == 'zh' else 'Use letters, digits and _ . + @ - only')
release = base + suffix
size = len(release.encode())
if mode == 'truncate':
    release = release.encode()[:64].decode('utf-8', 'ignore')
elif size > 64:
    print(f'{release}: {size}/64 bytes', file=sys.stderr)
    sys.exit(2)
print(release)
PY
}

config_kernel_name() {
    local base="${BUILD_CFG[kernel_version]}.${BUILD_CFG[sub_level]}" name release answer rc
    [[ $base != . ]] || base=0.0.0
    while true; do
        read -r -p "$(txt '自定义版本名（留空自动）: ' 'Custom version (blank for automatic): ')" name || return 1
        if [ -z "$name" ]; then BUILD_CFG[custom_version]=''; return 0; fi
        rc=0
        release=$(kernel_release_name "$base" "$name") || rc=$?
        if [ "$rc" = 2 ]; then
            answer=$(select_option "$(txt '版本名过长' 'Release name too long')" "$(txt '重新输入' 'Re-enter')" "$(txt '截断后缀' 'Truncate suffix')" "$(txt '自动生成' 'Automatic')") || return 1
            case "${answer%%$'\t'*}" in
                0) continue ;;
                1) release=$(kernel_release_name "$base" "$name" truncate) || return 1 ;;
                2) BUILD_CFG[custom_version]=''; return 0 ;;
            esac
        elif [ "$rc" != 0 ]; then
            continue
        fi
        echo "$(txt '预计版本' 'Estimated release'): $release ($(LC_ALL=C printf %s "$release" | wc -c)/64 bytes)"
        BUILD_CFG[custom_version]="$name"
        if [ "$rc" = 2 ]; then BUILD_CFG[custom_version]="${release#"$base"}"; fi
        return 0
    done
}

# 5.x/早期 6.x 的 Makefile 自行加基础版本；新 setlocalversion 输出完整版本。
# 只改最后一条输出语句，保留 --save-scmversion、--no-local 等调用的语义。
apply_kernel_name() {
    local file="$1/scripts/setlocalversion" base="$2" name="$3" stage="$4" release
    release=$(kernel_release_name "$base" "$name") || return 1
    cp -p "$file" "$stage/setlocalversion.orig" || return 1
    python3 - "$file" "${release#"$base"}" <<'PY'
from pathlib import Path
import sys, shlex
path, suffix = Path(sys.argv[1]), sys.argv[2]
text = path.read_text().rstrip()
head, _, last = text.rpartition('\n')
if last.strip() == 'echo "$res"':
    prefix = ''
elif last.strip() == 'echo "${KERNELVERSION}${file_localversion}${config_localversion}${LOCALVERSION}${scm_version}"':
    prefix = '"${KERNELVERSION}"'
else:
    sys.exit(f'Unsupported setlocalversion format: {path}')
path.write_text(head + '\n' + "printf '%s\\n' " + prefix + shlex.quote(suffix) + '\n')
PY
}

image_release_name() {
    python3 - "$1" <<'PY'
import mmap, re, sys
with open(sys.argv[1], 'rb') as f, mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ) as image:
    found = re.search(rb'Linux version (\d+\.\d+\.\d+[^\x00\s]*) ', image)
    if found:
        print(found[1].decode('utf-8', 'replace'))
PY
}
