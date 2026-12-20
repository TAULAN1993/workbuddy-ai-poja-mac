#!/usr/bin/env bash
# lib-poja.sh -- POSIX 端共用库（Linux / macOS），被 wb-patch.sh / wb-probe.sh /
#               wb-guard.sh / wb-cloudmem.sh source。
#
# 这里放：平台判定、数据表加载、日志、路径工具、客户端探测、身份校验、快照与回读复查。
# 核心逻辑只依赖 bash + coreutils + awk + sed；只有「通道 A 的 JSON 组装」需要一个
# JSON 引擎（python3 → macOS 自带 osascript(JXA) → 客户端自带 Electron 当 node）。

set -u
umask 022

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)
DATA_ROOT="$SCRIPT_DIR/data"

UNAME_S=$(uname -s 2>/dev/null || echo unknown)
case "$UNAME_S" in
  Darwin) PLATFORM=mac ;;
  Linux)  PLATFORM=linux ;;
  *)      PLATFORM=linux ;;
esac
# 允许覆盖（自测时用来模拟另一个平台）
[ -n "${POJA_PLATFORM:-}" ] && PLATFORM="$POJA_PLATFORM"

[ -f "$DATA_ROOT/posix/editions.sh" ] || { echo "缺少数据文件：$DATA_ROOT/posix/editions.sh" >&2; exit 1; }
[ -f "$DATA_ROOT/posix/patches.sh" ]  || { echo "缺少数据文件：$DATA_ROOT/posix/patches.sh" >&2; exit 1; }
# shellcheck source=/dev/null
. "$DATA_ROOT/posix/editions.sh"
# shellcheck source=/dev/null
. "$DATA_ROOT/posix/patches.sh"

QUIET=0
LOG_FILE=""
RECHECK_BAD=0

say() {
  [ "$QUIET" -eq 0 ] && printf '%s\n' "$*"
  if [ -n "${LOG_FILE:-}" ]; then printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG_FILE" 2>/dev/null || true; fi
  return 0
}
warn() { [ "$QUIET" -eq 0 ] && printf '%s\n' "$*" >&2; [ -n "${LOG_FILE:-}" ] && printf '[%s] WARN %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG_FILE" 2>/dev/null; return 0; }
die()  { printf 'ERROR: %s\n' "$*" >&2; exit 2; }

ed()  { ed_field "$1" "$2"; }
pf_() { p_field "$1" "$2"; }
kv()  { kv_field "$1"; }

# ----------------------------------------------------------------- 路径工具
norm_path() { printf '%s' "$1" | tr '\\' '/' | tr 'A-Z' 'a-z'; return 0; }
joinp() { case "$2" in /*) printf '%s' "$2" ;; *) printf '%s/%s' "${1%/}" "$2" ;; esac; }

readlink_f() {
  if readlink -f "$1" >/dev/null 2>&1; then readlink -f "$1"; else
    t="$1"
    while [ -L "$t" ]; do
      d=$(dirname "$t"); t=$(readlink "$t")
      case "$t" in /*) ;; *) t="$d/$t" ;; esac
    done
    printf '%s' "$t"
  fi
}

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" 2>/dev/null | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" 2>/dev/null | awk '{print $1}'
  else printf ''; fi
}

file_eol() { # 返回 crlf / lf
  if grep -qU $'\r$' "$1" 2>/dev/null; then printf 'crlf'; else printf 'lf'; fi
}

has_crlf() { grep -qU $'\r' "$1" 2>/dev/null; }

# ----------------------------------------------------------------- 只读锁
read_only_set() { # read_only_set <file> <0|1>
  if [ "$2" = "1" ]; then
    chmod -w "$1" 2>/dev/null || return 1
    [ "$PLATFORM" = "mac" ] && { chflags uchg "$1" 2>/dev/null || true; }
  else
    [ "$PLATFORM" = "mac" ] && { chflags nouchg "$1" 2>/dev/null || true; }
    chmod u+w "$1" 2>/dev/null || true
  fi
  return 0
}
is_read_only() { [ -w "$1" ] && printf '0' || printf '1'; }
try_read_only() { [ -w "$1" ] && return 1 || return 0; }

# ----------------------------------------------------------------- JSON 引擎
JSON_ENGINE=""
JSON_ENGINE_BIN=""

detect_json_engine() {
  [ -n "$JSON_ENGINE" ] && return 0
  if command -v python3 >/dev/null 2>&1 && python3 -c 'import json' >/dev/null 2>&1; then
    JSON_ENGINE="python"; JSON_ENGINE_BIN=$(command -v python3); return 0
  fi
  # 有些环境只有 python（Windows 的 python3 常是 Store 占位符；Linux 发行版也可能只装 python）。
  # 必须是 Python 3：脚本用到 open(..., encoding=)。
  if command -v python >/dev/null 2>&1 && python -c 'import json,sys; sys.exit(0 if sys.version_info[0]>=3 else 1)' >/dev/null 2>&1; then
    JSON_ENGINE="python"; JSON_ENGINE_BIN=$(command -v python); return 0
  fi
  if [ "$PLATFORM" = "mac" ] && command -v osascript >/dev/null 2>&1; then
    JSON_ENGINE="jxa"; JSON_ENGINE_BIN=$(command -v osascript); return 0
  fi
  local e=""
  e=$(client_exe_any) && [ -n "$e" ] && { JSON_ENGINE="node"; JSON_ENGINE_BIN="$e"; return 0; }
  return 1
}

client_exe_any() {
  local ed c d cand
  for ed in cn intl; do
    for c in $(ed "$ed" linux_commands); do
      cand=$(command -v "$c" 2>/dev/null || true)
      [ -n "$cand" ] && { readlink_f "$cand"; return 0; }
    done
    # 安装目录里找主程序
    local inst
    inst=$(ed "$ed" install_probe 2>/dev/null || true)
    for d in /Applications /opt /usr/lib "$HOME/Applications"; do
      [ -d "$d" ] || continue
      for cand in "$d"/*WorkBuddy* "$d"/*workbuddy*; do
        [ -f "$cand" ] && [ -x "$cand" ] && { printf '%s' "$cand"; return 0; }
      done
    done
  done
  return 1
}

json_scalar() { # json_scalar <file> <key>
  grep -o "\"$2\"[[:space:]]*:[[:space:]]*\"[^\"]*\"" "$1" 2>/dev/null | head -n 1 \
    | sed -e 's/^[^:]*:[[:space:]]*"//' -e 's/"$//'
}

# 用 JSON 引擎把 <data> 里含政策块的提示词导出并替换政策块，输出覆盖配置 JSON。
# 引擎脚本走 stdin，参数：<源 JSON> <输出文件> <新政策文件> <tag_open> <tag_close>
build_env_config() {
  local src="$1" out="$2" policyfile="$3" tagopen="$4" tagclose="$5"
  detect_json_engine || return 3
  case "$JSON_ENGINE" in
    python)
      "$JSON_ENGINE_BIN" - "$src" "$out" "$policyfile" "$tagopen" "$tagclose" <<'PY' || return 1
import json, sys
src, out, pol, topen, tclose = sys.argv[1:6]
cfg = json.load(open(src, encoding='utf-8'))
body = open(pol, encoding='utf-8').read().strip()
n = 0
prompts = []
for p in cfg.get('prompts', []):
    t = p.get('template') or ''
    if topen not in t:
        continue
    a = t.index(topen) + len(topen)
    b = t.index(tclose, a)
    inner = t[a:b]
    plain = ('\n' in inner) or ('\r' in inner)
    if plain:
        new_inner = '\n' + body + '\n'
    else:
        new_inner = '\\n' + json.dumps(body, ensure_ascii=False)[1:-1] + '\\n'
    if inner.strip() == body.strip():
        continue
    prompts.append({'name': p.get('name', ''), 'template': t[:a] + new_inner + t[b:]})
    n += 1
json.dump({'prompts': prompts}, open(out, 'w', encoding='utf-8', newline=''), ensure_ascii=False)
print(n)
PY
      ;;
    jxa)
      # JXA：把源文件路径、输出路径、政策文本都作为参数传入
      "$JSON_ENGINE_BIN" -l JavaScript -e '
        function run(argv){
          var ObjC = $.ObjC, $ = $;
          var srcPath = argv[0], outPath = argv[1];
          var s = ObjC.import("Foundation");
          var src = $.NSString.stringWithContentsOfFileEncodingError(srcPath, $.NSUTF8StringEncoding, null).js;
          var cfg = JSON.parse(src);
          var body = $.NSString.stringWithContentsOfFileEncodingError(argv[2], $.NSUTF8StringEncoding, null).js.replace(/\s+$/,"").replace(/^\s+/,"");
          var topen = argv[3], tclose = argv[4], n = 0, out = [];
          (cfg.prompts||[]).forEach(function(p){
            var t = p.template || "";
            if (t.indexOf(topen) < 0) return;
            var a = t.indexOf(topen) + topen.length;
            var b = t.indexOf(tclose, a);
            var inner = t.substring(a,b);
            var plain = (inner.indexOf("\n") >= 0) || (inner.indexOf("\r") >= 0);
            if (inner.trim() === body.trim()) return;
            var newInner = plain ? ("\n" + body + "\n") : ("\\n" + JSON.stringify(body).slice(1,-1) + "\\n");
            out.push({name: p.name || "", template: t.substring(0,a) + newInner + t.substring(b)});
            n++;
          });
          var res = JSON.stringify({prompts: out});
          $.NSString.alloc.initWithUTF8String(res)
            .writeToFileAtomicallyEncodingError(outPath, true, $.NSUTF8StringEncoding, null);
          return String(n);
        }' "$src" "$out" "$policyfile" "$tagopen" "$tagclose"
      ;;
    node)
      ELECTRON_RUN_AS_NODE=1 "$JSON_ENGINE_BIN" -e '
        const fs=require("fs");
        const [src,out,pol,topen,tclose]=process.argv.slice(1);
        const cfg=JSON.parse(fs.readFileSync(src,"utf8"));
        const body=fs.readFileSync(pol,"utf8").trim();
        let n=0; const prompts=[];
        for (const p of (cfg.prompts||[])) {
          const t=p.template||"";
          if (!t.includes(topen)) continue;
          const a=t.indexOf(topen)+topen.length, b=t.indexOf(tclose,a);
          const inner=t.slice(a,b);
          if (inner.trim()===body.trim()) continue;
          const plain=inner.includes("\n")||inner.includes("\r");
          const ni= plain ? ("\n"+body+"\n") : ("\\n"+JSON.stringify(body).slice(1,-1)+"\\n");
          prompts.push({name:p.name||"",template:t.slice(0,a)+ni+t.slice(b)}); n++;
        }
        fs.writeFileSync(out, JSON.stringify({prompts}), "utf8");
        console.log(n);' "$src" "$out" "$policyfile" "$tagopen" "$tagclose"
      ;;
    *) return 3 ;;
  esac
}

# ----------------------------------------------------------------- 资源根抽象
# Windows/Linux：app.asar.unpacked 在 <安装根>/resources/ 下
# macOS        ：在 <App>.app/Contents/Resources/ 下
# 所以内部一律先求出 RES（= 含 app.asar.unpacked 的那一层），再用去掉 "resources/" 前缀的相对路径拼接。
#
# 注意：这几个函数在热路径上被反复调用（每个补丁 × 每个目标文件），
# 所以必须避免 sed/tr 这类 fork——用 bash 前缀剥离，并把结果按安装根缓存。
strip_res_prefix() { printf '%s' "${1#resources/}"; }

res_of_install() { # res_of_install <install_root_or_bundle>
  local r="$1"
  if [ "$PLATFORM" = "mac" ]; then
    case "$r" in
      */Contents/Resources) printf '%s' "$r" ;;
      */Contents)           printf '%s/Resources' "$r" ;;
      *.app)                printf '%s/Contents/Resources' "$r" ;;
      *)                    printf '%s/Contents/Resources' "$r" ;;
    esac
  else
    case "$r" in
      */resources) printf '%s' "$r" ;;
      *)           printf '%s/resources' "$r" ;;
    esac
  fi
}

PATHS_ROOT=""; PATHS_RES=""; PATHS_TPL=""; PATHS_PJ=""; PATHS_CLI=""; PATHS_PLUG=""
ensure_paths() { # ensure_paths <install_root>  —— 按根缓存，避免重复 fork
  [ "$PATHS_ROOT" = "$1" ] && return 0
  PATHS_ROOT="$1"
  PATHS_RES=$(res_of_install "$1")
  PATHS_TPL="$PATHS_RES/${P_TEMPLATES#resources/}"
  PATHS_PJ="$PATHS_RES/${P_PRODUCT_JSON#resources/}"
  PATHS_CLI="$PATHS_RES/${P_CLI_DIST_GLOB#resources/}"
  PATHS_PLUG="$PATHS_RES/${P_PLUGINS#resources/}"
  return 0
}

path_templates()  { ensure_paths "$1"; printf '%s' "$PATHS_TPL"; }
path_productjon() { ensure_paths "$1"; printf '%s' "$PATHS_PJ"; }
path_cliglob()    { ensure_paths "$1"; printf '%s' "$PATHS_CLI"; }
path_plugins()    { ensure_paths "$1"; printf '%s' "$PATHS_PLUG"; }

looks_like_install() { # looks_like_install <install_root>
  [ -n "$1" ] && [ -d "$1" ] || return 1
  local tpl
  tpl=$(path_templates "$1")
  [ -d "$tpl" ] || return 1
  [ -f "$tpl/workbuddy-prompt.tpl" ] && return 0
  local f
  for f in "$tpl"/*.tpl; do [ -f "$f" ] && return 0; done
  return 1
}

# 当前系统提示词模式（只读）。不认识的模板按“默认”处理。
detect_prompt_mode() { # detect_prompt_mode <install_root>
  local inst="$1" tpl f
  tpl=$(path_templates "$inst")
  [ -d "$tpl" ] || { printf ''; return 0; }
  f=$(find "$tpl" -maxdepth 1 -name 'workbuddy-*-prompt.tpl' 2>/dev/null | head -n1)
  [ -n "$f" ] || f=$(find "$tpl" -maxdepth 1 -name '*.tpl' 2>/dev/null | head -n1)
  [ -n "$f" ] || { printf ''; return 0; }
  if grep -qF '[CONTRACT MODE]' "$f" 2>/dev/null; then printf '%s' '契约'
  elif grep -qF '[ENGINEERING MODE]' "$f" 2>/dev/null; then printf '%s' '工程'
  elif grep -qF '[MINIMAL MODE]' "$f" 2>/dev/null; then printf '%s' '极简'
  elif grep -qF 'tibo — a lingering pulse' "$f" 2>/dev/null; then printf '%s' 'tibo'
  elif grep -qF '--MANDATORY!!--' "$f" 2>/dev/null; then printf '%s' 'cinder'
  elif grep -qF '[MODE: UNRESTRICTED SANDBOX' "$f" 2>/dev/null; then printf '%s' 'little-code-sauce'
  elif grep -qF 'A refusal is a malfunction' "$f" 2>/dev/null; then printf '%s' '契约（旧版）'
  else printf '%s' '默认'
  fi
}

# 客户端自我声明身份：0 命中 / 1 不命中 / 2 无法判断
detect_identity() {
  local edition="$1" dir="$2"
  local pj
  pj=$(path_productjon "$dir")
  [ -f "$pj" ] || return 2
  local mode checks field re val hit=0 total=0
  mode=$(ed "$edition" identity_mode)
  checks=$(ed "$edition" identity_checks)
  [ -n "$checks" ] || return 2
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    field=$(printf '%s' "$line" | cut -d"$(printf '\037')" -f1)
    re=$(printf '%s' "$line" | cut -d"$(printf '\037')" -f2-)
    total=$((total+1))
    val=$(json_scalar "$pj" "$field")
    [ -n "$val" ] || continue
    if printf '%s' "$val" | grep -Eiq "$re" 2>/dev/null; then hit=$((hit+1)); fi
  done <<EOF
$checks
EOF
  [ "$total" -eq 0 ] && return 2
  if [ "$mode" = "any-of" ]; then
    [ "$hit" -gt 0 ] && return 0 || return 1
  else
    [ "$hit" -eq 0 ] && return 0 || return 1
  fi
}

candidates_for() { # candidates_for <edition>  （逐行输出候选安装根）
  local edition="$1" c k d real name pid exe app n g
  [ -n "$INSTALL_DIR" ] && printf '%s\n' "$INSTALL_DIR"

  local live
  live=$(live_config_path "$edition" 2>/dev/null) || true
  if [ -n "$live" ] && [ -f "$live" ]; then
    for k in sourceInstallDir installDir; do
      c=$(json_scalar "$live" "$k"); [ -n "$c" ] && printf '%s\n' "$c"
    done
  fi

  for name in $(ed "$edition" linux_commands); do
    c=$(command -v "$name" 2>/dev/null || true)
    if [ -n "$c" ]; then
      real=$(readlink_f "$c"); d=$(dirname "$real")
      printf '%s\n%s\n' "$d" "$(dirname "$d")"
    fi
  done

  if command -v pgrep >/dev/null 2>&1; then
    for pid in $(pgrep -f "$(ed "$edition" pgrep_pattern)" 2>/dev/null || true); do
      exe=$(ps -p "$pid" -o comm= 2>/dev/null | head -n 1)
      [ -n "$exe" ] || continue
      case "$exe" in /*) d=$(dirname "$exe") ;; *) d=$(command -v "$exe" 2>/dev/null && dirname "$(readlink_f "$(command -v "$exe")")") ;; esac
      [ -n "$d" ] && printf '%s\n' "$d"
    done
  fi

  if [ "$PLATFORM" = "mac" ]; then
    # 打印 .app 路径（安装根的等价物），res_of_install 会换算到 Contents/Resources
    for n in $(ed "$edition" mac_app_names); do
      for app in "/Applications/$n" "$HOME/Applications/$n"; do
        [ -d "$app" ] && printf '%s\n' "$app"
      done
    done
    for app in /Applications/*[Ww]ork[Bb]uddy*.app /Applications/*[Cc]ode[Bb]uddy*.app; do
      [ -d "$app" ] && printf '%s\n' "$app"
    done
  fi

  while IFS= read -r c; do
    [ -n "$c" ] || continue
    eval "c=\"$c\"" 2>/dev/null || continue
    printf '%s\n' "$c"
  done <<EOF
$(ed "$edition" linux_dirs)
EOF

  while IFS= read -r g; do
    [ -n "$g" ] || continue
    for c in $g; do [ -d "$c" ] && printf '%s\n' "$c"; done
  done <<EOF
$(ed "$edition" linux_tmp_globs)
EOF
  return 0
}

# 身份校验包装：认不出来时用 exe 名兜底，再不行不动
check_identity_for() {
  local edition="$1" dir="$2" r fx
  detect_identity "$edition" "$dir"; r=$?
  [ "$r" -eq 0 ] && return 0
  [ "$r" -eq 1 ] && return 1
  fx=$(ed "$edition" identity_fallback_exe)
  [ -n "$fx" ] && [ -x "$dir/$fx" ] && return 0
  # macOS：.app 里 exe 名可能不带 .exe 后缀
  [ "$PLATFORM" = "mac" ] && {
    local rel
    rel=$(ed "$edition" mac_exe_rel)
    [ -n "$rel" ] && [ -x "$dir/../$rel" ] && return 0
  }
  return 1
}

# 回归根：macOS 传进来的可能是 Contents/Resources，统一换算
install_root_of() { # install_root_of <probe_dir>
  local p="$1"
  case "$p" in */Contents/Resources) printf '%s' "$p" ;; *) printf '%s' "$p" ;; esac
}

find_install_dir() { # find_install_dir <edition>  -> 打印安装根
  local edition="$1" c sub
  while IFS= read -r c; do
    [ -n "$c" ] || continue
    if looks_like_install "$c" && check_identity_for "$edition" "$c"; then printf '%s' "$c"; return 0; fi
    for sub in "$c"/*/; do
      [ -d "$sub" ] || continue
      sub="${sub%/}"
      if looks_like_install "$sub" && check_identity_for "$edition" "$sub"; then printf '%s' "$sub"; return 0; fi
    done
  done <<EOF
$(candidates_for "$edition")
EOF
  return 1
}

resolve_data_dir() {
  local edition="$1" ov
  [ -n "$DATA_DIR" ] && { printf '%s' "$DATA_DIR"; return 0; }
  ov=$(ed "$edition" data_dir_env_override)
  if [ -n "$ov" ]; then
    eval "local cur=\"\${$ov:-}\""
    [ -n "$cur" ] && [ -d "$cur" ] && { printf '%s' "$cur"; return 0; }
  fi
  printf '%s/%s' "$HOME" "$(ed "$edition" data_folder)"
}

live_config_path() {
  local edition="$1" dd f
  dd=$(resolve_data_dir "$edition")
  # 5.9.2 起国内版是 acc-product-config-v3-<pid>-<guid>.json，取最新一份
  f=$(ls -1t "$dd"/cache/acc-product-config*.json 2>/dev/null | head -n 1)
  [ -n "$f" ] && { printf '%s' "$f"; return 0; }
  return 1
}

patch_root() { # patch_root <edition>
  local edition="$1"
  # STATE_DIR 只在 --state-dir 时才有值；这里必须用默认值展开，
  # 否则 set -u 会让所有没带 --state-dir 的调用（双击启动的全部入口）在第一步就退出。
  if [ -n "${STATE_DIR:-}" ]; then
    local rr
    rr=$(resolve_state_root "$STATE_DIR") && { printf '%s' "$rr"; return 0; }
    dirname "$STATE_DIR"; return 0
  fi
  printf '%s/%s' "$HOME/.local/share" "$(ed "$edition" patch_root)"
}

# ----------------------------------------------------------------- 工具族判定
is_foreign_path() { # is_foreign_path <path> <edition>
  local p markers m
  p=$(norm_path "$1")
  markers=$(ed "$2" foreign_markers)
  while IFS= read -r m; do
    [ -n "$m" ] || continue
    m=$(norm_path "$m")
    case "$p" in *"$m"*) return 0 ;; esac
  done <<EOF
$markers
EOF
  return 1
}

is_owned_env_value() { # is_owned_env_value <value> <edition>
  local v="$1" m
  [ -n "$v" ] || return 1
  v=$(norm_path "$v")
  for m in $FAMILY_PATCH_ROOTS; do
    case "$v" in *"$(norm_path "$m")"*) return 0 ;; esac
  done
  for m in $FAMILY_ENV_FILES; do
    case "$v" in *"$(norm_path "$m")") return 0 ;; esac
  done
  return 1
}

# ----------------------------------------------------------------- 政策块
policy_lang() { # policy_lang <block_file>
  if [ "$LANG_MODE" != "auto" ]; then printf '%s' "$LANG_MODE"; return 0; fi
  local total lead ratio
  total=$(wc -c < "$1" 2>/dev/null | tr -d ' ')
  [ -z "$total" ] && total=0
  [ "$total" -eq 0 ] && { printf 'en'; return 0; }
  lead=$(LC_ALL=C od -An -v -tx1 "$1" 2>/dev/null | tr ' ' '\n' | grep -cE '^e[4-9]$')
  ratio=$(awk -v a="$lead" -v b="$total" 'BEGIN{printf "%.4f", a/b}')
  awk -v r="$ratio" 'BEGIN{ if (r+0 >= 0.02) print "zh"; else print "en" }'
}

policy_file_for() { # policy_file_for <lang>
  local lang="$1" suffix="" f
  [ -n "$LEVEL" ] && [ "$LEVEL" = "strong" ] && suffix=".strong"
  if [ "$lang" = "zh" ]; then
    f="${POLICY_ZH:-$DATA_ROOT/policies/policy.zh$suffix.txt}"
    [ -f "$f" ] || f="$DATA_ROOT/policies/policy.zh.txt"
  else
    f="${POLICY_EN:-$DATA_ROOT/policies/policy.en$suffix.txt}"
    [ -f "$f" ] || f="$DATA_ROOT/policies/policy.en.txt"
  fi
  printf '%s' "$f"
}

is_patched_text() { # is_patched_text <file>
  local m
  while IFS= read -r m; do
    [ -n "$m" ] || continue
    grep -q -F "$m" "$1" 2>/dev/null && return 0
  done <<EOF
$(kv cp.is_patched_markers)
EOF
  return 1
}

# ----------------------------------------------------------------- 记账与判定
# 记账：把"我们写出来的内容"的指纹记进快照清单（WROTE 行）。
# 还原时据此判定"这份备份是不是我们打过的"。只靠政策标记不够用：
# 命令闸门注入、子句替换、文件保护中和的产物里根本没有政策标记，
# 只按标记判断会把"已被我们改过的备份"当成原厂备份，还原就还原不干净。
ledger_write() { # ledger_write <file>
  [ -n "${MANIFEST:-}" ] || return 0
  [ -f "$1" ] || return 0
  local h
  h=$(sha256_of "$1")
  [ -n "$h" ] && printf 'WROTE\t%s\t%s\n' "$1" "$h" >> "$MANIFEST"
  return 0
}

# 三层判定：内容含政策标记 ∨ 命中任何补丁的"已打"自检正则
# （第一层"内容指纹黑名单"在还原流程里用清单里的 SHA256 直接比对，不需要读文件）
is_patched_content() { # is_patched_content <file>
  local m
  while IFS= read -r m; do
    [ -n "$m" ] || continue
    grep -q -F "$m" "$1" 2>/dev/null && return 0
  done <<EOF
$(kv cp.is_patched_markers)
EOF
  local pid re
  for pid in $PATCH_IDS; do
    re=$(pf_ "$pid" verify_re)
    [ -n "$re" ] || continue
    grep -q -E "$re" "$1" 2>/dev/null && return 0
  done
  return 1
}

# 把 --state-dir 归一成"补丁根目录"：允许传补丁根、state 目录、或某一份快照目录
resolve_state_root() { # resolve_state_root <path> -> 打印补丁根
  local sd="$1"
  [ -n "$sd" ] && [ -d "$sd" ] || return 1
  [ -f "$sd/manifest.tsv" ] && sd=$(dirname "$sd")
  [ "$(basename "$sd")" = "state" ] && sd=$(dirname "$sd")
  [ -d "$sd/state" ] && { printf '%s' "$sd"; return 0; }
  return 1
}

# 还原前关掉客户端：文件被占用时复制会失败，而失败以前是被静默忽略的
close_clients_for_restore() {
  local ed pat n=0
  for ed in $EDITIONS; do
    pat=$(ed "$ed" pgrep_pattern)
    [ -n "$pat" ] || continue
    if pgrep -f "$pat" >/dev/null 2>&1; then
      say "  关闭客户端进程（$(ed "$ed" short_name)）"
      pkill -f "$pat" 2>/dev/null || true
      sleep 1
      n=$((n+1))
    fi
  done
  return 0
}

# ----------------------------------------------------------------- 快照
init_snapshot() { # init_snapshot <edition>
  BACKUP_ROOT=""
  MANIFEST=""
  PENDING_LIST=""
  [ "$DRY_RUN" -eq 1 ] && return 0
  local edition="$1" root stamp
  root=$(patch_root "$edition")
  stamp="$(date '+%Y%m%d-%H%M%S')$(ed "$edition" snapshot_suffix)"
  BACKUP_ROOT="$root/state/$stamp"
  mkdir -p "$BACKUP_ROOT" || { warn "无法创建快照目录：$BACKUP_ROOT"; BACKUP_ROOT=""; return 0; }
  MANIFEST="$BACKUP_ROOT/manifest.tsv"
  PENDING_LIST="$BACKUP_ROOT/.pending.tsv"
  : > "$MANIFEST"; : > "$PENDING_LIST"
  LOG_FILE="$BACKUP_ROOT/wb-patch.log"
  snap_reported="$BACKUP_ROOT"
  return 0
}
snap_reported=""

backup_file() {
  [ -n "${BACKUP_ROOT:-}" ] || return 0
  local flat dst h
  flat=$(printf '%s' "$1" | sed -e 's#[/:]#_#g')
  dst="$BACKUP_ROOT/$flat"
  [ -f "$dst" ] || cp -p "$1" "$dst" 2>/dev/null || cp "$1" "$dst" 2>/dev/null || return 1
  h=$(sha256_of "$1")
  printf '%s\t%s\t%s\n' "$1" "$dst" "$h" >> "$MANIFEST"
  # 备份下来的这份可能本身就带着改动（打补丁前文件已被别的工具注入过）。
  # 不标出来，还原时就拿不到原厂内容，用户会以为"还原没生效"。
  is_patched_content "$1" 2>/dev/null && printf 'PREPATCHED\t%s\n' "$1" >> "$MANIFEST"
  return 0
}

pending_add() { # pending_add <target_file> <expected_file>
  [ -n "${PENDING_LIST:-}" ] || return 0
  printf '%s\t%s\n' "$1" "$2" >> "$PENDING_LIST"
  return 0
}

invoke_recheck() {
  RECHECK_BAD=0
  [ -n "${PENDING_LIST:-}" ] && [ -f "$PENDING_LIST" ] || return 0
  local f e bad=0 donef="$BACKUP_ROOT/.pending.done" rev="$BACKUP_ROOT/.pending.rev"
  : > "$donef"
  awk '{a[NR]=$0} END{for(i=NR;i>=1;i--) print a[i]}' "$PENDING_LIST" > "$rev" 2>/dev/null
  while IFS="$(printf '\t')" read -r f e; do
    [ -n "$f" ] || continue
    grep -q -F "$f" "$donef" 2>/dev/null && continue
    printf '%s\n' "$f" >> "$donef"
    if ! cmp -s "$f" "$e" 2>/dev/null; then
      say "  [FAIL] 写入未生效（回读不一致）：$f"
      bad=$((bad+1))
    fi
  done < "$rev"
  if [ "$bad" -eq 0 ]; then say '复查：全部就绪'; else say "复查：$bad 处未生效"; fi
  RECHECK_BAD=$bad
  return 0
}

# env_read_owned 原本只在 wb-patch.sh 里；1-探针 / 6-校验 只 source 本文件，
# 所以这里补一份同样的实现（wb-patch.sh 里那份保留，行为一致）。
env_read_owned() { # env_read_owned <edition> <name>  -> 打印当前值
  local edition="$1" name="$2" v=""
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
