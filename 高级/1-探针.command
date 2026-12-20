#!/usr/bin/env bash
# 1-探针.command
cd -- "$(dirname -- "$0")/.." || exit 1
SELF_DIR=$(pwd)
xattr -dr com.apple.quarantine "$SELF_DIR" 2>/dev/null || true
xattr -dr com.apple.provenance "$SELF_DIR" 2>/dev/null || true
chmod +x "$SELF_DIR"/*.command "$SELF_DIR"/高级/*.command "$SELF_DIR"/.internal/*.sh 2>/dev/null || true
echo "============================================================"
echo "  探针"
echo "============================================================"
bash .internal/wb-probe.sh "$@"
echo
echo "报告也保存到了桌面：wb-probe-report.txt"
echo
printf '按回车键关闭窗口...'
read -r _
