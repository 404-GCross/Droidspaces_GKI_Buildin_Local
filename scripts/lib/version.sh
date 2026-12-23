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

# Nova 的计数基准是 main（即使检出 dev）。仅解析已知算式，不执行上游 Makefile。
ksu_source_version() {
    local src="$1" variant="$2" ref=HEAD count file base=30000 offset=0 sign
    case "$variant" in
        Official) ;;
        BakaSU) offset=700 ;;
        SukiSU-Nova)
            for file in "$src/kernel/"{kbuild-config/version.mk,Kbuild,Makefile}; do
                if [ -s "$file" ] && grep -qE '^VERSION_BASE[[:space:]]*:?[=]' "$file"; then break; fi
            done
            base=$(awk '$1=="VERSION_BASE" {print $3;exit}' "$file") || return 1
            offset=$(awk '$1=="VERSION_OFFSET" {print $3;exit}' "$file") || return 1
            sign=$(sed -nE '/^KSU_VERSION[[:space:]]/s/.*\$\(LOCAL_COUNT\)[[:space:]]*([+-])[[:space:]]*\$\(VERSION_OFFSET\).*/\1/p' "$file")
            [[ $base =~ ^[0-9]+$ && $offset =~ ^[0-9]+$ && $sign =~ ^[+-]$ ]] || {
                log_error "$(txt '无法识别 Nova 版本规则' 'Unknown Nova version rule'): $file"; return 1
            }
            if [ "$sign" = - ]; then offset=$((-offset)); fi
            ref=main
            if ! git -C "$src" show-ref --verify --quiet refs/heads/main; then ref=origin/main; fi
            ;;
        *) return 1 ;;
    esac
    count=$(git -C "$src" rev-list --count "$ref") || return 1
    [[ $count =~ ^[0-9]+$ ]] || return 1
    log_info "KSU: $base + $count ($ref) + $offset" >&2
    echo "$((base + count + offset))"
}

ksu_build_version() {
    local calculated="$1" compiler_log="$2" actual
    actual=$(sed -nE 's/.*-- (KernelSU|BakaSU|SukiSU(-Nova)?) version( code)?:[[:space:]]*([0-9]+).*/\4/p' "$compiler_log" | tail -1) || return 1
    if [[ -n $actual && $actual != "$calculated" ]]; then
        log_warn "$(txt '采用编译器输出的 KSU 版本号' 'Using KSU version from compiler output'): $calculated → $actual"
    fi
    printf '%s\n' "${actual:-$calculated}"
}
