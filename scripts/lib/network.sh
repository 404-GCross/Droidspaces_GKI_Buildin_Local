#!/usr/bin/env bash
# 仅代理公开 GitHub 资源。需要身份的 Actions 请求由 gh 直连。
GITHUB_MIRROR_PRESETS=(https://gh-proxy.com/ https://gh.llkk.cc/ https://gh.ddlc.top/)
MIRROR_MODE=direct
CUSTOM_GITHUB_MIRROR=""

load_mirror_config() {
    if [ -f "$MIRRORS_CONF" ]; then source "$MIRRORS_CONF"; fi
    if [[ ${use_custom_mirror:-false} == true && -n $CUSTOM_GITHUB_MIRROR ]]; then MIRROR_MODE=manual; fi
    if [ -f "$PROJECT_ROOT/.mirrors.conf" ]; then source "$PROJECT_ROOT/.mirrors.conf"; fi
}

mirror_label() {
    case "$MIRROR_MODE" in
        auto) txt 自动 Auto ;;
        manual) printf '%s' "$CUSTOM_GITHUB_MIRROR" ;;
        *) txt 直连 Direct ;;
    esac
}

# 自动模式按服务独立回退。某个站点支持文件下载不代表它也能代理 Git 或 API。
network_routes() {
    case "$MIRROR_MODE" in
        auto) printf '%s\n' "${GITHUB_MIRROR_PRESETS[@]}" '' ;;
        manual) printf '%s/\n' "${CUSTOM_GITHUB_MIRROR%/}" ;;
        *) printf '\n' ;;
    esac
}

retry_delay() {
    local delay=$((3 << ($1 > 3 ? 2 : $1 - 1)))
    log_warn "$(txt '网络请求失败，稍后重试' 'Request failed; retrying in') ${delay}s"
    sleep "$delay"
}

# 仅清理本次创建的临时目录，绝不清空调用者提供的目标。
git_clone() (
    local url="$1" target="$2" tmp prefix attempt rc routes=()
    shift 2
    [[ ! -e $target && ! -L $target ]] || { log_error "$(txt '目标已存在' 'Destination exists'): $target"; return 1; }
    tmp=$(mktemp -d "$(dirname "$target")/.clone.XXXXXXXX") || return 1
    trap 'rm -rf -- "$tmp"' EXIT
    mapfile -t routes < <(network_routes)
    for ((attempt=1; attempt<=4; attempt++)); do
        prefix=${routes[$(((attempt-1) % ${#routes[@]}))]}
        log_info "Git [$attempt/4] $prefix$url"
        if GIT_TERMINAL_PROMPT=0 GIT_HTTP_LOW_SPEED_LIMIT=1024 GIT_HTTP_LOW_SPEED_TIME=30 \
            timeout -k 10 20m git clone "$prefix$url" "$tmp/repo" "$@" 2>"$tmp/error"; then
            mv -T -- "$tmp/repo" "$target" || return 1
            if [ -e "$target/.git" ]; then
                build_event dependencies "${url##*/}" "$(git -C "$target" rev-parse HEAD 2>/dev/null || true)"
            fi
            return 0
        else
            rc=$?
        fi
        cat "$tmp/error" >&2
        # 普通 git 非网络错误（例如分支不存在）不用反复尝试。
        if [ "$attempt" = 4 ] || { [ "$rc" != 124 ] && [ "$MIRROR_MODE" != auto ] &&
            ! grep -qiE 'curl|tls|timed out|timeout|connection|resolve host|network|early EOF|RPC failed|HTTP.*(429|5[0-9]{2})' "$tmp/error"; }; then
            return "$rc"
        fi
        rm -rf -- "$tmp/repo" || return 1
        if [ "$attempt" -ge "${#routes[@]}" ]; then retry_delay "$attempt"; fi
    done
    return 1
)

# 只对有摘要保护的大文件续传。失败的下载永远不会替换目标文件。
download_file() (
    local url="$1" dest="$2" kind="${3:-file}" digest="${4:-}" prefix attempt rc status tmp
    local routes=() flags=() resume=()
    mapfile -t routes < <(network_routes)
    tmp=$(mktemp "${dest}.part.XXXXXXXX") || return 1
    trap 'rm -f -- "$tmp"' EXIT
    case "$kind" in
        api) flags=(--max-time 30 --compressed) ;;
        part) flags=(--speed-limit 1024 --speed-time 30 --progress-bar) ;;
        *) flags=(--max-time 180 --speed-limit 1024 --speed-time 30) ;;
    esac
    for ((attempt=1; attempt<=6; attempt++)); do
        prefix=${routes[$(((attempt-1) % ${#routes[@]}))]}
        if [ "$attempt" -gt 1 ]; then log_info "HTTP [$attempt/6] ${prefix:-GitHub}"; fi
        resume=()
        if [[ -n $digest && -s $tmp ]]; then resume=(-C -); fi
        rc=0
        status=$(curl -q -fLsS --connect-timeout 15 "${flags[@]}" "${resume[@]}" \
            -w '%{http_code}' -o "$tmp" -- "$prefix$url") || rc=$?
        if [[ $rc == 0 && -s $tmp ]]; then
            if [[ -n $digest && $(sha256sum < "$tmp" | cut -d' ' -f1) != "$digest" ]]; then
                log_warn "SHA256: $(txt '校验失败' 'mismatch') ${dest##*/}"
            elif [[ $kind == source ]] && ! grep -qE '^TAG="[a-zA-Z0-9._-]+"$' "$tmp"; then
                log_warn "$(txt '无法读取源码发布标签' 'Invalid source release tag')"
            elif [[ $kind == api ]] && ! python3 -c 'import json,sys; data=json.load(sys.stdin);sys.exit(not isinstance(data,(dict,list)) or isinstance(data,dict) and "message" in data)' < "$tmp" 2>/dev/null; then
                log_warn "$(txt 'API 返回数据无效' 'Invalid API response'): ${prefix:-GitHub}"
            else
                mv -fT -- "$tmp" "$dest" || return 1
                return 0
            fi
            : > "$tmp"
        elif [[ $rc == 33 || $status == 416 ]]; then
            : > "$tmp"  # 服务器拒绝 Range，完整重下
        elif [[ $status =~ ^4 && $status != 429 && $status != 408 && $attempt -ge ${#routes[@]} ]]; then
            break
        fi
        [ "$attempt" -lt 6 ] || break
        if [ "$attempt" -ge "${#routes[@]}" ]; then retry_delay "$attempt"; fi
    done
    log_error "$(txt '下载失败' 'Download failed'): $url"
    return 1
)

github_api() {
    download_file "https://api.github.com/repos/$1" "$2" api
}

# 只读取上游 TAG，不执行远程脚本。分卷、校验文件和元数据走同一网络策略。
fetch_source_release() (
    local dir="$1" repo=404-GCross/GKI-Kernel-Source_Fetch tmp tag base selected key name hash part i=0
    local keys=() names=()
    tmp=$(mktemp -d "$dir/.download.XXXXXXXX") || return 1
    trap 'rm -rf -- "$tmp"' EXIT
    cd "$tmp" || return 1
    download_file "https://raw.githubusercontent.com/$repo/main/fetch_kernel_source_no-extract.sh" fetch.sh source || return 1
    tag=$(sed -nE 's/^TAG="([a-zA-Z0-9._-]+)"$/\1/p' fetch.sh)
    [[ $tag =~ ^[a-zA-Z0-9._-]+$ ]] || return 1
    github_api "$repo/releases/tags/$tag" release.json || return 1
    base="https://github.com/$repo/releases/download/$tag"
    python3 - <<'PY' > assets || return 1
import json, re
with open('release.json') as f:
    for asset in json.load(f)['assets']:
        name = asset['name']
        if re.fullmatch(r'kernel-full-source-android\d+-\d+\.\d+-\d+-(?:lts|\d{4}-\d\d)\.tar\.zst\.(?:parts\.)?sha256', name):
            print(name, (asset.get('digest') or '').split(':')[-1])
PY
    for key in "${KERNEL_VERSION_KEYS[@]}"; do
        if grep -qF "kernel-full-source-$key-" assets; then keys+=("$key"); fi
    done
    [ "${#keys[@]}" -gt 0 ] || return 1
    selected=$(select_option "$(txt '选择源码分支' 'Select source branch')" "${keys[@]}") || return 1
    key=${selected#*$'\t'}
    mapfile -t names < <(awk -v prefix="kernel-full-source-$key-" 'index($1,prefix)==1 && sub(/\.parts\.sha256$/,"",$1) {print $1}' assets | sort -V)
    [ "${#names[@]}" -gt 0 ] || return 1
    selected=$(select_option "$(txt '选择源码包' 'Select source archive')" "${names[@]}") || return 1
    name=${selected#*$'\t'}
    local checksum
    for checksum in "$name.sha256" "$name.parts.sha256"; do
        hash=$(awk -v n="$checksum" '$1==n {print $2}' assets)
        download_file "$base/$checksum" "$checksum" file "$hash" || return 1
    done
    read -r hash part < "$name.sha256" || return 1
    [[ $hash =~ ^[a-fA-F0-9]{64}$ && $part == "$name" ]] || return 1
    local expected=$hash
    if [[ -f $dir/$name && $(sha256sum < "$dir/$name" | cut -d' ' -f1) == "$expected" ]]; then
        log_info "$(txt '复用已校验的源码包' 'Reusing verified source archive')"
    else
        while read -r hash part; do
            [[ $hash =~ ^[a-fA-F0-9]{64}$ && $part == "$name.part$(printf '%03d' "$i")" ]] || return 1
            log_info "$(txt '下载分卷' 'Downloading part'): $part"
            download_file "$base/$part" "$part" part "$hash" || return 1
            cat "$part" >> "$name" || return 1
            rm -f -- "$part"
            i=$((i+1))
        done < "$name.parts.sha256"
        [ "$i" -gt 0 ] && [ "$(sha256sum < "$name" | cut -d' ' -f1)" = "$expected" ] || return 1
        mv -fT -- "$name" "$dir/$name" || return 1
    fi
    mv -fT -- "$name.sha256" "$dir/$name.sha256" || return 1
    printf '%s\n' "$dir/$name"
)

network_diagnostics() {
    local prefix git_ok file_ok api_ok repo=404-GCross/Droidspaces_GKI_Buildin_Local
    for prefix in '' "${GITHUB_MIRROR_PRESETS[@]}"; do
        git_ok=FAIL; file_ok=FAIL; api_ok=FAIL
        if GIT_TERMINAL_PROMPT=0 timeout 15 git ls-remote --exit-code "${prefix}https://github.com/$repo.git" HEAD >/dev/null 2>&1; then git_ok=OK; fi
        if curl -q -fsSL --max-time 15 "${prefix}https://raw.githubusercontent.com/$repo/main/build_kernel.sh" | grep '^#!/' >/dev/null; then file_ok=OK; fi
        if curl -q -fsSL --max-time 15 "${prefix}https://api.github.com/repos/$repo" | grep '"full_name"' >/dev/null; then api_ok=OK; fi
        printf '%s: Git=%s  HTTP=%s  API=%s\n' "${prefix:-GitHub}" "$git_ok" "$file_ok" "$api_ok"
    done
}
