#!/bin/bash
# 由 FanGuard 设置里的「卸载」以管理员权限调用
# 先恢复风扇自动，再移除守护进程与全部系统文件
set -e

CTL="/Library/PrivilegedHelperTools/diskgard-fanctl"
if [ -x "$CTL" ]; then
  "$CTL" auto >/dev/null 2>&1 || true
fi

launchctl bootout system/com.local.diskguard.fan 2>/dev/null || true

rm -f /Library/LaunchDaemons/com.local.diskguard.fan.plist
rm -f /Library/PrivilegedHelperTools/diskgard-fanctl
rm -f /Library/PrivilegedHelperTools/diskgard-fan-daemon.sh
rm -f /tmp/diskgard-fan.conf /tmp/diskgard-fan.alive /tmp/diskgard-install.log
rm -f /var/log/diskgard-fan.log

echo "uninstalled"
