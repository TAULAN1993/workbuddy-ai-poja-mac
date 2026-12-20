#!/usr/bin/env bash
# wb-guard.sh -- 守护任务（抗升级）：定时/登录时自动重打补丁
#
#   Linux：systemd --user timer（首选）+ crontab 标记块（兜底）
#   macOS：LaunchAgent（StartInterval + RunAtLoad）
#
#   bash wb-guard.sh install     安装（两个客户端都装）
#   bash wb-guard.sh remove      卸载
#   bash wb-guard.sh status      查看状态
#   bash wb-guard.sh run-quiet   静默重打（定时任务实际调用的入口）
#
# 关键设计：run-quiet 先做"是否需要重打"的判定，全部到位就直接退出、不建快照。
# 否则每 30 分钟一份快照，几周就把磁盘撑满。

set -u
umask 022

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)
# shellcheck source=/dev/null
. "$SCRIPT_DIR/lib-poja.sh"

ACTION="${1:-}"

# ----------------------------------------------------------------- 是否需要重打
# 只做"缺什么"的判定，不判断内容是否最新——够用且便宜。
needs_repatch() { # needs_repatch <edition> <install_root> <data_dir>
  local edition="$1" inst="$2" dd="$3" f marker
  marker=$(kv cp.is_patched_markers | head -n 1)
  # 1) 模板政策块
  local tpl; tpl=$(path_templates "$inst")
  if [ -d "$tpl" ]; then
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      grep -q -F "$(kv cp.tag_open)" "$f" 2>/dev/null || continue
      grep -q -F "$marker" "$f" 2>/dev/null || return 0
    done <<EOF
$(find "$tpl" -type f \( -name '*.tpl' -o -name '*.md' \) 2>/dev/null)
EOF
  fi
  # 2) product.json
  local pj; pj=$(path_productjon "$inst")
  if [ -f "$pj" ] && grep -q -F "$(kv cp.tag_open)" "$pj" 2>/dev/null; then
    grep -q -F "$marker" "$pj" 2>/dev/null || return 0
  fi
  # 3) JS 闸门
  local pid f2
  for pid in $PATCH_IDS; do
    [ "$(pf_ "$pid" op)" = "insert_after" ] || continue
    patch_applies_here "$pid" || continue
    while IFS= read -r f2; do
      [ -n "$f2" ] || continue
      grep -q -F "$(pf_ "$pid" insert)" "$f2" 2>/dev/null || return 0
    done <<EOF
$(targets_for "$inst" "$dd" "$pid")
EOF
  done
  return 1
}

resolve_targets() {
  local e i
  for e in $EDITIONS; do
    i=$(find_install_dir "$e" 2>/dev/null) || continue
    [ -n "$i" ] || continue
    printf '%s\t%s\t%s\n' "$e" "$i" "$(resolve_data_dir "$e")"
  done
}

# ----------------------------------------------------------------- 静默入口
do_run_quiet() {
  QUIET=1
  local any=0 e i dd
  while IFS="$(printf '\t')" read -r e i dd; do
    [ -n "$e" ] || continue
    if needs_repatch "$e" "$i" "$dd"; then any=1; break; fi
  done <<EOF
$(resolve_targets)
EOF
  if [ "$any" -eq 0 ]; then exit 0; fi
  exec bash "$SCRIPT_DIR/wb-patch.sh" --quiet --no-restart
}

# ----------------------------------------------------------------- Linux
linux_units() { # 打印 "service_path\ttimer_path"
  local ed="$1"
  local d="$HOME/.config/systemd/user"
  printf '%s\t%s' "$d/$(kv gd.linux_service | sed "s/\.service/-$ed.service/")" \
                     "$d/$(kv gd.linux_timer | sed "s/\.timer/-$ed.timer/")"
}

linux_install_one() { # linux_install_one <edition>
  local ed="$1" d="$HOME/.config/systemd/user" svc tmr run
  mkdir -p "$d" 2>/dev/null || return 1
  run="$SCRIPT_DIR/wb-guard.sh run-quiet"
  svc="$d/workbuddy-unlock-$ed.service"
  tmr="$d/workbuddy-unlock-$ed.timer"
  cat > "$svc" <<EOF
[Unit]
Description=WorkBuddy poja guard ($ed)

[Service]
Type=oneshot
ExecStart=/bin/bash $run
EOF
  cat > "$tmr" <<EOF
[Unit]
Description=WorkBuddy poja guard timer ($ed)

[Timer]
OnBootSec=2min
OnUnitActiveSec=$(kv gd.linux_on_unit)
Unit=workbuddy-unlock-$ed.service

[Install]
WantedBy=timers.target
EOF
  if systemctl --user show-environment >/dev/null 2>&1; then
    systemctl --user daemon-reload >/dev/null 2>&1 || true
    systemctl --user enable --now "workbuddy-unlock-$ed.timer" >/dev/null 2>&1 \
      && say "  [OK] systemd --user timer 已启用：workbuddy-unlock-$ed.timer" \
      || { warn "  systemd --user 启用失败，改用 cron 兜底"; linux_cron_install "$ed"; return 0; }
  else
    say "  systemd --user 不可用，改用 cron 兜底"
    linux_cron_install "$ed"
  fi
  return 0
}

linux_cron_install() { # linux_cron_install <edition>
  local ed="$1" begin end line cur
  begin=$(kv gd.cron_begin); end=$(kv gd.cron_end)
  line="*/30 * * * * /bin/bash $SCRIPT_DIR/wb-guard.sh run-quiet >/dev/null 2>&1   # $ed"
  command -v crontab >/dev/null 2>&1 || { warn "  没有 crontab，无法安装守护（改用其他方式或手动定时）"; return 1; }
  cur=$(crontab -l 2>/dev/null | sed -e "/$begin/,/$end/d")
  {
    printf '%s\n' "$cur" | grep -v '^$'
    printf '%s\n' "$begin"
    printf '# %s\n' "$line"
    printf '%s\n' "$end"
  } | crontab - 2>/dev/null && say "  [OK] crontab 守护块已写入（每 30 分钟）"
  return 0
}

linux_remove_one() { # linux_remove_one <edition>
  local ed="$1" d="$HOME/.config/systemd/user"
  if command -v systemctl >/dev/null 2>&1; then
    systemctl --user disable --now "workbuddy-unlock-$ed.timer" >/dev/null 2>&1 || true
  fi
  rm -f "$d/workbuddy-unlock-$ed.timer" "$d/workbuddy-unlock-$ed.service" 2>/dev/null
  local begin end cur
  begin=$(kv gd.cron_begin); end=$(kv gd.cron_end)
  if command -v crontab >/dev/null 2>&1; then
    cur=$(crontab -l 2>/dev/null | sed -e "/$begin/,/$end/d")
    printf '%s\n' "$cur" | grep -v '^$' | crontab - 2>/dev/null || true
  fi
  say "  已移除守护（${ed}）"
  return 0
}

linux_status_one() { # linux_status_one <edition>
  local ed="$1" d="$HOME/.config/systemd/user" tmr
  tmr="workbuddy-unlock-$ed.timer"
  if command -v systemctl >/dev/null 2>&1 && systemctl --user show-environment >/dev/null 2>&1; then
    printf '  %s: enabled=%s active=%s\n' "$tmr" \
      "$(systemctl --user is-enabled "$tmr" 2>/dev/null || echo n/a)" \
      "$(systemctl --user is-active "$tmr" 2>/dev/null || echo n/a)"
  fi
  if command -v crontab >/dev/null 2>&1; then
    if crontab -l 2>/dev/null | grep -q -F "$(kv gd.cron_begin)"; then printf '  cron: 已安装\n'; else printf '  cron: 未安装\n'; fi
  fi
  return 0
}

# ----------------------------------------------------------------- macOS
mac_label_of() { printf '%s-guard' "$(ed "$1" mac_launch_label)"; }

mac_install_one() { # mac_install_one <edition>
  local ed="$1" label dir plist logdir
  label=$(mac_label_of "$ed")
  dir="$HOME/Library/LaunchAgents"
  plist="$dir/$label.plist"
  logdir=$(patch_root "$ed")
  mkdir -p "$dir" "$logdir" 2>/dev/null
  cat > "$plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$label</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/bash</string>
    <string>$SCRIPT_DIR/wb-guard.sh</string>
    <string>run-quiet</string>
  </array>
  <key>StartInterval</key><integer>$(kv gd.mac_interval)</integer>
  <key>RunAtLoad</key><true/>
  <key>StandardOutPath</key><string>$logdir/guard.log</string>
  <key>StandardErrorPath</key><string>$logdir/guard.err</string>
</dict>
</plist>
PLIST
  if command -v plutil >/dev/null 2>&1; then
    plutil -lint "$plist" >/dev/null 2>&1 || { warn "  plist 语法自检失败，已写但可能不生效：$plist"; }
  fi
  launchctl bootout "gui/$(id -u)/$label" >/dev/null 2>&1 || true
  if launchctl bootstrap "gui/$(id -u)" "$plist" >/dev/null 2>&1 || launchctl load -w "$plist" >/dev/null 2>&1; then
    say "  [OK] LaunchAgent 已加载：$label"
  else
    warn "  LaunchAgent 加载失败：${plist}（可注销重登后再看，或用 launchctl load -w 手动加载）"
  fi
  return 0
}

mac_remove_one() { # mac_remove_one <edition>
  local ed="$1" label plist
  label=$(mac_label_of "$ed")
  plist="$HOME/Library/LaunchAgents/$label.plist"
  launchctl bootout "gui/$(id -u)/$label" >/dev/null 2>&1 || launchctl unload -w "$plist" >/dev/null 2>&1 || true
  [ -f "$plist" ] && rm -f "$plist" && say "  已移除 LaunchAgent：$label"
  return 0
}

mac_status_one() { # mac_status_one <edition>
  local ed="$1" label
  label=$(mac_label_of "$ed")
  if launchctl print "gui/$(id -u)/$label" >/dev/null 2>&1; then
    printf '  %s: 已加载' "$label"
    launchctl print "gui/$(id -u)/$label" 2>/dev/null | grep -E 'last exit code|state =' | sed -e 's/^[[:space:]]*/ | /' | head -n 2
  else
    printf '  %s: 未加载\n' "$label"
  fi
  return 0
}

# ----------------------------------------------------------------- 分发
case "$ACTION" in
  run-quiet)
    do_run_quiet
    ;;
  install)
    say '=== 安装守护任务（抗升级）==='
    if [ "$PLATFORM" = "mac" ]; then
      for e in $EDITIONS; do mac_install_one "$e"; done
      say ''
      say '说明：LaunchAgent 每 30 分钟 + 每次登录自动重打补丁；只有"确实有东西待打"时才动手（否则不建快照）。'
    else
      for e in $EDITIONS; do linux_install_one "$e"; done
      say ''
      say '说明：systemd --user timer（或 crontab）每 30 分钟自动重打；只有"确实有东西待打"时才动手。'
    fi
    ;;
  remove)
    if [ "$PLATFORM" = "mac" ]; then
      for e in $EDITIONS; do mac_remove_one "$e"; done
    else
      for e in $EDITIONS; do linux_remove_one "$e"; done
    fi
    ;;
  status)
    say '=== 守护任务状态 ==='
    if [ "$PLATFORM" = "mac" ]; then
      for e in $EDITIONS; do mac_status_one "$e"; done
    else
      for e in $EDITIONS; do linux_status_one "$e"; done
    fi
    say ''
    say '当前是否需要重打：'
    while IFS="$(printf '\t')" read -r e i dd; do
      [ -n "$e" ] || continue
      if needs_repatch "$e" "$i" "$dd"; then say "  ${e}：需要重打"; else say "  ${e}：已是最新"; fi
    done <<EOF
$(resolve_targets)
EOF
    ;;
  *)
    cat <<'EOF'
用法: bash wb-guard.sh install|remove|status|run-quiet
  install    安装守护（Linux: systemd --user timer 或 crontab；macOS: LaunchAgent）
  remove     卸载守护
  status     查看状态 + 当前是否需要重打
  run-quiet  静默重打（定时任务内部调用；无需手动跑）
EOF
    exit 2 ;;
esac
exit 0
