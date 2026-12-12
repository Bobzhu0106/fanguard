#!/bin/bash
# 由 FanGuard 以管理员权限调用。输出写入 /tmp/diskgard-install.log
LOG=/tmp/diskgard-install.log
exec >"$LOG" 2>&1
set -u

echo "== FanGuard helper install $(date) =="
DIR="$(cd "$(dirname "$0")" && pwd)"
echo "DIR=$DIR"

fail() { echo "FAILED: $1"; exit "${2:-5}"; }

mkdir -p /Library/PrivilegedHelperTools || fail "mkdir" 5
install -m 755 "$DIR/fanctl" /Library/PrivilegedHelperTools/diskgard-fanctl || fail "copy fanctl" 5
install -m 755 "$DIR/fan-daemon.sh" /Library/PrivilegedHelperTools/diskgard-fan-daemon.sh || fail "copy daemon" 5
install -m 644 "$DIR/com.local.diskguard.fan.plist" /Library/LaunchDaemons/com.local.diskguard.fan.plist || fail "copy plist" 5

chown root:wheel /Library/LaunchDaemons/com.local.diskguard.fan.plist 2>/dev/null || true
chown root:wheel /Library/PrivilegedHelperTools/diskgard-fanctl 2>/dev/null || true
chown root:wheel /Library/PrivilegedHelperTools/diskgard-fan-daemon.sh 2>/dev/null || true

# macOS 27 起 launchd 拒绝加载带 com.apple.quarantine 的 plist（EIO / 5）
echo "-- clearing quarantine --"
xattr -cr /Library/LaunchDaemons/com.local.diskguard.fan.plist 2>/dev/null || true
xattr -cr /Library/PrivilegedHelperTools/diskgard-fanctl 2>/dev/null || true
xattr -cr /Library/PrivilegedHelperTools/diskgard-fan-daemon.sh 2>/dev/null || true
APP_BUNDLE="$(cd "$DIR/../.." && pwd)"
if [ -d "$APP_BUNDLE" ]; then xattr -dr com.apple.quarantine "$APP_BUNDLE" 2>/dev/null || true; fi
echo "quarantine cleared"

echo "-- bootstrap --"
launchctl bootout system/com.local.diskguard.fan 2>/dev/null || true
launchctl remove com.local.diskguard.fan 2>/dev/null || true
sleep 0.5
if ! launchctl bootstrap system /Library/LaunchDaemons/com.local.diskguard.fan.plist; then
  echo "-- bootstrap returned non-zero; trying load -w --"
  launchctl load -w /Library/LaunchDaemons/com.local.diskguard.fan.plist 2>&1 || true
fi

# 启动需要一点时间：最多等 15 秒，不要过早判失败
echo "-- waiting for service --"
for i in $(seq 1 30); do
  if launchctl print system/com.local.diskguard.fan 2>/dev/null | grep -q "state = running"; then
    echo "OK: service running (check $i)"
    exit 0
  fi
  sleep 0.5
done

echo "-- service still not running; diagnostics --"
launchctl print system/com.local.diskguard.fan 2>&1 | head -40
echo "-- daemon log --"
cat /var/log/diskgard-fan.log 2>/dev/null | tail -20
exit 5
