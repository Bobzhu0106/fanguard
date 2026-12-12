#!/bin/bash
# 双击运行：手动安装 FanGuard 风扇助手，并显示完整日志
cd "$(dirname "$0")"

APP="/Applications/FanGuard.app"
[ -d "$APP" ] || APP="$(pwd)/FanGuard.app"
[ -d "$APP" ] || APP="$(pwd)/../FanGuard.app"

echo "使用 App：$APP"
if [ ! -d "$APP" ]; then
  echo "找不到 FanGuard.app。请先把 App 拖到 Applications 再运行本脚本。"
  read -n 1 -s -r -p "按任意键退出..."
  exit 1
fi

sudo bash "$APP/Contents/Resources/install-fan-helper.sh"
RC=$?

echo
echo "=== 退出码：$RC ==="
echo "=== 安装日志 ==="
cat /tmp/diskgard-install.log 2>/dev/null
echo
echo "把上面的日志发给开发者即可定位问题。"
read -n 1 -s -r -p "按任意键退出..."
