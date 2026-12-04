#!/usr/bin/env bash

set -Eeuo pipefail
IFS=$'\n\t'

readonly LTOOLS_VERSION="2.12.0"
readonly REPO_RAW="https://raw.githubusercontent.com/LYISTR2/LTOOLS/main"

readonly CHECK_PLACE_URL="https://check.place"
readonly NODEQUALITY_URL="https://run.NodeQuality.com"
readonly NWS_URL="https://nws.sh"
readonly TCPQUALITY_URL="https://tcpquality.ibsgss.uk/run"
readonly SPEEDTEST_SETUP_URL="https://packagecloud.io/install/repositories/ookla/speedtest-cli/script.deb.sh"
readonly BBR_REF="${LTOOLS_BBR_REF:-main}"
readonly BBR_SOURCE_URL="https://raw.githubusercontent.com/Eric86777/vps-tcp-tune/${BBR_REF}/net-tcp-tune.sh"
readonly SB_SOURCE_URL="https://raw.githubusercontent.com/0xdabiaoge/singbox-lite/main/singbox.sh"
readonly SB_INSTALL_PATH="${LTOOLS_SB_INSTALL_PATH:-/usr/local/bin/sb}"
readonly DOG_SOURCE_URL="https://raw.githubusercontent.com/zywe03/realm-xwPF/main/port-traffic-dog.sh"
readonly DOG_INSTALL_PATH="${LTOOLS_DOG_INSTALL_PATH:-/usr/local/bin/port-traffic-dog.sh}"
readonly NFT_SOURCE_URL="${REPO_RAW}/nft-forward/nft-forward.sh"
readonly NFT_INSTALL_PATH="${LTOOLS_NFT_INSTALL_PATH:-/usr/local/bin/nft-forward}"
readonly CPA_SOURCE_URL="https://kejilion.sh"
readonly TG_NS_BOT_SOURCE_URL="https://raw.githubusercontent.com/LYISTR2/NS-Mirror/main/install.sh"
readonly SSH_MANAGER_SOURCE_URL="${REPO_RAW}/ssh-manager/ssh-manager.sh"
readonly TEMP_SSH_SOURCE_URL="https://raw.githubusercontent.com/LYISTR2/temp-ssh-tool/main/bootstrap.sh"
readonly TRAFFIC_BURNER_SOURCE_URL="${REPO_RAW}/traffic-burner/install.sh"

# 格式: 分组(test|tool)|标题|说明|是否自带交互菜单(1|0)
readonly -a MENU_ITEMS=(
    "test|网络质量检测|Check.Place -N|0"
    "test|硬件性能检测|Check.Place -H|0"
    "test|VPS 综合评测|NodeQuality|0"
    "test|带宽测速（Ookla）|Ookla · 本地|0"
    "test|国际网络测速|nws.sh|0"
    "test|TCP 连接质量检测|TcpQuality|0"
    "tool|BBR 与网络优化|Eric86777/vps-tcp-tune · 远程|1"
    "tool|代理节点管理|0xdabiaoge/singbox-lite · 上游|1"
    "tool|端口流量与限额管理|zywe03/realm-xwPF · 上游|1"
    "tool|端口转发（nftables）|LTOOLS/nft-forward · 本地|1"
    "tool|CLIProxyAPI 安装|kejilion.sh · CLIProxyAPI|0"
    "tool|Telegram 关键词机器人|NS-Mirror · 安装|0"
    "tool|SSH 登录与公钥管理|LTOOLS/ssh-manager · 交互|1"
    "tool|临时 SSH 账号|temp-ssh-tool · 安装|0"
    "tool|流量消耗（上传/下载）|LTOOLS/traffic-burner · 安装|1"
)
readonly MENU_COUNT="${#MENU_ITEMS[@]}"

OS_ID="unknown"
OS_NAME="Linux"
OS_LIKE=""
ACTIVE_TEMP_FILE=""
UTF8_READY=0

if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
    readonly RESET=$'\033[0m'
    readonly CYAN=$'\033[36m'
    readonly BRIGHT_CYAN=$'\033[1;36m'
    readonly BLUE=$'\033[34m'
    readonly GREEN=$'\033[32m'
    readonly WHITE=$'\033[1;37m'
    readonly YELLOW=$'\033[33m'
    readonly BOLD_YELLOW=$'\033[1;33m'
    readonly RED=$'\033[31m'
    readonly DIM=$'\033[2m'
else
    readonly RESET="" CYAN="" BRIGHT_CYAN="" BLUE="" GREEN="" WHITE="" YELLOW="" BOLD_YELLOW="" RED="" DIM=""
fi

info()    { printf '%b\n' "${CYAN}i${RESET}  $*"; }
success() { printf '%b\n' "${GREEN}OK${RESET} $*"; }
warn()    { printf '%b\n' "${YELLOW}!${RESET}  $*"; }
error()   { printf '%b\n' "${RED}x${RESET}  $*" >&2; }
die()     { error "$*"; exit 1; }

cleanup() {
    if [[ -n "${ACTIVE_TEMP_FILE}" ]]; then
        rm -f "${ACTIVE_TEMP_FILE}"
        ACTIVE_TEMP_FILE=""
    fi
}

on_interrupt() {
    printf '\n%b\n' "${DIM}已退出 LTOOLS。${RESET}"
    exit 130
}

trap cleanup EXIT
trap on_interrupt INT TERM

ensure_utf8_locale() {
    local charmap=""
    if command -v locale >/dev/null 2>&1; then
        charmap="$(locale charmap 2>/dev/null || true)"
        if [[ "${charmap}" =~ ^[Uu][Tt][Ff]-?8$ ]]; then
            UTF8_READY=1
            return 0
        fi
        if [[ "$(LC_ALL=C.UTF-8 locale charmap 2>/dev/null || true)" =~ ^[Uu][Tt][Ff]-?8$ ]]; then
            export LC_ALL=C.UTF-8
            UTF8_READY=1
            return 0
        fi
    fi
    UTF8_READY=0
}

detect_system() {
    if [[ -r /etc/os-release ]]; then
        # shellcheck disable=SC1091
        . /etc/os-release
        OS_ID="${ID:-unknown}"
        OS_NAME="${PRETTY_NAME:-${NAME:-Linux}}"
        OS_LIKE="${ID_LIKE:-}"
    fi
    if [[ " ${OS_ID} ${OS_LIKE} " != *" debian "* ]]; then
        warn "当前系统为 ${OS_NAME}；本工具箱主要针对 Debian 系列测试。"
    fi
}

run_as_root() {
    if (( EUID == 0 )); then
        "$@"
    elif command -v sudo >/dev/null 2>&1; then
        sudo "$@"
    else
        error "此操作需要 root 权限，但当前用户没有 sudo。"
        return 1
    fi
}

ensure_dependencies() {
    if command -v curl >/dev/null 2>&1 || command -v wget >/dev/null 2>&1; then
        return 0
    fi
    info "缺少基础下载工具（curl），正在安装..."
    command -v apt-get >/dev/null 2>&1 || die "未找到 apt-get，请先手动安装 curl。"
    run_as_root env DEBIAN_FRONTEND=noninteractive apt-get update
    run_as_root env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends ca-certificates curl
    hash -r
    command -v curl >/dev/null 2>&1 || die "依赖安装后仍未找到 curl。"
    success "基础依赖已就绪。"
}

nocache_url() {
    printf '%s?_=%s' "$1" "$(date +%s)"
}

download_file() {
    local url="$1" destination="$2"
    if command -v curl >/dev/null 2>&1; then
        if curl -q --fail --silent --show-error --location \
            --proto '=https' --tlsv1.2 \
            --connect-timeout 15 --max-time 900 \
            --retry 2 --retry-delay 1 \
            --output "${destination}" "${url}"; then
            return 0
        fi
        command -v wget >/dev/null 2>&1 || return 1
        warn "curl 下载失败，正在改用 wget 重试。"
    fi
    wget --quiet --https-only --timeout=30 --tries=3 --output-document="${destination}" "${url}"
}

verify_script() {
    local script_file="$1" interpreter="${2:-bash}"
    [[ -s "${script_file}" ]] || { error "下载结果为空。"; return 1; }
    if sed -n '1,8p' "${script_file}" | grep -Eqi '<(!doctype|html|head|body)([[:space:]>])'; then
        error "服务器返回了 HTML 页面，已拒绝执行。"
        return 1
    fi
    if ! "${interpreter}" -n "${script_file}"; then
        error "远程脚本未通过 ${interpreter} 语法检查，已拒绝执行。"
        return 1
    fi
}

fetch_verified_script() {
    local url="$1" interpreter="${2:-bash}" script_file=""
    script_file="$(mktemp "${TMPDIR:-/tmp}/ltools.XXXXXXXX.sh")" || {
        error "无法创建临时文件。"
        return 1
    }
    ACTIVE_TEMP_FILE="${script_file}"
    chmod 600 "${script_file}"

    info "来源：${url%%\?*}"
    if ! download_file "${url}" "${script_file}"; then
        error "下载失败，请检查 VPS 的 DNS 与网络连接。"
        cleanup
        return 1
    fi
    if ! verify_script "${script_file}" "${interpreter}"; then
        cleanup
        return 1
    fi
    chmod 700 "${script_file}"
    REPLY="${script_file}"
}

run_remote() {
    local title="$1" interpreter="$2" needs_root="$3" url="$4"
    shift 4
    local script_file="" exit_code=0

    printf '\n%b\n' "${WHITE}${title}${RESET}"
    fetch_verified_script "${url}" "${interpreter}" || return 1
    script_file="${REPLY}"

    if [[ "${needs_root}" == "yes" ]]; then
        run_as_root "${interpreter}" "${script_file}" "$@" || exit_code=$?
    else
        "${interpreter}" "${script_file}" "$@" || exit_code=$?
    fi
    cleanup

    if (( exit_code == 0 )); then
        success "${title}已结束。"
    else
        error "${title}退出，状态码：${exit_code}"
    fi
    return "${exit_code}"
}

run_persistent() {
    local refresh_mode="$1" title="$2" source_url="$3" install_path="$4"
    local fetch_url="${source_url}" install_dir="" script_file="" exit_code=0

    printf '\n%b\n' "${WHITE}${title}${RESET}"
    [[ "${install_path}" == /* ]] || { error "${title}的安装路径必须是绝对路径。"; return 1; }
    [[ ! -e "${install_path}" || -f "${install_path}" ]] || { error "安装路径不是普通文件：${install_path}"; return 1; }

    if [[ "${refresh_mode}" == "always" || ! -f "${install_path}" ]]; then
        command -v install >/dev/null 2>&1 || { error "系统缺少 install 命令，无法部署 ${title}。"; return 1; }
        [[ "${refresh_mode}" == "always" ]] && fetch_url="$(nocache_url "${source_url}")"
        info "正在部署到 ${install_path}"
        fetch_verified_script "${fetch_url}" bash || return 1
        script_file="${REPLY}"

        install_dir="$(dirname "${install_path}")"
        if [[ ! -d "${install_dir}" ]] && ! run_as_root install -d -m 0755 "${install_dir}"; then
            error "无法创建安装目录：${install_dir}"
            cleanup
            return 1
        fi
        if ! run_as_root install -m 0755 "${script_file}" "${install_path}"; then
            error "无法安装到 ${install_path}"
            cleanup
            return 1
        fi
        cleanup
    else
        info "使用已安装的本地工具：${install_path}"
        if [[ ! -r "${install_path}" || ! -x "${install_path}" ]] && ! run_as_root chmod 0755 "${install_path}"; then
            error "无法为本地工具恢复执行权限。"
            return 1
        fi
        if ! bash -n "${install_path}"; then
            error "本地 ${title}未通过 Bash 语法检查，已拒绝执行。"
            return 1
        fi
    fi

    run_as_root "${install_path}" || exit_code=$?
    if (( exit_code == 0 )); then
        success "${title}已结束。"
    else
        error "${title}退出，状态码：${exit_code}"
    fi
    return "${exit_code}"
}

run_speedtest_cli() {
    local title="$1" exit_code=0
    printf '\n%b\n' "${WHITE}${title}${RESET}"

    if ! command -v speedtest >/dev/null 2>&1; then
        command -v apt-get >/dev/null 2>&1 || { error "未找到 apt-get，无法安装官方 Ookla Speedtest CLI。"; return 1; }
        info "首次运行，正在配置 Ookla 官方软件源。"
        fetch_verified_script "${SPEEDTEST_SETUP_URL}" bash || return 1
        if ! run_as_root bash "${REPLY}"; then
            error "Ookla 软件源配置失败。"
            cleanup
            return 1
        fi
        cleanup
        if ! run_as_root env DEBIAN_FRONTEND=noninteractive apt-get install -y speedtest; then
            error "Speedtest CLI 安装失败。"
            return 1
        fi
        hash -r
        command -v speedtest >/dev/null 2>&1 || { error "安装完成后仍未找到 speedtest 命令。"; return 1; }
        success "Ookla Speedtest CLI 已安装。"
    else
        info "使用已安装的本地命令：$(command -v speedtest)"
    fi

    speedtest || exit_code=$?
    if (( exit_code == 0 )); then
        success "${title}已结束。"
    else
        error "${title}退出，状态码：${exit_code}"
    fi
    return "${exit_code}"
}

run_bbr_tool() {
    local title="$1"
    if [[ ! "${BBR_REF}" =~ ^[A-Za-z0-9._/-]+$ ]]; then
        error "LTOOLS_BBR_REF 含有非法字符。"
        return 1
    fi
    run_remote "${title}" bash yes "$(nocache_url "${BBR_SOURCE_URL}")"
}

run_item() {
    local choice="$1" title="$2"
    case "${choice}" in
        1)  run_remote "${title}" bash no  "${CHECK_PLACE_URL}" -N ;;
        2)  run_remote "${title}" bash no  "${CHECK_PLACE_URL}" -H ;;
        3)  run_remote "${title}" bash no  "${NODEQUALITY_URL}" ;;
        4)  run_speedtest_cli "${title}" ;;
        5)  run_remote "${title}" bash no  "${NWS_URL}" ;;
        6)  run_remote "${title}" bash yes "${TCPQUALITY_URL}" ;;
        7)  run_bbr_tool "${title}" ;;
        8)  run_persistent always     "${title}" "${SB_SOURCE_URL}"  "${SB_INSTALL_PATH}" ;;
        9)  run_persistent always     "${title}" "${DOG_SOURCE_URL}" "${DOG_INSTALL_PATH}" ;;
        10) run_persistent if_missing "${title}" "${NFT_SOURCE_URL}" "${NFT_INSTALL_PATH}" ;;
        11) run_remote "${title}" bash yes "${CPA_SOURCE_URL}" app CLIProxyAPI ;;
        12) run_remote "${title}" bash yes "$(nocache_url "${TG_NS_BOT_SOURCE_URL}")" ;;
        13) run_remote "${title}" sh   yes "$(nocache_url "${SSH_MANAGER_SOURCE_URL}")" ;;
        14) run_remote "${title}" bash yes "$(nocache_url "${TEMP_SSH_SOURCE_URL}")" ;;
        15) run_remote "${title}" sh   yes "$(nocache_url "${TRAFFIC_BURNER_SOURCE_URL}")" ;;
    esac
}

display_width() {
    local text="$1" i ch cp total=0 len=${#1}
    for (( i = 0; i < len; i++ )); do
        ch="${text:i:1}"
        printf -v cp '%d' "'${ch}" 2>/dev/null || cp=0
        (( total += (cp >= 0x1100 ? 2 : 1) ))
    done
    REPLY="${total}"
}

pad_label() {
    local text="$1" target="$2" pad=0 spaces=""
    display_width "${text}"
    pad=$(( target - REPLY ))
    (( pad < 0 )) && pad=0
    printf -v spaces '%*s' "${pad}" ""
    REPLY="${text}${spaces}"
}

print_menu_group() {
    local target_group="$1" heading="$2" label_width="$3"
    local i group label hint
    printf '\n%b\n' "${BOLD_YELLOW}${heading}${RESET}"
    for i in "${!MENU_ITEMS[@]}"; do
        IFS='|' read -r group label hint _ <<< "${MENU_ITEMS[i]}"
        [[ "${group}" == "${target_group}" ]] || continue
        pad_label "${label}" "${label_width}"
        printf '  %b%2d%b  %s  %b%s%b\n' "${BLUE}" "$((i + 1))" "${RESET}" "${REPLY}" "${DIM}" "${hint}" "${RESET}"
    done
}

show_menu() {
    local i label label_width=0 rule="------------------------------------------------------------"
    if [[ -t 1 && "${TERM:-dumb}" != "dumb" ]] && command -v clear >/dev/null 2>&1; then
        clear
    fi
    (( UTF8_READY == 1 )) && rule="────────────────────────────────────────────────────────────"

    for i in "${!MENU_ITEMS[@]}"; do
        IFS='|' read -r _ label _ _ <<< "${MENU_ITEMS[i]}"
        display_width "${label}"
        (( REPLY > label_width )) && label_width="${REPLY}"
    done

    printf '%bLTOOLS%b  %bVPS diagnostics & tuning%b\n' "${BRIGHT_CYAN}" "${RESET}" "${DIM}" "${RESET}"
    printf '%b%s · v%s%b\n' "${DIM}" "${OS_NAME}" "${LTOOLS_VERSION}" "${RESET}"
    printf '%b%s%b\n' "${DIM}" "${rule}" "${RESET}"

    print_menu_group test "测试类" "${label_width}"
    print_menu_group tool "实用类工具" "${label_width}"

    printf '\n  %b 0  退出%b\n\n' "${RED}" "${RESET}"
}

normalize_choice() {
    local value="$1"
    value="${value#"${value%%[![:space:]]*}"}"
    value="${value%"${value##*[![:space:]]}"}"
    value="${value,,}"
    if [[ "${value}" =~ ^[0-9]+$ ]]; then
        while [[ ${#value} -gt 1 && "${value}" == 0* ]]; do value="${value#0}"; done
    fi
    REPLY="${value}"
}

is_valid_choice() {
    case "$1" in
        ''|0|q|quit|exit) return 0 ;;
    esac
    [[ "$1" =~ ^[0-9]+$ ]] && (( "$1" >= 1 && "$1" <= MENU_COUNT ))
}

main() {
    local choice="" pending="" label="" interactive="0" result=0

    if [[ "${1:-}" == "--version" ]]; then
        printf 'LTOOLS %s\n' "${LTOOLS_VERSION}"
        return 0
    fi

    ensure_utf8_locale
    detect_system
    ensure_dependencies

    while true; do
        if [[ -n "${pending}" ]]; then
            choice="${pending}"
            pending=""
        else
            show_menu
            while true; do
                printf '请选择 [1-%d，0/q 退出，回车刷新]: ' "${MENU_COUNT}"
                if ! IFS= read -r choice; then printf '\n'; return 0; fi
                normalize_choice "${choice}"
                choice="${REPLY}"
                if is_valid_choice "${choice}"; then
                    break
                fi
                warn "无效选项，请输入 1-${MENU_COUNT} 或 0/q；不会执行任何操作。"
            done
        fi

        case "${choice}" in
            '') continue ;;
            0|q|quit|exit) printf '\n已退出 LTOOLS。\n'; return 0 ;;
        esac

        IFS='|' read -r _ label _ interactive <<< "${MENU_ITEMS[choice - 1]}"
        result=0
        run_item "${choice}" "${label}" || result=$?

        if [[ "${interactive}" == "1" && "${result}" -eq 0 ]]; then
            continue
        fi

        while true; do
            printf '\n回车返回菜单，或输入下一项编号 [1-%d，0/q 退出]: ' "${MENU_COUNT}"
            if ! IFS= read -r choice; then printf '\n'; return 0; fi
            normalize_choice "${choice}"
            if is_valid_choice "${REPLY}"; then
                [[ -n "${REPLY}" ]] && pending="${REPLY}"
                break
            fi
            warn "请输入有效编号，或直接回车。"
        done
    done
}

main "$@"
