#!/usr/bin/env bash
# ================================================================
# GKI 内核本地编译工具 - 核心构建流程
# 从 .github/workflows/build.yml 适配而来
# ================================================================

# --- 全局编译配置 ---
declare -A BUILD_CFG
BUILD_CFG[android_version]=""
BUILD_CFG[kernel_version]=""
BUILD_CFG[sub_level]=""
BUILD_CFG[os_patch_level]=""
BUILD_CFG[revision]=""
BUILD_CFG[ksu_variant]="None"
BUILD_CFG[ksu_branch]="Stable(标准)"
BUILD_CFG[manager_mode]=links
BUILD_CFG[custom_version]=""
BUILD_CFG[build_time]=""
BUILD_CFG[use_zram]="false"
BUILD_CFG[use_kpm]="disabled"
BUILD_CFG[use_rekernel]="false"
BUILD_CFG[cve_2026_43499_patch]="false"
BUILD_CFG[cve_auto]="true"
BUILD_CFG[droidspaces]="off"
BUILD_CFG[droidspaces_ntsync]="false"
BUILD_CFG[kernel_source]=""
BUILD_CFG[kernel_source_tarball]=""
BUILD_CFG[output_dir]=""
BUILD_CFG[package_boot]="true"

build_output_dir() {
    local id="${BUILD_CFG[android_version]}-${BUILD_CFG[kernel_version]}-${BUILD_CFG[sub_level]}"
    [[ "$id" =~ ^android[0-9]+-[0-9]+\.[0-9]+-([0-9]+|X)$ && -n ${KERNEL_VERSIONS[${id%-*}]:-} ]] || {
        log_error "$(txt '无效的内核版本' 'Invalid kernel version'): $id"
        return 1
    }
    realpath -m -- "${BUILD_CFG[output_dir]:-$PROJECT_ROOT/build/$id}"
}

finish_build() {
    local rc="$1" log_dir="$2" stage="$3" scratch="$4"
    local src="${BUILD_CFG[kernel_source]}" rej rel config_root
    set +e
    if [ -n "$src" ] && [ -d "$src" ]; then
        if [ -f "$stage/gki_defconfig" ]; then
            config_root="$src/common"
            [ -d "$config_root" ] || config_root="$src"
            if [ ! -f "$stage/config.diff" ]; then
                diff -u "$stage/gki_defconfig" "$config_root/arch/arm64/configs/gki_defconfig" > "$stage/config.diff"
            fi
            cp -- "$stage/config.diff" "$log_dir/config.diff"
            cp -- "$stage/gki_defconfig" "$config_root/arch/arm64/configs/gki_defconfig" || rc=1
            if [ -f "$stage/setlocalversion.orig" ]; then
                cp -p -- "$stage/setlocalversion.orig" "$config_root/scripts/setlocalversion" || rc=1
            fi
        fi
        while IFS= read -r -d '' rej; do
            rel="${rej#"$src"/}"
            mkdir -p "$log_dir/patch-rejects/$(dirname "$rel")"
            cp -- "$rej" "$log_dir/patch-rejects/$rel"
            printf '%s\n' "$rel" >> "$log_dir/patch-rejects/index.txt"
        done < <(find "$src" -path "$log_dir" -prune -o -type f -name '*.rej' -newer "$stage/started" -print0)
    fi
    [ ! -d "$log_dir/patch-rejects" ] || log_warn "$(txt '补丁诊断' 'Patch diagnostics'): $log_dir/patch-rejects"
    local key
    if ! { for key in "${!BUILD_CFG[@]}"; do printf '%s\0%s\0' "$key" "${BUILD_CFG[$key]}"; done; } |
         python3 "$SCRIPT_DIR/build_report.py" "$rc" "$log_dir" "$stage"; then
        log_warn "$(txt '构建报告生成失败，请查看日志' 'Failed to generate report; see build log')"
    fi
    [ -z "$scratch" ] || rm -rf -- "$scratch"
    rm -rf -- "$stage"
    if [ "$rc" -ne 0 ]; then log_error "$(txt '构建失败，日志' 'Build failed; log'): $log_dir/build.log"; fi
    exit "$rc"
}

run_build() {
    log_step "$(txt "开始内核构建" "Start kernel build")"

    local android_ver="${BUILD_CFG[android_version]}"
    local kernel_ver="${BUILD_CFG[kernel_version]}"
    local sub_level="${BUILD_CFG[sub_level]}"
    local os_patch="${BUILD_CFG[os_patch_level]}"
    local ksu_variant="${BUILD_CFG[ksu_variant]}"
    local ksu_branch="${BUILD_CFG[ksu_branch]}"
    local use_zram="${BUILD_CFG[use_zram]}"
    local use_kpm="${BUILD_CFG[use_kpm]}"
    local use_rekernel="${BUILD_CFG[use_rekernel]}"
    local cve_patch="${BUILD_CFG[cve_2026_43499_patch]:-false}"
    local droidspaces="${BUILD_CFG[droidspaces]}"
    local kernel_source="${BUILD_CFG[kernel_source]}"
    local custom_version="${BUILD_CFG[custom_version]}"
    local build_time="${BUILD_CFG[build_time]}"

    local package_boot="${BUILD_CFG[package_boot]:-true}"

    local stage="$1" build_dir="${BUILD_CFG[output_dir]}"
    log_info "$(txt "构建目录" "Build directory"): $build_dir"

    # ==================== 准备内核源码 ====================
    if [ -n "$kernel_source" ] && [ -d "$kernel_source" ]; then
        log_info "$(txt "使用本地内核源码" "Using local kernel source"): $kernel_source"

        if [ ! -d "$kernel_source/common" ] && [ ! -f "$kernel_source/Makefile" ]; then
            log_error "$(txt "无效的内核源码目录" "Invalid kernel source directory"): $kernel_source ($(txt "未找到 Makefile 或 common/ 目录" "Makefile or common/ was not found"))"
            return 1
        fi
    else
        log_error "$(txt "请先指定本地内核源码路径!" "Please specify the local kernel source path first!")"
        return 1
    fi

    # ==================== 环境变量 ====================
    local common_dir="$kernel_source/common"
    [ -d "$common_dir" ] || common_dir="$kernel_source"

    local defconfig="${common_dir}/arch/arm64/configs/gki_defconfig"
    if [ ! -f "$defconfig" ]; then
        log_error "$(txt "未找到 gki_defconfig" "gki_defconfig not found"): $defconfig"
        log_info "$(txt "请确认内核源码路径正确，且包含 GKI defconfig" "Confirm the kernel source path is correct and contains the GKI defconfig")"
        return 1
    fi

    # ==================== 打印构建摘要 ====================
    echo ""
    echo -e "${CYAN}========================================${NC}"
    echo -e "${CYAN}       $(txt "内核构建配置摘要" "Kernel Build Configuration Summary")${NC}"
    echo -e "${CYAN}========================================${NC}"
    echo -e "$(txt "Android 版本" "Android version")  : ${GREEN}$android_ver${NC}"
    echo -e "$(txt "内核版本" "Kernel version")      : ${GREEN}$kernel_ver${NC}"
    echo -e "$(txt "子版本号" "Sublevel")      : ${GREEN}$sub_level${NC}"
    echo -e "$(txt "补丁级别" "Patch level")      : ${GREEN}$os_patch${NC}"
    echo -e "$(txt "KSU 变体" "KSU variant")      : ${GREEN}$ksu_variant${NC}"
    echo -e "$(txt "KSU 分支" "KSU branch")      : ${GREEN}$(display_ksu_branch "$ksu_branch")${NC}"
    echo -e "$(txt "ZRAM 增强" "ZRAM enhancement")     : ${GREEN}$(status_bool "$use_zram")${NC}"
    echo -e "$(txt "KPM 功能" "KPM feature")      : ${GREEN}$(display_kpm "$use_kpm")${NC}"
    echo -e "Re-Kernel     : ${GREEN}$(status_bool "$use_rekernel")${NC}"
    echo -e "$(txt "CVE 修复链" "CVE fix chain")    : ${GREEN}$(status_bool "$cve_patch")${NC}"
    echo -e "Droidspaces   : ${GREEN}$droidspaces${NC}"
    echo -e "NTSync        : ${GREEN}$(status_bool "${BUILD_CFG[droidspaces_ntsync]}")${NC}"
    echo -e "$(txt "内核源码" "Kernel source")      : ${GREEN}$kernel_source${NC}"
    echo -e "$(txt "构建目录" "Build directory")      : ${GREEN}$build_dir${NC}"
    echo -e "${CYAN}========================================${NC}"
    echo ""

    local work_kernel="$kernel_source"
    cp "$defconfig" "$stage/gki_defconfig.tmp" && mv "$stage/gki_defconfig.tmp" "$stage/gki_defconfig" || return 1

    # ==================== 提取实际子版本号 ====================
    local actual_sub="$sub_level" source_version=""
    if [ -f "$common_dir/Makefile" ]; then
        source_version=$(awk '$1=="VERSION" {v=$3} $1=="PATCHLEVEL" {p=$3} END {if (v && p) print v "." p}' "$common_dir/Makefile") || return 1
        local extracted
        extracted=$(awk '$1=="SUBLEVEL" && $2=="=" {print $3;exit}' "$common_dir/Makefile") || return 1
        [ -z "$extracted" ] || actual_sub="$extracted"
    fi
    if [[ ! $actual_sub =~ ^[0-9]+$ || ( -n $source_version && $source_version != "$kernel_ver" ) ||
          ( $sub_level != X && $sub_level != "$actual_sub" ) ]]; then
        log_error "$(txt '内核版本与源码不匹配' 'Selected kernel version does not match source'): $kernel_ver.$sub_level / ${source_version:-$kernel_ver}.$actual_sub"
        return 1
    fi
    log_info "$(txt "实际子版本号" "Actual sublevel"): $actual_sub"
    BUILD_CFG[actual_sub]="$actual_sub"
    local requested_release="" actual_release
    if [ -n "$custom_version" ]; then
        requested_release=$(kernel_release_name "$kernel_ver.$actual_sub" "$custom_version") || return 1
    fi

    local current_sub="$actual_sub"

    # ==================== CVE-2026-43499 rtmutex 修复链 ====================
    if [ "$cve_patch" = "true" ]; then
        run_feature apply_cve_2026_43499 "$work_kernel" "$kernel_ver" "$actual_sub" || return 1
    fi

    # ==================== 修复 glibc 2.38 兼容性 ====================

    local needs_fix=false
    if [ "$android_ver" = "android12" ] && [ "$kernel_ver" = "5.10" ] && [ "$current_sub" -le 186 ]; then needs_fix=true; fi
    if [ "$android_ver" = "android13" ] && [ "$kernel_ver" = "5.15" ] && [ "$current_sub" -le 119 ]; then needs_fix=true; fi
    if [ "$android_ver" = "android14" ] && [ "$kernel_ver" = "6.1" ] && [ "$current_sub" -le 43 ]; then needs_fix=true; fi

    if [ "$needs_fix" = true ]; then
        local glibc_ver=$(ldd --version 2>/dev/null | head -n 1 | awk '{print $NF}')
        if [ "$(printf '%s\n' "2.38" "$glibc_ver" | sort -V | head -n1)" = "2.38" ]; then
            log_info "$(txt "应用 glibc 2.38 兼容性修复..." "Applying glibc 2.38 compatibility fix...")"
            cd "$common_dir" || return 1
            sed -i '/\$(Q)\$(MAKE) -C \$(SUBCMD_SRC) OUTPUT=\$(abspath \$(dir \$@))\/ \$(abspath \$@)/s//$(Q)$(MAKE) -C $(SUBCMD_SRC) EXTRA_CFLAGS="$(CFLAGS)" OUTPUT=$(abspath $(dir $@))\/ $(abspath $@)/' tools/bpf/resolve_btfids/Makefile 2>/dev/null || true

            if [ "$kernel_ver" = "5.10" ] || [ "$kernel_ver" = "5.15" ]; then
                sed -i '/char \*buf = NULL;/a int i;' tools/lib/subcmd/parse-options.c 2>/dev/null || true
                sed -i 's/for (int i = 0; subcommands\[i\]; i++) {/for (i = 0; subcommands[i]; i++) {/' tools/lib/subcmd/parse-options.c 2>/dev/null || true
                sed -i '/if (subcommands) {/a int i;' tools/lib/subcmd/parse-options.c 2>/dev/null || true
                sed -i 's/for (int i = 0; subcommands\[i\]; i++)/for (i = 0; subcommands[i]; i++)/' tools/lib/subcmd/parse-options.c 2>/dev/null || true
            fi
            cd "$build_dir" || return 1
        fi
    fi

    # ==================== 应用 KernelSU ====================
    if [ "$ksu_variant" = "None" ]; then
        log_info "$(txt "跳过 KernelSU (纯GKI内核)" "Skipping KernelSU (pure GKI kernel)")"
    else
        cd "$work_kernel" || return 1
        run_feature apply_kernelsu "$work_kernel" "$ksu_variant" "$ksu_branch" || return 1
    fi

    # ==================== 应用功能补丁 ====================
    cd "$work_kernel" || return 1

    # ZRAM
    if [ "$use_zram" = "true" ]; then
        local sukisu_patches="$stage/SukiSU_patch"
        BUILD_CFG[phase]=zram
        git_clone "https://github.com/ShirkNeko/SukiSU_patch.git" "$sukisu_patches" --depth 1 || return 1
        run_feature apply_zram "$work_kernel" "$kernel_ver" "$sukisu_patches" || return 1
    fi

    # Re-Kernel
    if [ "$use_rekernel" = "true" ]; then
        run_feature apply_rekernel "$work_kernel" || return 1
    fi

    # Droidspaces
    if [ "$droidspaces" != "off" ]; then
        run_feature apply_droidspaces "$work_kernel" "$android_ver" "$kernel_ver" "$droidspaces" "$defconfig" || return 1
    fi
    if [ "${BUILD_CFG[droidspaces_ntsync]}" = true ]; then
        run_feature apply_ntsync "$work_kernel" "$android_ver" "$kernel_ver" "$defconfig" || return 1
    fi

    run_feature apply_erofs_lz4_margin "$common_dir" || return 1
    if [ "$kernel_ver" = 6.6 ]; then
        run_feature apply_gki_66_module_compat "$common_dir" || return 1
    fi
    if [ "$kernel_ver" = 6.12 ] && [ -f "$work_kernel/tools/bazel" ]; then
        run_feature apply_gki_612_module_compat "$common_dir" || return 1
    fi

    # ==================== 配置内核选项 ====================
    BUILD_CFG[phase]=configure
    log_step "$(txt "配置内核选项" "Configure kernel options")"
    cd "$work_kernel" || return 1

    if [ "$ksu_variant" != "None" ]; then
        set_kernel_option "$defconfig" CONFIG_KSU y || return 1
    elif grep -qF 'drivers/kernelsu/Kconfig' "$common_dir/drivers/Kconfig" 2>/dev/null; then
        # 复用手动源码时，已接入的 KSU Kconfig 可能默认为 y。
        set_kernel_option "$defconfig" CONFIG_KSU n || return 1
    fi
    set_kernel_option "$defconfig" CONFIG_TMPFS_XATTR y || return 1
    set_kernel_option "$defconfig" CONFIG_TMPFS_POSIX_ACL y || return 1

    # 6.12+ 内核需要 Rust 支持
    if [ "$kernel_ver" = "6.12" ] || [ "$kernel_ver" = "6.18" ]; then
        set_kernel_option "$defconfig" CONFIG_RUST y || return 1
        set_kernel_option "$defconfig" CONFIG_ANDROID_BINDER_IPC_RUST m || return 1
        set_kernel_option "$defconfig" CONFIG_CC_OPTIMIZE_FOR_PERFORMANCE y || return 1
        set_kernel_option "$defconfig" CONFIG_HEADERS_INSTALL n || return 1
        set_kernel_option "$defconfig" CONFIG_MODULE_SIG n || return 1
    fi

    if kpm_available; then
        local kpm_value=n
        [[ $use_kpm != enabled* ]] || kpm_value=y
        set_kernel_option "$defconfig" CONFIG_KPM "$kpm_value" || return 1
    elif [[ $use_kpm == enabled* ]]; then
        log_error "$(txt '当前源码不支持 KPM' 'KPM is unavailable in these sources')"
        return 1
    fi

    # BakaSU + 特定版本 KALLSYMS 修复
    if [ "$ksu_variant" = "BakaSU" ] && [ "$android_ver" = "android13" ] && [ "$kernel_ver" = "5.15" ] \
        && [ "$current_sub" -ge 74 ] && [ "$current_sub" -le 137 ]; then
        echo "CONFIG_KALLSYMS=y" >> "$defconfig"
        echo "CONFIG_KALLSYMS_ALL=y" >> "$defconfig"
        local kallsyms="$common_dir/kernel/kallsyms.c"
        if [ -f "$kallsyms" ] \
            && grep -qF 'int kallsyms_on_each_symbol' "$kallsyms" \
            && grep -qF '#endif /* CONFIG_LIVEPATCH */' "$kallsyms"; then
            sed -i '/^#ifdef CONFIG_LIVEPATCH$/,/^int kallsyms_on_each_symbol/ { /^#ifdef CONFIG_LIVEPATCH$/d }' "$kallsyms"
            sed -i '/^int kallsyms_on_each_symbol/,/^#endif \/\* CONFIG_LIVEPATCH \*\// { /^#endif \/\* CONFIG_LIVEPATCH \*\//d }' "$kallsyms"
        fi
    fi

    [ -f "$common_dir/build.config.gki" ] && sed -i 's/check_defconfig//' "$common_dir/build.config.gki" || true

    # ZRAM 配置
    if [ "$use_zram" = "true" ]; then
        set_kernel_option "$defconfig" CONFIG_ZSMALLOC y || return 1
        set_kernel_option "$defconfig" CONFIG_ZRAM y || return 1
        if [ "$kernel_ver" = "5.10" ]; then
            set_kernel_option "$defconfig" CONFIG_MODULE_SIG n || return 1
            set_kernel_option "$defconfig" CONFIG_CRYPTO_LZO y || return 1
            set_kernel_option "$defconfig" CONFIG_ZRAM_DEF_COMP_LZ4KD y || return 1
        fi

        if [ "$android_ver" = "android14" ] || [ "$android_ver" = "android15" ]; then
            sed -i 's/"drivers\/block\/zram\/zram\.ko",//g; s/"mm\/zsmalloc\.ko",//g' "$common_dir/modules.bzl"
        fi

        if ! grep -qs '^config CRYPTO_LZ4K$' "$common_dir/crypto/Kconfig"; then
            log_error "$(txt 'ZRAM LZ4K 补丁校验失败' 'ZRAM LZ4K patch validation failed')"
            return 1
        fi
        cat "$PROJECT_ROOT/config/zram.config" >> "$defconfig" || return 1
    fi

    # ==================== 配置内核名称 ====================
    log_step "$(txt "配置内核版本名称" "Configure kernel version name")"

    cd "$work_kernel" || return 1
    if [ ! -f "tools/bazel" ] && [ -f "build/build.sh" ]; then
        if [ -z "$custom_version" ]; then sed -i 's/-dirty//' "$common_dir/scripts/setlocalversion"; fi
    else
        sed -i '/^[[:space:]]*"protected_exports_list"[[:space:]]*:[[:space:]]*"android\/abi_gki_protected_exports_aarch64",$/d' "$common_dir/BUILD.bazel"
        sed -i '/kmi_symbol_list_strict_mode/d' "$common_dir/BUILD.bazel"
        rm -f -- "$common_dir/android/abi_gki_protected_exports_aarch64" || return 1
        sed -i "/stable_scmversion_cmd/s/-maybe-dirty//g" "$work_kernel/build/kernel/kleaf/impl/stamp.bzl" 2>/dev/null || true
    fi

    if [ -n "$custom_version" ]; then
        apply_kernel_name "$common_dir" "$kernel_ver.$actual_sub" "$custom_version" "$stage" || return 1
    fi

    # ==================== 设置构建时间 ====================
    if [ -n "$build_time" ] && [ "$build_time" != "N" ] && [ "$build_time" != "n" ]; then
        export KBUILD_BUILD_TIMESTAMP="$build_time"
    else
        export KBUILD_BUILD_TIMESTAMP="$(TZ='UTC' date +'%a %b %d %T %Z %Y')"
    fi
    export KBUILD_BUILD_VERSION=1
    log_info "$(txt "构建时间" "Build timestamp"): $KBUILD_BUILD_TIMESTAMP"

    # mkcompile_h 补丁
    local mkcompile="$common_dir/scripts/mkcompile_h"
    if [ -f "$mkcompile" ]; then
        if [ "$kernel_ver" = "5.10" ] || [ "$kernel_ver" = "5.15" ]; then
            perl -pi -e "s{UTS_VERSION=\"\\\$\(echo \\\$UTS_VERSION \\\$CONFIG_FLAGS \\\$TIMESTAMP \\| cut -b -\\\$UTS_LEN\)\"}{UTS_VERSION=\"#1 SMP PREEMPT $KBUILD_BUILD_TIMESTAMP\"}" "$mkcompile"
        else
            if grep -q 'UTS_VERSION=' "$mkcompile"; then
                perl -pi -e "s{UTS_VERSION=\"\\\$\\\(.*?\\\)\"}{UTS_VERSION=\"#1 SMP PREEMPT $KBUILD_BUILD_TIMESTAMP\"}" "$mkcompile"
            else
                perl -0777 -pi -e "s{cat <<EOF}{cat <<EOF\n#undef UTS_VERSION\n#define UTS_VERSION \"#1 SMP PREEMPT $KBUILD_BUILD_TIMESTAMP\" } unless /UTS_VERSION/" "$mkcompile"
            fi
        fi
    fi

    # ==================== 编译内核 ====================
    BUILD_CFG[phase]=compile
    log_step "$(txt "编译内核" "Build kernel")"
    cd "$work_kernel" || return 1

    sed -i 's/BUILD_SYSTEM_DLKM=1/BUILD_SYSTEM_DLKM=0/' "$common_dir/build.config.gki.aarch64" 2>/dev/null || true
    sed -i '/MODULES_ORDER=android\/gki_aarch64_modules/d' "$common_dir/build.config.gki.aarch64" 2>/dev/null || true
    sed -i '/KMI_SYMBOL_LIST_STRICT_MODE/d' "$common_dir/build.config.gki.aarch64" 2>/dev/null || true

    # 统一 KCFLAGS
    KCFLAGS+=" -O2"
    KCFLAGS+=" -no-canonical-prefixes"
    KCFLAGS+=" -pipe"
    KCFLAGS+=" -Wno-error"
    KCFLAGS+=" -fno-stack-protector"
    KCFLAGS+=" -D__ANDROID_COMMON_KERNEL__"
    export KCFLAGS

    # 独立 dist 避免误取旧 bazel-bin 或 out 中的 Image。
    local dist="$stage/dist"
    mkdir "$dist" || return 1
    if [ -f "tools/bazel" ]; then
        BUILD_CFG[build_system]=bazel
        log_info "$(txt "使用 Bazel 编译..." "Building with Bazel...")"

        # modules_install 创建 build/source → 源码树的符号链接，
        # Bazel 处理产物时递归遍历 .git 目录导致 IOException。
        # 修复：将 ln 创建符号链接替换为 mkdir 创建空目录。
        sed -i 's|@ln -sf $(srctree) $(MODLIB)/source|@mkdir -p $(MODLIB)/source|' "$common_dir/Makefile" 2>/dev/null || true
        sed -i 's|$(Q)ln -sf $(srctree) $$@|mkdir -p $$@|' "$common_dir/scripts/Makefile.modinst" 2>/dev/null || true

        local frag="$common_dir/arch/arm64/configs/ksu.fragment"
        local diff_ret=0
        diff "$stage/gki_defconfig" "$defconfig" > "$stage/config.diff" || diff_ret=$?
        [ "$diff_ret" -le 1 ] || return 1
        sed -n 's/^> [[:space:]]*//p' "$stage/config.diff" > "$frag" || return 1
        cp "$stage/gki_defconfig" "$defconfig" || return 1

        log_info "KSU Fragment:"
        cat "$frag" 2>/dev/null || true
        echo ""

        local frag_flag=""
        [ -s "$frag" ] && frag_flag="--defconfig_fragment=//common:arch/arm64/configs/ksu.fragment"
        local lto_flag="--lto=thin"
        { [ "$kernel_ver" = "6.12" ] || [ "$kernel_ver" = "6.18" ]; } && lto_flag="--lto=none"

        cd "$work_kernel" || return 1
        tools/bazel run --disk_cache="$HOME/.cache/bazel" --config=fast "$lto_flag" $frag_flag //common:kernel_aarch64_dist -- --dist_dir="$dist" 2>&1 | tee "$stage/compiler.log" || {
            log_error "$(txt "Bazel 编译失败" "Bazel build failed")"
            return 1
        }
    elif [ -f "build/build.sh" ]; then
        BUILD_CFG[build_system]=build.sh
        log_info "$(txt "使用 build.sh 编译..." "Building with build.sh...")"
        DIST_DIR="$dist" LTO=thin BUILD_CONFIG=common/build.config.gki.aarch64 build/build.sh CC="/usr/bin/ccache clang" 2>&1 | tee "$stage/compiler.log" || {
            log_error "$(txt "内核编译失败" "Kernel build failed")"
            return 1
        }
    else
        log_error "$(txt "未找到支持的构建系统 (tools/bazel 或 build/build.sh)" "No supported build system found (tools/bazel or build/build.sh)")"
        return 1
    fi

    # ARM64 Image 头偏移 0x38 为 ARM\x64。
    BUILD_CFG[phase]=verify_image
    local image="$dist/Image" zip_name="" tag="$ksu_variant" ksu_ver=""
    if [ ! -s "$image" ] || [ ! -f "$image" ] || [ -L "$image" ] ||
       [ "$(od -An -tx1 -j56 -N4 "$image" | tr -d '[:space:]')" != 41524d64 ]; then
        log_error "$(txt '本次编译未生成有效 ARM64 Image，停止打包' 'No valid ARM64 Image produced by this build; refusing to package')"
        return 1
    fi
    actual_release=$(image_release_name "$image") || return 1
    BUILD_CFG[release]="$actual_release"
    if [[ -n $requested_release && $actual_release != "$requested_release" ]]; then
        log_error "$(txt '实际内核版本与请求不符' 'Kernel release mismatch'): $actual_release / $requested_release"
        return 1
    fi
    if [ -n "$actual_release" ]; then log_info "Linux version $actual_release"; fi
    if [ "$ksu_variant" = None ]; then
        tag=NoRoot
    else
        [ "$ksu_variant" != Official ] || tag=KernelSU
        ksu_ver=$(cat "$work_kernel/KernelSU/.ksu_version") || return 1
        ksu_ver=$(ksu_build_version "$ksu_ver" "$stage/compiler.log") || return 1
        BUILD_CFG[ksu_version]="$ksu_ver"
        [[ "$ksu_ver" =~ ^[0-9]+$ ]] || return 1
        tag+="($ksu_ver)"
    fi

    if [ "$package_boot" != "true" ]; then
        log_info "$(txt "跳过打包，仅输出内核镜像" "Skipping package step; outputting kernel image only")"
    else
        # ==================== AnyKernel3 打包 ====================
        BUILD_CFG[phase]=package
        log_step "$(txt '创建 AnyKernel3 刷入包' 'Create AnyKernel3 flash package')"
        local ak3="$stage/AnyKernel3"
        zip_name="${android_ver}-${kernel_ver}.${actual_sub}-${tag}-AnyKernel3.zip"
        git_clone 'https://github.com/404-GCross/AnyKernel3.git' "$ak3" --depth 1 -b gki-2.0 || return 1
        [ -s "$ak3/anykernel.sh" ] && [ -d "$ak3/META-INF" ] || return 1
        cp -T --remove-destination "$image" "$ak3/Image" || return 1
        (cd "$ak3" && zip -qr "$stage/$zip_name" ./*) || return 1
        if ! unzip -p "$stage/$zip_name" Image | cmp -s - "$image"; then
            log_error "$(txt '刷机包 Image 校验失败' 'Packaged Image verification failed')"
            return 1
        fi
        [ ! -d "$build_dir/$zip_name" ] || return 1
    fi
    BUILD_CFG[phase]=publish
    mv -fT -- "$image" "$build_dir/Image" || return 1
    if [ -n "$zip_name" ]; then mv -fT -- "$stage/$zip_name" "$build_dir/$zip_name" || return 1; fi
    BUILD_CFG[zip_file]="$zip_name"

    # ==================== 构建完成 ====================
    echo ""
    echo -e "${GREEN}${BOLD}========================================${NC}"
    echo -e "${GREEN}${BOLD}       $(txt "内核构建完成!" "Kernel build completed!")${NC}"
    echo -e "${GREEN}${BOLD}========================================${NC}"
    echo ""
    echo -e "$(txt "输出目录" "Output directory"): ${CYAN}$build_dir${NC}"
    echo ""
    echo -e "$(txt "产物列表:" "Artifacts:")"
    if [ -n "$zip_name" ]; then ls -lh "$build_dir/$zip_name"; fi
    ls -lh "$build_dir/Image"
    if [ -n "$ksu_ver" ]; then
        handle_manager "$ksu_variant" "$ksu_ver" "$work_kernel/KernelSU" "$stage/manager" "$build_dir" || log_warn "$(txt '管理器下载失败' 'Manager download failed')"
    fi
    BUILD_CFG[phase]=complete
}
