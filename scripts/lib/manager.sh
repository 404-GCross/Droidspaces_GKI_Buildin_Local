#!/usr/bin/env bash
manager_mode_label() {
    case "$1" in
        match) txt '匹配内核版本' 'Match kernel version' ;;
        latest) txt '最新正式版' 'Latest stable release' ;;
        *) txt '仅显示链接' 'Links only' ;;
    esac
}

config_manager() {
    local answer
    BUILD_CFG[manager_mode]=links
    if confirm "$(txt '编译完成后下载管理器 APK?' 'Download manager APK after building?')" n; then
        answer=$(select_option "$(txt '下载模式' 'Download mode')" "$(manager_mode_label match)" "$(manager_mode_label latest)" "$(manager_mode_label links)") || return 1
        case ${answer%%$'\t'*} in
            0) BUILD_CFG[manager_mode]=match ;;
            1) BUILD_CFG[manager_mode]=latest ;;
        esac
    fi
}

# gh 只访问官方 API，网络镜像永远不接收登录凭据。
_manager_actions() {
    local repo="$1" workflow="$2" commit="$3" code="$4" tmp="$5" run artifact
    local helper="$SCRIPT_DIR/manager.py"
    [[ $commit =~ ^[a-f0-9]{40}$ ]] && command -v gh >/dev/null || return 1
    export GH_PROMPT_DISABLED=1 GH_NO_UPDATE_NOTIFIER=1
    timeout 30 gh api --hostname github.com "repos/$repo/actions/workflows/$workflow/runs?head_sha=$commit&status=success&per_page=30" > "$tmp/runs" || return 1
    run=$(python3 "$helper" run "$repo" "$code" "$commit" "$tmp/runs") || return 1
    timeout 30 gh api --hostname github.com "repos/$repo/actions/runs/$run/artifacts?per_page=100" > "$tmp/artifacts" || return 1
    artifact=$(python3 "$helper" artifact "$repo" "$code" - "$tmp/artifacts") || return 1
    timeout 180 gh api --hostname github.com "repos/$repo/actions/artifacts/$artifact/zip" > "$tmp/manager.zip" || return 1
    python3 "$helper" extract "$repo" "$code" - "$tmp/manager.zip"
}

download_manager() {
    local repo="$1" workflow="$2" code="$3" commit="$4" tmp="$5" out="$6"
    local mode="${BUILD_CFG[manager_mode]}" helper="$SCRIPT_DIR/manager.py"
    local endpoint='releases?per_page=100' candidate name apk_code url digest source
    mkdir -p "$tmp" || return 1
    if [ "$mode" = latest ]; then endpoint=releases/latest; fi
    if github_api "$repo/$endpoint" "$tmp/releases" &&
       candidate=$(python3 "$helper" release "$repo" "$code" "$mode" "$tmp/releases"); then
        IFS=$'\t' read -r name apk_code url digest <<< "$candidate"
        if download_file "$url" "$tmp/$name" file "${digest#-}" &&
           python3 "$helper" validate "$repo" "$apk_code" - "$tmp/$name"; then
            source=release
        fi
    fi
    if [ -z "${source:-}" ]; then
        [ "$mode" = match ] || return 1
        name=$(_manager_actions "$repo" "$workflow" "$commit" "$code" "$tmp") || return 1
        python3 "$helper" validate "$repo" "$code" - "$tmp/$name" || return 1
        source=actions
        apk_code="$code"
    fi
    mkdir -p "$out/manager" || return 1
    mv -fT -- "$tmp/$name" "$out/manager/$name" || return 1
    BUILD_CFG[manager_file]="manager/$name"
    BUILD_CFG[manager_version]="$apk_code"
    BUILD_CFG[manager_status]="$source"
    log_info "$(txt '已下载管理器' 'Manager downloaded') ($source): $out/manager/$name"
    if [ "$apk_code" != "$code" ]; then
        log_warn "$(txt '正式版版本号与内核不同' 'Stable manager version differs from kernel'): $apk_code / $code"
    fi
}

handle_manager() {
    local variant="$1" code="$2" src="$3" tmp="$4" out="$5" repo commit workflow=build-manager.yml
    repo=$(ksu_repo "$variant") || return 1
    if [ "$variant" = SukiSU-Nova ]; then workflow=manager.yml; fi
    BUILD_CFG[manager_status]=links
    if [ "${BUILD_CFG[manager_mode]}" != links ]; then
        commit=$(git -C "$src" rev-parse HEAD 2>/dev/null) || commit=''
        if download_manager "$repo" "$workflow" "$code" "$commit" "$tmp" "$out"; then return 0; fi
        BUILD_CFG[manager_status]=unavailable
        log_warn "$(txt '未取得可验证的管理器，内核已保留，请手动下载' 'No verified manager available; kernel saved. Download manually')"
    fi
    echo "$(txt '管理器下载' 'Manager download') ($variant $code): https://github.com/$repo/releases"
    echo "Actions: https://github.com/$repo/actions/workflows/$workflow"
}
