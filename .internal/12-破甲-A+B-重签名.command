#!/usr/bin/env bash
# 12-破甲-A+B-重签名.command -- A+B 通道，并在改完后对 .app 做 ad-hoc 重签名
#
# 与 4-破甲-A+B通道 的唯一区别：多传一个 --resign。
# 适用：A 通道跑过、诊断显示"块外 IMPORTANT 拒绝条款：存在"，模型仍按原厂
#       安全条款拒绝时。会改 .app 内文件，签名变成 ad-hoc（本机可用，不再是原厂签名）。
#
# 还原：5-还原.command。
cd -- "$(dirname -- "$0")" || exit 1

SELF_DIR=$(pwd)
xattr -dr com.apple.quarantine "$SELF_DIR" 2>/dev/null || true
xattr -dr com.apple.provenance "$SELF_DIR" 2>/dev/null || true
chmod +x "$SELF_DIR"/*.command "$SELF_DIR"/*.sh 2>/dev/null || true

echo "============================================================"
echo "  macOS 通道 A+B + ad-hoc 重签名"
echo "  会修改 .app 内文件；原厂签名失效，改完用 codesign 重新签成本机可用"
echo "  随时可用 5-还原.command 恢复原样"
echo "============================================================"
printf '确认继续？输入 yes 回车：'
read -r ans
[ "$ans" = "yes" ] || { echo "已取消。"; printf '按回车键关闭窗口...'; read -r _; exit 0; }

bash ./wb-patch.sh --channel ab --resign "$@"
rc=$?
echo
snap=$(ls -1t "$HOME/.local/share/WorkBuddyPatch/state" 2>/dev/null | head -1)
if [ -n "$snap" ]; then
  m="$HOME/.local/share/WorkBuddyPatch/state/$snap/manifest.tsv"
  n=$(grep -c '^WROTE' "$m" 2>/dev/null); [ -n "$n" ] || n=0
  b=$(grep -cE 'templates/|cli/' "$m" 2>/dev/null); [ -n "$b" ] || b=0
  echo "本次快照：$snap"
  echo "  WROTE=$n   磁盘补丁目标=$b"
  if [ "$b" -gt 0 ]; then
    echo "  通道 B 已执行（签名会失效，预期）"
  else
    echo "  通道 B 没有改动任何 .app 文件——请把本窗口输出发回"
  fi
fi
echo "退出码：$rc"
echo
printf '按回车键关闭窗口...'
read -r _
