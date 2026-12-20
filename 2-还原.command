#!/usr/bin/env bash
# 2-还原.command -- 撤销全部改动，恢复原厂文件
cd -- "$(dirname -- "$0")" || exit 1
SELF_DIR=$(pwd)
xattr -dr com.apple.quarantine "$SELF_DIR" 2>/dev/null || true
xattr -dr com.apple.provenance "$SELF_DIR" 2>/dev/null || true
chmod +x "$SELF_DIR"/*.command "$SELF_DIR"/高级/*.command "$SELF_DIR"/.internal/*.sh 2>/dev/null || true
echo "============================================================"
echo "  还原：把所有被改过的文件恢复原样"
echo "============================================================"
bash .internal/wb-patch.sh --restore "$@"
echo
printf '按回车键关闭窗口...'
read -r _
