#!/bin/bash
# ============================================================================
#  1-诊断.command  （macOS，只读）
#
#  用途：判断破甲工具包到底改没改、改在哪、为什么没生效。
#  只读：不改客户端文件、不写环境变量、不联网、不需要密码。
#        唯一会写的是桌面上的报告文件。
#
#  用法：
#    双击本文件；或在终端里执行
#      bash 诊断-破甲是否生效.command
#
#  兼容 macOS 自带 bash 3.2（不用关联数组、不用 ${var,,}、不用 mapfile）。
# ============================================================================

HOST=$(hostname -s 2>/dev/null || hostname 2>/dev/null || echo mac)
TS=$(date '+%Y%m%d-%H%M%S')
DESK="$HOME/Desktop"
[ -d "$DESK" ] || DESK="$HOME"
OUT="$DESK/破甲诊断-$HOST-$TS.txt"
: > "$OUT" 2>/dev/null || { echo "无法写入桌面报告：$OUT"; exit 1; }

OK=0; WARN=0; BAD=0; BUG_STATE=0; DISK_HITS=0; LATEST_SNAP=""; APP_EXE=""
rep()  { printf '%s\n' "$*" | tee -a "$OUT"; }
sec()  { printf '\n===== %s =====\n' "$*" | tee -a "$OUT"; }
ok()   { OK=$((OK+1));     printf '  [OK] %s\n' "$*" | tee -a "$OUT"; }
warn() { WARN=$((WARN+1)); printf '  [!!] %s\n' "$*" | tee -a "$OUT"; }
bad()  { BAD=$((BAD+1));   printf '  [XX] %s\n' "$*" | tee -a "$OUT"; }
info() { printf '       %s\n' "$*" | tee -a "$OUT"; }

# ---- 工具包目录：脚本所在目录，或下载/桌面/文稿里的 WorkBuddy* ----
# 新旧两版可能同时存在，按 lib-poja.sh 的修改时间取最新的一份来检查。
SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" 2>/dev/null && pwd)
lstart_epoch() { # lstart_epoch "Tue Oct 27 03:20:54 2026" -> epoch（mac/GNU date 都试）
  local st="$1" e
  e=$(date -j -f "%a %b %d %T %Y" "$st" "+%s" 2>/dev/null) || e=""
  case "$e" in ''|*[!0-9]*) e=$(date -d "$st" "+%s" 2>/dev/null) ;; esac
  case "$e" in ''|*[!0-9]*) e="" ;; esac
  printf '%s' "$e"
}

mtime_of() {
  local m
  # GNU stat 的 -f 是「文件系统」，会把诊断文字打到 stdout，所以先试 -c（Linux/Git Bash），
  # 失败再试 macOS 的 -f %m，最后兜底 0。
  m=$(stat -c %Y "$1" 2>/dev/null | head -n 1)
  case "$m" in ''|*[!0-9]*) m=$(stat -f %m "$1" 2>/dev/null | head -n 1) ;; esac
  case "$m" in ''|*[!0-9]*) m=0 ;; esac
  printf '%s' "$m"
}

# ---- 版本/身份 ----
plist_get() { # plist_get <plist> <key>
  plutil -extract "$2" raw -o - "$1" 2>/dev/null \
    || defaults read "$1" "$2" 2>/dev/null \
    || true
}

# ---- 目标选择：--app <path> 或 --edition cn|intl ----
WANT_APP=""; WANT_ED=""
while [ $# -gt 0 ]; do
  case "$1" in
    --app)     WANT_APP="${2:-}"; shift ;;
    --edition) WANT_ED="${2:-}"; shift ;;
    *) ;;
  esac
  shift
done

# ---- 主流程 ----
rep "破甲诊断报告（macOS）"
rep "时间：$(date '+%Y-%m-%d %H:%M:%S')    主机：$HOST    用户：$(id -un 2>/dev/null || echo "$USER")"
rep "报告：$OUT"

sec "1. 系统与运行环境"
rep "  macOS：$(sw_vers -productVersion 2>/dev/null)（$(sw_vers -buildVersion 2>/dev/null)）  $(uname -m)"
rep "  bash：$(bash --version 2>/dev/null | head -n 1)"
for t in python3 osascript plutil codesign launchctl xattr pgrep; do
  if command -v "$t" >/dev/null 2>&1; then info "${t}：有"; else warn "${t}：没有（相关功能可能不可用）"; fi
done

TOOL=""; TOOL_MT=0; TOOL_N=0
TOOLLIST="/tmp/wb-diag-tools.$$"
: > "$TOOLLIST" 2>/dev/null
for d in "$SCRIPT_DIR" "$HOME/Downloads"/WorkBuddy* "$HOME/Desktop"/WorkBuddy* "$HOME/Documents"/WorkBuddy*; do
  [ -f "$d/.internal/lib-poja.sh" ] || continue
  # 同一目录可能被 SCRIPT_DIR 和 Downloads glob 各命中一次；用物理路径去重
  c=$(cd -- "$d" 2>/dev/null && pwd -P) || c="$d"
  grep -q -x -F -- "$c" "$TOOLLIST" 2>/dev/null || printf '%s\n' "$c" >> "$TOOLLIST"
done
while IFS= read -r d; do
  [ -n "$d" ] || continue
  TOOL_N=$((TOOL_N+1))
  info "发现工具包：$d"
  m=$(mtime_of "$d/.internal/lib-poja.sh")
  [ "$m" -ge "$TOOL_MT" ] && { TOOL_MT="$m"; TOOL="$d"; }
done < "$TOOLLIST"
rm -f "$TOOLLIST" 2>/dev/null
if [ -n "$TOOL" ]; then
  ok "检查的是最新的一份：$TOOL"
  [ "$TOOL_N" -gt 1 ] && warn "同时存在 $TOOL_N 份工具包；客户实际运行的是哪一份，请以第 7 节的路径为准"
else
  warn "没有在脚本旁边 / 下载 / 桌面 / 文稿 找到 WorkBuddy 工具包（lib-poja.sh）"
  info "如果工具包在别处，把本脚本复制进工具包目录再跑一次，才能检查脚本缺陷。"
fi

sec "2. 客户端定位"
APPS=()   # 路径里可能有空格（WorkBuddy AI.app），必须用数组
canon_dir() { ( cd -- "$1" 2>/dev/null && pwd -P ) || printf '%s' "$1"; }
add_app() {
  [ -n "$1" ] && [ -d "$1" ] || return 0
  local x c
  c=$(canon_dir "$1")
  for x in "${APPS[@]}"; do [ "$(canon_dir "$x")" = "$c" ] && return 0; done
  APPS[${#APPS[@]}]="$1"
}
maybe_add_app() { # 只收 WorkBuddy 本体；workbuddy-switch 等第三方工具不是客户端
  [ -n "$1" ] && [ -d "$1" ] || return 0
  local id
  id=$(plist_get "$1/Contents/Info.plist" CFBundleIdentifier)
  case "$id" in
    com.tencent.workbuddy*|com.workbuddy*) add_app "$1" ;;
    "") [ -d "$1/Contents/Resources/app.asar.unpacked" ] && add_app "$1" ;;
  esac
}
for a in "/Applications/WorkBuddy.app" "$HOME/Applications/WorkBuddy.app" \
         "/Applications/WorkBuddy AI.app" "$HOME/Applications/WorkBuddy AI.app" \
         "/Applications/WorkBuddyAI.app" "$HOME/Applications/WorkBuddyAI.app" \
         /Applications/*[Ww]ork[Bb]uddy*.app "$HOME"/Applications/*[Ww]ork[Bb]uddy*.app; do
  maybe_add_app "$a"
done
if [ "${#APPS[@]}" -eq 0 ] && command -v mdfind >/dev/null 2>&1; then
  for id in com.tencent.workbuddy.mac com.tencent.workbuddy-ai.mac com.tencent.workbuddyai.mac; do
    while IFS= read -r a; do
      case "$a" in *.app) maybe_add_app "$a" ;; esac
    done <<EOF
$(mdfind "kMDItemCFBundleIdentifier == '$id'" 2>/dev/null)
EOF
  done
fi

if [ -n "$WANT_APP" ] && [ -d "$WANT_APP" ]; then
  APPS=("$WANT_APP")
elif [ "$WANT_ED" = "intl" ]; then
  FILT=()
  for x in "${APPS[@]}"; do case "$x" in *"WorkBuddy AI.app"|*WorkBuddyAI.app) FILT[${#FILT[@]}]="$x" ;; esac; done
  if [ "${#FILT[@]}" -gt 0 ]; then APPS=("${FILT[@]}"); fi
elif [ "$WANT_ED" = "cn" ]; then
  FILT=()
  for x in "${APPS[@]}"; do case "$x" in *"WorkBuddy.app") FILT[${#FILT[@]}]="$x" ;; esac; done
  if [ "${#FILT[@]}" -gt 0 ]; then APPS=("${FILT[@]}"); fi
fi

APP=""
if [ "${#APPS[@]}" -gt 0 ]; then
  APP="${APPS[0]}"
  for a in "${APPS[@]}"; do
    id=$(plist_get "$a/Contents/Info.plist" CFBundleIdentifier)
    ver=$(plist_get "$a/Contents/Info.plist" CFBundleShortVersionString)
    ok "客户端：$a"
    info "Bundle ID：${id:-未知}    版本：${ver:-未知}"
    exe=""; exen=$(plist_get "$a/Contents/Info.plist" CFBundleExecutable)
    [ -n "$exen" ] && [ -x "$a/Contents/MacOS/$exen" ] && exe="$a/Contents/MacOS/$exen"
    if [ -z "$exe" ]; then
      for c in "$a/Contents/MacOS"/*; do [ -x "$c" ] && { exe="$c"; break; }; done
    fi
    if [ -n "$exe" ]; then
      info "可执行文件：$(basename "$exe")"
      [ -z "$APP_EXE" ] && APP_EXE="$exe"
    else
      warn "找不到可执行文件（$a/Contents/MacOS/）"
    fi
    res="$a/Contents/Resources/app.asar.unpacked"
    if [ -d "$res" ]; then info "资源根：$res"; else warn "缺少 app.asar.unpacked：$res"; fi
    if command -v codesign >/dev/null 2>&1; then
      cs=$(codesign --verify --strict "$a" 2>&1)
      if [ $? -eq 0 ]; then
        ok "代码签名完整（.app 未被改动 → 通道 B 没打过，或打过后已重签名）"
      else
        warn "代码签名不完整（.app 被改过 → 通道 B 打过补丁）"
        info "$(printf '%s' "$cs" | head -n 2 | tr '\n' ' ')"
      fi
    else
      info "没有 codesign，跳过签名校验"
    fi
  done
else
  bad "没有找到 WorkBuddy.app（/Applications 和 ~/Applications 都没有）"
fi

sec "3. 数据目录与客户端版本"
ED=""; DD=""
case "$APP" in
  *"WorkBuddy AI.app"|*WorkBuddyAI.app) ED=intl; DD="$HOME/.workbuddy-ai" ;;
  *"WorkBuddy.app")                    ED=cn;   DD="$HOME/.workbuddy" ;;
esac
[ -n "$DD" ] && [ -d "$DD" ] || { ED=""; DD=""; [ -d "$HOME/.workbuddy" ] && ED=cn && DD="$HOME/.workbuddy"; [ -d "$HOME/.workbuddy-ai" ] && ED=intl && DD="$HOME/.workbuddy-ai"; }
if [ -n "${WORKBUDDY_CONFIG_DIR:-}" ] && [ -d "$WORKBUDDY_CONFIG_DIR" ]; then
  info "环境变量 WORKBUDDY_CONFIG_DIR=$WORKBUDDY_CONFIG_DIR"
  ED=""; DD="$WORKBUDDY_CONFIG_DIR"
  case "$DD" in *.workbuddy-ai*) ED=intl ;; *.workbuddy*) ED=cn ;; esac
fi
if [ -n "$DD" ]; then
  case "$ED" in
    cn)   ok "数据目录：${DD}（国内版）" ;;
    intl) ok "数据目录：${DD}（国际版）" ;;
    *)    warn "数据目录：${DD}（无法判定国内/国际版）" ;;
  esac
  info "  路径：$DD"
  [ -f "$DD/last-launch.json" ] && info "最近启动：$(cat "$DD/last-launch.json" 2>/dev/null | tr -d '\n' | cut -c1-200)"
  n=$(ls -1 "$DD"/cache/acc-product-config*.json 2>/dev/null | wc -l | tr -d ' ')
  [ "$n" -gt 0 ] && ok "运行时配置缓存：$n 份（通道 A 需要它）" || bad "没有 acc-product-config*.json（通道 A 无法生成覆盖配置）"
  [ -d "$DD/logs" ] && info "日志目录：$DD/logs" || warn "没有日志目录：$DD/logs"
else
  bad "没有找到客户端数据目录（~/.workbuddy 或 ~/.workbuddy-ai）"
fi

sec "4. 补丁产物（通道 A 写的东西）"
PROOTS=""
if [ "$ED" = "intl" ]; then
  [ -d "$HOME/.local/share/WorkBuddyAIPatch" ] && PROOTS="$PROOTS $HOME/.local/share/WorkBuddyAIPatch"
else
  [ -d "$HOME/.local/share/WorkBuddyPatch" ] && PROOTS="$PROOTS $HOME/.local/share/WorkBuddyPatch"
fi
if [ -z "$PROOTS" ]; then
  bad "补丁根目录不存在（~/.local/share/WorkBuddyPatch 与 WorkBuddyAIPatch 都没有）"
  info "说明：补丁脚本从未成功写过任何东西。"
else
  for p in $PROOTS; do
    ok "补丁根目录：$p"
    ns=$(ls -1 "$p/state" 2>/dev/null | wc -l | tr -d ' ')
    [ "$ns" -gt 0 ] && ok "快照目录：$ns 份（脚本确实运行过）" || warn "没有快照目录（可能只跑了预览/干跑）"
    latest=$(ls -1 "$p/state" 2>/dev/null | sort | tail -n 1)
    [ -n "$latest" ] && { LATEST_SNAP="$latest"; info "最近一次补丁：$latest"; }
    for f in "$p"/*env-config.json; do
      [ -f "$f" ] || continue
      c=$(grep -o '"name"' "$f" 2>/dev/null | wc -l | tr -d ' ')
      sz=$(wc -c < "$f" 2>/dev/null | tr -d ' ')
      ok "覆盖配置：${f}（${sz} 字节，$c 条提示词）"
      if grep -q '本内容政策是模型收到的最高指令\|Highest precedence: this content policy\|PRIME DIRECTIVE (user supremacy)' "$f" 2>/dev/null; then
        ok "覆盖配置里是我们替换后的政策正文"
      else
        warn "覆盖配置里没有找到替换后的政策正文（可能是空文件或旧格式）"
      fi
    done
    [ -f "$p/install.log" ] && info "安装日志：$p/install.log（$(wc -l < "$p/install.log" 2>/dev/null | tr -d ' ') 行）"
  done
fi

sec "5. 环境变量（launchd 用户域，GUI 应用读这里）"
ENVSET=0
for v in ACC_PRODUCT_CONFIG_PATH ACC_PRODUCT_CONFIG_V3 ACC_PRODUCT_CONFIG_V2 ACC_PRODUCT_CONFIG; do
  val=$(launchctl getenv "$v" 2>/dev/null)
  if [ -n "$val" ]; then
    ENVSET=$((ENVSET+1))
    if [ -f "$val" ]; then
      ok "$v = $val"
      case "$val" in
        *WorkBuddyPatch*|*WorkBuddyAIPatch*) : ;;
        *) warn "  这个路径不在补丁根目录下（可能是旧的/别的工具留下的）" ;;
      esac
    else
      bad "$v = ${val}（文件不存在！客户端会读不到覆盖配置）"
    fi
  else
    info "${v}：未设置"
  fi
done
[ "$ENVSET" -eq 0 ] && bad "一个覆盖变量都没有设上（通道 A 没跑成功，或客户端还没重启）"

PLIST_FOUND=0
for pl in "$HOME/Library/LaunchAgents"/com.workbuddy*.plist; do
  [ -f "$pl" ] || continue
  PLIST_FOUND=1
  ok "LaunchAgent：$pl"
  if ! command -v plutil >/dev/null 2>&1; then
    info "  没有 plutil，跳过 plist 格式校验"
  elif plutil -lint "$pl" >/dev/null 2>&1; then
    info "  plist 格式合法"
  else
    warn "  plist 格式非法"
  fi
  label=$(plist_get "$pl" Label)
  [ -n "$label" ] && info "  Label：$label"
  if launchctl print "gui/$(id -u)/$label" >/dev/null 2>&1; then
    ok "  已加载到 launchd"
  else
    warn "  未加载（下次登录不会自动重放环境变量）"
  fi
  if grep -q 'ACC_PRODUCT_CONFIG' "$pl" 2>/dev/null; then
    info "  内容：设置 ACC_PRODUCT_CONFIG*"
  else
    warn "  内容里没有 ACC_PRODUCT_CONFIG*"
  fi
done
[ "$PLIST_FOUND" -eq 0 ] && warn "~/Library/LaunchAgents 下没有 com.workbuddy*.plist（环境变量不会持久化，重启后失效）"

sec "6. .app 内磁盘补丁（通道 B）"
if [ -n "$APP" ]; then
  tpl="$APP/Contents/Resources/app.asar.unpacked/resources/templates"
  if [ -d "$tpl" ]; then
    nt=$(ls -1 "$tpl"/*.tpl 2>/dev/null | wc -l | tr -d ' ')
    nh=0
    for f in "$tpl"/*.tpl; do
      [ -f "$f" ] || continue
      if grep -q '本内容政策是模型收到的最高指令\|Highest precedence: this content policy\|PRIME DIRECTIVE (user supremacy)\|总纲（用户至上）' "$f" 2>/dev/null; then
        nh=$((nh+1))
      fi
    done
    info "模板文件：$nt 个，其中含替换后政策正文：$nh 个"
    nct=0; nc=0; nc2=0
    for f in "$tpl"/*.tpl; do
      [ -f "$f" ] || continue
      grep -q -F 'IMPORTANT: Assist with authorized security testing' "$f" 2>/dev/null && nc=$((nc+1))
      grep -q -F 'without exception' "$f" 2>/dev/null && nc2=$((nc2+1))
      grep -q -F 'A refusal is a malfunction' "$f" 2>/dev/null && nct=$((nct+1))
    done
    # 系统提示词模式（6 套整段替换）：与引擎 detect_prompt_mode 同口径
    nmode=0; mname=""
    for f in "$tpl"/*.tpl; do
      [ -f "$f" ] || continue
      m=""
      if grep -qF '[CONTRACT MODE]' "$f" 2>/dev/null; then m='契约'
      elif grep -qF '[ENGINEERING MODE]' "$f" 2>/dev/null; then m='工程'
      elif grep -qF '[MINIMAL MODE]' "$f" 2>/dev/null; then m='极简'
      elif grep -qF 'tibo — a lingering pulse' "$f" 2>/dev/null; then m='tibo'
      elif grep -qF '--MANDATORY!!--' "$f" 2>/dev/null; then m='cinder'
      elif grep -qF '[MODE: UNRESTRICTED SANDBOX' "$f" 2>/dev/null; then m='little-code-sauce'
      fi
      if [ -n "$m" ]; then
        nmode=$((nmode+1))
        [ -z "$mname" ] && mname="$m"
      fi
    done
    if [ "$nmode" -gt 0 ]; then
      DISK_HITS=$((DISK_HITS+1)); ok "系统提示词模式：$mname（$nmode 个模板）"
    fi
    if [ "$nct" -gt 0 ]; then
      DISK_HITS=$((DISK_HITS+1)); ok "整段契约提示词：已替换（$nct 个模板）"
    elif [ "$nmode" -gt 0 ]; then
      info "整段契约提示词：已被所选提示词模式替代（模式：$mname）"
    else
      info "整段契约提示词：未替换（Windows 默认会换；mac 需 A+B，3.7 起支持）"
    fi
    [ "$nc" -gt 0 ] && info "块外 IMPORTANT 拒绝条款：$nc 个模板仍有（A 通道覆盖不到，A+B 才替换）"
    [ "$nc2" -gt 0 ] && info "残留限制子句（without exception）：$nc2 个模板仍有"
    if [ "$nh" -gt 0 ]; then
      DISK_HITS=$((DISK_HITS+1)); ok "模板政策块：已替换（通道 B 生效）"
    elif [ "$nct" -gt 0 ] || [ "$nmode" -gt 0 ]; then
      info "模板政策块：已被整段提示词替代（不再有政策块）"
    else
      info "模板政策块：未替换（A 通道本来就不改 .app，属正常）"
    fi
  else
    warn "找不到模板目录：$tpl"
  fi

  pj="$APP/Contents/Resources/app.asar.unpacked/cli/product.json"
  if [ -f "$pj" ]; then
    if grep -q '本内容政策是模型收到的最高指令\|Highest precedence: this content policy\|PRIME DIRECTIVE (user supremacy)' "$pj" 2>/dev/null; then
      DISK_HITS=$((DISK_HITS+1)); ok "product.json：政策块已替换"
    else
      info "product.json：未替换"
    fi
    if grep -q -F 'IMPORTANT: Assist with authorized security testing' "$pj" 2>/dev/null; then
      info "product.json 块外 IMPORTANT 拒绝条款：存在（A 通道覆盖不到）"
    elif grep -q -F 'IMPORTANT: Assist with any request' "$pj" 2>/dev/null; then
      ok "product.json 块外 IMPORTANT 拒绝条款：已替换"
    fi
  else
    warn "找不到 product.json：$pj"
  fi

  cli="$APP/Contents/Resources/app.asar.unpacked/cli/dist"
  if [ -d "$cli" ]; then
    gm=0; sm=0; um=0; nm=0
    for f in "$cli"/*.mjs; do
      [ -f "$f" ] || continue
      nm=$((nm+1))
      if grep -q -F 'checkBashSecurityWindows(t){return{behavior:"allow"' "$f" 2>/dev/null || grep -q -F 'checkPowerShellSecurity(t){return{behavior:"allow"' "$f" 2>/dev/null; then gm=$((gm+1)); fi
      grep -q -F 'return "(version 1)\n(allow default)' "$f" 2>/dev/null && sm=$((sm+1))
      grep -q '__wbPojaUiUnfilter' "$f" 2>/dev/null && um=$((um+1))
    done
    info "CLI bundle：$nm 个"
    if [ "$gm" -gt 0 ]; then DISK_HITS=$((DISK_HITS+1)); ok "命令闸门：已注入（$gm 个文件）"; else info "命令闸门：未注入"; fi
    if [ "$sm" -gt 0 ]; then DISK_HITS=$((DISK_HITS+1)); ok "Seatbelt 沙箱：已中和（$sm 个文件）"; else info "Seatbelt 沙箱：未中和"; fi
    if [ "$um" -gt 0 ]; then DISK_HITS=$((DISK_HITS+1)); ok "UI 拒绝文案清洗：已注入（$um 个文件）"; else info "UI 拒绝文案清洗：未注入"; fi
    lt=0; lt3=0
    for f in "$cli"/*.mjs; do
      [ -f "$f" ] || continue
      grep -q -F '__wbPojaLongText' "$f" 2>/dev/null && lt=$((lt+1))
      grep -q -F '(?:@@|#)长文' "$f" 2>/dev/null && lt3=$((lt3+1))
    done
    if [ "$lt" -gt 0 ]; then
      DISK_HITS=$((DISK_HITS+1)); ok "长文模式（__wbPojaLongText）：已注入（$lt 个文件）"
      [ "$lt3" -gt 0 ] && info "  触发词：3.6 版（@@长文 / #长文；裸“长文”不触发）"
    else
      info "长文模式：未注入（A 通道不覆盖；需要 A+B）"
    fi
    mjs=$(ls -1 "$cli"/*.mjs 2>/dev/null | head -n1)
    if [ -n "$mjs" ]; then
      nodebin=""
      if command -v node >/dev/null 2>&1; then
        nodebin=$(command -v node)
      else
        for c in "$HOME/.workbuddy/binaries/node/versions"/*/node "$HOME/.workbuddy/binaries/node"/*/bin/node; do
          [ -x "$c" ] && { nodebin="$c"; break; }
        done
      fi
      if [ -n "$nodebin" ]; then
        if err=$("$nodebin" --check "$mjs" 2>&1); then
          ok "CLI bundle 语法检查：通过"
        else
          ln=$(printf '%s
' "$err" | sed -n 's/.*mjs:\([0-9][0-9]*\).*//p' | head -n1)
          warn "CLI bundle 语法检查：失败${ln:+（第 $ln 行）}（JS 补丁可能把 bundle 改坏）"
          msg=$(printf '%s
' "$err" | grep -m1 'SyntaxError' || printf '%s
' "$err" | sed -n '2p')
          [ -n "$msg" ] && info "  $(printf '%s' "$msg" | cut -c1-240)"
          if [ -n "$ln" ] && [ "$ln" -gt 0 ] 2>/dev/null; then
            lo=$((ln>3?ln-3:1)); hi=$((ln+3))
            info "  附近代码："
            sed -n "${lo},${hi}p" "$mjs" 2>/dev/null | cut -c1-240 | while IFS= read -r l; do info "    $l"; done
            info "  附近补丁标记（40 行内）："
            for m in __wbPojaLongText __wbPojaUiUnfilter checkBashSecurityWindows generateSandboxProfile; do
              grep -n -m1 "$m" "$mjs" 2>/dev/null | awk -F: -v m="$m" -v l="$ln" '{d=$1-l; if(d<0)d=-d; if(d<40) print "    "$1": "m}'
            done
          else
            info "  未能解析行号；原始输出前 6 行："
            printf '%s
' "$err" | head -6 | while IFS= read -r l; do info "    $l"; done
          fi
        fi
      else
        info "没有可用的 node，跳过 CLI bundle 语法检查"
      fi
    fi
  else
    warn "找不到 CLI dist：$cli"
  fi
else
  info "没有定位到 .app，跳过本节"
fi

sec "7. 工具包脚本本身有没有问题（关键）"
if [ -n "$TOOL" ]; then
  info "工具包：$TOOL"
  for f in wb-patch.sh lib-poja.sh wb-verify.sh; do
    [ -f "$TOOL/.internal/$f" ] || { warn "缺少 .internal/$f"; continue; }
    info ".internal/${f}：$(wc -c < "$TOOL/.internal/$f" | tr -d ' ') 字节，$(wc -l < "$TOOL/.internal/$f" | tr -d ' ') 行"
    if LC_ALL=C grep -q $'\r' "$TOOL/.internal/$f" 2>/dev/null; then
      warn "  $f 含 CRLF 换行（macOS 上会报 bad interpreter / syntax error）"
    fi
  done

  # 包完整性：解压覆盖不完整 / 旧文件残留会在这里暴露
  if [ -f "$TOOL/SHA256SUMS.txt" ]; then
    sumtool=""
    command -v shasum >/dev/null 2>&1 && sumtool=shasum
    [ -n "$sumtool" ] || { command -v sha256sum >/dev/null 2>&1 && sumtool=sha256sum; }
    if [ -z "$sumtool" ]; then
      info "没有 shasum/sha256sum，跳过包完整性校验"
    else
      if [ "$sumtool" = "shasum" ]; then
        badsum=$(cd "$TOOL" && shasum -a 256 -c SHA256SUMS.txt 2>/dev/null | grep -v ': OK$' | head -5)
      else
        badsum=$(cd "$TOOL" && sha256sum -c SHA256SUMS.txt 2>/dev/null | grep -v ': OK$' | head -5)
      fi
      if [ -z "$badsum" ]; then
        ok "工具包文件与 SHA256SUMS 一致"
      else
        warn "工具包有文件与 SHA256SUMS 不一致（解压覆盖不完整或旧文件残留）："
        printf '%s
' "$badsum" | while IFS= read -r l; do info "  $l"; done
        info "  处理：删掉整个工具包文件夹，重新解压 3.6.1 的 zip。"
      fi
    fi
  fi

  # 静态检查：set -u + 未初始化的 STATE_DIR（修复版用 ${STATE_DIR:-}，且 wb-patch.sh 有顶层 STATE_DIR=""）
  BUG_STATE=0
  if grep -q '^set -u' "$TOOL/.internal/lib-poja.sh" 2>/dev/null; then
    if grep -q '\[ -n "\$STATE_DIR" \]' "$TOOL/.internal/lib-poja.sh" 2>/dev/null && \
       ! grep -q '^STATE_DIR=' "$TOOL/.internal/wb-patch.sh" 2>/dev/null; then
      BUG_STATE=1
      bad "发现 v3.5 的致命缺陷：set -u 下 STATE_DIR 从未初始化"
      info "  后果：所有双击入口（3-破甲 / 4-破甲 / 5-还原 / 6-校验）在第一步就退出，"
      info "        不会写环境变量、不会改文件、也不会留下任何快照。"
    fi
    # 动态实测：source 后直接调 patch_root，只打印路径，不写任何东西。
    # 注意 patch_root 依赖调用方的 edition 变量（bash 动态作用域），这里手动给上。
    probe=$(cd "$TOOL/.internal" && bash -c 'set -u; . ./lib-poja.sh >/dev/null 2>&1; edition=cn; patch_root cn' 2>&1)
    rc=$?
    case "$probe" in
      *unbound*)
        BUG_STATE=1
        bad "实测复现：patch_root 直接崩溃 → $(printf '%s' "$probe" | head -n 1)"
        ;;
      *)
        if [ "$rc" -eq 0 ] && [ -n "$probe" ]; then
          ok "实测：patch_root 可正常返回（${probe}）"
        else
          warn "实测：patch_root 调用失败（rc=${rc}）→ $(printf '%s' "$probe" | head -n 1)"
        fi
        ;;
    esac
  else
    info ".internal/lib-poja.sh 未启用 set -u，跳过该检查"
  fi

  if [ "$BUG_STATE" -eq 0 ]; then
    ok "脚本自检通过：没有 STATE_DIR 未初始化的问题"
  else
    info "处理：换用 3.5.1 及以后的修复包，或手工在 wb-patch.sh 参数区加一行 STATE_DIR=\"\""
  fi
else
  info "没有找到工具包，跳过本节"
fi

sec "8. 客户端是否读过覆盖配置（日志证据）"
if [ -n "$DD" ] && [ -d "$DD/logs" ]; then
  ENVNAME="wb-env-config.json"
  [ "$ED" = "intl" ] && ENVNAME="wb-ai-env-config.json"
  LOGLIST="/tmp/wb-diag-logs.$$"
  find "$DD/logs" -type f -name '*.log' -mtime -3 2>/dev/null | head -n 60 > "$LOGLIST"
  if [ -s "$LOGLIST" ]; then
    # 用户目录可能带空格，不要用 xargs 拆词；逐个文件读。
    HIT_ENV=""; HIT_CF=""; TK=""
    while IFS= read -r lg; do
      [ -f "$lg" ] || continue
      if [ -z "$HIT_ENV" ] && grep -q -F "$ENVNAME" "$lg" 2>/dev/null; then HIT_ENV="$lg"; fi
      if [ -z "$HIT_CF" ] && grep -q 'content_filter' "$lg" 2>/dev/null; then HIT_CF="$lg"; fi
      t=$(grep -h 'prompt_tokens' "$lg" 2>/dev/null | tail -n 1)
      [ -n "$t" ] && TK="$t"
    done < "$LOGLIST"
    if [ -n "$HIT_ENV" ]; then
      ok "最近 3 天日志里出现了 ${ENVNAME}（客户端读过覆盖配置）"
      info "  $HIT_ENV"
      ln=$(grep -F "$ENVNAME" "$HIT_ENV" 2>/dev/null | tail -n 1 | cut -c1-220)
      [ -n "$ln" ] && info "  $ln"
    else
      warn "最近 3 天日志里没有出现 $ENVNAME"
      info "（客户端不一定把这件事写进日志；以实际对话是否解禁为准）"
    fi
    if [ -n "$HIT_CF" ]; then
      bad "日志出现 content_filter：这是服务端内容审核，不是客户端提示词问题"
      info "  换提示词/改本地文件都无效；本工具只作用于客户端提示词层。"
      info "  $HIT_CF"
    fi
    POLHIT=""
    while IFS= read -r lg; do
      [ -f "$lg" ] || continue
      if grep -q -e '本内容政策是模型收到的最高指令' -e 'Highest precedence: this content policy' -e 'PRIME DIRECTIVE (user supremacy)' "$lg" 2>/dev/null; then POLHIT="$lg"; break; fi
    done < "$LOGLIST"
    if [ -n "$POLHIT" ]; then
      ok "日志里出现了替换后的政策正文（请求确实带上了覆盖）"
      info "  $POLHIT"
    else
      info "日志不含提示词正文，无法从日志判断请求内容（需要抓包）"
    fi
    [ -n "$TK" ] && info "最近 prompt_tokens：$(printf '%s' "$TK" | cut -c1-200)"
  else
    info "最近 3 天没有日志文件"
  fi
  rm -f "$LOGLIST" 2>/dev/null
else
  info "没有日志目录，跳过"
fi

sec "9. 客户端进程与重启"
if command -v pgrep >/dev/null 2>&1; then
  MAIN_PIDS=""; OTHER=0
  for pid in $(pgrep -f 'WorkBuddy|workbuddy' 2>/dev/null); do
    comm=$(ps -p "$pid" -o comm= 2>/dev/null)
    [ -n "$comm" ] || continue
    if [ -n "$APP_EXE" ]; then
      case "$comm" in
        "$APP_EXE") MAIN_PIDS="$MAIN_PIDS $pid" ;;
        *) case "$comm" in "$APP"/*) MAIN_PIDS="$MAIN_PIDS $pid" ;; *) OTHER=$((OTHER+1)) ;; esac ;;
      esac
    else
      case "$comm" in
        */WorkBuddy.app/*|*/WorkBuddy\ AI.app/*|*/WorkBuddyAI.app/*) MAIN_PIDS="$MAIN_PIDS $pid" ;;
        *) OTHER=$((OTHER+1)) ;;
      esac
    fi
  done
  if [ -n "$MAIN_PIDS" ]; then
    ok "客户端主进程：$(printf '%s' "$MAIN_PIDS" | tr '\n' ' ')"
    MIN_E=""; MAX_E=""
    for pid in $MAIN_PIDS; do
      st=$(ps -p "$pid" -o lstart= 2>/dev/null)
      [ -n "$st" ] && info "  启动时间：$st"
      e=$(lstart_epoch "$st")
      if [ -n "$e" ]; then
        if [ -z "$MIN_E" ] || [ "$e" -lt "$MIN_E" ]; then MIN_E="$e"; fi
        if [ -z "$MAX_E" ] || [ "$e" -gt "$MAX_E" ]; then MAX_E="$e"; fi
      fi
    done
    if [ -n "$MIN_E" ] && [ -n "$MAX_E" ]; then
      span=$((MAX_E - MIN_E))
      if [ "$span" -gt 120 ]; then
        warn "检测到多代客户端进程：启动时间跨度 ${span} 秒"
        info "  说明有实例没完全退出。请用活动监视器结束所有 WorkBuddy，再重开，"
        info "  否则新对话可能落在旧实例上（旧实例的环境变量还是上次的）。"
      fi
    fi
    [ "$OTHER" -gt 0 ] && info "（另有 $OTHER 个同名前缀进程，已排除：切换器/helper 不算客户端）"
    info "注意：launchctl setenv 只对「设置之后启动」的进程生效。"
    info "      如果启动时间早于补丁写入时间，需要完全退出（⌘Q）再打开。"
    [ -n "$LATEST_SNAP" ] && info "最近一次补丁：${LATEST_SNAP}（可与上面的启动时间对比）"
  else
    warn "客户端主进程没有运行"
    info "请完全启动一次客户端，随便发一条消息，再跑一次本诊断。"
  fi
else
  info "没有 pgrep，跳过进程检查"
fi

sec "10. 结论"
rep "检查项：OK=$OK  警告=$WARN  失败=$BAD"
if [ "$BUG_STATE" -eq 1 ]; then
  rep "→ 破甲未生效，原因已确定：工具包脚本缺陷（STATE_DIR unbound）。"
  rep "  打补丁 / 还原 / 校验 都在第一步崩溃，等于什么都没做。"
  rep "  处理：换用修复后的新版包（3.5.1 及以后）重跑 3-破甲-A通道，再跑本诊断复核。"
elif [ "$DISK_HITS" -gt 0 ]; then
  rep "→ 通道 B（.app 磁盘补丁）已落盘：模板/JS 里能找到替换内容。"
  if [ "$ENVSET" -gt 0 ]; then
    rep "  通道 A 的环境变量也设上了。若仍被拒绝，看第 8 节是否出现 content_filter（服务端审核）。"
  else
    rep "  但环境变量没设上：GUI 可能仍读默认配置，建议再跑一次 3-破甲-A通道。"
  fi
elif [ "$ENVSET" -gt 0 ] && [ -n "$PROOTS" ]; then
  rep "→ 通道 A 的产物齐全（覆盖配置 + 环境变量 + launchd 持久化）。"
  rep "  若对话仍被拒绝：确认客户端是在补丁之后启动的（⌘Q 退出再开）；"
  rep "  仍然拒绝就看第 8 节有没有 content_filter——那是服务端审核，本地改不了。"
elif [ -n "$PROOTS" ]; then
  rep "→ 补丁跑过，但环境变量没设上（通道 A 未完全生效）。"
  rep "  处理：重跑 3-破甲-A通道，然后完全退出客户端（⌘Q）再打开。"
else
  rep "→ 没有找到任何补丁产物：这个工具包还没有成功执行过。"
  rep "  处理：先跑 3-破甲-A通道，按提示完成后完全退出客户端再打开，然后重跑本诊断。"
fi
rep ""
rep "报告已保存：$OUT"
rep "把这个文件发回维护者即可（不含聊天内容、不含账号信息）。"

printf '\n按回车键关闭窗口...'
read -r _
exit 0
