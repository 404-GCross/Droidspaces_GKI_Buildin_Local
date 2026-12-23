#!/usr/bin/env bash
# ================================================================
# GKI 内核本地编译工具 - 功能模块
# 处理: KernelSU, ZRAM, Re-Kernel, Droidspaces 等
# ================================================================

# --- 从原始 build.yml 适配而来 ---

set_kernel_option() {
    local file="$1" key="$2" value="$3"
    sed -i "/^${key}=/d; /^# ${key} is not set$/d" "$file" || return 1
    printf '%s=%s\n' "$key" "$value" >> "$file"
}

ensure_line() {
    [ -f "$1" ] || { log_error "$(txt '缺少文件' 'Missing file'): $1"; return 1; }
    grep -Fxq -- "$2" "$1" || printf '%s\n' "$2" >> "$1"
}

register_driver() {
    local dir="$1/drivers" name="$2" symbol="$3"
    [ -f "$dir/$name/Kconfig" ] && [ -f "$dir/Kconfig" ] || return 1
    if ! grep -qF "source \"drivers/$name/Kconfig\"" "$dir/Kconfig"; then
        sed -i "0,/^endmenu$/s|^endmenu$|source \"drivers/$name/Kconfig\"\\nendmenu|" "$dir/Kconfig" || return 1
        grep -qF "source \"drivers/$name/Kconfig\"" "$dir/Kconfig" || return 1
    fi
    ensure_line "$dir/Makefile" "obj-\$(CONFIG_$symbol) += $name/"
}

ksu_repo() {
    case "$1" in
        BakaSU|ReSukiSU) echo Baka-SU/BakaSU ;;
        SukiSU-Nova) echo SukiSU-Nova/SukiSU-Nova ;;
        Official) echo tiann/KernelSU ;;
        *) log_error "$(txt '未知 KernelSU 变体' 'Unknown KernelSU variant'): $1"; return 1 ;;
    esac
}

ksu_branch_name() {
    case "$1" in
        Stable*|main) echo main ;;
        Dev*|dev) echo dev ;;
        *) log_error "$(txt '未知 KernelSU 分支' 'Unknown KernelSU branch'): $1"; return 1 ;;
    esac
}

kpm_available() {
    local root="${BUILD_CFG[kernel_source]}"
    case "${BUILD_CFG[ksu_variant]}" in BakaSU|SukiSU-Nova) ;; *) return 1 ;; esac
    # 源码包尚未解压时允许预选 Nova 的 KPM；集成后再按 Kconfig 确认。
    if [[ -z $root || ! -d $root/KernelSU/kernel ]]; then
        [[ ${BUILD_CFG[ksu_variant]} == SukiSU-Nova ]]
        return
    fi
    grep -rqsE --include='Kconfig*' '^[[:space:]]*(menuconfig|config)[[:space:]]+KPM([[:space:]]|$)' "$root/KernelSU/kernel"
}

# 直接检出选定的分支。上游 setup.sh 在 checkout 失败时会回退到默认分支。
apply_kernelsu() {
    local root="$1" variant="$2" repo branch origin version clone_args=(--single-branch)
    local src="$root/KernelSU" drivers="$root/common/drivers"
    repo=$(ksu_repo "$variant") || return 1
    branch=$(ksu_branch_name "$3") || return 1
    log_step "$(txt '集成 KernelSU' 'Integrate KernelSU'): $repo ($branch)"
    if [ ! -e "$src" ]; then
        if [[ $variant == SukiSU-Nova && $branch == dev ]]; then clone_args=(); fi
        git_clone "https://github.com/$repo.git" "$src" --branch "$branch" "${clone_args[@]}" || return 1
    fi
    origin=$(git -C "$src" remote get-url origin) || return 1
    origin="${origin%.git}"
    if [[ $variant = BakaSU && $origin == */ReSukiSU/ReSukiSU ]]; then origin="https://github.com/$repo"; fi
    if [[ $variant = SukiSU-Nova && $origin == */SukiSU-Ultra/SukiSU-Ultra ]]; then origin="https://github.com/$repo"; fi
    if [[ $origin != */"$repo" || ! -e "$src/.git" || ( ! -s "$src/kernel/Kbuild" && ! -s "$src/kernel/Makefile" ) ]] ||
       [ "$(git -C "$src" branch --show-current)" != "$branch" ] ||
       [ "$(git -C "$src" rev-parse --is-shallow-repository)" != false ] ||
       ! grep -qE '^(menuconfig|config) KSU$' "$src/kernel/Kconfig"; then
        log_error "$(txt 'KernelSU 源码、分支或历史不匹配，请使用干净的源码目录' 'KernelSU source, branch or history mismatch; use a clean tree'): $src"
        return 1
    fi
    version=$(ksu_source_version "$src" "$variant") || return 1
    BUILD_CFG[ksu_commit]=$(git -C "$src" rev-parse HEAD) || return 1
    BUILD_CFG[ksu_calculated]="$version"
    build_event dependencies "${repo##*/}.git" "${BUILD_CFG[ksu_commit]}"
    if [ ! -e "$drivers/kernelsu" ]; then
        ln -srT "$src/kernel" "$drivers/kernelsu" || return 1
    fi
    [ "$drivers/kernelsu" -ef "$src/kernel" ] || return 1
    register_driver "$root/common" kernelsu KSU || return 1
    printf '%s\n' "$version" > "$src/.ksu_version" || return 1
    log_info "$variant $version ($branch)"
}

# 预检同时识别已应用的补丁；不接受 patch 自动反向或只成功部分 hunk。
apply_checked_patch() {
    local file="$1" log="${run_dir:-}"; shift
    [ -s "$file" ] || { build_event patches "${file##*/}" missing; log_error "$(txt '缺少补丁' 'Missing patch'): $file"; return 1; }
    if patch --batch --forward --dry-run -p1 "$@" < "$file" >/dev/null 2>&1; then
        if patch --batch --forward --no-backup-if-mismatch -p1 "$@" < "$file"; then
            build_event patches "${file##*/}" applied
            return 0
        fi
    elif patch --force --reverse --dry-run -p1 "$@" < "$file" >/dev/null 2>&1; then
        log_info "$(txt '补丁已存在' 'Patch already applied'): ${file##*/}"
        build_event patches "${file##*/}" already_applied
        return 0
    else
        patch --batch --forward --dry-run -p1 "$@" < "$file" || true
    fi
    log_error "$(txt '补丁冲突' 'Patch conflict'): ${file##*/}"
    build_event patches "${file##*/}" conflict
    if [ -n "$log" ]; then
        mkdir -p "$log/patch-rejects" && cp "$file" "$log/patch-rejects/"
    fi
    return 1
}

# 应用 ZRAM LZ4 增强
apply_zram() {
    local kernel_root="$1"
    local kernel_ver="$2"
    local sukisu_patches="$3"
    local zzh_patches="$PROJECT_ROOT"

    log_step "$(txt "集成 ZRAM LZ4 增强算法" "Integrate ZRAM LZ4 enhancement")"

    local common_dir="$kernel_root/common"
    cd "$common_dir" || return 1

    log_info "$(txt "升级 LZ4 模块..." "Updating LZ4 module...")"
    local zram="$sukisu_patches/other/zram"
    apply_checked_patch "$zram/zram_patch/$kernel_ver/lz4kd.patch" -F 3 || return 1
    apply_checked_patch "$zram/zram_patch/$kernel_ver/lz4k_oplus.patch" -F 3 || return 1
    cp -r "$zzh_patches/zram/lz4/"* ./lib/lz4/ || return 1
    cp -r "$zzh_patches/zram/include/linux/"* ./include/linux/ || return 1
    rm -f lib/lz4/lz4_compress.c lib/lz4/lz4_decompress.c lib/lz4/lz4defs.h lib/lz4/lz4hc_compress.c || return 1
    bash "$zzh_patches/zram/apply_lz4_neon.sh" || return 1

    if [ -f "fs/f2fs/Makefile" ] && ! grep -qF "f2fs-\$(CONFIG_F2FS_IOSTAT) += iostat.o" "fs/f2fs/Makefile"; then
        echo "f2fs-\$(CONFIG_F2FS_IOSTAT) += iostat.o" >> "fs/f2fs/Makefile"
    fi

    cp -r "$zram/lz4k/include/linux/"* ./include/linux/ || return 1
    cp -r "$zram/lz4k/lib/"* ./lib/ || return 1
    cp -r "$zram/lz4k/crypto/"* ./crypto/ || return 1
    cp -r "$zram/lz4k_oplus" ./lib/ || return 1

    log_info "$(txt "ZRAM 增强集成完成" "ZRAM enhancement integration completed")"
}


# 应用 Re-Kernel 驱动
apply_rekernel() (
    local kernel_root="$1"

    log_step "$(txt "集成 Re-Kernel 驱动" "Integrate Re-Kernel driver")"

    local tmp_rekernel
    tmp_rekernel=$(mktemp -d) || return 1
    trap 'rm -rf -- "$tmp_rekernel"' EXIT
    git_clone "https://github.com/Sakion-Team/Re-Kernel.git" "$tmp_rekernel/repo" --depth 1 || {
        log_error "$(txt "Re-Kernel 仓库克隆失败" "Failed to clone Re-Kernel repository")"
        return 1
    }

    local common_dir="$kernel_root/common"
    local drv_dir="$common_dir/drivers/rekernel"
    local src="$tmp_rekernel/repo/LKM-Source" file
    for file in Makefile Kconfig rekernel{,_internal}.h rekernel_{main,binder,signal,netlink,netfilter}.c; do
        [ -s "$src/$file" ] || { log_error "Re-Kernel: $(txt '缺少文件' 'Missing file') $file"; return 1; }
    done
    # 保留上游多文件目标与内核版本判断，只把外置模块改为内建驱动。
    sed -i 's/^obj-m := rekernel\.o$/obj-$(CONFIG_REKERNEL) += rekernel.o/' "$src/Makefile" || return 1
    grep -qFx 'obj-$(CONFIG_REKERNEL) += rekernel.o' "$src/Makefile" || return 1
    ensure_line "$src/Makefile" 'ccflags-$(CONFIG_REKERNEL_LEGACY_NETLINK) += -DLEGACY_NETLINK' || return 1
    sed -i '/^[[:space:]]*depends on MODULES[[:space:]]*$/d' "$src/Kconfig" || return 1
    sed -i 's|<../android/binder_internal.h>|"../android/binder_internal.h"|' "$src/rekernel_binder.c" || return 1
    if ! grep -qF '#include <linux/seq_file.h>' "$src/rekernel_binder.c"; then
        sed -i '/#include <linux\/kprobes.h>/a #include <linux/seq_file.h>' "$src/rekernel_binder.c" || return 1
    fi
    [ ! -L "$drv_dir" ] && mkdir -p "$drv_dir" || return 1
    cp -a "$src/." "$drv_dir/" || return 1
    register_driver "$common_dir" rekernel REKERNEL || return 1

    local defconfig="$common_dir/arch/arm64/configs/gki_defconfig"
    set_kernel_option "$defconfig" CONFIG_REKERNEL y || return 1
    set_kernel_option "$defconfig" CONFIG_REKERNEL_NETWORK y || return 1
    log_info "$(txt "Re-Kernel 集成完成" "Re-Kernel integration completed")"
)

# 应用 CVE-2026-43499 / CVE-2026-53163 rtmutex 修复链
apply_cve_2026_43499() {
    local kernel_root="$1"
    local kernel_ver="$2"
    local actual_sub="$3"

    log_step "$(txt "应用 CVE-2026-43499 rtmutex 修复链" "Apply CVE-2026-43499 rtmutex fix chain")"

    local patch_dir="$PROJECT_ROOT/security_patch"
    local script="$patch_dir/apply_cve_2026_43499.sh"
    local common_dir="$kernel_root/common"
    [ -d "$common_dir" ] || common_dir="$kernel_root"

    if [ ! -f "$script" ]; then
        log_error "$(txt "未找到 CVE 修复脚本" "CVE fix script not found"): $script"
        return 1
    fi
    if [ ! -f "$common_dir/kernel/locking/rtmutex.c" ]; then
        log_error "$(txt "未找到 rtmutex.c" "rtmutex.c not found"): $common_dir/kernel/locking/rtmutex.c"
        return 1
    fi

    (cd "$common_dir" && bash "$script" "$kernel_ver" "$actual_sub" "$patch_dir") || {
        log_error "$(txt "CVE-2026-43499 rtmutex 修复链应用失败" "Failed to apply CVE-2026-43499 rtmutex fix chain")"
        return 1
    }

    log_info "$(txt "CVE-2026-43499 rtmutex 修复链处理完成" "CVE-2026-43499 rtmutex fix chain completed")"
}

# 应用 Droidspaces 容器支持
apply_droidspaces() (
    local kernel_root="$1"
    local android_ver="$2"
    local kernel_ver="$3"
    local slot="$4"       # off / 678 / 123 / 345
    local defconfig="$5"

    [ "$slot" = "off" ] && return 0

    log_step "$(txt "集成 Droidspaces 容器支持" "Integrate Droidspaces container support") ($(txt "槽位" "slot"): $slot)"

    local tmp_ds
    tmp_ds=$(mktemp -d) || return 1
    trap 'rm -rf -- "$tmp_ds"' EXIT
    git_clone "https://github.com/ravindu644/Droidspaces-OSS.git" "$tmp_ds/repo" --depth 1 || {
        log_error "$(txt "克隆 Droidspaces 仓库失败，终止编译" "Failed to clone Droidspaces repository; aborting build")"
        return 1
    }

    local patch_dir="$tmp_ds/repo/Documentation/resources/kernel-patches/GKI"
    local common_dir="$kernel_root/common"
    cd "$common_dir" || return 1

    # SYSVIPC kABI 修复
    local slot_name="${slot:0:1}_${slot:1:1}_${slot:2:1}"
    local patch_file=""
    case "$kernel_ver:$slot" in
        6.12:on|6.18:on) patch_file="$patch_dir/kernel-6.12/001.GKI-6.12-or-above-fix_sysvipc_kabi.patch" ;;
        *:123|*:345|*:678) patch_file="$patch_dir/below-kernel-6.12/001.GKI-below-6.12-fix_sysvipc_kabi_${slot_name}.patch" ;;
        *) log_error "Droidspaces: $kernel_ver / $slot"; return 1 ;;
    esac
    apply_checked_patch "$patch_file" || return 1
    if [ "$slot" = on ]; then
        grep -qF '__kabi_ignored_0' include/linux/sched.h && grep -qF '__kabi_ignored_1' include/linux/sched.h || return 1
    else
        grep -qF "ANDROID_KABI_USE(${slot:0:1}, struct sysv_sem sysvsem)" include/linux/sched.h || return 1
        grep -qF "ANDROID_KABI_RESERVE(${slot:2:1}), struct sysv_shm sysvshm)" include/linux/sched.h || return 1
    fi

    # 5.10 POSIX_MQUEUE 修复
    if [ "$kernel_ver" = "5.10" ]; then
        local posix_patch="$patch_dir/below-kernel-6.12/002.5.10_or_lower_use_android_abi_padding_for_posix_mqueue.patch"
        apply_checked_patch "$posix_patch" || return 1
        grep -qF 'ANDROID_KABI_USE(1, unsigned long mq_bytes)' include/linux/sched/user.h || return 1
    fi

    # Android 16+ / 6.12+ IPC_NS 符号导出
    if [ "$kernel_ver" = "6.12" ] || [ "$kernel_ver" = "6.18" ]; then
        grep -qE '^EXPORT_SYMBOL(_GPL)?\(init_ipc_ns\);' ipc/msgutil.c || \
            sed -i '/^struct msg_msgseg {/i EXPORT_SYMBOL(init_ipc_ns);' ipc/msgutil.c || return 1
        grep -qE '^EXPORT_SYMBOL(_GPL)?\(put_ipc_ns\);' ipc/namespace.c || \
            sed -i '/^static struct ns_common \*ipcns_get(/i EXPORT_SYMBOL(put_ipc_ns);' ipc/namespace.c || return 1
        if ! grep -qE '^EXPORT_SYMBOL(_GPL)?\(init_ipc_ns\);' ipc/msgutil.c ||
           ! grep -qE '^EXPORT_SYMBOL(_GPL)?\(put_ipc_ns\);' ipc/namespace.c; then
            log_error "Droidspaces: $(txt '缺少 IPC_NS 符号导出' 'Missing IPC_NS exports')"
            return 1
        fi
    fi

    local cfg
    for cfg in SYSVIPC POSIX_MQUEUE IPC_NS PID_NS USER_NS DEVTMPFS; do
        set_kernel_option "$defconfig" "CONFIG_$cfg" y || return 1
    done

    for cfg in CONFIG_NETFILTER_XT_MATCH_ADDRTYPE CONFIG_NETFILTER_XT_TARGET_LOG \
               CONFIG_NETFILTER_XT_MATCH_RECENT CONFIG_IP_SET CONFIG_IP_SET_HASH_IP \
               CONFIG_IP_SET_HASH_NET CONFIG_NETFILTER_XT_SET CONFIG_NETFILTER_XT_TARGET_REJECT \
               CONFIG_IP_NF_TARGET_REJECT CONFIG_IP6_NF_TARGET_REJECT; do
        if grep -rqsE --include='Kconfig*' "^[[:space:]]*(menuconfig|config)[[:space:]]+${cfg#CONFIG_}[[:space:]]*$" net; then
            set_kernel_option "$defconfig" "$cfg" y || return 1
        fi
    done
    if [ "$android_ver-$kernel_ver" = android15-6.6 ] &&
       grep -rqsE --include='Kconfig*' '^[[:space:]]*config[[:space:]]+ANDROID_PARANOID_NETWORK[[:space:]]*$' .; then
        set_kernel_option "$defconfig" CONFIG_ANDROID_PARANOID_NETWORK n || return 1
    fi
    log_info "$(txt "Droidspaces 集成完成" "Droidspaces integration completed")"
)

# 6.12 早期实现只有信号量。驱动和 UAPI 必须同时提供完整接口。
_ntsync_complete() {
    local root="$1" symbol
    local driver="$root/drivers/misc/ntsync.c" header="$root/include/uapi/linux/ntsync.h"
    [ -f "$driver" ] && [ -f "$header" ] || return 1
    for symbol in CREATE_MUTEX CREATE_EVENT WAIT_ANY WAIT_ALL; do
        grep -qE "^[[:space:]]*case[[:space:]]+NTSYNC_IOC_${symbol}:" "$driver" || return 1
        grep -qE "^#define[[:space:]]+NTSYNC_IOC_${symbol}[[:space:]]" "$header" || return 1
    done
}

_ntsync_wired() {
    grep -qE '^[[:space:]]*obj-\$\(CONFIG_NTSYNC\)[[:space:]]*\+=[[:space:]]*ntsync\.o([[:space:]]|$)' drivers/misc/Makefile || return 1
    awk '
        /^(menuconfig|config)[[:space:]]/ { active = ($2 == "NTSYNC"); count += active }
        active && /depends on .*BROKEN/ { broken = 1 }
        END { exit !(count == 1 && !broken) }
    ' drivers/misc/Kconfig
}

apply_ntsync() (
    local kernel_root="$1" target="$2-$3"
    local defconfig="$4"
    local driver=drivers/misc/ntsync.c header=include/uapi/linux/ntsync.h
    local need_base=false need_compat=false tmp patch_dir compat
    log_step "$(txt "集成 NTSync 支持" "Integrate NTSync support"): $target"
    cd "$kernel_root/common" || return 1

    if ! _ntsync_complete .; then
        if [ -e "$driver" ] || [ -e "$header" ]; then
            if [ "$target" != android16-6.12 ] || [ ! -f "$driver" ] || [ ! -f "$header" ] ||
               ! grep -qF NTSYNC_IOC_SEM_POST "$driver" ||
               ! grep -qF NTSYNC_IOC_SEM_POST "$header" ||
               grep -qE 'NTSYNC_IOC_(CREATE_MUTEX|CREATE_EVENT|WAIT_ANY|WAIT_ALL)' "$driver" "$header"; then
                log_error "$(txt "已有 NTSync 实现不完整或无法识别，未覆盖源码" "Unknown or incomplete NTSync implementation; refusing to overwrite it")"
                return 1
            fi
            log_info "$(txt "升级 6.12 的信号量版 NTSync" "Upgrading semaphore-only NTSync on 6.12")"
        fi
        need_base=true
    fi
    _ntsync_wired || need_compat=true

    # 已有完整驱动（包括 6.18）直接复用，重复构建无需拉取补丁。
    if $need_base || $need_compat; then
        case "$target" in
            android12-5.10|android13-5.15|android14-6.1|android15-6.6|android16-6.12) ;;
            *) log_error "$(txt "没有适用的 NTSync 补丁" "No applicable NTSync patch"): $target"; return 1 ;;
        esac
        tmp=$(mktemp -d) || return 1
        trap 'rm -rf -- "$tmp"' EXIT
        git_clone "https://github.com/404-GCross/Droidspaces_Kernel_patch.git" "$tmp/repo" --depth 1 || {
            log_error "$(txt "无法获取 NTSync 补丁" "Failed to fetch NTSync patches")"
            return 1
        }
        patch_dir="$tmp/repo/NTsync"
        compat="$patch_dir/ntsync_compat_$target.patch"
    fi

    # 新建文件补丁只在临时目录展开，通过接口检查和兼容补丁预检后再安装。
    if $need_base; then
        mkdir -p "$tmp/base/drivers/misc" "$tmp/base/include/uapi/linux" || return 1
        if ! patch --batch --forward -p1 -d "$tmp/base" < "$patch_dir/ntsync_base.patch" ||
           ! _ntsync_complete "$tmp/base"; then
            log_error "$(txt "NTSync 基础补丁校验失败" "Invalid NTSync base patch")"
            return 1
        fi
    fi
    if $need_compat; then
        apply_checked_patch "$compat" || return 1
        _ntsync_wired || {
            log_error "NTSync: $(txt "Kconfig 或 Makefile 接入失败" "Kconfig or Makefile integration failed")"
            return 1
        }
    fi
    if $need_base; then
        cp "$tmp/base/$driver" "$driver" || return 1
        cp "$tmp/base/$header" "$header" || return 1
    fi

    set_kernel_option "$defconfig" CONFIG_NTSYNC y || return 1
    log_info "$(txt "NTSync 集成完成" "NTSync integration completed")"
)

# Android 15 GKI：三星蓝牙需要 min_kdp，小米需要保留 device_find_any_child。
apply_gki_66_module_compat() (
    local assets="$PROJECT_ROOT/min_kdp" symbol file
    local galaxy=android/abi_gki_aarch64_galaxy xiaomi=android/abi_gki_aarch64_xiaomi
    cd "$1" || return 1
    log_step "$(txt '处理 6.6 三星及小米 WiFi/蓝牙兼容性' 'Apply 6.6 Samsung/Xiaomi WiFi and Bluetooth compatibility fix')"
    for file in "$galaxy" "$xiaomi" drivers/Makefile "$assets/min_kdp.c"; do
        [ -f "$file" ] || { log_error "$(txt '缺少文件' 'Missing file'): $file"; return 1; }
    done
    if [ -e drivers/min_kdp.c ] && ! cmp -s drivers/min_kdp.c "$assets/min_kdp.c"; then
        log_error "$(txt '已存在不同的 min_kdp 驱动，拒绝覆盖' 'Existing min_kdp driver differs; refusing to overwrite')"
        return 1
    fi
    apply_checked_patch "$assets/add-min_kdp-symbols.patch" || return 1
    for symbol in kdp_set_cred_non_rcu kdp_usecount_dec_and_test kdp_usecount_inc; do
        grep -qF "name: \"$symbol\"" android/abi_gki_aarch64.stg || return 1
        ensure_line "$galaxy" "$symbol" || return 1
    done
    cp "$assets/min_kdp.c" drivers/min_kdp.c || return 1
    ensure_line drivers/Makefile 'obj-y += min_kdp.o' || return 1
    ensure_line "$xiaomi" device_find_any_child || return 1
)

# GKI 6.12 在构建时从模块名单生成导出表，旧版静态表处理对它无效。
apply_gki_612_module_compat() {
    local file="$1/BUILD.bazel"
    log_step "$(txt "处理 6.12 WiFi/蓝牙模块兼容性" "Apply 6.12 WiFi/Bluetooth module compatibility fix")"
    sed -i -E '/^[[:space:]]*protected_module_names_list[[:space:]]*=[[:space:]]*":[a-zA-Z0-9_]+_protected_module_names",[[:space:]]*$/d' "$file" || return 1
    if grep -nE '^[[:space:]]*protected_module_names_list\b' "$file"; then
        log_error "$(txt "无法识别的模块名单配置，请检查" "Unrecognized protected module list in") $file"
        return 1
    fi
}

# HyperOS 4 兼容性尝试：只调整 EROFS 共用缓冲区的判断，保留解码器要求的更大余量。
apply_erofs_lz4_margin() {
    local file="$1/fs/erofs/decompressor.c" calls=() margin size required line
    local pattern='LZ4_DECOMPRESS_INPLACE_MARGIN\((inlen|inputsize|rq->inputsize)\)'
    if [ ! -f "$file" ]; then
        log_warn "$(txt "未找到 EROFS 解压器，跳过 LZ4 兼容修复" "EROFS decompressor not found; skipping LZ4 compatibility fix")"
        build_event patches erofs_lz4_margin skipped
        return 0
    fi
    mapfile -t calls < <(grep -n '^[^#*/]*\bLZ4_DECOMPRESS_INPLACE_MARGIN(' "$file")
    if (( ${#calls[@]} != 1 )) || [[ ! ${calls[0]} =~ $pattern ]]; then
        log_error "$(txt "无法识别 EROFS LZ4 原地解压余量判断" "Unrecognized EROFS LZ4 in-place margin check"): $file"
        return 1
    fi
    margin="${BASH_REMATCH[0]}"
    size="${BASH_REMATCH[1]}"
    required="max_t(unsigned int, $margin, ($size >> 8) + 65)"
    if [[ ${calls[0]} == *"$required"* ]]; then build_event patches erofs_lz4_margin already_applied; return 0; fi
    line="${calls[0]%%:*}"
    sed -i "${line}s/$margin/$required/" "$file" || return 1
    build_event patches erofs_lz4_margin applied
    log_info "$(txt "已提高 EROFS LZ4 原地解压余量下限" "Raised the EROFS LZ4 in-place decompression margin")"
}
