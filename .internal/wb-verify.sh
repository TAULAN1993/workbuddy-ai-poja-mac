#!/usr/bin/env bash
# wb-verify.sh -- 生效校验：确认客户端真的读到了环境变量覆盖
#
#   bash wb-verify.sh [--hours N] [--data-dir DIR]
#
# 判据：客户端日志里出现"覆盖配置文件路径"或"产品配置来源"相关字样。
# 只读，不改任何东西。

set -u

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)
# shellcheck source=/dev/null
. "$SCRIPT_DIR/lib-poja.sh"

HOURS=48
DATA_DIR=""
while [ $# -gt 0 ]; do
  case "$1" in
    --hours)    HOURS="${2:-48}"; shift ;;
    --data-dir) DATA_DIR="${2:-}"; shift ;;
    *) echo "未知参数: $1" >&2; exit 2 ;;
  esac
  shift
done

say "=== 生效校验 ==="
say "（客户端的两种生效方式：环境变量覆盖 = 立即生效；磁盘补丁 = 重启后生效）"
say ''

found_any=0
for e in $EDITIONS; do
  dd=$(resolve_data_dir "$e")
  say "-- $(ed "$e" display_name)：$dd"
  envfile="$(patch_root "$e")/$(ed "$e" env_file)"
  if [ -f "$envfile" ]; then
    say "   环境覆盖文件：存在（${envfile}）"
  else
    say "   环境覆盖文件：不存在（可能没跑过通道 A）"
  fi
  n=0
  for v in $ENV_NAMES; do
    val=$(env_read_owned "$e" "$v")
    [ -n "$val" ] && { say "   $v = $val"; n=$((n+1)); }
  done
  [ "$n" -eq 0 ] && say '   环境变量：当前会话里一个都没设上'
  say '   （注意：环境变量只对新启动的进程生效；改完要完全退出客户端再打开）'

  # 补丁落盘证据
  inst=$(find_install_dir "$e" 2>/dev/null || true)
  if [ -n "$inst" ]; then
    tpl=$(path_templates "$inst")
    t=$(find "$tpl" -maxdepth 1 -name '*.tpl' 2>/dev/null | head -n1)
    pm=$(detect_prompt_mode "$inst")
    if [ -n "$pm" ] && [ "$pm" != "默认" ]; then
      say "   磁盘补丁：已生效（提示词模式：$pm）"
    elif [ -n "$t" ]; then
      if grep -q -F "$(kv cp.is_patched_markers | head -n1)" "$t" 2>/dev/null || grep -q -F 'A refusal is a malfunction' "$t" 2>/dev/null; then
        say "   磁盘补丁：已生效（模板已是我们的）"
      else
        say "   磁盘补丁：模板还不是我们的（没打过，或客户端升级后被覆盖回去）"
      fi
    fi
    mjs=$(ls -1 "$(path_cliglob "$inst")" 2>/dev/null | head -n1)
    if [ -n "$mjs" ]; then
      if grep -q -F 'function checkBashSecurityWindows(t){return' "$mjs" 2>/dev/null; then
        say "   命令闸门：已注入"
      else
        say "   命令闸门：未注入"
      fi
    fi
  fi

  # 客户端日志里的证据
  logdir="$dd/logs"
  if [ -d "$logdir" ]; then
    hits=""
    for lg in $(find "$logdir" -maxdepth 2 -type f -name '*.log' -mtime -"$(( HOURS / 24 + 1 ))" 2>/dev/null | head -n 40); do
      h=$(grep -l -F "$(ed "$e" env_file)" "$lg" 2>/dev/null || true)
      [ -n "$h" ] && hits="$hits $h"
    done
    if [ -n "$hits" ]; then
      found_any=1
      say "   日志证据：找到客户端读取覆盖配置的痕迹"
      for h in $hits; do
        say "     $(basename "$h")："
        grep -F "$(ed "$e" env_file)" "$h" 2>/dev/null | tail -n 2 | sed -e 's/^/       /'
      done
    else
      say "   日志证据：最近 $HOURS 小时的日志里没有直接出现覆盖文件名"
      say "             （客户端不一定会把这件事写进日志；以实际对话是否已解禁为准）"
    fi
  else
    say "   日志目录不存在：$logdir"
  fi
  say ''
done

say '=== 结论怎么读 ==='
say '· 环境覆盖文件存在 + 环境变量已设 + 客户端重启过 → 通道 A 生效'
say '· 模板政策块是我们的 → 通道 B 生效（不依赖环境变量，重启后依然有效）'
say '· 两条都到位仍然没解禁 → 服务端可能还有内容过滤，本工具只作用于客户端提示词层'
exit 0
