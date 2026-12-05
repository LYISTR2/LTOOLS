#!/bin/sh
# ============================================================================
# traffic-burner.sh v2.0 — 消耗本机流量的跨发行版脚本 (Debian / Ubuntu / Alpine)
#
# 纯 POSIX sh 编写(dash 与 BusyBox ash 通吃), 只依赖 curl (缺失时自动用 apt/apk 安装)。
# 单流限速 + 时长控制: 通过限速 (MB/s) 与运行时长 (秒) 精确控制流量消耗。
#
# 流量统计: /proc/net/dev 前后差值 —— download 看 RX(下行), upload 看 TX(上行),
#           口径贴近厂商计费; 汇总同时给出双向流量与平均速率。
#
# 用法示例:
#   ./traffic-burner.sh -r 10 -d 60                   # 限速 10 MB/s, 运行 60 秒
#   ./traffic-burner.sh -r 0.5 -d 600                 # 限速 0.5 MB/s, 运行 10 分钟
#   ./traffic-burner.sh -r 0 -d 30                    # 不限速, 运行 30 秒
#   ./traffic-burner.sh -r 20 -t 500                  # 限速 20 MB/s, 累计 500 MB 即停
#   ./traffic-burner.sh -u "https://你的源/big.bin"    # 自定义下载源
#   ./traffic-burner.sh -m upload -r 5 -d 60 -u "http://你另一台机:18080/up"
#   ./traffic-burner.sh -c                            # 只做平台自检, 不跑流量
#
# 常驻: nohup ./traffic-burner.sh -r 5 -d 86400 >/dev/null 2>&1 &
# 停止: Ctrl-C 或 kill $(cat /tmp/traffic-burner.pid) —— 均会优雅收尾并打汇总
#
# 注意: 默认 URL 为公开测速节点(示例性质), 长期跑请换成自己可控的目标并遵守目标站条款;
#       同一台机同时只允许一个实例 (PID 文件 /tmp/traffic-burner.pid)。
# ============================================================================
set -u
set -f      # URL 含 ? & 等字符, 关闭通配展开更安全

DURATION=60
TARGET_MB=0
RATE="10"
RATE_BPS=""
RATE_LABEL="10 MB/s"
URLS=""
URLS_FILE=""
MODE=download
IFACE=""
LOGFILE=/tmp/traffic-burner.log
CHECK_ONLY=0
TICK=${TICK:-1}              # 目标/停止 检查间隔(秒)
LOG_INTERVAL=${LOG_INTERVAL:-10}  # 进度日志间隔(秒)
MAXTIME=${MAXTIME:-600}      # 单次请求最长时长(秒)
UP_CHUNK_MB=${UP_CHUNK_MB:-64}    # upload 模式每块大小(MB)

PIDFILE=/tmp/traffic-burner.pid
STOPFLAG=/tmp/traffic-burner.stop

# 注: Cloudflare __down 单次请求有上限(约 50MB, 超过会 403), 故用 bytes=50000000
DEFAULT_URLS="\
https://speed.cloudflare.com/__down?bytes=50000000
https://fsn1-speed.hetzner.com/100MB.bin
https://ash-speed.hetzner.com/100MB.bin
https://speedtest.tokyo2.linode.com/100MB-tokyo2.bin
https://speedtest.singapore.linode.com/100MB-singapore.bin
https://proof.ovh.net/files/100Mb.dat"

# --------------------------------------------------------------- 基础工具 ---
logf() {
  _ts=$(date '+%Y-%m-%d %H:%M:%S')
  printf '%s %s\n' "$_ts" "$*"
  printf '%s %s\n' "$_ts" "$*" >> "$LOGFILE"
}

usage() {
  cat <<'EOF'
traffic-burner.sh — 消耗本机流量的跨发行版脚本 (Debian/Ubuntu/Alpine)

用法: traffic-burner.sh [选项]
  -r MB/s   限速，单位 MB/s (支持小数如 0.5，也兼容 500k/10M/1G；0=不限，默认 10)
  -d 秒     运行时长秒，0=不限 (默认 60)
  -t MB     可选目标流量上限 MB(十进制)，0=不限 (默认 0)，达到即停
  -u 列表   URL 列表(逗号或空格分隔), 覆盖内置默认源
  -f 文件   从文件读 URL (每行一条, # 注释)
  -m 模式   download|upload (默认 download; upload 需目标可接收 POST/PUT)
  -i 网卡   统计网卡 (默认自动检测默认路由网卡)
  -l 文件   日志文件 (默认 /tmp/traffic-burner.log)
  -c        只做平台自检, 不跑
  -h        显示本帮助

示例:
  ./traffic-burner.sh -r 10 -d 60
  ./traffic-burner.sh -r 0.5 -d 600
  ./traffic-burner.sh -r 0 -d 30
  ./traffic-burner.sh -m upload -r 5 -d 60 -u "http://你另一台机:18080/up"
EOF
}

is_num() { case "$1" in ''|*[!0-9]*) return 1 ;; *) return 0 ;; esac; }

parse_rate() {
  _raw=$1
  _parsed=$(awk -v s="$_raw" 'BEGIN{
    if (s !~ /^[0-9]+([.][0-9]+)?[kKmMgG]?$/) exit 1
    unit = ""
    num_str = s
    if (s ~ /[kKmMgG]$/) {
      unit = substr(s, length(s), 1)
      num_str = substr(s, 1, length(s) - 1)
    }
    val = num_str + 0
    if (val == 0) {
      printf "0|不限\n"
      exit 0
    }
    if (unit == "k" || unit == "K") {
      bps = val * 1000
      label = num_str " KB/s"
    } else if (unit == "g" || unit == "G") {
      bps = val * 1000000000
      label = num_str " GB/s"
    } else {
      bps = val * 1000000
      label = num_str " MB/s"
    }
    bps_int = sprintf("%.0f", bps)
    if (bps_int + 0 < 1000) exit 2
    printf "%s|%s\n", bps_int, label
  }' 2>/dev/null) || return 1

  RATE_BPS=${_parsed%%|*}
  RATE_LABEL=${_parsed#*|}
  [ "$RATE_BPS" = "0" ] && RATE_BPS=""
  return 0
}

netdev_bytes() { # $1=iface $2=rx|tx
  awk -v ifc="$1" -v dir="$2" '{n=$1; sub(/:$/,"",n)} n==ifc { if (dir=="rx") print $2; else print $10; exit }' /proc/net/dev
}
nbytes() {
  _v=$(netdev_bytes "$1" "$2")
  case "$_v" in ''|*[!0-9]*) _v=0 ;; esac
  printf '%s' "$_v"
}
human() {
  awk -v b="$1" 'BEGIN{b=b+0; if (b>=1000000000) printf "%.2f GB", b/1000000000; else printf "%.1f MB", b/1000000}'
}
mbs() {
  awk -v b="$1" -v s="$2" 'BEGIN{if (s<=0) s=1; printf "%.2f", b/s/1000000}'
}
mbps() {
  awk -v b="$1" -v s="$2" 'BEGIN{if (s<=0) s=1; printf "%.2f", b*8/s/1000000}'
}
est_bytes() {
  awk -v bps="$1" -v dur="$2" 'BEGIN{printf "%.0f", (bps+0) * (dur+0)}'
}

# --------------------------------------------------------------- 平台探测 ---
detect_os() {
  OS_ID=unknown; OS_PRETTY=""
  if [ -r /etc/os-release ]; then
    OS_ID=$(awk -F= '/^ID=/{sub(/^[^=]*=/,""); gsub(/"/,""); print; exit}' /etc/os-release)
    OS_PRETTY=$(awk -F= '/^PRETTY_NAME=/{sub(/^[^=]*=/,""); gsub(/"/,""); print; exit}' /etc/os-release)
  fi
  [ -n "$OS_ID" ] || OS_ID=unknown
}
detect_pkg() {
  if command -v apk >/dev/null 2>&1; then PKG=apk
  elif command -v apt-get >/dev/null 2>&1; then PKG=apt
  else PKG=unknown; fi
}
detect_init() {
  if command -v systemctl >/dev/null 2>&1 && { [ -d /run/systemd/system ] || [ "$(cat /proc/1/comm 2>/dev/null)" = systemd ]; }; then
    INIT=systemd
  elif [ "${OS_ID:-}" = alpine ] || command -v rc-service >/dev/null 2>&1 || command -v openrc-run >/dev/null 2>&1; then
    INIT=openrc
  else
    INIT=unknown
  fi
}
detect_iface() {
  _if=$(awk '$2=="00000000"{print $1; exit}' /proc/net/route 2>/dev/null)
  if [ -z "$_if" ]; then
    _if=$(awk -F: 'NR>2{gsub(/ /,"",$1); if ($1!="" && $1!="lo"){print $1; exit}}' /proc/net/dev)
  fi
  printf '%s' "$_if"
}

ensure_curl() {
  command -v curl >/dev/null 2>&1 && return 0
  logf "curl 缺失, 尝试自动安装 (包管理器: ${PKG})..."
  [ "$(id -u 2>/dev/null)" = "0" ] || { logf "非 root 无法自动安装, 请先手动装 curl"; return 1; }
  case "$PKG" in
    apk)
      apk add --no-cache curl ca-certificates || { logf "apk 安装失败"; return 1; }
      update-ca-certificates >/dev/null 2>&1 || true
      ;;
    apt)
      apt-get update || { logf "apt-get update 失败"; return 1; }
      apt-get install -y --no-install-recommends curl ca-certificates || { logf "apt 安装失败"; return 1; }
      ;;
    *)
      logf "未识别的包管理器, 请手动安装 curl"; return 1 ;;
  esac
  command -v curl >/dev/null 2>&1 || { logf "安装后仍找不到 curl"; return 1; }
  logf "curl 就绪: $(curl --version 2>/dev/null | head -1)"
}

do_check() {
  printf 'OS         : %s (ID=%s)\n' "${OS_PRETTY:-unknown}" "${OS_ID:-unknown}"
  printf '包管理器   : %s\n' "$PKG"
  printf 'init       : %s\n' "$INIT"
  if command -v curl >/dev/null 2>&1; then
    printf 'curl       : %s (%s)\n' "$(command -v curl)" "$(curl --version 2>/dev/null | head -1 | awk '{print $2}')"
  else
    printf 'curl       : 缺失 (运行时将自动安装)\n'
  fi
  printf '网卡(统计) : %s\n' "$IFACE"
  printf 'shell      : sh -> %s\n' "$(readlink -f /bin/sh 2>/dev/null || echo '?')"
  printf 'netdev探测 : rx=%s tx=%s (当前累计字节)\n' "$(nbytes "$IFACE" rx)" "$(nbytes "$IFACE" tx)"
}

# ------------------------------------------------------------------- 工作 ---
fetch() { # $1=url $2=max_time; 结果放全局 _rc
  _url=$1
  _tmax=$2
  _cpid=""
  set -- -fsS --connect-timeout 10 --max-time "$_tmax"
  if [ -n "$RATE_BPS" ]; then
    set -- "$@" --limit-rate "$RATE_BPS"
  fi
  if [ "$MODE" = upload ]; then
    dd if=/dev/zero bs=1048576 count="$UP_CHUNK_MB" 2>/dev/null | \
      curl "$@" -X POST --data-binary @- -H 'Content-Type: application/octet-stream' \
           -o /dev/null "$_url" 2>>"$LOGFILE" &
  else
    curl "$@" -L -o /dev/null "$_url" 2>>"$LOGFILE" &
  fi
  _cpid=$!
  wait "$_cpid"; _rc=$?
  _cpid=""
}

transfer_loop() {
  trap 'if [ -n "${_cpid:-}" ]; then kill "$_cpid" 2>/dev/null; fi; exit 0' TERM INT HUP
  while :; do
    for _u in $URLS; do
      [ -e "$STOPFLAG" ] && exit 0
      _req_max=$MAXTIME
      if [ "$DURATION" -gt 0 ]; then
        _rem=$((START_TS + DURATION - $(date +%s)))
        [ "$_rem" -le 0 ] && exit 0
        [ "$_rem" -lt "$_req_max" ] && _req_max=$_rem
      fi
      fetch "$_u" "$_req_max"
      if [ "$_rc" -ne 0 ] && [ ! -e "$STOPFLAG" ]; then
        if [ "$DURATION" -gt 0 ]; then
          _rem=$((START_TS + DURATION - $(date +%s)))
          [ "$_rem" -le 0 ] && exit 0
        fi
        logf "请求失败 rc=${_rc} (${_u}), 2 秒后继续"
        if [ "$DURATION" -gt 0 ] && [ "$_rem" -le 2 ]; then
          sleep 1
        else
          sleep 2
        fi
      fi
    done
  done
}

# --------------------------------------------------------------- 参数解析 ---
while getopts "d:t:r:u:f:m:i:l:ch" opt; do
  case "$opt" in
    d) DURATION=$OPTARG ;;
    t) TARGET_MB=$OPTARG ;;
    r) RATE=$OPTARG ;;
    u) URLS=$OPTARG ;;
    f) URLS_FILE=$OPTARG ;;
    m) MODE=$OPTARG ;;
    i) IFACE=$OPTARG ;;
    l) LOGFILE=$OPTARG ;;
    c) CHECK_ONLY=1 ;;
    h) usage; exit 0 ;;
    *) usage; exit 2 ;;
  esac
done

is_num "$DURATION"  || { echo "-d 需为非负整数(秒)"; exit 2; }
is_num "$TARGET_MB" || { echo "-t 需为非负整数(MB)"; exit 2; }
parse_rate "$RATE"  || { echo "-r 限速格式无效 (示例: 10 / 0.5 / 500k / 0=不限, 且非零速率需 >= 1 KB/s)"; exit 2; }
case "$MODE" in download|upload) : ;; *) echo "-m 只能是 download 或 upload"; exit 2 ;; esac
is_num "$TICK" && [ "$TICK" -ge 1 ] || TICK=1
is_num "$LOG_INTERVAL" && [ "$LOG_INTERVAL" -ge 1 ] || LOG_INTERVAL=10

if [ -n "$URLS" ]; then
  URLS=$(printf '%s' "$URLS" | tr ',' ' ')
else
  URLS=$DEFAULT_URLS
fi
if [ -n "$URLS_FILE" ]; then
  [ -r "$URLS_FILE" ] || { echo "URL 文件不可读: $URLS_FILE"; exit 1; }
  URLS="$URLS $(awk '!/^[ \t]*#/ && NF' "$URLS_FILE" | tr '\n' ' ')"
fi

detect_os; detect_pkg; detect_init
[ -n "$IFACE" ] || IFACE=$(detect_iface)
[ -n "$IFACE" ] || { echo "无法自动识别网卡, 请用 -i 指定"; exit 1; }

if [ "$CHECK_ONLY" = 1 ]; then do_check; exit 0; fi

ensure_curl || exit 1
: >> "$LOGFILE" || { echo "无法写入日志: $LOGFILE"; exit 1; }

if [ -f "$PIDFILE" ]; then
  _old=$(cat "$PIDFILE" 2>/dev/null)
  if [ -n "${_old:-}" ] && kill -0 "$_old" 2>/dev/null; then
    echo "已有实例在运行 (pid $_old); 停止它或删除 $PIDFILE 后重试"; exit 1
  fi
fi
printf '%s\n' "$$" > "$PIDFILE"
rm -f "$STOPFLAG"

stopped=0; RUNNER_PID=""
# shellcheck disable=SC2317
on_signal() {
  stopped=1
  : > "$STOPFLAG"
  if [ -n "$RUNNER_PID" ]; then kill "$RUNNER_PID" 2>/dev/null || :; fi
}
trap on_signal INT TERM HUP

# --------------------------------------------------------------- 启动 ------
logf "================================================================="
logf "traffic-burner v2.0 启动 | OS: ${OS_PRETTY:-$OS_ID} | 模式: $MODE"
if [ "$DURATION" -gt 0 ]; then _d="${DURATION}s"; else _d="不限(手动停止)"; fi
_info="限速: $RATE_LABEL | 时长: $_d"
if [ -n "$RATE_BPS" ] && [ "$DURATION" -gt 0 ]; then
  _est=$(est_bytes "$RATE_BPS" "$DURATION")
  _info="$_info | 预计流量: ~$(human "$_est")"
fi
if [ "$TARGET_MB" -gt 0 ]; then
  _info="$_info | 目标上限: ${TARGET_MB} MB"
fi
logf "$_info"
logf "网卡: $IFACE | 日志: $LOGFILE"
logf "URL: $(printf '%s' "$URLS" | tr '\n' ' ' | awk '{print substr($0,1,160)}')"

START_TS=$(date +%s)
RX0=$(nbytes "$IFACE" rx); TX0=$(nbytes "$IFACE" tx)

transfer_loop &
RUNNER_PID=$!

# --------------------------------------------------------------- 主循环 ----
ticks=0; REASON=""
while :; do
  sleep "$TICK"
  if [ "$stopped" = 1 ]; then REASON="收到停止信号"; break; fi
  now=$(date +%s); el=$((now - START_TS))
  if [ "$DURATION" -gt 0 ] && [ "$el" -ge "$DURATION" ]; then REASON="时长结束"; break; fi
  cur_rx=$(( $(nbytes "$IFACE" rx) - RX0 ))
  cur_tx=$(( $(nbytes "$IFACE" tx) - TX0 ))
  if [ "$MODE" = upload ]; then cur=$cur_tx; else cur=$cur_rx; fi
  if [ "$TARGET_MB" -gt 0 ] && [ "$cur" -ge $((TARGET_MB * 1000000)) ]; then REASON="达到目标流量"; break; fi
  if ! kill -0 "$RUNNER_PID" 2>/dev/null; then
    if [ "$DURATION" -gt 0 ] && [ "$el" -ge $((DURATION - 1)) ]; then
      REASON="时长结束"
    else
      REASON="传输结束"
    fi
    break
  fi
  ticks=$((ticks + TICK))
  if [ "$ticks" -ge "$LOG_INTERVAL" ]; then
    ticks=0
    if [ "$DURATION" -gt 0 ]; then _el_txt="${el}/${DURATION}s"; else _el_txt="${el}s"; fi
    logf "进行中 ${_el_txt} | RX $(human "$cur_rx") | TX $(human "$cur_tx") | 均速 $(mbs "$cur" "$el") MB/s ($(mbps "$cur" "$el") Mbps)"
  fi
done

# --------------------------------------------------------------- 收尾 ------
: > "$STOPFLAG"
if [ -n "$RUNNER_PID" ]; then
  kill "$RUNNER_PID" 2>/dev/null || :
  wait "$RUNNER_PID" 2>/dev/null || :
fi

END_TS=$(date +%s); EL=$((END_TS - START_TS)); [ "$EL" -le 0 ] && EL=1
RX1=$(nbytes "$IFACE" rx); TX1=$(nbytes "$IFACE" tx)
RX=$((RX1 - RX0)); TX=$((TX1 - TX0))

logf "===================== 汇总 ($REASON) ====================="
logf "运行: ${EL}s | 网卡: $IFACE | 模式: $MODE | 限速: $RATE_LABEL"
logf "RX 下行: $(human "$RX")  |  平均 $(mbs "$RX" "$EL") MB/s ($(mbps "$RX" "$EL") Mbps)"
logf "TX 上行: $(human "$TX")  |  平均 $(mbs "$TX" "$EL") MB/s ($(mbps "$TX" "$EL") Mbps)"
if [ "$TARGET_MB" -gt 0 ]; then
  if [ "$MODE" = upload ]; then _fin=$TX; else _fin=$RX; fi
  logf "目标上限 ${TARGET_MB} MB ($MODE 方向): 实际 $(human "$_fin")"
fi
logf "================================================================="

rm -f "$PIDFILE" "$STOPFLAG"
exit 0
