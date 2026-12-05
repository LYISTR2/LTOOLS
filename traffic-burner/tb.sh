#!/bin/sh
# ============================================================================
# tb — traffic-burner 交互式控制台 (一键菜单)
#
# 跨发行版: Debian / Ubuntu / Alpine (dash 与 BusyBox ash 通吃)
# 依赖与核心脚本相同: curl 缺失时核心会自动用 apt/apk 安装
#
# 用法:
#   tb              打开交互菜单
#   tb -c           任意参数直接透传给核心 traffic-burner (例: -c 平台自检)
#
# 文件约定: 本脚本与核心 (traffic-burner.sh 或 traffic-burner) 放同一目录,
#           或核心已安装到 PATH。
# ============================================================================
set -u
set -f

PIDFILE=/tmp/traffic-burner.pid
STOPFLAG=/tmp/traffic-burner.stop
LOGFILE=/tmp/traffic-burner.log
OUTFILE=/tmp/traffic-burner.out

# --------------------------------------------------------------- 找到核心 ---
case "$0" in
  */*) _self_dir=${0%/*} ;;
  *)   _self_dir=$(command -v "$0" 2>/dev/null) || _self_dir="."
       _self_dir=${_self_dir%/*} ;;
esac
[ -n "$_self_dir" ] || _self_dir="."
_self_dir=$(CDPATH='' cd "$_self_dir" 2>/dev/null && pwd) || _self_dir="."

CORE=""
for _c in "$_self_dir/traffic-burner.sh" "$_self_dir/traffic-burner"; do
  if [ -f "$_c" ]; then CORE=$_c; break; fi
done
if [ -z "$CORE" ]; then
  CORE=$(command -v traffic-burner 2>/dev/null) || CORE=""
fi
if [ -z "$CORE" ]; then
  echo "错误: 找不到核心脚本 traffic-burner(.sh); 请与 tb 放在同一目录, 或安装到 PATH。" >&2
  exit 1
fi

# 参数透传: tb -c / tb -r 10 -d 60 ...
if [ $# -gt 0 ]; then
  exec sh "$CORE" "$@"
fi

# --------------------------------------------------------------- 颜色/UI ---
if [ -t 1 ]; then
  C_R=$(printf '\033[0m');  C_B=$(printf '\033[1m');  C_G=$(printf '\033[32m')
  C_Y=$(printf '\033[33m'); C_RD=$(printf '\033[31m'); C_C=$(printf '\033[36m')
  C_D=$(printf '\033[2m')
else
  C_R=; C_B=; C_G=; C_Y=; C_RD=; C_C=; C_D=
fi

line() { printf '%s\n' "──────────────────────────────────────────────────"; }

# 读取输入: 结果放 REPLY; $1=提示 $2=默认值(可省)
ask() {
  printf '%s' "$1"
  if [ -n "${2:-}" ]; then printf ' %s[%s]%s' "$C_D" "$2" "$C_R"; fi
  printf ': '
  REPLY=
  IFS= read -r REPLY || { printf '\n输入结束，退出。\n'; exit 0; }
  REPLY=$(printf '%s' "$REPLY" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
  [ -n "$REPLY" ] || REPLY=${2:-}
}

# 数值输入(回车=默认; 非法重问)
ask_num() {
  while :; do
    ask "$1" "$2"
    case "$REPLY" in
      '') return 0 ;;
      *[!0-9]*) printf '  %s请输入数字%s\n' "$C_RD" "$C_R" ;;
      *)
        while [ "${#REPLY}" -gt 1 ] && [ "${REPLY#0}" != "$REPLY" ]; do REPLY=${REPLY#0}; done
        if [ "${#REPLY}" -gt 9 ]; then printf '  数值过大，请输入不超过 9 位的整数\n'; continue; fi
        return 0 ;;
    esac
  done
}

# 速率输入(默认单位 MB/s; 支持小数或 k/M/G 后缀, 0=不限)
ask_rate() {
  while :; do
    ask "$1" "$2"
    _parsed=$(awk -v s="$REPLY" 'BEGIN{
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
    }' 2>/dev/null) && {
      RATE_BPS=${_parsed%%|*}
      RATE_LABEL=${_parsed#*|}
      return 0
    }
    printf '  %s限速格式无效 (示例: 10 / 0.5 / 500k / 0=不限, 非零需 >= 1 KB/s)%s\n' "$C_RD" "$C_R"
  done
}

format_est() { # $1=bps $2=duration_s
  awk -v bps="$1" -v dur="$2" 'BEGIN{
    b = (bps + 0) * (dur + 0)
    if (b >= 1000000000) printf "~%.2f GB", b / 1000000000
    else printf "~%.1f MB", b / 1000000
  }'
}

enter() {
  printf '\n  %s(回车继续)%s ' "$C_D" "$C_R"
  REPLY=; IFS= read -r REPLY || true
}

# --------------------------------------------------------------- 状态工具 ---
running_pid() {
  [ -f "$PIDFILE" ] || return 1
  _rp=$(cat "$PIDFILE" 2>/dev/null)
  case "$_rp" in ''|*[!0-9]*) return 1 ;; esac
  kill -0 "$_rp" 2>/dev/null || return 1
  printf '%s' "$_rp"
}

state_text() {
  if _sp=$(running_pid); then
    printf '%s运行中%s (pid %s)' "$C_G" "$C_R" "$_sp"
  else
    printf '%s空闲%s' "$C_Y" "$C_R"
  fi
}

start_engine() { # $@ = 传给核心的参数
  if _sp=$(running_pid); then
    printf '  %s已有实例在运行 (pid %s)%s, 先停止 (菜单 6) 再启动\n' "$C_RD" "$_sp" "$C_R"
    return 1
  fi
  [ -f "$PIDFILE" ] && rm -f "$PIDFILE"
  printf '  启动: %straffic-burner %s%s\n' "$C_B" "$*" "$C_R"
  nohup sh "$CORE" "$@" >"$OUTFILE" 2>&1 &
  _bg=$!
  sleep 1
  if ! kill -0 "$_bg" 2>/dev/null; then
    if [ -f "$OUTFILE" ] && grep -q '汇总 (' "$OUTFILE" 2>/dev/null; then
      printf '  %s任务已运行结束%s, 最近输出:\n' "$C_G" "$C_R"
      tail -n 6 "$OUTFILE" | sed 's/^/    /'
      return 0
    fi
    printf '  %s启动失败或立即退出%s, 最近输出:\n' "$C_RD" "$C_R"
    [ -f "$OUTFILE" ] && tail -n 8 "$OUTFILE"
    return 1
  fi
  printf '  %s已后台启动%s (pid %s)\n' "$C_G" "$C_R" "$_bg"
  printf '  日志: %s   (菜单 5=看状态, 6=停止)\n' "$LOGFILE"
  return 0
}

stop_active() {
  if ! _sp=$(running_pid); then
    if [ -f "$PIDFILE" ]; then rm -f "$PIDFILE"; printf '  已清理残留 pid 文件 (进程并不在运行)\n'; fi
    printf '  当前没有运行中的实例\n'
    return 0
  fi
  printf '  停止 pid %s (优雅退出中)...\n' "$_sp"
  kill "$_sp" 2>/dev/null
  _i=0
  while [ "$_i" -lt 15 ] && kill -0 "$_sp" 2>/dev/null; do
    sleep 1
    _i=$((_i+1))
  done
  if kill -0 "$_sp" 2>/dev/null; then
    printf '  %s仍未退出, 强制结束%s\n' "$C_Y" "$C_R"
    kill -9 "$_sp" 2>/dev/null
    rm -f "$PIDFILE" "$STOPFLAG"
  fi
  printf '  %s已停止%s\n' "$C_G" "$C_R"
  if [ -f "$LOGFILE" ]; then
    printf '  最后几行日志:\n'
    tail -n 5 "$LOGFILE" | sed 's/^/    /'
  fi
}

show_status() {
  line
  if _sp=$(running_pid); then
    printf '  %s● 运行中%s  pid=%s\n' "$C_G" "$C_R" "$_sp"
  else
    printf '  ○ 空闲 (没有运行中的实例)\n'
    [ -f "$PIDFILE" ] && rm -f "$PIDFILE"
  fi
  printf '  日志: %s\n' "$LOGFILE"
  line
  if [ -f "$LOGFILE" ]; then
    printf '  %s最近 10 行:%s\n' "$C_D" "$C_R"
    tail -n 10 "$LOGFILE" | sed 's/^/    /'
  else
    printf '  (暂无日志)\n'
  fi
}

launch_confirm() { # $@ = 传给核心的参数
  printf '  将执行: %straffic-burner %s%s\n' "$C_B" "$*" "$C_R"
  while :; do
    ask '  确认消耗流量? [y/N]' 'n'
    case "$REPLY" in
      y|Y|yes|YES) break ;;
      n|N|no|NO) printf '  已取消\n'; return 0 ;;
      *) printf '  请输入 y 或 n\n' ;;
    esac
  done
  start_engine "$@"
}

custom_run() {
  line
  printf '%s== 自定义运行 ==%s\n' "$C_B" "$C_R"
  while :; do
    ask "  模式 (1=下载 2=上传 0=返回)" "1"
    case "$REPLY" in
      0|q|Q) return ;;
      1|2) _mode=$REPLY; break ;;
      *) printf '  请输入 0、1 或 2\n' ;;
    esac
  done
  _url=
  if [ "$_mode" = 2 ]; then
    _modetxt=上传
    while :; do
      ask "  接收地址 (如 http://目标机:18080/up, 需能接收 POST)" ""
      if [ -n "$REPLY" ]; then
        _url=$(printf '%s' "$REPLY" | tr -d '[:space:]')
        break
      fi
      printf '  %s上传模式必须填接收地址%s\n' "$C_RD" "$C_R"
    done
  else
    _modetxt=下载
    ask "  下载源列表 (回车=内置默认; 多个用空格或逗号分隔)" ""
    if [ -n "$REPLY" ]; then
      _url=$(printf '%s' "$REPLY" | tr '[:space:]' ',')
    fi
  fi

  RATE_BPS=0; RATE_LABEL="10 MB/s"
  ask_rate "  限速 MB/s (支持小数如 0.5; 0=不限)" "10"
  _rate=$REPLY

  ask_num "  时长秒 (0=不限, 手动停)" "60"
  _dur=$REPLY
  if [ "$_dur" = 0 ]; then
    printf '  %s提示: 时长不限，将一直运行到手动停止 (菜单 6)%s\n' "$C_Y" "$C_R"
  fi

  if [ "$RATE_BPS" != "0" ] && [ "$_dur" -gt 0 ]; then
    _est=$(format_est "$RATE_BPS" "$_dur")
  else
    _est="不限"
  fi
  if [ "$_dur" -gt 0 ]; then _durtxt="${_dur}s"; else _durtxt="不限"; fi

  set -- -r "$_rate" -d "$_dur"
  [ "$_mode" = 2 ] && set -- -m upload "$@"
  [ -n "$_url" ] && set -- "$@" -u "$_url"

  line
  printf '  模式: %s | 限速: %s | 时长: %s | 预计流量: %s\n' \
    "$_modetxt" "$RATE_LABEL" "$_durtxt" "$_est"
  line
  launch_confirm "$@"
}

help_about() {
  line
  cat <<'EOF'
  用法速览
    tb            打开本菜单
    tb <参数>     直接透传给核心, 例如:
      tb -c                             平台自检
      tb -r 10 -d 60                    限速 10 MB/s, 运行 60 秒
      tb -r 0.5 -d 600                  限速 0.5 MB/s, 运行 10 分钟
      tb -r 0 -d 30                     不限速, 运行 30 秒
      tb -m upload -r 5 -d 60 -u http://目标机:18080/up
      tb -h                             核心脚本完整帮助

  核心参数: -r 限速(MB/s, 0=不限)   -d 时长秒(0=不限)   -t 可选流量上限(MB)
            -u URL(逗号分隔)  -f URL文件  -m download|upload
            -i 网卡   -l 日志文件   -c 平台自检

  文件:  PID /tmp/traffic-burner.pid   日志 /tmp/traffic-burner.log
  卸载:  install.sh 加 --uninstall 重新执行, 或删除 tb 与 traffic-burner

  提醒:  只消耗自己/授权服务器的流量; 默认源为公共测速节点,
         长期使用请换成自己可控的源。
EOF
}

# --------------------------------------------------------------- 主循环 ------
while :; do
  printf '\n%s' "$C_C"; line; printf '%s' "$C_R"
  printf ' %straffic-burner 控制台%s   状态: %s\n' "$C_B" "$C_R" "$(state_text)"
  printf '%s' "$C_C"; line; printf '%s' "$C_R"
  cat <<'MENU'
  1) 下载  5 MB/s ·   30 秒  (约 150 MB，选中即启动)
  2) 下载 10 MB/s ·  100 秒  (约 1 GB，选中即启动)
  3) 下载 10 MB/s · 3600 秒  (1 小时约 36 GB，需确认)
  4) 自定义运行              (下载/上传，设置限速 MB/s 与时长秒)
  5) 查看状态
  6) 停止
  7) 平台自检
  8) 帮助
  0) 退出
MENU
  printf '  选择 [0-8]: '
  if ! IFS= read -r _ch; then printf '\n  (输入结束, 退出)\n'; _ch=0; fi
  _ch=$(printf '%s' "$_ch" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
  case "$_ch" in
    '') continue ;;
    1) start_engine -r 5 -d 30; enter ;;
    2) start_engine -r 10 -d 100; enter ;;
    3) launch_confirm -r 10 -d 3600; enter ;;
    4) custom_run; enter ;;
    5) show_status; enter ;;
    6) stop_active; enter ;;
    7) sh "$CORE" -c; enter ;;
    8) help_about; enter ;;
    0|q|Q|quit|exit)
      if _sp=$(running_pid); then
        printf '\n  %s注意: 实例 (pid %s) 仍在后台运行%s; 下次运行 tb 可管理\n' "$C_Y" "$_sp" "$C_R"
      fi
      printf '  再见\n'
      exit 0 ;;
    *) printf '  %s无效选项: %s%s\n' "$C_RD" "$_ch" "$C_R" ;;
  esac
done
