#!/bin/bash
# FanGuard 风扇助手：以 root 运行，按 /tmp/diskgard-fan.conf 维持风扇状态。
# 配置格式： "<auto|manual> <rpm> <epoch秒>"
# 手动模式下，若配置超过 15 秒未刷新（app 退出/崩溃），自动回到系统控制。

CTL="/Library/PrivilegedHelperTools/diskgard-fanctl"
CONF="/tmp/diskgard-fan.conf"

while true; do
  touch /tmp/diskgard-fan.alive 2>/dev/null || true
  mode="auto"; rpm=0; ts=0
  if [ -r "$CONF" ]; then
    read -r mode rpm ts < "$CONF" || true
  fi
  now=$(date +%s)
  if [ "$mode" = "manual" ] && [ -n "$rpm" ] && [ $((now - ${ts:-0})) -lt 15 ]; then
    "$CTL" set "$rpm" >/dev/null 2>&1
  else
    "$CTL" auto-fast >/dev/null 2>&1
  fi
  sleep 0.5
done
