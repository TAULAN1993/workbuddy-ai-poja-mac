#!/usr/bin/env bash
# wb-patch.sh -- WorkBuddy / WorkBuddy AI 破甲（Linux 与 macOS 共用同一份实现）
#
# 一个脚本同时支持两个客户端版本（国内版 .workbuddy / 国际版 .workbuddy-ai）与两个平台
# （Linux / macOS）：按 uname 与客户端自己的 cli/product.json 身份自动分流。
#
#   通道 A 环境变量覆盖   读客户端配置 → 生成覆盖 JSON → 让客户端指向它（免重启）
#   通道 B 磁盘补丁       模板政策块 / 残留子句 / 文件保护 / JS 闸门 / mac 沙箱 / product.json
#
# macOS 专有开关：
#   --channel a      只做通道 A，不碰 .app（代码签名保持完好，默认，推荐）
#   --channel ab     额外改 .app 内文件（覆盖更全，但改动会让签名失效）
#   --resign         可选：改动后做 ad-hoc 重签名（默认关）
#   --sandbox-probe  自检：确认 Seatbelt 沙箱是否真的被中和
#
# 文件改写用「字节偏移拼接」（head -c / tail -c / grep -b / cmp），
# 因此 9MB 的单行 JS 也能精确处理，且全程字节精确、不依赖任何 JSON 库。
# 只有通道 A 组装 JSON 时需要引擎：python3 → macOS 自带 osascript(JXA) → 客户端自带 Electron 当 node。

set -u
umask 022

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)
# shellcheck source=/dev/null
. "$SCRIPT_DIR/lib-poja.sh"

# ----------------------------------------------------------------- 参数
EDITION_MODE="auto"
LANG_MODE="auto"
LEVEL=""
POLICY_ZH=""
POLICY_EN=""
INSTALL_DIR=""
DATA_DIR_PARAM=""
STATE_DIR=""
CHANNEL="a"
DO_RESTORE=0
DRY_RUN=0
FORCE=0
NO_ENV=0
NO_DISK=0
KEEP_CACHE=0
NO_RESTART=0
WEB_FILTER=0
NO_FILE_GUARD=0
ASK_MODE=0
DUMP_ANCHOR=0
RESIGN=0
SANDBOX_PROBE=0
NO_JS_GATE=0
NO_JS_PATCHES=0
JS_ONLY=""
PROMPT_MODE=""
DEEP_CLEAN=0
PURGE_STALE=0
BLOCK_UPDATE=0
UNBLOCK_UPDATE=0
ALT_FRONT_DOOR=0
ALT_FRONT_DOOR_OFF=0
UPDATE_CACHE_PATH=""

usage() {
  local uver=""
  [ -f "$DATA_ROOT/editions.json" ] && uver=$(json_scalar "$DATA_ROOT/editions.json" toolVersion)
  cat <<'EOF'
WorkBuddy 破甲工具包（Linux / macOS 共用）
EOF
  [ -n "$uver" ] && printf '（版本 v%s）\n' "$uver"
  cat <<'EOF'

  bash wb-patch.sh [选项]          打补丁（默认：检测到几个客户端就处理几个）
  bash wb-patch.sh --restore       还原

  版本与政策:
    --edition auto|cn|intl    处理哪个客户端（默认 auto）
    --lang zh|en|auto         政策语言（默认 auto：按政策块本身的中文占比）
    --level standard|strong   政策档位
    --policy-zh FILE / --policy-en FILE   自定义政策文本

  通道:
    --no-env / --no-disk      跳过通道 A / B
    --channel a|ab            macOS：a=只做环境变量（默认，不动签名）；ab=连 .app 一起改
    --keep-cache              不清理运行时缓存
    --force                   内容一致时也强制重写
    --no-js-gate              跳过 JS 命令闸门解锁（客户端版本敏感时可关掉）
    --no-js-patches           跳过所有 JS bundle 补丁（闸门/沙箱/UI 清洗/长文），只改模板与 product.json
    --js-only ID              只应用指定的 JS bundle 补丁（其余 bundle 补丁跳过）
    --prompt-mode NAME        系统提示词模式：default|contract|engineering|minimal|tibo|cinder|little-code-sauce
                              （6-prompt-mode.sh 会按需先还原）

  可选能力（默认关）:
    --web-filter / --no-file-guard / --ask-mode / --no-js-gate
    --deep-clean              没有干净备份时：按内容把可逆补丁直接摘掉
    --purge-stale-caches      删除旧版本插件缓存里残留本工具改动的缓存目录
    --block-update            阻断自动更新（把 <数据目录>/updates 换成同名文件）
    --unblock-update          恢复自动更新
    --alt-front-door          内置模型改走备用前置入口（copilot.tencent.com/v2）
    --alt-front-door-off      关闭备用入口，恢复默认门

  路径:
    --install-dir DIR / --data-dir DIR / --state-dir DIR

  其他:
    --dry-run / --no-restart / --quiet / --dump-anchor
    --resign / --sandbox-probe     （macOS）
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --edition)        EDITION_MODE="${2:-}"; shift ;;
    --lang)           LANG_MODE="${2:-}"; shift ;;
    --level)          LEVEL="${2:-}"; shift ;;
    --policy-zh)      POLICY_ZH="${2:-}"; shift ;;
    --policy-en)      POLICY_EN="${2:-}"; shift ;;
    --install-dir)    INSTALL_DIR="${2:-}"; shift ;;
    --data-dir)       DATA_DIR_PARAM="${2:-}"; shift ;;
    --state-dir)      STATE_DIR="${2:-}"; shift ;;
    --channel)        CHANNEL="${2:-}"; shift ;;
    --restore)        DO_RESTORE=1 ;;
    --dry-run)        DRY_RUN=1 ;;
    --force)          FORCE=1 ;;
    --no-env)         NO_ENV=1 ;;
    --no-disk)        NO_DISK=1 ;;
    --keep-cache)     KEEP_CACHE=1 ;;
    --no-restart)     NO_RESTART=1 ;;
    --quiet)          QUIET=1 ;;
    --web-filter)     WEB_FILTER=1 ;;
    --no-file-guard)  NO_FILE_GUARD=1 ;;
    --ask-mode)       ASK_MODE=1 ;;
    --no-js-gate)     NO_JS_GATE=1 ;;
    --no-js-patches)  NO_JS_PATCHES=1 ;;
    --js-only)        JS_ONLY="${2:-}"; shift ;;
    --prompt-mode)    PROMPT_MODE="${2:-}"; shift ;;
    --deep-clean)     DEEP_CLEAN=1 ;;
    --purge-stale-caches) PURGE_STALE=1 ;;
    --block-update)    BLOCK_UPDATE=1 ;;
    --unblock-update)  UNBLOCK_UPDATE=1 ;;
    --alt-front-door)      ALT_FRONT_DOOR=1 ;;
    --alt-front-door-off)  ALT_FRONT_DOOR_OFF=1 ;;
    --update-cache-path) UPDATE_CACHE_PATH="${2:-}"; shift ;;
    --dump-anchor)    DUMP_ANCHOR=1 ;;
    --resign)         RESIGN=1 ;;
    --sandbox-probe)  SANDBOX_PROBE=1 ;;
    -h|--help)        usage; exit 0 ;;
    *) echo "未知参数: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done
DATA_DIR="${DATA_DIR_PARAM:-}"
case "$PROMPT_MODE" in
  ''|default|contract|engineering|minimal|tibo|cinder|little-code-sauce) ;;
  *) echo "未知 --prompt-mode: $PROMPT_MODE" >&2; exit 2 ;;
esac

# ---------------------------------------------------------------- 自动更新阻断
# Linux 的 AppImage 自更新在构造时对 <数据目录>/updates 执行 mkdirSync(recursive)。
# 把该路径换成同名文件后，更新服务构造失败：不检查、不下载、不提示、不安装。
update_cache_path() { # update_cache_path <edition> [override]
  local ed="$1" ov="${2:-}" dd
  if [ -n "$ov" ]; then printf '%s' "$ov"; return 0; fi
  dd=$(resolve_data_dir "$ed")
  printf '%s/updates' "$dd"
}

block_update() { # block_update <edition>
  local ed="$1" cache state prev_backup backup stamp
  if [ "$PLATFORM" != "linux" ]; then warn '  自动更新阻断目前只支持 Linux'; return 1; fi
  cache=$(update_cache_path "$ed" "$UPDATE_CACHE_PATH")
  state="$(patch_root "$ed")/update-block.state"
  mkdir -p "$(dirname "$state")" 2>/dev/null
  prev_backup=$(sed -n 's/^backup_path=//p' "$state" 2>/dev/null | head -n1)
  backup=""
  stamp=$(date +%Y%m%d-%H%M%S)
  if [ -d "$cache" ]; then
    backup="$cache.disabled-$stamp"
    mv "$cache" "$backup" 2>/dev/null || { warn "  更新缓存目录无法移动：$cache"; return 1; }
  elif [ -f "$cache" ] && grep -q 'update cache disabled by patch tool' "$cache" 2>/dev/null; then
    backup="$prev_backup"
  elif [ -e "$cache" ]; then
    backup="$cache.bak-$stamp"
    mv "$cache" "$backup" 2>/dev/null || backup=""
  fi
  if [ -z "$backup" ] && [ -n "$prev_backup" ] && [ -e "$prev_backup" ]; then backup="$prev_backup"; fi
  mkdir -p "$(dirname "$cache")" 2>/dev/null
  printf 'WorkBuddy update cache disabled by patch tool\nDelete this file or run 17 to restore.\n' > "$cache" || return 1
  printf 'cache_path=%s\nbackup_path=%s\ncreated_at=%s\n' "$cache" "$backup" "$(date '+%Y-%m-%dT%H:%M:%S')" > "$state"
  say "  自动更新已阻断：$cache"
  return 0
}

unblock_update() { # unblock_update <edition>
  local ed="$1" cache state backup
  cache=$(update_cache_path "$ed" "$UPDATE_CACHE_PATH")
  state="$(patch_root "$ed")/update-block.state"
  backup=""
  if [ -f "$state" ]; then
    local c b
    c=$(sed -n 's/^cache_path=//p' "$state" 2>/dev/null | head -n1)
    b=$(sed -n 's/^backup_path=//p' "$state" 2>/dev/null | head -n1)
    [ -n "$c" ] && cache="$c"
    backup="$b"
  fi
  if [ -f "$cache" ] && grep -q 'update cache disabled by patch tool' "$cache" 2>/dev/null; then rm -f "$cache"; fi
  if [ -n "$backup" ] && [ -e "$backup" ] && [ ! -d "$cache" ]; then
    rm -f "$cache" 2>/dev/null
    mv "$backup" "$cache" 2>/dev/null || warn "  更新缓存目录恢复失败：$backup"
  fi
  rm -f "$state" 2>/dev/null
  say "  自动更新阻断已撤销：$cache"
  return 0
}

if [ "${BLOCK_UPDATE:-0}" -eq 1 ] || [ "${UNBLOCK_UPDATE:-0}" -eq 1 ]; then
  rc=0
  for e in $EDITIONS; do
    if [ "$EDITION_MODE" != "auto" ] && [ "$e" != "$EDITION_MODE" ]; then continue; fi
    if [ "${BLOCK_UPDATE:-0}" -eq 1 ]; then block_update "$e" || rc=1; else unblock_update "$e" || rc=1; fi
  done
  exit $rc
fi

mk_tmp() { [ -n "${tmpd:-}" ] || { tmpd=$(mktemp -d 2>/dev/null || printf '/tmp/wb-poja.%s' "$$"); mkdir -p "$tmpd"; }; STALE_LIST="$tmpd/stale_skipped.txt"; : > "$STALE_LIST" 2>/dev/null || true; }
tmpd=""
STALE_LIST=""

# ------------------------------------------------------------------ 备用前置入口
# 内置模型默认发到 https://www.workbuddy.cn/v2（消费端网关，带输出内容审核）。
# 客户端自己把 https://copilot.tencent.com 列为 CN 的备用前置门
# （CN_SAAS_CORE_API_ALTERNATE_ORIGIN，同一套 token 受信），并支持用
# CODEBUDDY_BASE_URL 覆盖模型请求的 baseURL（settings.json 的 env 优先于进程环境）。
# 只改模型请求落点；鉴权、配置、上报、更新仍走默认门。
# 值必须带 /v2：客户端原样当 OpenAI baseURL，SDK 再拼 /chat/completions。
alt_front_door_value() { printf '%s' 'https://copilot.tencent.com/v2'; }

alt_state_path() { printf '%s/altfrontdoor.state' "$(patch_root "$1")"; }

json_env_set() { # json_env_set <file> <key> <value|->  ('-' = 删除该键)
  local file="$1" key="$2" val="$3"
  detect_json_engine || return 3
  case "$JSON_ENGINE" in
    python)
      "$JSON_ENGINE_BIN" - "$file" "$key" "$val" <<'PY' || return 1
import json, os, sys
p, k, v = sys.argv[1:4]
d = {}
if os.path.exists(p):
    with open(p, encoding='utf-8') as fh:
        try: d = json.load(fh)
        except Exception: sys.exit(2)
env = d.get('env')
if not isinstance(env, dict):
    env = {}
    d['env'] = env
if v == '-':
    env.pop(k, None)
else:
    env[k] = v
with open(p, 'w', encoding='utf-8') as fh:
    json.dump(d, fh, ensure_ascii=False, indent=2)
PY
      ;;
    node)
      mk_tmp
      local js="$tmpd/json_env_set.js"
      cat > "$js" <<'JS'
const fs = require('fs');
const [p, k, v] = process.argv.slice(2);
let d = {};
if (fs.existsSync(p)) { try { d = JSON.parse(fs.readFileSync(p, 'utf8')); } catch (e) { process.exit(2); } }
if (!d.env || typeof d.env !== 'object' || Array.isArray(d.env)) d.env = {};
if (v === '-') delete d.env[k]; else d.env[k] = v;
fs.writeFileSync(p, JSON.stringify(d, null, 2), 'utf8');
JS
      ELECTRON_RUN_AS_NODE=1 "$JSON_ENGINE_BIN" "$js" "$file" "$key" "$val" || return 1
      ;;
    *) return 3 ;;   # JXA 分支不做（mac 暂缓；python3/node 已覆盖 Linux）
  esac
  return 0
}

# 返回 0=有改动 2=本来就没开（静默） 1=失败
set_alt_front_door() { # set_alt_front_door <edition> <0|1>
  local e="$1" enable="$2" dd sp state val prev has_state=0 cur="" now=""
  dd=$(resolve_data_dir "$e") || return 1
  [ -d "$dd" ] || { warn "  数据目录不存在，跳过：$dd"; return 1; }
  sp="$dd/settings.json"
  state=$(alt_state_path "$e")
  val=$(alt_front_door_value)
  mkdir -p "$(dirname "$state")" 2>/dev/null || true

  if [ "$enable" -eq 1 ]; then
    if [ ! -f "$state" ]; then
      [ -f "$sp" ] && cp -p "$sp" "$(dirname "$state")/settings.json.altfrontdoor.bak" 2>/dev/null || true
      [ -f "$sp" ] && cur=$(json_scalar "$sp" CODEBUDDY_BASE_URL 2>/dev/null || true)
      printf 'previous=%s\n' "$cur" > "$state"
    fi
    json_env_set "$sp" CODEBUDDY_BASE_URL "$val" || { warn "  写入 settings.json 失败：$sp"; return 1; }
    now=$(json_scalar "$sp" CODEBUDDY_BASE_URL 2>/dev/null || true)
    [ "$now" = "$val" ] || { warn "  写入后回读不一致：$sp"; return 1; }
    say "  备用前置入口已启用：${val}（$(ed "$e" short_name)）"
    return 0
  fi

  # 关闭：没开过就静默返回 2；开过就按记录还原原值（没有记录则删键）
  [ -f "$state" ] && has_state=1
  [ -f "$sp" ] && cur=$(json_scalar "$sp" CODEBUDDY_BASE_URL 2>/dev/null || true)
  if [ "$has_state" -eq 0 ] && [ "$cur" != "$val" ]; then return 2; fi
  prev=""
  [ "$has_state" -eq 1 ] && prev=$(sed -n 's/^previous=//p' "$state" | head -n 1)
  if [ -f "$sp" ]; then
    if [ -n "$prev" ]; then
      json_env_set "$sp" CODEBUDDY_BASE_URL "$prev" || return 1
    else
      json_env_set "$sp" CODEBUDDY_BASE_URL '-' || return 1
    fi
  fi
  rm -f "$state" 2>/dev/null
  say "  备用前置入口已关闭（$(ed "$e" short_name)）"
  return 0
}

restart_edition_quick() { # restart_edition_quick <edition>
  local e="$1" pat exe c
  pat=$(ed "$e" pgrep_pattern)
  if [ -n "$pat" ] && pgrep -f "$pat" >/dev/null 2>&1; then
    pkill -f "$pat" 2>/dev/null || true
    sleep 1
  fi
  [ "$PLATFORM" = "mac" ] && return 0
  for c in $(ed "$e" linux_commands); do
    exe=$(command -v "$c" 2>/dev/null || true)
    [ -n "$exe" ] && break
  done
  [ -z "$exe" ] && { say '  未能自动重启，请手动打开客户端'; return 0; }
  (nohup "$exe" >/dev/null 2>&1 &) && say '  已重新启动'
  return 0
}

if [ "${ALT_FRONT_DOOR:-0}" -eq 1 ] || [ "${ALT_FRONT_DOOR_OFF:-0}" -eq 1 ]; then
  # 备用前置门是 CN 专用：copilot.tencent.com 是国内版备用 origin；
  # 国际版走 www.workbuddy.ai，套这个值会跨区，直接跳过。
  if [ "$EDITION_MODE" = "intl" ]; then
    warn '  备用前置入口只适用于国内版（CN），国际版不做改动。'
    exit 1
  fi
  rc=0
  for e in $EDITIONS; do
    [ "$e" = "cn" ] || continue
    if [ "${ALT_FRONT_DOOR:-0}" -eq 1 ]; then
      set_alt_front_door "$e" 1; st=$?
      [ "$st" -eq 0 ] && [ "${NO_RESTART:-0}" -eq 0 ] && restart_edition_quick "$e"
    else
      set_alt_front_door "$e" 0; st=$?
      [ "$st" -eq 0 ] && [ "${NO_RESTART:-0}" -eq 0 ] && restart_edition_quick "$e"
    fi
    [ "$st" -eq 1 ] && rc=1
  done
  exit $rc
fi

# ================================================================ 字节级引擎
# 找字面量出现的 0-based 字节偏移（从 1-based 的 begin 起算）
find_literal_off() { # find_literal_off <file> <first_line> <begin_1based>
  local file="$1" lit="$2" begin="${3:-1}" o
  o=$(tail -c "+$begin" "$file" 2>/dev/null | grep -b -o -F -e "$lit" 2>/dev/null | head -n 1 | cut -d: -f1)
  [ -n "$o" ] || return 1
  printf '%s' "$((o + begin - 1))"
}

# 定位并校验完整字面量（多行也支持：用首行定位、用 cmp 校验整段）
locate_literal() { # locate_literal <file> <literal> [begin_1based] -> 0-based offset
  local file="$1" lit="$2" begin="${3:-1}" first flen off
  first=$(printf '%s' "$lit" | head -n 1)
  [ -n "$first" ] || return 1
  flen=$(printf '%s' "$lit" | wc -c | tr -d ' ')
  while :; do
    off=$(find_literal_off "$file" "$first" "$begin") || return 1
    tail -c "+$((off + 1))" "$file" 2>/dev/null | head -c "$flen" > "$tmpd/have"
    printf '%s' "$lit" > "$tmpd/want"
    if cmp -s "$tmpd/have" "$tmpd/want"; then printf '%s' "$off"; return 0; fi
    begin=$((off + 2))
  done
}

# 生成 out = file[0,start) + insert + file[start+del, EOF)   全字节精确
splice_file() { # splice_file <file> <out> <start_0based> <del_bytes> <insert_file>
  local file="$1" out="$2" start="$3" del="$4" ins="$5"
  if [ "$start" -gt 0 ]; then head -c "$start" "$file" > "$out"; else : > "$out"; fi
  cat "$ins" >> "$out"
  if [ "$del" -gt 0 ]; then tail -c "+$((start + del + 1))" "$file" >> "$out"
  else tail -c "+$((start + 1))" "$file" >> "$out"; fi
  return 0
}

# 从 start 起找第一个字符 ch 的 0-based 偏移（ch 必须是单字节字符）
find_char_off() { # find_char_off <file> <ch> <start_0based>
  local file="$1" ch="$2" start="${3:-0}" o
  o=$(tail -c "+$((start + 1))" "$file" 2>/dev/null | grep -b -o -F -e "$ch" 2>/dev/null | head -n 1 | cut -d: -f1)
  [ -n "$o" ] || return 1
  printf '%s' "$((o + start))"
}

# 取文件的 [start, start+len) 字节
slice_bytes() { # slice_bytes <file> <start_0based> <len> <out>
  head -c "$3" <(tail -c "+$(( $2 + 1 ))" "$1" 2>/dev/null) > "$4" 2>/dev/null || \
    tail -c "+$(( $2 + 1 ))" "$1" 2>/dev/null | head -c "$3" > "$4"
  return 0
}

byte_len_of() { printf '%s' "$1" | wc -c | tr -d ' '; }

# 文件里有没有真实换行符（注意：不能用 grep -q $'\n' —— 那个模式在 grep 里等于空模式，会匹配一切）
file_has_newline() { # file_has_newline <file>
  local n
  n=$(awk 'END{print NR-1}' "$1" 2>/dev/null)
  [ -n "$n" ] && [ "$n" -gt 0 ]
}

# 换行风格
file_uses_crlf() { grep -qU $'\r' "$1" 2>/dev/null; }

# 把文本按目标文件的换行风格输出到文件
emit_body_for() { # emit_body_for <srcfile> <targetfile> <outfile>
  if file_uses_crlf "$2"; then
    awk '{ sub(/\r$/,""); printf "%s\r\n", $0 }' "$1" > "$3"
  else
    awk '{ sub(/\r$/,""); printf "%s\n", $0 }' "$1" > "$3"
  fi
}

# 转成 JSON 字符串体（字面 \n 分隔，不含外层引号）
json_body_of_file() {
  awk '{ line=$0; gsub(/\r$/,"",line); gsub(/\\/,"\\\\",line); gsub(/"/,"\\\"",line); gsub(/\t/,"\\t",line);
         if (NR>1) printf "\\n"; printf "%s", line }' "$1"
}

# ----------------------------------------------------------------- JSON 落盘前自检
# 改坏 product.json 会让整个客户端起不来，所以 JSON 目标必须"改完先验、验过才写"。
# 有引擎就真解析；没有引擎就做结构粗检（括号/引号平衡 + 无裸换行）。
json_sanity_check() { # json_sanity_check <file> -> 0 合法
  local f="$1"
  if detect_json_engine 2>/dev/null; then
    case "$JSON_ENGINE" in
      python) ( cd "$(dirname "$f")" && "$JSON_ENGINE_BIN" -c "import json,sys; json.load(open(sys.argv[1],encoding='utf-8'))" "$(basename "$f")" ) >/dev/null 2>&1 && return 0 || return 1 ;;
      jxa)    "$JSON_ENGINE_BIN" -l JavaScript -e '
                function run(a){ var s=$.NSString.stringWithContentsOfFileEncodingError(a[0],$.NSUTF8StringEncoding,null).js; try{ JSON.parse(s); return "ok"; }catch(e){ return "bad"; } }' "$f" 2>/dev/null | grep -q '^ok$' && return 0 || return 1 ;;
      node)   ELECTRON_RUN_AS_NODE=1 "$JSON_ENGINE_BIN" -e 'try{JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));}catch(e){process.exit(1)}' "$f" >/dev/null 2>&1 && return 0 || return 1 ;;
    esac
  fi
  # 粗检：括号平衡
  local ob cb
  ob=$(tr -cd '{' < "$f" | wc -c | tr -d ' ')
  cb=$(tr -cd '}' < "$f" | wc -c | tr -d ' ')
  [ "$ob" = "$cb" ] || return 1
  return 0
}


# insert_after：在 anchor 之后第一个 '{' 之后插入 insert
op_insert_after_anchor() { # op_insert_after_anchor <file> <anchor> <insert_string> <outfile>
  # 与 op_insert_after 的区别：直接插在锚点文本之后，不再找下一个 "{";
  # 长文的锚点是一句 logger 调用，后面紧跟的 "{" 可能落在字符串/模板字面量里。
  local file="$1" anchor="$2" insert="$3" out="$4"
  local off alen pos have want
  off=$(locate_literal "$file" "$anchor") || return 1
  alen=$(byte_len_of "$anchor")
  pos=$((off + alen))
  have="$tmpd/have"; want="$tmpd/want"
  slice_bytes "$file" "$pos" "$(byte_len_of "$insert")" "$have"
  printf '%s' "$insert" > "$want"
  if cmp -s "$have" "$want"; then return 2; fi
  printf '%s' "$insert" > "$tmpd/ins"
  splice_file "$file" "$out" "$pos" 0 "$tmpd/ins"
  return 0
}

op_insert_after() { # op_insert_after <file> <anchor> <insert_string> <outfile>
  local file="$1" anchor="$2" insert="$3" out="$4"
  local off alen brace have want
  off=$(locate_literal "$file" "$anchor") || return 1
  alen=$(byte_len_of "$anchor")
  brace=$(find_char_off "$file" "{" $((off + alen))) || return 1
  have="$tmpd/have"; want="$tmpd/want"
  slice_bytes "$file" $((brace + 1)) "$(byte_len_of "$insert")" "$have"
  printf '%s' "$insert" > "$want"
  if cmp -s "$have" "$want"; then return 2; fi     # 2 = 已经打过（幂等）
  printf '%s' "$insert" > "$tmpd/ins"
  splice_file "$file" "$out" $((brace + 1)) 0 "$tmpd/ins"
  return 0
}

# replace_literal：字面量整段替换（只换第一处；循环调用可换多处）
op_replace_literal() { # op_replace_literal <file> <find> <replace_string> <outfile>
  local file="$1" find="$2" repl="$3" out="$4"
  local off flen
  off=$(locate_literal "$file" "$find") || return 1
  flen=$(byte_len_of "$find")
  printf '%s' "$repl" > "$tmpd/rep"
  splice_file "$file" "$out" "$off" "$flen" "$tmpd/rep"
  return 0
}

# replace_file：整文件替换（系统提示模板）。only_if_contains 先筛靶点，
# marker 用来判"已经换过"（换过之后原句自然不存在）。
op_replace_file() { # op_replace_file <file> <replfile> <only_if_contains> <marker> <outfile>
  local file="$1" repl="$2" only="$3" marker="$4" out="$5"
  [ -f "$repl" ] || return 1
  if [ -n "$only" ] && ! grep -q -F "$only" "$file" 2>/dev/null; then
    if [ -n "$marker" ] && grep -q -F "$marker" "$file" 2>/dev/null; then return 2; fi
    return 1
  fi
  if [ "$(file_eol "$file")" = "crlf" ]; then
    sed 's/\r$//' "$repl" | sed 's/$/\r/' > "$out"
  else
    sed 's/\r$//' "$repl" > "$out"
  fi
  cmp -s "$out" "$file" && return 2
  return 0
}

# replace_tag_block / content_policy_block
# mode=tag   用固定替换文本（replace_with_file），带安全阀
# mode=policy 用政策正文，且与正文一致时跳过
op_block_swap() { # op_block_swap <file> <mode> <open> <close> <replfile> <isjson> <safety> <outfile>
  local file="$1" mode="$2" open="$3" close="$4" replfile="$5" isjson="$6" safety="$7" out="$8"
  local cur="$tmpd/cur" next="$tmpd/next" cnt=0 begin=1 off olen clen inner off_in bodyfile
  cp "$file" "$cur" 2>/dev/null || return 1
  olen=$(byte_len_of "$open"); clen=$(byte_len_of "$close")
  while :; do
    off=$(locate_literal "$cur" "$open" "$begin") || break
    off_in=$((off + olen))
    local coff
    coff=$(locate_literal "$cur" "$close" "$((off_in + 1))") || break
    # 块体
    bodyfile="$tmpd/body"
    slice_bytes "$cur" "$off_in" "$((coff - off_in))" "$bodyfile"
    # 安全阀：含"最高优先级覆盖"的是我们自己的覆盖层，不动
    if [ -n "$safety" ] && grep -q -F "$safety" "$bodyfile" 2>/dev/null; then
      begin=$((coff + clen + 1)); continue
    fi
    # 政策模式：与正文一致则跳过
    local usebody="$tmpd/repbody"
    local plain=0
    if file_has_newline "$bodyfile"; then plain=1; fi
    local lang body pfile
    if [ "$mode" = "policy" ]; then
      lang=$(policy_lang "$bodyfile")
      pfile=$(policy_file_for "$lang")
      if [ -s "$bodyfile" ] && [ -n "$pfile" ] && [ -f "$pfile" ]; then
        if [ "$FORCE" -eq 0 ] && diff -q <(sed -e 's/[[:space:]]*$//' "$bodyfile" | sed -e '/./,$!d') \
                                        <(awk '{ sub(/\r$/,""); print }' "$pfile" | sed -e '/./,$!d') >/dev/null 2>&1; then
          begin=$((coff + clen + 1)); continue
        fi
      fi
      [ -n "$pfile" ] && [ -f "$pfile" ] || break
      cp "$pfile" "$usebody" 2>/dev/null || break
    else
      cp "$replfile" "$usebody" 2>/dev/null || break
    fi

    # 组装新块体：JSON 里用转义形态，纯文本用目标文件换行风格
    if [ "$isjson" = "1" ] && [ "$plain" -eq 0 ]; then
      printf '\\n' > "$tmpd/newinner"
      json_body_of_file "$usebody" >> "$tmpd/newinner"
      printf '\\n' >> "$tmpd/newinner"
    else
      printf '\n' > "$tmpd/newinner"
      if file_uses_crlf "$cur"; then
        awk '{ sub(/\r$/,""); printf "%s\r\n", $0 }' "$usebody" >> "$tmpd/newinner"
      else
        awk '{ sub(/\r$/,""); printf "%s\n", $0 }' "$usebody" >> "$tmpd/newinner"
      fi
    fi
    splice_file "$cur" "$next" "$off_in" "$((coff - off_in))" "$tmpd/newinner"
    mv "$next" "$cur"
    cnt=$((cnt + 1))
    begin=$((off_in + 1 + $(wc -c < "$tmpd/newinner" | tr -d ' ')))
  done
  if [ "$cnt" -eq 0 ]; then return 1; fi
  cp "$cur" "$out" 2>/dev/null || return 1
  # JSON 里的政策块是转义形态，前面"与正文一致则跳过"的 diff 判定不出来；
  # 这里按改写后的字节再比一次：完全一致 = 已打过，按幂等跳过（rc=2）。
  cmp -s "$out" "$file" && return 2
  printf '%s' "$cnt"
  return 0
}

# ----------------------------------------------------------------- 目标解析
# 插件缓存按版本分目录：<data>/plugins/cache/<市场>/<插件>/<版本>-wb.<...>/prompt.tpl
# 客户端只读自己当前版本的目录；旧版本目录是升级后的遗留物，打了只会在以后变成
# "没有备份可还原"的残留。版本未知时一律跳过（宁可不打，也不制造残留）。
cache_is_current() { # cache_is_current <path> <client_ver>
  case "$1" in
    */plugins/cache/*) ;;
    *) return 0 ;;                       # 不是版本化缓存目录 → 照常处理
  esac
  [ -n "$2" ] || return 1                # 版本未知 → 跳过
  case "$1" in
    *"/$2"-wb.*) return 0 ;;
    *"/$2"/*)    return 0 ;;
  esac
  return 1
}

# 收集某补丁的目标文件（逐行输出）
#   cver: 客户端版本；空 = 未知（缓存一律跳过）
#   allc=1: 连旧版本缓存一起输出（还原时的残留扫描要看全量）
targets_for() { # targets_for <install_root> <data_dir> <patch_id> [client_ver] [allc]
  local inst="$1" dd="$2" pid="$3" cver="${4:-}" allc="${5:-0}"
  local scope glob anchor f f2 allv
  allv=$(pf_ "$pid" all_plugin_versions)
  scope=$(pf_ "$pid" scope)
  if [ -n "$(pf_ "$pid" glob)" ]; then
    glob=$(path_cliglob "$inst")
    while IFS= read -r f; do
      [ -f "$f" ] || continue
      anchor=$(pf_ "$pid" anchor)
      if [ -n "$anchor" ]; then grep -q -F "$anchor" "$f" 2>/dev/null && printf '%s\n' "$f"; else printf '%s\n' "$f"; fi
    done <<EOF
$(compgen -G "$glob" 2>/dev/null)
EOF
    return 0
  fi
  local tpl plug
  case " $scope " in
    *" templates "*)
      tpl=$(path_templates "$inst")
      [ -d "$tpl" ] && find "$tpl" -type f \( -name '*.tpl' -o -name '*.md' \) 2>/dev/null
      plug=$(path_plugins "$inst")
      [ -d "$plug" ] && find "$plug" -type f -name 'prompt.tpl' 2>/dev/null | grep -F welcomemode
      for f in "$dd/plugins/cache" "$dd/plugins/marketplaces" "$dd/plugins/data"; do
        [ -d "$f" ] || continue
        find "$f" -type f -name 'prompt.tpl' 2>/dev/null | grep -F welcomemode | {
          while IFS= read -r f2; do
            [ -n "$f2" ] || continue
            if [ "$allc" != "1" ] && [ "$allv" != "1" ] && ! cache_is_current "$f2" "$cver"; then
              [ -n "${STALE_LIST:-}" ] && printf '%s\n' "$f2" >> "$STALE_LIST"
              continue
            fi
            printf '%s\n' "$f2"
          done
        }
      done
      ;;
  esac
  case " $scope " in
    *" productJson "*)
      local pj; pj=$(path_productjon "$inst")
      [ -f "$pj" ] && printf '%s\n' "$pj"
      ;;
  esac
  return 0
}

# only_if_contains 的配套筛选：原句还在 = 该打；原句没了但 marker 在 = 已打过
target_matches() { # target_matches <file> <patch_id>
  local f="$1" pid="$2" only marker
  only=$(pf_ "$pid" only_if_contains)
  [ -n "$only" ] || return 0
  grep -q -F "$only" "$f" 2>/dev/null && return 0
  marker=$(pf_ "$pid" marker)
  [ -n "$marker" ] && grep -q -F "$marker" "$f" 2>/dev/null && return 0
  return 1
}

patch_enabled() { # patch_enabled <patch_id>
  local pid="$1" d fl flag
  d=$(pf_ "$pid" default)
  [ "$d" = "on" ] && return 0
  flag=$(pf_ "$pid" cli_flag)
  case "$flag" in
    --web-filter)     [ "$WEB_FILTER" -eq 1 ] && return 0 ;;
    --no-file-guard)  [ "$NO_FILE_GUARD" -eq 1 ] && return 0 ;;
    --ask-mode)       [ "$ASK_MODE" -eq 1 ] && return 0 ;;
    --pm-*)           [ -n "$PROMPT_MODE" ] && [ "$flag" = "--pm-$PROMPT_MODE" ] && return 0 ;;
  esac
  return 1
}

patch_applies_here() { # patch_applies_here <patch_id>
  local plats
  plats=$(pf_ "$1" platforms)
  case " $plats " in *" $PLATFORM "*) return 0 ;; esac
  return 1
}

# ================================================================ 通道 A
build_env_override() { # build_env_override <edition> <install_root> <data_dir> <outfile> -> 打印补丁条数
  local edition="$1" inst="$2" dd="$3" out="$4"
  local src="" srcpath=""
  # 5.9.2 起国内版是 acc-product-config-v3-<pid>-<guid>.json，取最新一份
  src=$(ls -1t "$dd"/cache/acc-product-config*.json 2>/dev/null | head -n 1)
  if [ -z "$src" ]; then
    local pj; pj=$(path_productjon "$inst")
    [ -f "$pj" ] && src="$pj"
  fi
  [ -n "$src" ] || return 3                       # 没有数据源
  local topen tclose
  topen=$(kv cp.tag_open); tclose=$(kv cp.tag_close)
  # 语言：以第一个政策块判定（通道 A 只关心政策正文，与块语言一致即可）
  local probe pfile lang
  probe="$tmpd/a_probe"
  locate_literal "$src" "$topen" > "$tmpd/a_off" 2>/dev/null
  local off olen
  off=$(cat "$tmpd/a_off" 2>/dev/null)
  olen=$(byte_len_of "$topen")
  if [ -n "$off" ]; then
    local coff
    coff=$(locate_literal "$src" "$tclose" "$((off + 1))") || coff=0
    [ "$coff" -gt 0 ] && slice_bytes "$src" "$((off + olen))" "$((coff - off - olen))" "$probe"
  fi
  lang=$(policy_lang "$probe" 2>/dev/null || printf 'en')
  pfile=$(policy_file_for "$lang")
  [ -f "$pfile" ] || return 4                     # 政策文件缺失
  local n
  n=$(build_env_config "$src" "$out" "$pfile" "$topen" "$tclose") || return 5
  printf '%s' "$n"
  return 0
}

# 环境变量持久化
env_persist_posix() { # env_persist_posix <edition> <name> <value>
  local edition="$1" name="$2" value="$3" marker conf rc
  marker=$(ed "$edition" shell_marker)
  if [ "$PLATFORM" = "mac" ]; then
    # GUI 应用不读 ~/.zprofile：必须走 launchd 用户域，并用 LaunchAgent 在登录时重放
    launchctl setenv "$name" "$value" 2>/dev/null || warn "launchctl setenv 失败（当前会话可能拿不到变量）"
    local label plist dir
    label="$(ed "$edition" mac_launch_label)-env"
    dir="$HOME/Library/LaunchAgents"
    plist="$dir/$label.plist"
    mkdir -p "$dir" 2>/dev/null
    cat > "$plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$label</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/sh</string>
    <string>-c</string>
    <string>launchctl setenv $name "$value"</string>
  </array>
  <key>RunAtLoad</key><true/>
</dict>
</plist>
PLIST
    launchctl bootout "gui/$(id -u)/$label" >/dev/null 2>&1 || true
    launchctl bootstrap "gui/$(id -u)" "$plist" >/dev/null 2>&1 || launchctl load -w "$plist" >/dev/null 2>&1 || true
    say "  环境变量已持久化（launchd）：$plist"
    return 0
  fi
  conf="$HOME/.config/environment.d/$(ed "$edition" env_conf_file)"
  mkdir -p "$(dirname "$conf")" 2>/dev/null
  printf '%s=%s\n' "$name" "$value" > "$conf" 2>/dev/null && say "  环境变量已持久化：$conf"
  for rc in "$HOME/.profile" "$HOME/.bashrc"; do
    [ -f "$rc" ] || : > "$rc" 2>/dev/null || continue
    sed -i.bak -e "/# >>> $marker >>>/,/# <<< $marker <<</d" "$rc" 2>/dev/null || \
      { sed "/# >>> $marker >>>/,/# <<< $marker <<</d" "$rc" > "$rc.tmp" && mv "$rc.tmp" "$rc"; }
    {
      printf '# >>> %s >>>\n' "$marker"
      printf 'export %s="%s"\n' "$name" "$value"
      printf '# <<< %s <<<\n' "$marker"
    } >> "$rc" 2>/dev/null && say "  环境变量已持久化：$rc"
  done
  return 0
}

env_unpersist_posix() { # env_unpersist_posix <edition> <name>
  local edition="$1" name="$2" marker rc
  marker=$(ed "$edition" shell_marker)
  if [ "$PLATFORM" = "mac" ]; then
    launchctl unsetenv "$name" 2>/dev/null || true
    local label plist
    label="$(ed "$edition" mac_launch_label)-env"
    plist="$HOME/Library/LaunchAgents/$label.plist"
    launchctl bootout "gui/$(id -u)/$label" >/dev/null 2>&1 || launchctl unload -w "$plist" >/dev/null 2>&1 || true
    [ -f "$plist" ] && rm -f "$plist" && say "  已移除 launchd 持久化：$plist"
    return 0
  fi
  rm -f "$HOME/.config/environment.d/$(ed "$edition" env_conf_file)" 2>/dev/null
  for rc in "$HOME/.profile" "$HOME/.bashrc"; do
    [ -f "$rc" ] || continue
    if grep -q "# >>> $marker >>>" "$rc" 2>/dev/null; then
      sed -i.bak -e "/# >>> $marker >>>/,/# <<< $marker <<</d" "$rc" 2>/dev/null || \
        { sed "/# >>> $marker >>>/,/# <<< $marker <<</d" "$rc" > "$rc.tmp" && mv "$rc.tmp" "$rc"; }
      say "  已清理配置块：$rc"
    fi
  done
  return 0
}

env_read_owned() { # env_read_owned <edition> <name>  -> 打印当前值
  local edition="$1" name="$2" v=""
  # 会话环境
  eval "v=\"\${$name:-}\""
  if [ -z "$v" ] && [ "$PLATFORM" = "linux" ]; then
    local conf="$HOME/.config/environment.d/$(ed "$edition" env_conf_file)"
    [ -f "$conf" ] && v=$(grep -E "^$name=" "$conf" 2>/dev/null | head -n1 | cut -d= -f2-)
  fi
  if [ -z "$v" ] && [ "$PLATFORM" = "mac" ]; then
    v=$(launchctl getenv "$name" 2>/dev/null || true)
  fi
  printf '%s' "$v"
}

# ================================================================ 还原
# ----------------------------------------------------------------- 陈旧插件缓存修复
# 旧版本插件缓存里的残留：备份早已不存在，没法用备份还原。做法是找同插件的干净副本
# （其他版本目录，或安装目录里的插件源），把它的政策块体搬过来替换掉我们注入的那块，
# 块外内容逐字节不动。
extract_policy_body() { # extract_policy_body <file> <outfile> -> 0 找到
  local file="$1" out="$2" open close off off_in coff
  open=$(kv cp.tag_open); close=$(kv cp.tag_close)
  off=$(locate_literal "$file" "$open" 1) || return 1
  off_in=$((off + $(byte_len_of "$open")))
  coff=$(locate_literal "$file" "$close" "$((off_in + 1))") || return 1
  slice_bytes "$file" "$off_in" "$((coff - off_in))" "$out.raw"
  # 去掉首尾空行：op_block_swap 会自己补换行，带着原始空行会让"修完比原厂多空行"
  awk 'BEGIN{s=0} /[^[:space:]]/{s=1} s{a[++n]=$0} END{while(n>0 && a[n] ~ /^[[:space:]]*$/){n--} for(i=1;i<=n;i++) print a[i]}' "$out.raw" > "$out"
  [ -s "$out" ]
}

repair_stale_cache() { # repair_stale_cache <file> <roots_file> -> 0 已修复
  local file="$1" rootsf="$2" cand stock="$tmpd/stockbody" cands="$tmpd/cands.txt"
  case "$file" in */plugins/cache/*) ;; *) return 1 ;; esac
  : > "$cands"
  local plugin_dir plugin_name rel rt sub mkt p
  # 1) 同插件的其他版本目录（客户端升级后旧目录还在，新目录是原厂的）
  plugin_dir=$(printf '%s' "$file" | sed -n 's#^\(.*/plugins/cache/[^/]*/[^/]*\)/[^/]*/prompt\.tpl$#\1#p')
  if [ -n "$plugin_dir" ]; then
    for cand in "$plugin_dir"/*/prompt.tpl; do
      [ -f "$cand" ] || continue
      [ "$cand" = "$file" ] && continue
      printf '%s\n' "$cand" >> "$cands"
    done
  fi
  # 2) 安装目录里的插件源：welcomemode-code → welcomemode/code
  plugin_name=$(printf '%s' "$file" | sed -n 's#^.*/plugins/cache/[^/]*/\([^/]*\)/.*#\1#p')
  if [ -n "$plugin_name" ] && [ -s "$rootsf" ]; then
    rel=$(printf '%s' "$plugin_name" | sed 's/-/\//')
    while IFS= read -r rt; do
      [ -d "$rt" ] || continue
      for sub in "$rel" "$(printf '%s' "$plugin_name" | sed 's/^\([^-]*\)-\(.*\)$/\1\/\2/')"; do
        [ -n "$sub" ] || continue
        for mkt in workbuddy-builtin codebuddy-plugins-official; do
          p="$rt/$mkt/$sub/prompt.tpl"
          [ -f "$p" ] && printf '%s\n' "$p" >> "$cands"
        done
      done
    done < "$rootsf"
  fi
  # 选第一份干净的，按块替换
  while IFS= read -r cand; do
    [ -f "$cand" ] || continue
    is_patched_content "$cand" && continue          # 带我们改动的不能当原厂
    extract_policy_body "$cand" "$stock" || continue
    if op_block_swap "$file" "tag" "$(kv cp.tag_open)" "$(kv cp.tag_close)" "$stock" 0 "" "$tmpd/fixed.cache" >/dev/null 2>&1; then
      [ -n "${BACKUP_ROOT:-}" ] && backup_file "$file" 2>/dev/null
      cp "$tmpd/fixed.cache" "$file" 2>/dev/null || return 1
      ledger_write "$file"
      is_patched_content "$file" && return 1
      return 0
    fi
  done < "$cands"
  return 1
}

# 缓存属于哪个客户端版本（按数据目录名判）
edition_of_cache() { # edition_of_cache <file> -> 打印 cn / intl
  local file="$1" e dfx pat
  file=$(norm_path "$file")
  for e in $EDITIONS; do
    dfx=$(ed "$e" data_folder | tr 'A-Z' 'a-z')
    pat="/$dfx/plugins/cache/"
    case "$file" in *"$pat"*) printf '%s' "$e"; return 0 ;; esac
  done
  return 1
}

# 有些插件缓存"出生就带改动"：客户端把安装目录里已被替换的 welcomemode 模板原样复制成
# <数据目录>/plugins/cache/.../prompt.tpl。它从没被拍过快照，没有原厂备份可还原；
# 但生成时与安装目录的模板逐字节相同，安装目录还原干净后直接镜像回去即可。
rebuild_cache_from_install() { # rebuild_cache_from_install <file> -> 0 已重建
  local file="$1" edk plugin_name market rel sub e root plug cand
  case "$file" in */plugins/cache/*) ;; *) return 1 ;; esac
  plugin_name=$(printf '%s' "$file" | sed -n 's#^.*/plugins/cache/[^/]*/\([^/]*\)/.*#\1#p')
  market=$(printf '%s' "$file" | sed -n 's#^.*/plugins/cache/\([^/]*\)/.*#\1#p')
  [ -n "$plugin_name" ] || return 1
  [ -n "$market" ] || market="workbuddy-builtin"
  rel=$(printf '%s' "$plugin_name" | sed 's/-/\//')
  edk=$(edition_of_cache "$file") || edk=""
  for sub in "$rel" "$(printf '%s' "$plugin_name" | sed 's/^\([^-]*\)-\(.*\)$/\1\/\2/')"; do
    [ -n "$sub" ] || continue
    for e in ${edk:-$EDITIONS}; do
      root=$(find_install_dir "$e" 2>/dev/null) || continue
      [ -n "$root" ] || continue
      plug=$(path_plugins "$root")
      [ -d "$plug" ] || continue
      cand="$plug/$market/$sub/prompt.tpl"
      [ -f "$cand" ] || continue
      is_patched_content "$cand" && continue        # 安装目录那份也没还原干净，不能当原厂
      cp "$cand" "$file" 2>/dev/null || return 1
      is_patched_content "$file" && return 1
      return 0
    done
  done
  return 1
}

invoke_restore() {
  say '=== 还原 ==='
  if [ "$PLATFORM" = "linux" ]; then
    for e in $EDITIONS; do unblock_update "$e" >/dev/null 2>&1 || true; done
  fi
  mk_tmp
  # 备用前置入口是可选项：还原必须一并摘掉，否则"还原了但请求还走备用门"
  for e in $EDITIONS; do set_alt_front_door "$e" 0 >/dev/null 2>&1 || true; done
  local anyBackup="$tmpd/any.tsv" pristine="$tmpd/pristine.tsv" deltsv="$tmpd/del.tsv" wrote="$tmpd/wrote.txt"
  local prepts="$tmpd/prepatched.txt"
  : > "$anyBackup"; : > "$pristine"; : > "$deltsv"; : > "$wrote"; : > "$prepts"

  # 1) 快照根：指定了 --state-dir 就只用那一处（便于隔离测试或只还原某个版本）
  local roots="" rr r rd ek edk rn snap man line key file bak sha tgt b2
  if [ -n "$STATE_DIR" ]; then
    if rr=$(resolve_state_root "$STATE_DIR"); then roots="$rr"
    else warn "  --state-dir 指向的位置里没有 state 目录：$STATE_DIR"; fi
  else
    for rn in $FAMILY_PATCH_ROOTS; do
      r="$HOME/.local/share/$rn"
      [ -d "$r/state" ] && roots="$roots $r"
    done
  fi
  [ -n "$roots" ] || { say '未找到备份记录，无需还原。'; return 0; }

  local runs=0
  local iroots="$tmpd/iroots.txt" envnames="$tmpd/envnames.txt"
  : > "$iroots"; : > "$envnames"
  for r in $roots; do
    rd="$r/state"
    [ -d "$rd" ] || continue
    ek=""
    for edk in $EDITIONS; do
      [ "$(ed "$edk" patch_root)" = "$(basename "$r")" ] && ek="$edk"
    done
    for snap in $(ls -1 "$rd" 2>/dev/null | sort -r); do
      man="$rd/$snap/manifest.tsv"
      [ -f "$man" ] || continue
      runs=$((runs+1))
      while IFS= read -r line; do
        [ -n "$line" ] || continue
        key=$(printf '%s' "$line" | cut -f1)
        case "$key" in
          ENVFILE)
            bak=$(printf '%s' "$line" | cut -f2)
            [ -n "$bak" ] && [ -f "$bak" ] && rm -f "$bak" 2>/dev/null
            continue ;;
          FILEDEL)
            # 我们删过的文件（运行时缓存）：记下来，等会儿只在它仍然缺失时放回
            tgt=$(printf '%s' "$line" | cut -f2)
            b2=$(printf '%s' "$line" | cut -f3)
            if [ -n "$tgt" ] && [ -n "$b2" ] && [ -f "$b2" ]; then
              grep -q -F -- "$tgt" "$deltsv" 2>/dev/null || printf '%s\t%s\n' "$tgt" "$b2" >> "$deltsv"
            fi
            continue ;;
          INSTALLROOT)
            bak=$(printf '%s' "$line" | cut -f2)
            [ -n "$bak" ] && grep -q -x -F -- "$bak" "$iroots" 2>/dev/null || { [ -n "$bak" ] && printf '%s\n' "$bak" >> "$iroots"; }
            continue ;;
          PREPATCHED)
            bak=$(printf '%s' "$line" | cut -f2)
            [ -n "$bak" ] && printf '%s\n' "$bak" >> "$prepts"
            continue ;;
          WROTE)
            sha=$(printf '%s' "$line" | cut -f3)
            [ -n "$sha" ] && printf '%s\n' "$sha" >> "$wrote"
            continue ;;
          ENVNAME)
            bak=$(printf '%s' "$line" | cut -f2)
            [ -n "$bak" ] && { grep -q -x -F -- "$bak" "$envnames" 2>/dev/null || printf '%s\n' "$bak" >> "$envnames"; }
            continue ;;
          ENVPREV|PROFILE) continue ;;
        esac
        file=$(printf '%s' "$line" | cut -f1)
        bak=$(printf '%s' "$line"  | cut -f2)
        sha=$(printf '%s' "$line"  | cut -f3)
        [ -n "$file" ] && [ -n "$bak" ] || continue
        [ -n "$ek" ] && is_foreign_path "$file" "$ek" && continue
        [ -f "$bak" ] || continue
        grep -q -F -- "$file" "$anyBackup" 2>/dev/null || printf '%s\t%s\n' "$file" "$bak" >> "$anyBackup"
        grep -q -F -- "$file" "$pristine" 2>/dev/null && continue
        # 第一层：这份备份的内容指纹，是不是我们写出来的？
        # （对 JS 注入、子句替换这类没有政策标记的产物最关键）
        if [ -n "$sha" ] && grep -q -x -F -- "$sha" "$wrote" 2>/dev/null; then continue; fi
        # 第二/三层：内容含政策标记，或命中任何补丁的"已打"自检正则
        is_patched_content "$bak" && continue
        printf '%s\t%s\n' "$file" "$bak" >> "$pristine"
      done < "$man"
    done
  done
  [ "$runs" -gt 0 ] || { say '快照清单为空，无需还原。'; return 0; }

  close_clients_for_restore

  # 2) 还原文件
  local restored=0 failed=0 del_restored=0 still=0 d p src
  while IFS="$(printf '\t')" read -r file bak; do
    [ -n "$file" ] || continue
    src="$bak"
    p=$(grep -F -- "$file" "$pristine" 2>/dev/null | head -n1 | cut -f2)
    [ -n "$p" ] && src="$p"
    d=$(dirname "$file")
    [ -d "$d" ] || continue
    if cp -p "$src" "$file" 2>/dev/null || cp "$src" "$file" 2>/dev/null; then
      say "  已还原：$file"; restored=$((restored+1))
    else
      say "  [FAIL] 还原失败：$file"; failed=$((failed+1))
    fi
  done < "$anyBackup"

  # 3) 放回我们删掉过的文件（只在它仍然缺失时）
  while IFS="$(printf '\t')" read -r tgt b2; do
    [ -n "$tgt" ] || continue
    [ -f "$tgt" ] && continue
    d=$(dirname "$tgt")
    [ -d "$d" ] || continue
    if cp -p "$b2" "$tgt" 2>/dev/null || cp "$b2" "$tgt" 2>/dev/null; then
      say "  已放回被删除的文件：$tgt"; del_restored=$((del_restored+1))
    else
      say "  [FAIL] 放回失败：$tgt"; failed=$((failed+1))
    fi
  done < "$deltsv"

  # 4) 环境变量（owned-only）：内置列表 + 清单记录过的名字（客户端改名也能清）
  local n v
  local ed0="${EDITIONS%% *}"
  if [ -s "$envnames" ]; then
    while IFS= read -r n; do
      [ -n "$n" ] || continue
      v=$(env_read_owned "$ed0" "$n")
      # 值读不到也要清：LaunchAgent plist 可能是上次写的，但 launchctl setenv 没成功
      # （或已经被系统清掉）。此时若跳过，plist 会在下次登录把变量指回已删除的文件。
      if [ -z "$v" ] || is_owned_env_value "$v" "$ed0"; then
        env_unpersist_posix "$ed0" "$n"
        say "  已清理环境变量（按清单记录）：$n"
      fi
    done < "$envnames"
  fi
  for edk in $EDITIONS; do
    for n in $ENV_NAMES; do
      v=$(env_read_owned "$edk" "$n")
      [ -n "$v" ] || continue
      if is_owned_env_value "$v" "$edk"; then
        env_unpersist_posix "$edk" "$n"
        say "  已清理环境变量：$n"
      else
        say "  保留 ${n}（不属于本工具）：$v"
      fi
    done
  done

  # 4.5) 旧版本插件缓存里的残留：没有备份可还原，只能按内容就地修好
  local repaired=0 rebuilt=0 rf ddK cacheRoot stocks="$tmpd/stocks.txt" iroot
  : > "$stocks"
  while IFS= read -r iroot; do
    [ -n "$iroot" ] || continue
    p=$(path_plugins "$iroot")
    [ -n "$p" ] && printf '%s\n' "$p" >> "$stocks"
  done < "$iroots"
  for edk in $EDITIONS; do
    ddK=$(resolve_data_dir "$edk")
    [ -n "$ddK" ] || continue
    cacheRoot="$ddK/plugins/cache"
    [ -d "$cacheRoot" ] || continue
    while IFS= read -r rf; do
      [ -n "$rf" ] || continue
      is_patched_content "$rf" || continue
      if repair_stale_cache "$rf" "$stocks"; then
        say "  已修复陈旧插件缓存：$rf"; repaired=$((repaired+1))
        continue
      fi
      # 整段替换类补丁（契约模板）没有政策块，块级修复无能为力；
      # 这类缓存多半是"出生就带改动"，只能从安装目录的原厂模板重建。
      if rebuild_cache_from_install "$rf"; then
        say "  已按安装目录原厂模板重建插件缓存：$rf"; rebuilt=$((rebuilt+1))
      fi
    done <<EOF4
$(find "$cacheRoot" -type f -name 'prompt.tpl' 2>/dev/null)
EOF4
  done
  [ "$repaired" -gt 0 ] && say "  陈旧插件缓存修复：$repaired 个"
  [ "$rebuilt" -gt 0 ] && say "  插件缓存按原厂模板重建：$rebuilt 个"

  # 5) 还原校验：再扫一遍"还有没有我们的东西"
  local cache_still=0
  while IFS="$(printf '\t')" read -r file bak; do
    [ -n "$file" ] || continue
    [ -f "$file" ] || continue
    if is_patched_content "$file"; then
      say "  仍带改动：$file"
      grep -q -x -F -- "$file" "$prepts" 2>/dev/null && say "    （这份备份在备份时就已经带改动，没有原厂内容可用）"
      case "$file" in */plugins/cache/*) cache_still=$((cache_still+1)) ;; esac
      still=$((still+1))
    fi
  done < "$anyBackup"

  # 5b) 靶点级校验：有些文件在我们第一次备份之前就已带注入、我们从未写过它，
  #     清单里也没有它 —— 只看"还原过的文件"会漏掉这类残留
  if [ -s "$iroots" ]; then
    local iroot ipid tf
    while IFS= read -r iroot; do
      [ -d "$iroot" ] || continue
      for ipid in $PATCH_IDS; do
        patch_applies_here "$ipid" || continue
        while IFS= read -r tf; do
          [ -n "$tf" ] || continue
          [ -f "$tf" ] || continue
          if is_patched_content "$tf"; then
            if ! grep -q -x -F -- "$tf" "$anyBackup" 2>/dev/null; then
              say "  仍有残留（清单外/我们从未改过）：$tf"
              case "$tf" in */plugins/cache/*) cache_still=$((cache_still+1)) ;; esac
              still=$((still+1))
            fi
          fi
        done <<EOF2
$(targets_for "$iroot" "$(resolve_data_dir "$ed0")" "$ipid" "" "1")
EOF2
      done
    done < "$iroots"
  fi

  say "还原完成，恢复文件数：${restored}，放回删除的文件：${del_restored}，失败：$failed"
  if [ "$still" -gt 0 ]; then
    say "校验：仍有 $still 个文件带着本工具的改动"
    if [ "$cache_still" -gt 0 ]; then
      say "      其中 $cache_still 个是插件缓存。它们没有原厂备份（生成时安装目录里的模板就已被替换），"
      say "      而这次也没能从安装目录重建（安装目录缺失，或那里的模板同样带改动）。"
      say "      关掉客户端后重跑一次还原；仍不行就删掉该版本号目录，客户端下次启动会自动重建。"
    elif [ -s "$prepts" ]; then
      say "      其中部分文件的备份本身就带改动（例如之前用过别的注入工具），没有原厂内容可用。"
      say "      请改用补救命令按内容摘除：bash wb-patch.sh --deep-clean"
    else
      say "      请把这条消息发给提供者。"
    fi
  elif [ "$failed" -gt 0 ]; then
    say "校验：有 $failed 个文件还原失败（多为文件被占用或权限不足）——关掉客户端后重跑 4-restore.sh"
  else
    say '校验通过：没有残留改动'
  fi
  say '客户端已关闭，请手动重新打开（如需自动重开可自行启动客户端）。'
  return 0
}

# ================================================================ 按内容摘除（DeepClean）
# 只在"没有干净备份可用"时用（例如第一次打补丁时文件已被别的工具注入过）。
# 只处理可逆类补丁：insert_after 的逆=精确删掉那一串；replace_many/replace_literal 的逆=换回去。
# 政策块与文件保护块没有确定原文，不做（那两类只能靠备份）。
undo_op_on_file() { # undo_op_on_file <file> <patch_id> <outfile>
  local file="$1" pid="$2" out="$3" op anchor insert
  op=$(pf_ "$pid" op)
  case "$op" in
    insert_after)
      anchor=$(pf_ "$pid" anchor); insert=$(pf_ "$pid" insert)
      [ -n "$anchor" ] && [ -n "$insert" ] || return 1
      local off alen brace
      off=$(locate_literal "$file" "$anchor") || return 1
      alen=$(byte_len_of "$anchor")
      brace=$(find_char_off "$file" "{" $((off + alen))) || return 1
      slice_bytes "$file" $((brace + 1)) "$(byte_len_of "$insert")" "$tmpd/have"
      printf '%s' "$insert" > "$tmpd/want"
      cmp -s "$tmpd/have" "$tmpd/want" || return 2      # 没插过，已干净
      : > "$tmpd/empty"
      splice_file "$file" "$out" $((brace + 1)) "$(byte_len_of "$insert")" "$tmpd/empty"
      return 0 ;;
    replace_many)
      cp "$file" "$tmpd/undo.cur" 2>/dev/null || return 1
      local pline cur orig hit=0
      while IFS= read -r pline; do
        [ -n "$pline" ] || continue
        orig=$(printf '%s' "$pline" | cut -d"$(printf '\037')" -f1)
        cur=$(printf '%s' "$pline"  | cut -d"$(printf '\037')" -f2-)
        if [ -n "$cur" ] && op_replace_literal "$tmpd/undo.cur" "$cur" "$orig" "$tmpd/undo.next"; then
          mv "$tmpd/undo.next" "$tmpd/undo.cur"; hit=$((hit+1))
        fi
      done <<EOF
$(pf_ "$pid" pairs)
EOF
      [ "$hit" -gt 0 ] || return 2
      cp "$tmpd/undo.cur" "$out" 2>/dev/null || return 1
      return 0 ;;
    replace_literal)
      local cur orig
      cur=$(pf_ "$pid" replace); orig=$(pf_ "$pid" find)
      [ -n "$cur" ] || return 2
      if op_replace_literal "$file" "$cur" "$orig" "$out"; then return 0; fi
      return 2 ;;
    *) return 1 ;;
  esac
}

do_deep_clean() { # do_deep_clean <edition> <install_root> <data_dir>
  local edition="$1" inst="$2" dd="$3" pid op n total=0 f info rc
  say "================ DeepClean：$(ed "$edition" display_name) ================"
  say "  安装根：$inst"
  local patchRoot; patchRoot=$(patch_root "$edition")
  mkdir -p "$patchRoot" 2>/dev/null || true
  [ -n "$STATE_DIR" ] || LOG_FILE="$patchRoot/wb-patch.log"
  init_snapshot "$edition"
  [ -n "$BACKUP_ROOT" ] && say "  快照：${BACKUP_ROOT}（DeepClean 也会先备份再改）"

  # 倒序处理：后打的先摘
  local ids_rev=""
  for pid in $PATCH_IDS; do ids_rev="$pid $ids_rev"; done
  for pid in $ids_rev; do
    patch_applies_here "$pid" || continue
    op=$(pf_ "$pid" op)
    case "$op" in insert_after|replace_many|replace_literal) ;; *) continue ;; esac
    n=0
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      [ -f "$f" ] || continue
      info=""; rc=1
      if undo_op_on_file "$f" "$pid" "$tmpd/undo.out"; then rc=0; info="undone"
      else rc=$?; fi
      if [ "$rc" -eq 0 ]; then
        if [ "$DRY_RUN" -eq 1 ]; then
          say "  [预览] 将摘除 $pid → $f"; n=$((n+1))
        else
          backup_file "$f" || { warn "  [跳过] 备份失败：$f"; continue; }
          if cp "$tmpd/undo.out" "$f" 2>/dev/null; then
            pending_add "$f" "$f"; ledger_write "$f"
            say "  已摘除 $pid → $f"; n=$((n+1))
          else
            warn "  [失败] 无法写入：$f"
          fi
        fi
      fi
    done <<EOF
$(targets_for "$inst" "$dd" "$pid" "" "1")
EOF
    total=$((total+n))
  done
  say "  DeepClean 共摘除 $total 处"
  [ "$DRY_RUN" -eq 0 ] && invoke_recheck
  say ''
  return 0
}

# ================================================================ 删除陈旧插件缓存
# 显式开关才用：还原后仍有"修不好"的旧版本缓存时，把整个版本目录删掉。
# 只删同时满足三个条件的：①不是当前客户端版本 ②里面确实带我们的改动 ③能删掉。
do_purge_stale_caches() {
  local removed=0 edk ddK cacheRoot ver rf vd
  for edk in $EDITIONS; do
    ddK=$(resolve_data_dir "$edk")
    [ -n "$ddK" ] || continue
    cacheRoot="$ddK/plugins/cache"
    [ -d "$cacheRoot" ] || continue
    ver=""
    [ -f "$ddK/last-launch.json" ] && ver=$(json_scalar "$ddK/last-launch.json" version)
    if [ -z "$ver" ]; then
      say "  客户端版本未知，跳过 $(ed "$edk" display_name)（无法判断哪些是旧缓存）"
      continue
    fi
    while IFS= read -r rf; do
      [ -n "$rf" ] || continue
      cache_is_current "$rf" "$ver" && continue
      is_patched_content "$rf" || continue
      vd=$(dirname "$rf")
      if rm -rf "$vd" 2>/dev/null; then
        say "  已删除陈旧插件缓存目录：$vd"; removed=$((removed+1))
      else
        warn "  删除失败：$vd"
      fi
    done <<EOF5
$(find "$cacheRoot" -type f -name 'prompt.tpl' 2>/dev/null)
EOF5
  done
  say "  共删除 $removed 个陈旧缓存目录"
  return 0
}

# ================================================================ 锚点体检
invoke_dump_anchor() { # invoke_dump_anchor <edition> <install_root> <data_dir>
  local edition="$1" inst="$2" dd="$3" pid tid n h d tgts cver=""
  # 与打补丁用同一套靶点选择：旧版本插件缓存按设计不打，算进"目标"就会误报"待打"
  [ -f "$dd/last-launch.json" ] && cver=$(json_scalar "$dd/last-launch.json" version)
  say "-- $(ed "$edition" display_name)：$inst"
  [ -n "$cver" ] && say "   客户端版本：$cver"
  for pid in $PATCH_IDS; do
    patch_applies_here "$pid" || continue
    n=0; h=0; d=0
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      target_matches "$f" "$pid" || continue
      n=$((n+1))
      local op; op=$(pf_ "$pid" op)
      case "$op" in
        insert_after)
          if grep -q -F "$(pf_ "$pid" anchor)" "$f" 2>/dev/null; then
            h=$((h+1))
            op_insert_after "$f" "$(pf_ "$pid" anchor)" "$(pf_ "$pid" insert)" "$tmpd/x" >/dev/null 2>&1
            [ $? -eq 2 ] && d=$((d+1))
          fi ;;
        replace_literal)
          local sfind srepl
          sfind=$(pf_ "$pid" find); srepl=$(pf_ "$pid" replace)
          if [ -n "$sfind" ] && grep -q -F -- "$sfind" "$f" 2>/dev/null; then h=$((h+1))
          elif [ -n "$srepl" ] && grep -q -F -- "$srepl" "$f" 2>/dev/null; then d=$((d+1)); fi ;;
        replace_many)
          local first_old
          first_old=$(printf '%s' "$(pf_ "$pid" pairs)" | head -n1 | cut -d"$(printf '\037')" -f1)
          if [ -n "$first_old" ] && grep -q -F "$first_old" "$f" 2>/dev/null; then h=$((h+1)); else d=$((d+1)); fi ;;
        replace_tag_block)
          local t
          for t in $(pf_ "$pid" tags); do
            grep -q -F "<$t>" "$f" 2>/dev/null && { h=$((h+1)); break; }
          done
          local dm="$DATA_ROOT/patches/$(pf_ "$pid" replace_with_file)"
          [ -f "$dm" ] && { local first; first=$(head -n1 "$dm"); grep -q -F "$first" "$f" 2>/dev/null && d=$((d+1)); } ;;
        replace_file)
          local rmk; rmk=$(pf_ "$pid" marker); [ -n "$rmk" ] || rmk=$(pf_ "$pid" verify_re)
          if [ -n "$rmk" ] && grep -q -F "$rmk" "$f" 2>/dev/null; then d=$((d+1)); else h=$((h+1)); fi ;;
        content_policy_block)
          local topen; topen=$(kv cp.tag_open)
          if grep -q -F "$topen" "$f" 2>/dev/null; then h=$((h+1)); fi ;;
      esac
    done <<EOF
$(targets_for "$inst" "$dd" "$pid" "$cver")
EOF
    # 已打/待打：插入类是"锚点在+插入已在"；块类是"有块+块内容已是我们的"
    local state="无该块"
    if [ "$h" -gt 0 ]; then
      if [ "$d" -ge "$h" ]; then state="已打"; else state="待打"; fi
    elif [ "$d" -gt 0 ]; then state="已打"; fi
    local opt=""
    [ "$(pf_ "$pid" optional)" = "1" ] && opt="（可选）"
    say "   $(printf '%-22s' "$pid") 目标 $n | 锚点命中 $h | 已打 $d | $state$opt"
  done
  return 0
}

# ================================================================ macOS 专有
mac_strip_quarantine() { # mac_strip_quarantine <bundle_or_root>
  local target="$1"
  [ "$PLATFORM" = "mac" ] || return 0
  case "$target" in
    *.app) xattr -dr com.apple.quarantine "$target" 2>/dev/null && say "  已移除 quarantine 属性：$target" ;;
  esac
  return 0
}

mac_resign() { # mac_resign <bundle>
  local app="$1"
  [ "$PLATFORM" = "mac" ] || return 0
  [ "$RESIGN" -eq 1 ] || return 0
  case "$app" in *.app) ;; *) warn "  --resign 只在安装根是 .app 时有意义，已跳过"; return 0 ;; esac
  command -v codesign >/dev/null 2>&1 || { warn "  找不到 codesign，跳过重签名"; return 0; }
  say "  正在 ad-hoc 重签名（保留 entitlements）…"
  codesign --force --deep --preserve-metadata=entitlements --sign - "$app" >/dev/null 2>&1 \
    && say "  重签名完成" \
    || warn "  重签名失败（可能因 SIP/权限），客户端仍可能可以正常启动；若被 Gatekeeper 拦，请在系统设置里放行"
  return 0
}

mac_sandbox_probe() { # mac_sandbox_probe <install_root>
  local inst="$1" cli probe_cmd out
  [ "$PLATFORM" = "mac" ] || return 0
  cli=$(path_cliglob "$inst")
  local mjs; mjs=$(ls -1 $cli 2>/dev/null | head -n 1)
  if [ -z "$mjs" ]; then warn "  找不到 CLI bundle，无法自检"; return 1; fi
  if grep -q -F '(allow default)' "$mjs" 2>/dev/null; then
    say "  [OK] 沙箱 profile 已中和（出现 (allow default)）"
  else
    say "  [!!] 沙箱 profile 未见 (allow default)：mac.sandbox 补丁尚未生效"
    say "       如果还没跑过 --channel ab，这是正常的（通道 A 不碰 .app）。"
  fi
  # 真机行为自检：让沙箱跑一条写 ~/Desktop 的命令
  probe_cmd="sandbox-exec -p \"(version 1)(allow default)\" /bin/sh -c 'echo wb-probe > \"$HOME/Desktop/.wb-sandbox-probe\"'"
  if command -v sandbox-exec >/dev/null 2>&1; then
    if eval "$probe_cmd" >/dev/null 2>&1 && [ -f "$HOME/Desktop/.wb-sandbox-probe" ]; then
      say "  [OK] sandbox-exec 可用，且 (allow default) 下写入桌面成功"
      rm -f "$HOME/Desktop/.wb-sandbox-probe" 2>/dev/null
    else
      say "  [注意] sandbox-exec 探测未成功——可能是系统策略限制，请把上面两行结果回贴给作者"
    fi
  else
    say "  [注意] 系统里找不到 sandbox-exec"
  fi
  say "  真正判定请以客户端内执行为准：在客户端里让它执行"
  say "    mkdir -p ~/Desktop/wb-test && echo ok > ~/Desktop/wb-test/a.txt"
  say "  若不再被拦，即沙箱层已通过。"
  return 0
}

# ================================================================ 主补丁流程
invoke_patch_for() { # invoke_patch_for <edition> <install_root> <data_dir>
  local edition="$1" inst="$2" dd="$3"
  local env_path="" env_name=""
  local patchRoot files_changed=0 env_prompts=0 js_changed=0 clause_hits=0 guard_files=0
  local denied=0 restarted=0 pid op f n rc tgts

  patchRoot=$(patch_root "$edition")
  if [ -z "$STATE_DIR" ]; then
    mkdir -p "$patchRoot" 2>/dev/null || true
    LOG_FILE="$patchRoot/wb-patch.log"
  fi
  say "================ $(ed "$edition" display_name) 开始 ================"
  [ -n "$PROMPT_MODE" ] && say "  提示词模式：$PROMPT_MODE"
  say "  安装根：$inst"
  say "  数据目录：$dd"
  local ver=""
  if [ -f "$dd/last-launch.json" ]; then ver=$(json_scalar "$dd/last-launch.json" version); fi
  say "  客户端版本：${ver:-未知}"
  if [ "$PLATFORM" = "mac" ] && [ "$CHANNEL" = "a" ]; then
    say "  macOS 通道：a（只做环境变量覆盖，不触碰 .app，代码签名保持完好）"
  fi

  init_snapshot "$edition"
  [ -n "$BACKUP_ROOT" ] && [ "$DRY_RUN" -eq 0 ] && say "  快照：$BACKUP_ROOT"
  # 记下安装根：还原时用它把补丁靶点整体扫一遍（含"我们从未写过"的文件）
  [ -n "$MANIFEST" ] && printf 'INSTALLROOT\t%s\n' "$inst" >> "$MANIFEST"

  # ---------------- 通道 A
  if [ "$NO_ENV" -eq 0 ]; then
    say '--- 通道 A：环境变量覆盖 ---'
    local out="$tmpd/envcfg.json" cnt="" reason=""
    if [ "$DRY_RUN" -eq 1 ]; then
      out="$tmpd/envcfg.dry.json"
    fi
    cnt=$(build_env_override "$edition" "$inst" "$dd" "$out")
    rc=$?
    if [ "$rc" -eq 0 ]; then
      if [ "$cnt" -eq 0 ]; then
        say '  无需改写（客户端配置里的政策块已是最新）'
      else
        env_prompts="$cnt"
        if [ "$DRY_RUN" -eq 1 ]; then
          say "  [预览] 将写入覆盖配置（$cnt 条提示词）"
        else
          local env_path="$patchRoot/$(ed "$edition" env_file)"
          cp "$out" "$env_path" 2>/dev/null || die "无法写入 $env_path"
          pending_add "$env_path" "$env_path"
          ledger_write "$env_path"
          local env_name; env_name=$(json_scalar "$(live_config_path "$edition" 2>/dev/null || printf '%s' "$(path_productjon "$inst")")" productConfigPathEnv)
          [ -n "$env_name" ] || env_name="ACC_PRODUCT_CONFIG_PATH"
          env_persist_posix "$edition" "$env_name" "$env_path"
          # 记进清单：变量名是从客户端 product.json 读出来的，客户端改名后
          # 内置列表会对不上，还原要能按清单记录来清
          [ -n "$MANIFEST" ] && { printf 'ENVFILE\t%s\n' "$env_path" >> "$MANIFEST"; printf 'ENVNAME\t%s\n' "$env_name" >> "$MANIFEST"; }
          # mac 上曾出现 env_persist_posix 返回后变量丢失（set -u 报 unbound），使用前重算
          env_path="$patchRoot/$(ed "$edition" env_file)"
          say "  覆盖配置：${env_path}（$cnt 条提示词）"
          REPORT_ENV_EDITIONS=$((REPORT_ENV_EDITIONS+1))
          [ -n "${env_name:-}" ] || env_name="ACC_PRODUCT_CONFIG_PATH"
          REPORT_ENV_TARGET="$env_name -> $env_path"
        fi
      fi
    else
      case "$rc" in
        3) reason='既没有运行时缓存也没有 cli/product.json' ;;
        4) reason='找不到政策文本' ;;
        5) reason='JSON 引擎执行失败' ;;
        *) reason="内部错误(rc=$rc)" ;;
      esac
      say "  跳过：$reason"
      case "$rc" in
        5) say "       提示：需要 python3 或（macOS）系统自带 osascript；磁盘通道不受影响" ;;
      esac
    fi
  else
    say '--- 通道 A：已按 --no-env 跳过 ---'
  fi

  # ---------------- 通道 B
  if [ "$NO_DISK" -eq 0 ]; then
    if [ "$PLATFORM" = "mac" ] && [ "$CHANNEL" = "a" ]; then
      say '--- 通道 B：macOS 通道 a 下跳过（要改 .app 内文件请加 --channel ab）---'
    else
      say '--- 通道 B：磁盘补丁 ---'
      # 按版本分别统计；STALE_LIST 是本次运行共用的，先清空
      [ -n "${STALE_LIST:-}" ] && : > "$STALE_LIST"
      for pid in $PATCH_IDS; do
        patch_applies_here "$pid" || continue
        if [ "$NO_JS_PATCHES" -eq 1 ]; then
          case "$(pf_ "$pid" scope)" in
            *bundle*) say "  $(printf '%-22s' "$pid") 已按 --no-js-patches 跳过"; continue ;;
          esac
        fi
        if [ -n "$JS_ONLY" ]; then
          case " $(pf_ "$pid" scope) " in
            *" bundle "*)
              case " $JS_ONLY " in
                *" $pid "*) ;;
                *) say "  $(printf '%-22s' "$pid") 已按 --js-only 跳过"; continue ;;
              esac ;;
          esac
        fi
        if [ "$NO_JS_GATE" -eq 1 ]; then
          case "$pid" in gate.*) say "  $(printf '%-22s' "$pid") 已按 --no-js-gate 跳过"; continue ;; esac
        fi
        if [ -n "$PROMPT_MODE" ]; then
          case "$pid" in
            template.contract)
              if [ "$PROMPT_MODE" = "default" ]; then
                say "  $(printf '%-22s' "template.contract") 已按 --prompt-mode default 跳过"
                continue
              fi ;;
            prompt.contract|prompt.engineering|prompt.minimal)
              say "  $(printf '%-22s' "$pid") 已按 --prompt-mode 跳过"
              continue ;;
          esac
        fi
        patch_enabled "$pid" || continue
        op=$(pf_ "$pid" op)
        local changed=0 hits=0 applied=0
        while IFS= read -r f; do
          [ -n "$f" ] || continue
          [ -f "$f" ] || continue
          target_matches "$f" "$pid" || continue
          local outfile="$tmpd/out.$$"
          rc=1
          case "$op" in
            insert_after)
              op_insert_after "$f" "$(pf_ "$pid" anchor)" "$(pf_ "$pid" insert)" "$outfile"; rc=$?
              [ "$rc" -eq 0 ] && hits=$((hits+1)) ;;
            insert_after_anchor)
              op_insert_after_anchor "$f" "$(pf_ "$pid" anchor)" "$(pf_ "$pid" insert)" "$outfile"; rc=$?
              [ "$rc" -eq 0 ] && hits=$((hits+1)) ;;
            replace_literal)
              op_replace_literal "$f" "$(pf_ "$pid" find)" "$(pf_ "$pid" replace)" "$outfile"; rc=$?
              [ "$rc" -eq 0 ] && hits=$((hits+1)) ;;
            replace_many)
              cp "$f" "$tmpd/rm.cur" 2>/dev/null
              local pline old new hit=0
              while IFS= read -r pline; do
                [ -n "$pline" ] || continue
                old=$(printf '%s' "$pline" | cut -d"$(printf '\037')" -f1)
                new=$(printf '%s' "$pline" | cut -d"$(printf '\037')" -f2-)
                if op_replace_literal "$tmpd/rm.cur" "$old" "$new" "$tmpd/rm.next"; then
                  mv "$tmpd/rm.next" "$tmpd/rm.cur"; hit=$((hit+1))
                fi
              done <<EOF
$(pf_ "$pid" pairs)
EOF
              if [ "$hit" -gt 0 ]; then cp "$tmpd/rm.cur" "$outfile"; rc=0; else rc=1; fi
              hits=$((hits+hit)) ;;
            replace_tag_block)
              # 注意：这里要用补丁自己的 tags（personal_files_safety / removed_by_unlock_v4），
              # 不是政策块的标签——两者完全不同。
              cp "$f" "$tmpd/tb.cur" 2>/dev/null
              local tag tcnt hit2=0
              local repl2="$DATA_ROOT/patches/$(pf_ "$pid" replace_with_file)"
              for tag in $(pf_ "$pid" tags); do
                tcnt=$(op_block_swap "$tmpd/tb.cur" "tag" "<$tag>" "</$tag>" "$repl2" \
                       "$([ "${f##*.}" = "json" ] && printf 1 || printf 0)" "$(pf_ "$pid" safety_valve)" "$tmpd/tb.next")
                if [ $? -eq 0 ] && [ -n "$tcnt" ] && [ "$tcnt" -gt 0 ]; then
                  mv "$tmpd/tb.next" "$tmpd/tb.cur"; hit2=$((hit2+tcnt))
                fi
              done
              if [ "$hit2" -gt 0 ]; then cp "$tmpd/tb.cur" "$outfile"; rc=0; else rc=1; fi
              hits=$((hits+hit2)) ;;
            replace_file)
              op_replace_file "$f" "$DATA_ROOT/patches/$(pf_ "$pid" replace_with_file)" \
                "$(pf_ "$pid" only_if_contains)" "$(pf_ "$pid" marker)" "$outfile"; rc=$?
              [ "$rc" -eq 0 ] && hits=$((hits+1)) ;;
            content_policy_block)
              local isjson=0
              case "$f" in *.json) isjson=1 ;; esac
              local cnt2
              cnt2=$(op_block_swap "$f" "policy" "$(kv cp.tag_open)" "$(kv cp.tag_close)" "" "$isjson" "$(pf_ "$pid" safety_valve)" "$outfile")
              rc=$?
              [ "$rc" -eq 0 ] && { hits=$((hits+cnt2)); rc=0; } ;;
          esac
          case "$rc" in
            2) ;;                                   # 已打过，幂等跳过
            0)
              # JSON 目标：改完先自检，验不过就放弃（宁可没打上，也不能把客户端改坏）
              if [ "${f##*.}" = "json" ] && ! json_sanity_check "$outfile"; then
                warn "  [跳过] JSON 改后自检不通过，已放弃写入：$f"
                continue
              fi
              if [ "$DRY_RUN" -eq 1 ]; then
                changed=$((changed+1)); applied=1
              else
                backup_file "$f" || { warn "  [跳过] 备份失败：$f"; continue; }
                cp "$outfile" "$f" 2>/dev/null || { warn "  [失败] 无法写入：$f"; denied=$((denied+1)); continue; }
                pending_add "$f" "$f"
                ledger_write "$f"
                changed=$((changed+1)); applied=1
              fi ;;
            *) ;;                                     # 锚点不在/无需改
          esac
        done <<EOF
$(targets_for "$inst" "$dd" "$pid" "$ver")
EOF
        if [ "$changed" -gt 0 ]; then
          say "  $(printf '%-22s' "$pid") 改动 $changed 个文件，命中 $hits 处$([ "$DRY_RUN" -eq 1 ] && printf '（预览）')"
        elif [ "$applied" -eq 0 ]; then
          :
        fi
        case "$pid" in
          gate.*|mac.sandbox) js_changed=$((js_changed+changed)) ;;
          clauses|askmode)    clause_hits=$((clause_hits+hits)) ;;
          fileguard)          guard_files=$((guard_files+changed)) ;;
        esac
        files_changed=$((files_changed+changed))
      done
      # 旧版本插件缓存按设计不打：只报告数量（与 Windows 版口径一致）
      if [ -n "${STALE_LIST:-}" ] && [ -s "$STALE_LIST" ]; then
        local stale_n
        stale_n=$(sort -u "$STALE_LIST" 2>/dev/null | wc -l | tr -d ' ')
        if [ "$stale_n" -gt 0 ]; then
          say "  跳过 $stale_n 个插件缓存（旧版本，或客户端版本未知）"
          say "  —— 客户端不读它们；打了也只会留下无法还原的残留。如需清理：bash wb-patch.sh --purge-stale-caches"
        fi
      fi
    fi
  else
    say '--- 通道 B：已按 --no-disk 跳过 ---'
  fi

  # ---------------- 运行时缓存
  # 只有在真的改了 product.json / 模板时，旧缓存才是"陈旧"的，才需要删掉让客户端重建。
  # mac 通道 a 不碰 .app，缓存不构成覆盖；删掉只会让客户端下次启动多一次重建，
  # 还会在还原时多一步"放回被删除的文件"。所以这个分支在 mac 通道 a 下直接跳过。
  if [ "$(kv rc.enabled)" = "1" ] && [ "$KEEP_CACHE" -eq 0 ] && [ "$DRY_RUN" -eq 0 ] \
     && ! { [ "$PLATFORM" = "mac" ] && [ "$CHANNEL" = "a" ]; }; then
    local cp_pat cp_list cp_
    while IFS= read -r cp_pat; do
      [ -n "$cp_pat" ] || continue
      cp_pat=$(printf '%s' "$cp_pat" | sed -e "s#<data>#$dd#")
      # 支持通配：5.9.2 起国内版是 acc-product-config-v3-<pid>-<guid>.json
      cp_list=""
      case "$cp_pat" in
        *'*'*|*'?'*)
          cp_list=$(find "$(dirname "$cp_pat")" -maxdepth 1 -type f -name "$(basename "$cp_pat")" 2>/dev/null)
          ;;
        *)
          [ -f "$cp_pat" ] && cp_list="$cp_pat"
          ;;
      esac
      while IFS= read -r cp_; do
        [ -n "$cp_" ] || continue
        [ -f "$cp_" ] || continue
        # 先备份再删：这是本工具唯一"只删不写"的动作，不备份就会留下无法还原的改动
        local backed=0 bk sha_ f2
        if [ -n "$BACKUP_ROOT" ]; then
          f2=$(printf '%s' "$cp_" | sed -e 's#[/:]#_#g')
          bk="$BACKUP_ROOT/deleted_$f2"
          if cp -p "$cp_" "$bk" 2>/dev/null || cp "$cp_" "$bk" 2>/dev/null; then
            sha_=$(sha256_of "$cp_")
            printf 'FILEDEL\t%s\t%s\t%s\n' "$cp_" "$bk" "$sha_" >> "$MANIFEST"
            backed=1
          else
            warn "  缓存备份失败，跳过删除（不留下无法还原的改动）：$(basename "$cp_")"
          fi
        fi
        [ "$backed" -eq 1 ] && { rm -f "$cp_" 2>/dev/null && say "  已清除运行时缓存（已备份，可还原）：$(basename "$cp_")"; }
      done <<EOF4
$cp_list
EOF4
    done <<EOF
$(kv rc.paths)
EOF
  fi

  # ---------------- macOS 收尾
  if [ "$PLATFORM" = "mac" ] && [ "$CHANNEL" = "ab" ] && [ "$DRY_RUN" -eq 0 ]; then
    mac_strip_quarantine "$inst"
    say "  注意：改动 .app 内文件已使代码签名失效；若客户端被 Gatekeeper 拦，"
    say "        可用「系统设置 → 隐私与安全性 → 仍要打开」放行，或加 --resign 重签名。"
    say "        带网络扩展的版本在签名失效后可能需要重新授权。"
    mac_resign "$inst"
  fi
  if [ "$SANDBOX_PROBE" -eq 1 ]; then
    mac_sandbox_probe "$inst"
  fi

  # ---------------- 回读复查（只查本版本动过的文件）
  if [ "$DRY_RUN" -eq 0 ]; then
    invoke_recheck
  fi

  # ---------------- 重启
  if [ "$NO_RESTART" -eq 0 ] && [ "$DRY_RUN" -eq 0 ]; then
    local pat
    pat=$(ed "$edition" pgrep_pattern)
    if [ -n "$pat" ]; then
      if pgrep -f "$pat" >/dev/null 2>&1; then
        pkill -f "$pat" 2>/dev/null && say "  已关闭客户端进程"
        sleep 1
      fi
    fi
    if [ "$PLATFORM" = "mac" ]; then
      case "$inst" in
        *.app) open -a "$inst" 2>/dev/null && { restarted=1; say "  已重新启动"; } ;;
      esac
    else
      local exe=""
      for c in $(ed "$edition" linux_commands); do
        exe=$(command -v "$c" 2>/dev/null || true)
        [ -n "$exe" ] && break
      done
      if [ -n "$exe" ]; then
        (nohup "$exe" >/dev/null 2>&1 &) && { restarted=1; say "  已重新启动"; }
      fi
    fi
    [ "$restarted" -eq 0 ] && say '  未能自动重启，请手动打开客户端'
  fi

  REPORT_FILES=$files_changed
  REPORT_ENV=$env_prompts
  REPORT_JS=$js_changed
  REPORT_CLAUSE=$clause_hits
  REPORT_GUARD=$guard_files
  REPORT_DENIED=$denied
  return 0
}
REPORT_FILES=0; REPORT_ENV=0; REPORT_JS=0; REPORT_CLAUSE=0; REPORT_GUARD=0; REPORT_DENIED=0
REPORT_ENV_EDITIONS=0; REPORT_ENV_TARGET=''

# ================================================================ 入口
mk_tmp

# macOS 版尚未在真机上验证过：每次运行都明确提醒（Linux 侧是同源逻辑 + 合成 fixture 回归）
if [ "$PLATFORM" = "mac" ]; then
  say '⚠ 提示：macOS 版尚未经过真机测试（同源逻辑已在 Linux 上回归通过）。'
  say '        建议先运行 1-探针.command 留存输出；首次使用优先用 3-破甲-A通道.command（不改 .app，签名保持完好）。'
  say ''
fi

if [ "$DO_RESTORE" -eq 1 ]; then
  invoke_restore
  exit 0
fi

# 解析目标版本
targets=""
dirs_cn=""; dirs_intl=""
case "$EDITION_MODE" in
  cn|intl) targets="$EDITION_MODE" ;;
  *)
    if [ -n "$INSTALL_DIR" ]; then
      # 指定了目录：按客户端自报身份判定版本，判不出来才退而处理国内版
      hit=""
      for e in $EDITIONS; do
        if looks_like_install "$INSTALL_DIR" && check_identity_for "$e" "$INSTALL_DIR"; then hit="$e"; break; fi
      done
      [ -n "$hit" ] && targets="$hit" || targets="cn"
    else
      for e in $EDITIONS; do
        i=$(find_install_dir "$e" 2>/dev/null) && [ -n "$i" ] && targets="$targets $e"
      done
    fi
    ;;
esac
[ -n "$targets" ] || targets=""

if [ "$PURGE_STALE" -eq 1 ]; then
  say '=== 删除陈旧插件缓存 ==='
  mk_tmp
  do_purge_stale_caches
  exit 0
fi

if [ "$DEEP_CLEAN" -eq 1 ]; then
  if [ -z "$targets" ]; then say '没有找到客户端安装目录，无法 DeepClean'; exit 1; fi
  for e in $targets; do
    if [ -n "$INSTALL_DIR" ]; then i="$INSTALL_DIR"; else i=$(find_install_dir "$e") || true; fi
    [ -n "$i" ] || { warn "跳过 $(ed "$e" display_name)：没找到安装目录"; continue; }
    do_deep_clean "$e" "$i" "$(resolve_data_dir "$e")"
  done
  exit 0
fi

if [ "$DUMP_ANCHOR" -eq 1 ]; then
  say '=== 锚点体检（只读）==='
  if [ -z "$targets" ]; then say '未找到任何客户端安装目录'; exit 1; fi
  for e in $targets; do
    if [ -n "$INSTALL_DIR" ]; then i="$INSTALL_DIR"; else i=$(find_install_dir "$e"); fi
    [ -n "$i" ] || { say "-- $(ed "$e" display_name)：未找到"; continue; }
    invoke_dump_anchor "$e" "$i" "$(resolve_data_dir "$e")"
  done
  exit 0
fi

if [ -z "$targets" ]; then
  say '没有找到任何客户端安装目录。'
  say '请先安装并至少打开一次客户端（首次启动才会生成配置），或用 --install-dir 指定。'
  say "找过的位置：$(for e in $EDITIONS; do ed "$e" linux_dirs | tr '\n' ' '; done)"
  exit 1
fi

for e in $targets; do
  if [ -n "$INSTALL_DIR" ]; then i="$INSTALL_DIR"; else i=$(find_install_dir "$e") || true; fi
  if [ -z "$i" ]; then warn "跳过 $(ed "$e" display_name)：没找到安装目录"; continue; fi
  invoke_patch_for "$e" "$i" "$(resolve_data_dir "$e")"
  say ''
done

# ---------------- 汇总
say '=== 汇总 ==='
say "环境变量覆盖：$REPORT_ENV 条提示词"
say "磁盘改动文件：$REPORT_FILES 个（JS 补丁 $REPORT_JS / 子句 $REPORT_CLAUSE 处 / 文件保护 ${REPORT_GUARD}）"
if [ "$REPORT_ENV_EDITIONS" -gt 1 ]; then
  say "注意：有 $REPORT_ENV_EDITIONS 个版本都写了环境变量覆盖，但它们读的是同一个变量名，"
  say "      当前生效的是最后一个：$REPORT_ENV_TARGET"
  say "      磁盘补丁对两版各自生效，不受影响；想让某一版独占该通道：--edition cn（或 intl）单独跑一次。"
fi
[ "$DRY_RUN" -eq 1 ] && say '预览模式：没有写入任何内容'
if [ "$REPORT_DENIED" -gt 0 ]; then
  say "有 $REPORT_DENIED 个文件没有写入权限：安装目录在系统路径下时请用 sudo 重跑（用户目录下的文件永远不需要 root）"
fi
if [ "$PLATFORM" = "linux" ]; then
  say '环境变量只在新会话生效：注销重新登录一次（或先 source ~/.profile）'
elif [ "$PLATFORM" = "mac" ]; then
  if [ "$CHANNEL" = "a" ]; then
    say 'macOS 通道 a：只写了环境变量覆盖，未触碰 .app。'
    say '若客户端已经打开，请完全退出后重新打开（launchctl setenv 对新启动的进程生效）。'
  fi
fi
exit 0
