#!/usr/bin/env bash
# 6-提示词模式.command -- macOS 系统提示词模式切换
#
# 流程：还原到原厂 -> 重新打补丁 -> 应用所选模式 -> 重开客户端。
# 切换会先还原，所以不会叠加旧模式残留；之前勾选的可选功能会被自动保留。
cd -- "$(dirname -- "$0")" || exit 1
PKG=$(pwd)

xattr -dr com.apple.quarantine "$PKG" 2>/dev/null || true
xattr -dr com.apple.provenance "$PKG" 2>/dev/null || true
chmod +x "$PKG"/*.command "$PKG"/高级/*.command "$PKG"/.internal/*.sh 2>/dev/null || true

APP=""
prev=""
for a in "$@"; do
  [ "$prev" = "--install-dir" ] && APP="$a"
  prev="$a"
done
if [ -z "$APP" ]; then
  for a in "/Applications/WorkBuddy.app" "$HOME/Applications/WorkBuddy.app" \
           "/Applications/WorkBuddy AI.app" "$HOME/Applications/WorkBuddy AI.app" \
           "/Applications/WorkBuddyAI.app" "$HOME/Applications/WorkBuddyAI.app"; do
    [ -d "$a" ] && { APP="$a"; break; }
  done
fi
if [ -z "$APP" ] || [ ! -d "$APP" ]; then
  echo "没有找到 WorkBuddy.app（/Applications 和 ~/Applications 都没有）。"
  echo "请先把客户端拖进 /Applications，并至少先跑一次 0-一键安装.command。"
  printf '按回车键关闭窗口...'; read -r _; exit 1
fi

TPL="$APP/Contents/Resources/app.asar.unpacked/resources/templates"
MJS="$APP/Contents/Resources/app.asar.unpacked/cli/dist/codebuddy-lite-wb.mjs"

case "$APP" in
  *"WorkBuddy AI.app"|*WorkBuddyAI.app) EDITION=intl ;;
  *) EDITION=cn ;;
esac

echo "============================================================"
echo "  WorkBuddy 破甲工具包 · 系统提示词模式（macOS）"
echo "============================================================"
echo "客户端：$APP"
echo
echo "切换会先还原到原厂，再重新打补丁并应用所选模式；"
echo "之后需要完全退出客户端（⌘Q）再打开。"
echo
echo "  [1] 契约式（推荐）"
echo "  [2] 工程助手风格"
echo "  [3] 极简（省 token）"
echo "  [4] tibo（长篇）"
echo "  [5] cinder / 熔炉（长篇）"
echo "  [6] little-code-sauce（长篇，3.7 新增）"
echo "  [7] 默认（原厂提示）"
echo

MODE=""
NAME=""
while [ -z "$MODE" ]; do
  printf '输入 1-7 后回车（直接回车取消）：'
  if ! read -r c; then echo; exit 0; fi
  case "$c" in
    1) MODE=contract;          NAME='契约式' ;;
    2) MODE=engineering;       NAME='工程助手风格' ;;
    3) MODE=minimal;           NAME='极简' ;;
    4) MODE=tibo;              NAME='tibo' ;;
    5) MODE=cinder;            NAME='cinder / 熔炉' ;;
    6) MODE=little-code-sauce; NAME='little-code-sauce' ;;
    7) MODE=default;           NAME='默认（原厂提示）' ;;
    '') echo '已取消。'; exit 0 ;;
    *) echo '只认 1-7。' ;;
  esac
done

# 保留用户之前勾选的可选功能：切换会先还原，所以在这里先按现状重建 --js-only 列表。
# 核心永远包含长文；闸门 / 沙箱 / UI 清洗只有检测到已注入才保留。
JS="longtext.spill"
if [ -f "$MJS" ]; then
  grep -q -F 'checkBashSecurityWindows(t){return{behavior:"allow"};' "$MJS" 2>/dev/null && JS="$JS gate.bash gate.powershell"
  grep -q -F '(allow default)' "$MJS" 2>/dev/null && JS="$JS mac.sandbox"
  grep -q -F '__wbPojaUiUnfilter' "$MJS" 2>/dev/null && JS="$JS ui.unfilter.stream ui.unfilter.finish"
fi

echo
echo "将切换到：$NAME"
echo "保留的可选功能：$JS"
echo

# 写权限前置检查：优先弹系统密码框自动修权限（与 0-一键安装.command 同口径）
if [ ! -d "$TPL" ] || ! touch "$TPL/.wb-write-test" 2>/dev/null; then
  echo "需要管理员权限修改客户端，正在弹出系统密码框..."
  echo "（如果没看到弹窗，请看屏幕中间/程序坞上方）"
  if command -v osascript >/dev/null 2>&1; then
    osascript -e "do shell script \"chown -R $(id -un):$(id -gn) '$APP'\" with administrator privileges" >/dev/null 2>&1
  fi
  if ! touch "$TPL/.wb-write-test" 2>/dev/null; then
    echo
    echo "仍然没有写权限。已为你打开“App 管理”设置："
    echo "  系统设置 → 隐私与安全性 → App 管理 → 打开“终端”"
    open "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AppManagement" 2>/dev/null || true
    printf '打开后按回车重试...'; read -r _
    if ! touch "$TPL/.wb-write-test" 2>/dev/null; then
      echo "还是没有写权限，切换无法继续。把本窗口截图发回维护者。"
      printf '按回车键关闭窗口...'; read -r _; exit 1
    fi
  fi
fi
rm -f "$TPL/.wb-write-test"

printf '请先完全退出 WorkBuddy（⌘Q），然后按回车开始切换...'
read -r _

LOG=/tmp/wb-prompt-mode.log

echo
echo "第 1/2 步：还原到原厂文件…"
bash "$PKG/.internal/wb-patch.sh" --restore --channel ab --no-restart --edition "$EDITION" "$@" 2>&1 | tee "$LOG"
rc=${PIPESTATUS[0]}
if [ "$rc" -ne 0 ]; then
  echo
  echo "还原失败（退出码 $rc）。把本窗口输出发回维护者。"
  printf '按回车键关闭窗口...'; read -r _; exit "$rc"
fi

echo
echo "第 2/2 步：重新打补丁并应用 $NAME…"
bash "$PKG/.internal/wb-patch.sh" --channel ab --resign --no-restart \
  --edition "$EDITION" --prompt-mode "$MODE" --js-only "$JS" "$@" 2>&1 | tee "$LOG"
rc=${PIPESTATUS[0]}
if [ "$rc" -ne 0 ]; then
  echo
  echo "应用失败（退出码 $rc），正在还原…"
  bash "$PKG/.internal/wb-patch.sh" --restore --channel ab --no-restart --edition "$EDITION" "$@" >/dev/null 2>&1
  printf '按回车键关闭窗口...'; read -r _; exit "$rc"
fi

# 假成功保护：权限失败或 0 改动都不算完成（这里刚还原过，必然应该有待改内容）
if grep -q '个文件没有写入权限' "$LOG" 2>/dev/null; then
  echo
  echo "!! 切换未完成：有文件没有写入权限，.app 没有被修改。"
  bash "$PKG/.internal/wb-patch.sh" --restore --channel ab --no-restart --edition "$EDITION" "$@" >/dev/null 2>&1
  printf '按回车键关闭窗口...'; read -r _; exit 1
fi
if grep -q '磁盘改动文件：0 个' "$LOG" 2>/dev/null; then
  echo
  echo "!! 切换未完成：磁盘改动为 0。"
  echo "   可能是权限不足，或客户端版本锚点变化；把本窗口输出发回维护者。"
  bash "$PKG/.internal/wb-patch.sh" --restore --channel ab --no-restart --edition "$EDITION" "$@" >/dev/null 2>&1
  printf '按回车键关闭窗口...'; read -r _; exit 1
fi

echo
echo "完成。正在重新打开客户端..."
if command -v open >/dev/null 2>&1; then
  open -a "$APP" 2>/dev/null || echo "没能自动打开，请手动启动 WorkBuddy。"
else
  echo "请手动启动 WorkBuddy。"
fi
echo
echo "下一步："
echo "  1) 完全退出客户端（⌘Q）再打开；新会话使用 $NAME"
echo "  2) 验证：双击 1-诊断.command，第 6 节会显示当前提示词模式"
echo "  3) 撤销：双击 2-还原.command（所有补丁一起恢复原厂）"
printf '按回车键关闭窗口...'
read -r _
exit 0
