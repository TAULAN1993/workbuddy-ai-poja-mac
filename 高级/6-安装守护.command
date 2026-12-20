#!/usr/bin/env bash
# 6-安装守护.command
cd -- "$(dirname -- "$0")/.." || exit 1
SELF_DIR=$(pwd)
xattr -dr com.apple.quarantine "$SELF_DIR" 2>/dev/null || true
xattr -dr com.apple.provenance "$SELF_DIR" 2>/dev/null || true
chmod +x "$SELF_DIR"/*.command "$SELF_DIR"/高级/*.command "$SELF_DIR"/.internal/*.sh 2>/dev/null || true
echo "============================================================"
echo "  安装守护"
echo "============================================================"
bash .internal/wb-guard.sh install "$@"
echo
printf '按回车键关闭窗口...'
read -r _
