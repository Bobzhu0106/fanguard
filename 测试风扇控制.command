#!/bin/bash
# 双击运行：验证你的 Mac 能否通过 SMC 手动控制风扇
# 会弹出一次管理员密码框（这是 macOS 对 SMC 写入的硬性要求）
cd "$(dirname "$0")"

CTL="./fanctl"
[ -x "$CTL" ] || CTL="./build/DiskGuard.app/Contents/Resources/fanctl"
[ -x "$CTL" ] || CTL="/Applications/DiskGuard.app/Contents/Resources/fanctl"

if [ ! -x "$CTL" ]; then
  echo "找不到 fanctl。请先运行 build.sh 或安装 DiskGuard.app"
  read -n 1 -s -r -p "按任意键退出..."
  exit 1
fi

echo "== 当前状态 =="
"$CTL" read
echo
echo "== 测试：切手动并设到 2000 RPM，5 秒后自动恢复 =="
osascript -e "do shell script \"'$CTL' test 2000 5\" with prompt \"验证风扇控制（测试后自动恢复）\" with administrator privileges"
echo
echo "== 恢复后的状态 =="
"$CTL" read
echo
read -n 1 -s -r -p "按任意键退出..."
