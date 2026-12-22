#!/bin/bash
# FanGuard 一键安装：检测旧版本 → 自动覆盖 → 更新旧风扇助手 → 打开新版
# 用法：在 FanGuard 的 DMG 里双击本文件。首次可能需要 Finder 右键 → 打开。
# 加 --dry-run 可只查看将执行的操作，不改动任何文件。

set -u
cd "$(dirname "$0")" || exit 1

SRC_APP="$(pwd)/FanGuard.app"
DEST_APP="/Applications/FanGuard.app"
LEGACY_APP="/Applications/DiskGuard.app"
HELPER_PLIST="/Library/LaunchDaemons/com.local.diskguard.fan.plist"
HELPER_CTL="/Library/PrivilegedHelperTools/diskgard-fanctl"
LOGIN_PLIST="$HOME/Library/LaunchAgents/com.local.diskguard.plist"
BUNDLE_ID="com.local.diskguard"
DRY=0
[ "${1:-}" = "--dry-run" ] && DRY=1

info() { printf '  %s\n' "$*"; }
ok()   { printf '  ✅ %s\n' "$*"; }
warn() { printf '  ⚠️  %s\n' "$*"; }
fail() { printf '\n❌ %s\n' "$*"; printf '\n按任意键退出…'; read -n 1 -s -r; echo; exit 1; }

bundle_id()  { /usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$1/Contents/Info.plist" 2>/dev/null; }
bundle_ver() { /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$1/Contents/Info.plist" 2>/dev/null; }

run_admin() {
  # 以管理员身份执行一段 shell 命令（弹出一次系统授权）
  local script="$1" esc
  esc="${script//\\/\\\\}"
  esc="${esc//\"/\\\"}"
  osascript -e "do shell script \"$esc\" with administrator privileges"
}

printf '\n'
printf '  FanGuard 一键安装\n'
printf '  ─────────────────────────────\n'

[ -d "$SRC_APP" ] || fail "找不到 FanGuard.app。请确认是从 FanGuard 的 DMG 里运行本脚本。"
NEW_VER="$(bundle_ver "$SRC_APP")"
[ -n "${NEW_VER:-}" ] || fail "安装包里的 FanGuard.app 不完整。"
info "安装包版本：FanGuard $NEW_VER"

# ---------- 1. 检测旧版本 ----------
FOUND_OLD=0
NEED_ADMIN_COPY=0

if [ -d "$DEST_APP" ]; then
  if [ "$(bundle_id "$DEST_APP")" = "$BUNDLE_ID" ]; then
    OLD_VER="$(bundle_ver "$DEST_APP")"
    info "🔎 检测到旧版 FanGuard ${OLD_VER:-?} → 将自动覆盖"
    FOUND_OLD=1
  else
    warn "/Applications/FanGuard.app 不是 FanGuard 的 App，已跳过（不会动它）。"
  fi
fi

if [ -d "$LEGACY_APP" ] && [ "$(bundle_id "$LEGACY_APP")" = "$BUNDLE_ID" ]; then
  info "🔎 检测到旧名称 DiskGuard.app → 将一并清理"
  FOUND_OLD=1
fi

if [ -d "$DEST_APP" ] && [ "$(bundle_id "$DEST_APP")" != "$BUNDLE_ID" ]; then
  fail "/Applications/FanGuard.app 不是 FanGuard（可能是别的 App）。请先手动移走它再运行本脚本。"
fi

HELPER_NEEDS_UPDATE=0
if [ -f "$HELPER_PLIST" ] || [ -f "$HELPER_CTL" ]; then
  CUR_HELPER="$("$HELPER_CTL" version 2>/dev/null || true)"
  if [ "$CUR_HELPER" != "fanctl 3" ]; then
    info "🔎 检测到旧版风扇助手（${CUR_HELPER:-未知}）→ 稍后自动更新"
    HELPER_NEEDS_UPDATE=1
  else
    info "✓ 风扇助手已是最新版（${CUR_HELPER}）"
  fi
else
  info "风扇助手尚未安装 —— 首次调速时 App 会引导安装（只需一次密码）"
fi

[ "$FOUND_OLD" = 0 ] && info "没有检测到旧版 App，这是一次全新安装"

if [ "$DRY" = 1 ]; then
  printf '\n  （--dry-run：仅检查，不修改任何文件）\n'
  exit 0
fi

# ---------- 2. 退出正在运行的旧版本 ----------
if pgrep -f '/Applications/FanGuard.app/Contents/MacOS/FanGuard' >/dev/null 2>&1 \
   || pgrep -f '/Applications/DiskGuard.app/Contents/MacOS/' >/dev/null 2>&1; then
  info "⏹  正在退出旧版本 FanGuard…"
  pkill -f '/Applications/FanGuard.app/Contents/MacOS/FanGuard' 2>/dev/null || true
  pkill -f '/Applications/DiskGuard.app/Contents/MacOS/' 2>/dev/null || true
  sleep 1
  pgrep -f '/Applications/FanGuard.app/Contents/MacOS/FanGuard' >/dev/null 2>&1 \
    && pkill -9 -f '/Applications/FanGuard.app/Contents/MacOS/FanGuard' 2>/dev/null || true
  sleep 1
fi

# ---------- 3. 覆盖旧版 App ----------
if [ -d "$DEST_APP" ] && [ "$(bundle_id "$DEST_APP")" = "$BUNDLE_ID" ]; then
  rm -rf "$DEST_APP" 2>/dev/null
fi
if [ -d "$LEGACY_APP" ] && [ "$(bundle_id "$LEGACY_APP")" = "$BUNDLE_ID" ]; then
  rm -rf "$LEGACY_APP" 2>/dev/null
fi

if ! ditto "$SRC_APP" "$DEST_APP" 2>/dev/null; then
  info "需要管理员权限来写入 /Applications…"
  SRC_Q="$(printf '%q' "$SRC_APP")"
  DEST_Q="$(printf '%q' "$DEST_APP")"
  LEG_Q="$(printf '%q' "$LEGACY_APP")"
  run_admin "rm -rf $DEST_Q $LEG_Q; ditto $SRC_Q $DEST_Q; xattr -dr com.apple.quarantine $DEST_Q" || fail "复制到 /Applications 失败。"
fi

xattr -dr com.apple.quarantine "$DEST_APP" 2>/dev/null || true
if [ ! -d "$DEST_APP" ] || [ "$(bundle_ver "$DEST_APP")" != "$NEW_VER" ]; then
  fail "安装校验失败：/Applications/FanGuard.app 不是 ${NEW_VER}。"
fi
ok "已覆盖安装 FanGuard $NEW_VER → $DEST_APP"
[ -d "$LEGACY_APP" ] && warn "旧的 DiskGuard.app 未能删除（可手动移到废纸篓）"

# ---------- 4. 旧版风扇助手 ----------
if [ "$HELPER_NEEDS_UPDATE" = 1 ]; then
  printf '\n  🔐 更新风扇助手需要一次管理员密码（输入时不显示，按回车确认）\n\n'
  sudo /bin/bash "$DEST_APP/Contents/Resources/install-fan-helper.sh"
  RC=$?
  NEW_HELPER="$("$HELPER_CTL" version 2>/dev/null || true)"
  if [ "$RC" = 0 ] && [ "$NEW_HELPER" = "fanctl 3" ]; then
    ok "风扇助手已更新：$NEW_HELPER"
  else
    warn "风扇助手更新未成功（退出码 ${RC}）。稍后打开 App 还会提示更新；日志：/tmp/diskgard-install.log"
  fi
fi

# ---------- 5. 旧的开机自启路径 ----------
if [ -f "$LOGIN_PLIST" ] && grep -q 'DiskGuard.app' "$LOGIN_PLIST" 2>/dev/null; then
  /usr/libexec/PlistBuddy -c "Set :ProgramArguments:2 $DEST_APP" "$LOGIN_PLIST" >/dev/null 2>&1 \
    && ok "开机自启已指向新路径"
fi

# ---------- 6. 打开新版 ----------
# 刷新 LaunchServices 登记，避免旧的“不兼容”记录残留
LSREG="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [ -x "$LSREG" ]; then "$LSREG" -f "$DEST_APP" >/dev/null 2>&1 || true; fi
xattr -cr "$DEST_APP" 2>/dev/null || true

printf '\n'
ok "安装完成！正在打开 FanGuard…"
if ! open "$DEST_APP"; then
  warn "系统没能打开 FanGuard（上面有系统给的错误）。"
fi
sleep 2
if pgrep -f '/Applications/FanGuard.app/Contents/MacOS/FanGuard' >/dev/null 2>&1; then
  ok "FanGuard 已在运行（看屏幕右上角菜单栏）"
else
  warn "没有检测到 FanGuard 进程，可能是启动后立即退出。"
  warn "请把 ~/Library/Logs/FanGuard.log 和 FanGuard-crash.log 的最后几行发给开发者。"
  if command -v curl >/dev/null 2>&1; then
    {
      echo "FanGuard ${NEW_VER} install: app-process-missing"
      sw_vers
      uname -m
      echo "--- FanGuard.log ---"
      tail -30 "$HOME/Library/Logs/FanGuard.log" 2>/dev/null
      echo "--- FanGuard-crash.log ---"
      tail -30 "$HOME/Library/Logs/FanGuard-crash.log" 2>/dev/null
    } | curl -s -m 8 -X POST "https://bob0430.org/fanguard-report" -H 'Content-Type: text/plain; charset=utf-8' --data-binary @- -o /dev/null -w "  ⚠️ 错误日志已发送到服务器（HTTP %{http_code}）\n" || true
  fi
fi
printf '\n  这个窗口可以关闭了（按任意键）。\n'
read -n 1 -s -r
echo
