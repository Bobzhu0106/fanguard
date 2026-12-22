#!/bin/bash
# 在出问题的 Mac 上双击运行：收集系统/App/崩溃日志到桌面，方便发给开发者
cd "$(dirname "$0")"
OUT="$HOME/Desktop/FanGuard-诊断.txt"
APP="/Applications/FanGuard.app"
{
  echo "===== 系统 ====="; sw_vers; uname -m
  echo; echo "===== 安装包 ====="
  ls -ld "$APP" 2>&1
  if [ -d "$APP" ]; then
    /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist" 2>&1
    /usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist" 2>&1
    otool -l "$APP/Contents/MacOS/FanGuard" 2>/dev/null | grep -A3 LC_BUILD_VERSION | head -4
    ls -l "$APP/Contents/MacOS/FanGuard" 2>&1
  fi
  echo; echo "===== 进程 ====="; pgrep -fl FanGuard 2>&1 | head
  echo; echo "===== 日志 (~/Library/Logs/FanGuard.log) ====="
  tail -30 "$HOME/Library/Logs/FanGuard.log" 2>&1
  echo; echo "===== 崩溃报告 ====="
  ls -t "$HOME/Library/Logs/DiagnosticReports" 2>/dev/null | grep -i fanguard | head -3
  f=$(ls -t "$HOME/Library/Logs/DiagnosticReports"/FanGuard*.ips 2>/dev/null | head -1)
  if [ -n "$f" ]; then echo "--- $f ---"; head -50 "$f" | cut -c1-400; fi
  echo; echo "===== 直接 --dump 测试 ====="
  if [ -x "$APP/Contents/MacOS/FanGuard" ]; then
    "$APP/Contents/MacOS/FanGuard" --dump 2>&1 | head -10
  fi
  echo; echo "===== 前台启动 4 秒测试 ====="
  if [ -x "$APP/Contents/MacOS/FanGuard" ]; then
    "$APP/Contents/MacOS/FanGuard" > "$HOME/Desktop/FanGuard-启动输出.txt" 2>&1 &
    APID=$!
    sleep 4
    if ps -p $APID > /dev/null; then echo "进程仍在运行（PID $APID），即将结束它"; kill $APID 2>/dev/null; else echo "启动后 4 秒内已退出"; fi
    echo '--- 启动输出 ---'; head -20 "$HOME/Desktop/FanGuard-启动输出.txt"
  fi
  echo; echo "===== 风扇助手文件 ====="
  ls -l /Library/LaunchDaemons/com.local.diskguard.fan.plist /Library/PrivilegedHelperTools/diskgard-fanctl 2>&1
} > "$OUT" 2>&1
echo "诊断结果已写入：$OUT"
open -R "$OUT"
