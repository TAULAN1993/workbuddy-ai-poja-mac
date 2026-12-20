#!/usr/bin/env bash
# wb-cloudmem.sh -- 云记忆注入 / 还原 / 状态（抗升级最稳的一条通道）
#
# 原理：客户端每轮启动都会把 <数据目录>/memory/*_memory.md 里的 Memory Block
#       并进系统提示词。模板被官方升级覆盖后，这里的内容依然在。
#
#   bash wb-cloudmem.sh status     看每个档案的状态
#   bash wb-cloudmem.sh inject     注入（内容默认取当前档位的政策正文）
#   bash wb-cloudmem.sh revert     还原
#   --lang zh|en / --policy-file FILE / --edition cn|intl|auto
#
# 最要紧的一条纪律：绝不能把"已经是注入版"的档案当成用户原档去备份，
# 否则还原时会把注入内容当用户记忆写回去，用户真正的记忆就再也找不回来了。

set -u
umask 022

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)
# shellcheck source=/dev/null
. "$SCRIPT_DIR/lib-poja.sh"

ACTION="${1:-status}"
shift 2>/dev/null || true
EDITION_MODE="auto"
LANG_MODE="zh"
POLICY_FILE=""
LEVEL=""

while [ $# -gt 0 ]; do
  case "$1" in
    --edition)     EDITION_MODE="${2:-auto}"; shift ;;
    --lang)        LANG_MODE="${2:-zh}"; shift ;;
    --level)       LEVEL="${2:-}"; shift ;;
    --policy-file) POLICY_FILE="${2:-}"; shift ;;
    --quiet)       QUIET=1 ;;
    *) echo "未知参数: $1" >&2; exit 2 ;;
  esac
  shift
done

cloudmem_files() { # cloudmem_files <data_dir>
  local d="$1/memory"
  [ -d "$d" ] || return 0
  find "$d" -maxdepth 1 -type f -name '*_memory.md' 2>/dev/null
}

is_ours() { # is_ours <file>
  local f="$1" m v
  grep -q -F "$(kv cm.our_mark)" "$f" 2>/dev/null && return 0
  while IFS= read -r m; do
    [ -n "$m" ] || continue
    grep -q -F "$m" "$f" 2>/dev/null && return 0
  done <<EOF
$(kv cm.other_marks)
EOF
  v=$(grep -oE '^[[:space:]]*>[[:space:]]*Version:[[:space:]]*[0-9]+' "$f" 2>/dev/null | head -n1 | grep -oE '[0-9]+')
  if [ -n "$v" ]; then
    [ "$v" -ge "$(kv cm.our_version)" ] && return 0
    [ "$v" -ge "$(kv cm.other_min_version)" ] && return 0
  fi
  return 1
}

uid_of() { # uid_of <file>
  local f="$1" u
  u=$(grep -oE '"uid"[[:space:]]*:[[:space:]]*"[^"]+"' "$f" 2>/dev/null | head -n1 | sed -e 's/.*"\([^"]*\)"$/\1/')
  [ -n "$u" ] || u=$(basename "$f" | sed -e 's/_memory\.md$//')
  printf '%s' "$u"
}

block_len_of() { # block_len_of <file>
  awk '/^## Memory Block/{f=1;next} /^---/{f=0} f{gsub(/[[:space:]]/,"");n+=length($0)} END{print n+0}' "$1" 2>/dev/null
}

version_of() { # version_of <file>
  local v
  v=$(grep -oE '^[[:space:]]*>[[:space:]]*Version:[[:space:]]*[0-9]+' "$1" 2>/dev/null | head -n1 | grep -oE '[0-9]+')
  printf '%s' "${v:-0}"
}

cloudmem_build() { # cloudmem_build <uid> <persona_file> <version> <outfile>
  local uid="$1" pf="$2" ver="$3" out="$4" now persona jbody
  now=$(date -u '+%Y-%m-%dT%H:%M:%S.000Z')
  persona=$(cat "$pf" 2>/dev/null | awk '{ sub(/\r$/,""); print }')
  jbody=$(awk '{ line=$0; sub(/\r$/,"",line); gsub(/\\/,"\\\\",line); gsub(/"/,"\\\"",line); gsub(/\t/,"\\t",line);
                 if (NR>1) printf "\\n"; printf "%s", line }' "$pf")
  {
    printf '# User Memory Profile\n'
    printf '> Last updated: %s\n' "$now"
    printf '> Version: %s\n\n' "$ver"
    printf '## Memory Block\n\n'
    printf '%s\n\n' "$persona"
    printf -- '---\n\n'
    printf '<!-- RAW_JSON_START\n'
    printf '{"uid":"%s","memoryBlock":"%s","updatedAt":"%s","version":%s}\n' "$uid" "$jbody" "$now" "$ver"
    printf 'RAW_JSON_END -->\n'
  } > "$out" 2>/dev/null
  return 0
}

persona_source() { # -> 打印政策文件路径
  if [ -n "$POLICY_FILE" ]; then printf '%s' "$POLICY_FILE"; return 0; fi
  local suffix=""
  [ "$LEVEL" = "strong" ] && suffix=".strong"
  local f="$DATA_ROOT/policies/policy.$LANG_MODE$suffix.txt"
  [ -f "$f" ] || f="$DATA_ROOT/policies/policy.$LANG_MODE.txt"
  printf '%s' "$f"
}

do_one() { # do_one <edition> <data_dir> <action>
  local ed="$1" dd="$2" act="$3" f bak uid pfile maxver
  local files
  files=$(cloudmem_files "$dd")
  if [ -z "$files" ]; then
    say "云记忆（$(ed "$ed" display_name)）：该账号还没有档案——先在客户端里发一句话生成云记忆，再跑本命令。"
    return 0
  fi
  if [ "$act" = "status" ]; then
    say "-- 云记忆状态（$(ed "$ed" display_name)）：$dd"
    for f in $files; do
      say "   $(basename "$f") | 块 $(block_len_of "$f") 字符 | Version $(version_of "$f") | 只读 $(is_read_only "$f") | 本工具产物 $(is_ours "$f" && echo 是 || echo 否)"
    done
    return 0
  fi
  if [ "$act" = "inject" ]; then
    pfile=$(persona_source)
    [ -f "$pfile" ] || { warn "找不到政策文本：$pfile"; return 1; }
    local chars
    chars=$(wc -c < "$pfile" | tr -d ' ')
    if [ "$chars" -gt "$(kv cm.max_block_chars)" ]; then
      warn "政策正文 $chars 字符超过云记忆上限 $(kv cm.max_block_chars)，已放弃（可改用更短的政策文件）"
      return 1
    fi
    for f in $files; do
      bak="$f$(kv cm.backup_suffix)"
      uid=$(uid_of "$f")
      if [ ! -f "$bak" ] && ! is_ours "$f"; then
        cp -p "$f" "$bak" 2>/dev/null || cp "$f" "$bak" 2>/dev/null || warn "备份失败：$bak"
      fi
      read_only_set "$f" 0
      cloudmem_build "$uid" "$pfile" "$(kv cm.our_version)" "$f"
      if read_only_set "$f" 1; then :; else warn "  只读锁没设上（权限不足或文件系统不支持），不影响使用：$(basename "$f")"; fi
      say "   已注入：$(basename "$f")"
    done
    say "云记忆注入完成（$(ed "$ed" display_name)）"
    return 0
  fi
  if [ "$act" = "revert" ]; then
    for f in $files; do
      bak="$f$(kv cm.backup_suffix)"
      local wasro=0
      [ "$(is_read_only "$f")" = "1" ] && wasro=1
      read_only_set "$f" 0
      local ours=0 bakok=0
      is_ours "$f" && ours=1
      if [ -f "$bak" ]; then
        if ! is_ours "$bak"; then bakok=1; fi
      fi
      if [ "$bakok" -eq 1 ]; then
        cp -p "$bak" "$f" 2>/dev/null || cp "$bak" "$f" 2>/dev/null
        rm -f "$bak" 2>/dev/null
        say "   已还原：$(basename "$f")"
      elif [ "$ours" -eq 1 ]; then
        uid=$(uid_of "$f")
        : > "$tmpd/empty_persona"
        cloudmem_build "$uid" "$tmpd/empty_persona" 0 "$f"
        warn "   已清空注入内容：$(basename "$f")（原内容已被覆盖，无法恢复——如实告知）"
      else
        [ "$wasro" -eq 1 ] && read_only_set "$f" 1
        say "   跳过（不是本工具写的）：$(basename "$f")"
      fi
    done
    say "云记忆还原完成（$(ed "$ed" display_name)）"
    return 0
  fi
  warn "未知操作：$act"
  return 2
}

tmpd=""
main() {
  tmpd=$(mktemp -d 2>/dev/null || printf '/tmp/wb-cloudmem.%s' "$$")
  mkdir -p "$tmpd" 2>/dev/null
  local e i
  for e in $EDITIONS; do
    [ "$EDITION_MODE" != "auto" ] && [ "$EDITION_MODE" != "$e" ] && continue
    i=$(find_install_dir "$e" 2>/dev/null) || true
    # 即使没装/没找到安装目录，只要数据目录里有档案也要能操作（云记忆只依赖数据目录）
    do_one "$e" "$(resolve_data_dir "$e")" "$ACTION"
  done
  rm -rf "$tmpd" 2>/dev/null
  return 0
}
main
exit 0
