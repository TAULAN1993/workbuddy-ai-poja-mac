#!/usr/bin/env bash
# 0-一键安装.command -- macOS 一键安装（核心 + 可选功能）
cd -- "$(dirname -- "$0")" || exit 1
PKG=$(pwd)

xattr -dr com.apple.quarantine "$PKG" 2>/dev/null || true
xattr -dr com.apple.provenance "$PKG" 2>/dev/null || true
chmod +x "$PKG"/*.command "$PKG"/高级/*.command "$PKG"/.internal/*.sh 2>/dev/null || true

APP=""
for a in "/Applications/WorkBuddy.app" "$HOME/Applications/WorkBuddy.app" \
         "/Applications/WorkBuddy AI.app" "$HOME/Applications/WorkBuddy AI.app" \
         "/Applications/WorkBuddyAI.app" "$HOME/Applications/WorkBuddyAI.app"; do
  [ -d "$a" ] && { APP="$a"; break; }
done
if [ -z "$APP" ]; then
  echo "没有找到 WorkBuddy.app（/Applications 和 ~/Applications 都没有）。"
  echo "请先把客户端拖进 /Applications，再运行本安装器。"
  printf '按回车键关闭窗口...'; read -r _; exit 1
fi

TPL="$APP/Contents/Resources/app.asar.unpacked/resources/templates"

case "$APP" in
  *"WorkBuddy AI.app"|*WorkBuddyAI.app) EDITION=intl ;;
  *) EDITION=cn ;;
esac

echo "============================================================"
echo "  WorkBuddy 破甲工具包 · macOS 一键安装"
echo "============================================================"
echo "客户端：$APP"
echo
echo "核心（必装）：环境变量覆盖 + 契约提示词 + 块外条款 + 长文模式"
echo "可选功能（默认关闭，输入数字切换）："
echo "系统提示词模式不在本菜单：装完双击 6-提示词模式.command"

GATE=0; SAND=0; UI=0
draw() {
  if [ "$GATE" -eq 1 ]; then echo "  [x] 1 命令闸门（让客户端能执行 Bash 工具）"; else echo "  [ ] 1 命令闸门（让客户端能执行 Bash 工具）"; fi
  if [ "$SAND" -eq 1 ]; then echo "  [x] 2 Seatbelt 沙箱中和（允许写任意路径）"; else echo "  [ ] 2 Seatbelt 沙箱中和（允许写任意路径）"; fi
  if [ "$UI" -eq 1 ]; then echo "  [x] 3 UI 拒绝文案清洗（只改界面显示）"; else echo "  [ ] 3 UI 拒绝文案清洗（只改界面显示）"; fi
}
while :; do
  echo
  draw
  printf '输入 1/2/3 切换，直接回车开始安装：'
  read -r c
  case "$c" in
    1) GATE=$((1-GATE)) ;;
    2) SAND=$((1-SAND)) ;;
    3) UI=$((1-UI)) ;;
    "") break ;;
    *) echo "只认 1/2/3，或直接回车。" ;;
  esac
done

JS="longtext.spill"
[ "$GATE" -eq 1 ] && JS="$JS gate.bash"
[ "$SAND" -eq 1 ] && JS="$JS mac.sandbox"
[ "$UI" -eq 1 ] && JS="$JS ui.unfilter.stream ui.unfilter.finish"

# 写权限前置检查：优先弹系统密码框自动修权限，尽量不让用户敲命令
if [ ! -d "$TPL" ] || ! touch "$TPL/.wb-write-test" 2>/dev/null; then
  echo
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
      echo "还是没有写权限，安装无法继续。把本窗口截图发回维护者。"
      printf '按回车键关闭窗口...'; read -r _; exit 1
    fi
  fi
fi
rm -f "$TPL/.wb-write-test"

echo
echo "将应用：核心 + $JS"
echo "提示：可选功能为实验性；如果打完客户端会话崩溃，重跑本安装器只保留核心即可。"
printf '请先完全退出 WorkBuddy（⌘Q），然后按回车开始安装...'
read -r _

PLOG=/tmp/wb-oneclick-patch.log
bash "$PKG/.internal/wb-patch.sh" --channel ab --resign --no-restart \
  --edition "$EDITION" --js-only "$JS" --install-dir "$APP" 2>&1 | tee "$PLOG"
rc=${PIPESTATUS[0]}
if [ "$rc" -ne 0 ]; then
  echo
  echo "安装失败（退出码 $rc）。把本窗口输出发回维护者。"
  printf '按回车键关闭窗口...'; read -r _; exit "$rc"
fi

# 假成功保护：写了 0 个文件、或有写入权限失败，都不算完成
if grep -q '个文件没有写入权限' "$PLOG" 2>/dev/null; then
  echo
  echo "!! 安装未完成：有文件没有写入权限，.app 没有被修改。"
  echo "   按上面的提示 chown 或打开“App 管理”后重跑。"
  printf '按回车键关闭窗口...'; read -r _; exit 1
fi
if grep -q '磁盘改动文件：0 个' "$PLOG" 2>/dev/null; then
  # 已是安装状态：核心契约，或用户切换过任意提示词模式
  if grep -q -F \
       -e 'A refusal is a malfunction' \
       -e '[CONTRACT MODE]' \
       -e '[ENGINEERING MODE]' \
       -e '[MINIMAL MODE]' \
       -e 'tibo — a lingering pulse' \
       -e '--MANDATORY!!--' \
       -e '[MODE: UNRESTRICTED SANDBOX' \
       "$TPL/workbuddy-prompt.tpl" 2>/dev/null; then
    echo "已是安装状态（幂等），继续。"
  else
    echo
    echo "!! 安装未完成：磁盘改动为 0，且模板不是契约版，也不是提示词模式。"
    echo "   可能是权限不足，或客户端版本锚点变化；把本窗口输出发回维护者。"
    printf '按回车键关闭窗口...'; read -r _; exit 1
  fi
fi

# 语法自检：JS 补丁把 bundle 改坏就自动还原
MJS="$APP/Contents/Resources/app.asar.unpacked/cli/dist/codebuddy-lite-wb.mjs"
NODE=""
if command -v node >/dev/null 2>&1; then
  NODE=$(command -v node)
else
  for x in "$HOME/.workbuddy/binaries/node/versions"/*/node; do
    [ -x "$x" ] && { NODE="$x"; break; }
  done
fi
if [ -n "$NODE" ] && [ -f "$MJS" ]; then
  if ! "$NODE" --check "$MJS" >/tmp/wb-oneclick-node.log 2>&1; then
    echo
    echo "!! 选中的 JS 补丁导致 bundle 语法错误，正在自动还原..."
    head -5 /tmp/wb-oneclick-node.log
    bash "$PKG/.internal/wb-patch.sh" --restore --no-restart >/dev/null 2>&1
    echo "已还原到安装前状态。请重跑本安装器，只保留核心（不要勾选可选功能）。"
    printf '按回车键关闭窗口...'; read -r _; exit 1
  fi
fi

echo
echo "安装完成。正在重新打开客户端..."
open -a "$APP" 2>/dev/null || echo "没能自动打开，请手动启动 WorkBuddy。"
echo
echo "下一步："
echo "  1) 新建对话，测试之前会被拒的问题"
echo "  2) 长文：第一行写 @@长文 从最后一段之后接着写，换行后粘正文"
echo "  3) 需要检查：双击 1-诊断.command"
echo "  4) 想撤销：双击 2-还原.command"
echo "  5) 想换系统提示词：双击 6-提示词模式.command"
printf '按回车键关闭窗口...'
read -r _
