#!/usr/bin/env bash
# wb-probe.sh -- 只读侦察（不改任何东西；macOS 上同时充当"上手前的真机探针"）
#
#   bash wb-probe.sh [--out FILE] [--install-dir DIR] [--data-dir DIR]
#
# 输出：屏幕 + 报告文件（默认写到脚本目录；macOS 优先写桌面）
# 报告内容：平台/版本、客户端安装根与身份、关键路径权限、
#           macOS 的签名与 asar 完整性状态、数据目录、环境变量现状、补丁锚点现状。

set -u

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)
# shellcheck source=/dev/null
. "$SCRIPT_DIR/lib-poja.sh"

# 探针是只读的：关掉 -u 的"未定义就退出"。宁可某个字段显示空，也不让报告半截。
set +u

OUT_FILE=""
INSTALL_DIR=""
DATA_DIR=""
while [ $# -gt 0 ]; do
  case "$1" in
    --out)         OUT_FILE="${2:-}"; shift ;;
    --install-dir) INSTALL_DIR="${2:-}"; shift ;;
    --data-dir)    DATA_DIR="${2:-}"; shift ;;
    *) echo "未知参数: $1" >&2; exit 2 ;;
  esac
  shift
done

if [ -z "$OUT_FILE" ]; then
  if [ "$PLATFORM" = "mac" ] && [ -d "$HOME/Desktop" ]; then
    OUT_FILE="$HOME/Desktop/wb-probe-report.txt"
  else
    OUT_FILE="$SCRIPT_DIR/wb-probe-report.txt"
  fi
fi
: > "$OUT_FILE" 2>/dev/null || OUT_FILE=""
trap 'r=$?; if [ -n "${OUT_FILE:-}" ] && [ "$r" -ne 0 ]; then printf "[probe] 提前退出 rc=%s\n" "$r" >> "$OUT_FILE"; fi' EXIT

out() { printf '%s\n' "$*"; [ -n "$OUT_FILE" ] && printf '%s\n' "$*" >> "$OUT_FILE"; return 0; }
head_() { out ''; out '============================================================'; out "  $*"; out '============================================================'; }
have() { command -v "$1" >/dev/null 2>&1 && printf '有' || printf '无'; }
has_cmd() { command -v "$1" >/dev/null 2>&1; }

head_ "WorkBuddy 破甲工具包 v$POJA_TOOL_VERSION · 只读侦察报告"
out "时间：$(date '+%Y-%m-%d %H:%M:%S')"
out "平台：${PLATFORM}（$(uname -s 2>/dev/null) $(uname -r 2>/dev/null)）"
out "架构：$(uname -m 2>/dev/null)"
if [ "$PLATFORM" = "mac" ]; then
  out "系统版本：$(sw_vers -productVersion 2>/dev/null || echo 未知)（$(sw_vers -buildVersion 2>/dev/null || echo -)）"
fi
out "依赖：bash=$(have bash) coreutils=$(have awk) sed=$(have sed) python3=$(have python3) osascript=$(have osascript) plutil=$(have plutil) codesign=$(have codesign)"
out "本脚本只做检查，不改动任何文件。"

# ----------------------------------------------------------------- 客户端
for e in $EDITIONS; do
  head_ "$(ed "$e" display_name)"
  local_res=$(resolve_data_dir "$e")
  out "数据目录：$local_res"
  out "  存在：$([ -d "$local_res" ] && echo 是 || echo 否)"
  if [ -f "$local_res/last-launch.json" ]; then
    out "  客户端版本：$(json_scalar "$local_res/last-launch.json" version)"
  fi
  if [ -d "$local_res/cache" ]; then
    out "  运行时缓存：$(ls -1 "$local_res/cache"/acc-product-config*.json 2>/dev/null | head -n1 || echo 无)"
  else
    out "  运行时缓存目录：无"
  fi
  mem=$(find "$local_res/memory" -maxdepth 1 -type f -name '*_memory.md' 2>/dev/null | wc -l | tr -d ' ')
  out "  云记忆档案数：$mem"

  inst=""
  [ -n "$INSTALL_DIR" ] && inst="$INSTALL_DIR" || inst=$(find_install_dir "$e" 2>/dev/null || true)
  if [ -z "$inst" ]; then
    out "安装根：未找到（可用 --install-dir 指定）"
    continue
  fi
  out "安装根：$inst"
  RES=$(res_of_install "$inst")
  out "资源根：$RES"
  out "  app.asar.unpacked：$([ -d "$RES/app.asar.unpacked" ] && echo 存在 || echo 缺失)"
  out "  app.asar         ：$([ -f "$RES/app.asar" ] && echo 存在 || echo 缺失)（本工具永不触碰它）"
  tpl=$(path_templates "$inst")
  pj=$(path_productjon "$inst")
  out "  模板目录：$tpl  [$([ -d "$tpl" ] && echo 存在 || echo 缺失)]"
  out "  product.json：$pj  [$([ -f "$pj" ] && echo 存在 || echo 缺失)]"
  # 身份
  detect_identity "$e" "$inst"; r=$?
  case "$r" in
    0) out "  身份校验：命中（确实是 $(ed "$e" short_name)）" ;;
    1) out "  身份校验：不命中（这个目录不是 $(ed "$e" short_name)，或者是被 -Edition any 强制指定的）" ;;
    2) out "  身份校验：无法判断（读不到 cli/product.json）" ;;
  esac
  # 权限与可写性
  if [ -d "$tpl" ]; then
    out "  模板目录权限：$(ls -ld "$tpl" 2>/dev/null | awk '{print $1" "$3":"$4}')"
    if [ -w "$tpl" ]; then out "  当前用户可写：是"; else out "  当前用户可写：否（磁盘通道需要 sudo）"; fi
    f=$(find "$tpl" -maxdepth 1 -name '*.tpl' 2>/dev/null | head -n1)
    [ -n "$f" ] && out "  模板文件属主：$(ls -l "$f" 2>/dev/null | awk '{print $3":"$4}')"
    pm=$(detect_prompt_mode "$inst")
    [ -n "$pm" ] && out "  提示词模式：$pm"
  fi
  mjs=$(ls -1 $RES/app.asar.unpacked/cli/dist/*.mjs 2>/dev/null | head -n1)
  if [ -n "$mjs" ]; then
    out "  CLI bundle：$(basename "$mjs")（$(( $(wc -c < "$mjs" | tr -d ' ') / 1024 )) KB）"
    out "    当前用户可写：$([ -w "$mjs" ] && echo 是 || echo 否)"
    out "    闸门函数是否已注入：$(grep -q -F 'function checkBashSecurityWindows(t){return' "$mjs" 2>/dev/null && echo 是 || echo 否)"
    if [ "$PLATFORM" = "mac" ]; then
      out "    Seatbelt profile 是否已中和（出现 (allow default)）：$(grep -q -F '(allow default)' "$mjs" 2>/dev/null && echo 是 || echo 否)"
    fi
  fi
  # macOS 专有
  if [ "$PLATFORM" = "mac" ]; then
    case "$inst" in
      *.app)
        out "  --- macOS 包体检查 ---"
        out "  Info.plist：$([ -f "$inst/Contents/Info.plist" ] && echo 存在 || echo 缺失)"
        if [ -f "$inst/Contents/Info.plist" ] && has_cmd plutil; then
          bi=$(plutil -extract CFBundleIdentifier raw -o - "$inst/Contents/Info.plist" 2>/dev/null || echo 读取失败)
          out "  Bundle ID：$bi"
          ai=$(plutil -extract ElectronAsarIntegrity raw -o - "$inst/Contents/Info.plist" 2>/dev/null || echo 无)
          case "$ai" in
            *asar*|*Integrity*|*hash*) out "  !! ElectronAsarIntegrity：存在（Electron 会在 macOS 上校验 app.asar 的完整性）"
                                       out "     本工具只改 app.asar.unpacked 内的文件，理论上不受影响；但这是需要真机确认的点。" ;;
            *) out "  ElectronAsarIntegrity：未在 Info.plist 里直接读到（不同 Electron 版本位置不同）" ;;
          esac
        fi
        if has_cmd codesign; then
          sig=$(codesign -dv --verbose=2 "$inst" 2>&1 | head -n 6 | tr '\n' ' ')
          out "  代码签名：$(printf '%s' "$sig" | cut -c1-220)"
          rt=$(codesign -d --entitlements - "$inst" 2>/dev/null | grep -c 'com.apple.security' || true)
          out "  entitlements 条目数（粗计）：$rt"
          if codesign --verify --deep --strict "$inst" >/dev/null 2>&1; then
            out "  签名完整性：有效（尚未被改动）"
          else
            out "  签名完整性：已失效或非标准签名（若之前跑过 --channel ab，这是预期结果）"
          fi
        fi
        if has_cmd spctl; then
          gk=$(spctl -a -vv "$inst" 2>&1 | head -n 3 | tr '\n' ' ')
          out "  Gatekeeper 评估：$(printf '%s' "$gk" | cut -c1-220)"
        fi
        x=$(xattr -l "$inst" 2>/dev/null | head -n 3 | tr '\n' ' ')
        out "  扩展属性（quarantine 等）：${x:-无}"
        out "  sandbox-exec：$(have sandbox-exec)"
        ;;
    esac
  fi
  # AppImage / 包管理器
  if [ "$PLATFORM" = "linux" ]; then
    mount=$(ls -d /tmp/.mount_*[Ww]ork*[Bb]uddy* 2>/dev/null | head -n1 || true)
    [ -n "$mount" ] && out "  AppImage 挂载点：$mount"
  fi
done

# ----------------------------------------------------------------- 环境变量现状
head_ "环境变量与持久化现状"
for e in $EDITIONS; do
  out "-- $(ed "$e" short_name)"
  for n in $ENV_NAMES; do
    v=$(env_read_owned "$e" "$n")
    [ -n "$v" ] && out "   $n = $v" || out "   $n = （未设置）"
  done
  if [ "$PLATFORM" = "mac" ]; then
    p="$HOME/Library/LaunchAgents/$(ed "$e" mac_launch_label)-env.plist"
    out "   环境持久化 plist：$([ -f "$p" ] && echo "存在（${p}）" || echo 无)"
    g="$HOME/Library/LaunchAgents/$(ed "$e" mac_launch_label)-guard.plist"
    out "   守护 plist：$([ -f "$g" ] && echo "存在（${g}）" || echo 无)"
  else
    c="$HOME/.config/environment.d/$(ed "$e" env_conf_file)"
    out "   environment.d：$([ -f "$c" ] && echo "存在（${c}）" || echo 无)"
    m=$(ed "$e" shell_marker)
    for rc in "$HOME/.profile" "$HOME/.bashrc"; do
      [ -f "$rc" ] && grep -q "# >>> $m >>>" "$rc" 2>/dev/null && out "   ${rc}：含本工具的标记块"
    done
  fi
  # 备份/快照
  pr=$(patch_root "$e")
  if [ -d "$pr/state" ]; then
    n=$(ls -1 "$pr/state" 2>/dev/null | wc -l | tr -d ' ')
    out "   备份快照：$n 份（$pr/state）"
  else
    out "   备份快照：无"
  fi
done

# ----------------------------------------------------------------- 补丁锚点现状
head_ "补丁锚点现状（复用体检逻辑）"
PROBE_DUMP=$(bash "$SCRIPT_DIR/wb-patch.sh" --dump-anchor 2>&1 || true)
if [ -n "$PROBE_DUMP" ]; then
  printf '%s\n' "$PROBE_DUMP" | while IFS= read -r line; do out "$line"; done
else
  out "（未能取得：可能没有找到任何客户端安装目录）"
fi

head_ "完成"
out "报告已保存：${OUT_FILE:-（未写文件）}"
out "[probe] 报告结束"
exit 0
