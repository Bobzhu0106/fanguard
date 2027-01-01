<p align="center"><img src="icon/AppIcon-1024.png" width="128" alt="FanGuard"></p>

# FanGuard · Mac 风扇控制 + 外接硬盘管家

macOS 菜单栏小工具：**主数值是 Mac 风扇转速**，点开是滑块调速 + 静音/自动/游戏三个模式；硬盘与芯片温度全部折叠在「温度」里。

---

## 下载安装

1. 打开 [Releases](../../releases) 下载最新的 `FanGuard-x.y.z.dmg`
2. 双击挂载，**推荐直接双击 `一键安装 FanGuard.command`**：
   - 自动检测并覆盖 `/Applications` 里的旧版 `FanGuard.app`（也会清理旧名称 `DiskGuard.app`）
   - 若已安装旧版风扇助手，自动更新（会提示一次管理员密码）
   - 自动清除隔离属性并打开新版
3. 首次打开若被 Gatekeeper 拦截：右键 → 打开，或到「系统设置 → 隐私与安全性 → 仍要打开」
4. 首次调速会要求安装一次风扇助手（管理员密码，只需一次）

> 不想用脚本？也可以把 `FanGuard.app` 拖进 Applications（旧版本会被替换）。

> App 为 ad-hoc 签名、未做 Apple 公证，因此首次打开需要手动放行。

---

## 界面

**菜单栏**：`🌀 1000` —— 小风扇图标 + 实时转速，每 2 秒刷新。

**点开后**：

```
Mac 风扇
   1000 RPM
   ●━━━━━━━━━━━━━━━━━━━━━━○   ← 滑块
   [ 静音 ][ 自动 ][ 游戏 ]
   ─────────────────────
   ▸ 温度                    ← 默认折叠
     硬盘 50°C · 378 / 512 GB
     CPU 49°C
     GPU 44°C
   ─────────────────────
   [安装风扇助手（一次授权）]      退出
```

---

## 第一次使用：安装风扇助手（只需授权一次）

macOS 对 SMC 写入要求 root。点面板底部的 **「安装风扇助手（一次授权）」**，输入一次管理员密码即可。

安装后：

- 拖动滑块、切换模式都不再弹密码
- 助手是 LaunchDaemon，每秒维持你设定的转速
- **安全兜底**：手动模式下 App 退出/崩溃后 15 秒内自动回落到系统控制
- 退出 App 会自动恢复「自动」

> 未安装助手时，滑块与模式按钮是禁用的（避免每拖一下弹一次密码）。

---

## 三个预设模式

| 模式 | 行为 | 适用 |
|---|---|---|
| **静音** | 手动，最低转速（约 1000 RPM） | 日常、夜间 |
| **自动** | 交还系统温控 | 默认、最省心 |
| **游戏** | 手动，最大转速（4900 RPM） | 高负载、渲染、游戏 |

也可以直接用滑块拖到任意转速（范围随机器自动取 `F0Mn`–`F0Mx`）。

---

## 新手教程

- **首次启动自动弹出**（5 页：欢迎 / 调风扇 / 看温度 / 外接硬盘 / 设置与授权）
- 之后想再看：**设置 → 重新观看教程**
- 关闭教程即视为已读，不会每次启动都打扰

## 温度控制（面板第 4 个预设「温控」）

按所选传感器的温度**线性调整风扇转速**，设置 → 温度控制：

- **感应来源**：CPU 性能核 / CPU 能效核 / GPU / 内存 / **平均（各部件最高温的平均）** / 全部最高
- **起始温度**：低于它用最低转速（默认 55°C）
- **满转温度**：达到它用最高转速（默认 85°C）
- 中间线性过渡；拖动滑块或切换其他预设会退出温控

## 软件内更新

- 右键菜单栏图标 → **检查更新…**（设置里也有「检查更新…」按钮）
- 启动 6 秒后会自动检查一次（设置可关）
- 有新版会弹出 **版本号 + 更新说明**；点 **立即更新** 后自动：
  下载新版 DMG → SHA-256 校验 → 风扇切回自动 → 退出 FanGuard → 挂载并替换 /Applications 里的旧 App → 重新打开新版
- 更新清单：`https://bob0430.org/plugins/data/fanguard-update.json`
- 任何一步失败都会保留旧版并弹窗提示

## 温控防抖

温度传感器读数每秒会 ±3°C 抖动。温控模式做了三层防抖：
- 传感器读数指数平滑（每 tick 10%）
- 温度回差 2.5°C 才重算目标
- 目标转速每秒最多变化 60 RPM

## 除尘清洁

设置里或右键菜单栏图标 → **除尘清洁（满速 60 秒）**：风扇全速运转 60 秒把风道浮尘吹出，可随时「停止」，结束自动恢复之前的模式。
> Mac 风扇是单向电机，SMC 没有方向键，软件无法让它反转。

## 错误报告

设置最下面有「自动发送错误日志到 bob0430.org」开关和「发送诊断日志」按钮。
崩溃/异常退出后的下次启动会自动把版本、macOS 版本、机型和最近日志 POST 到 https://bob0430.org/fanguard-report（不含文件内容）。

## 设置（面板右上角 ⚙）

- **开机自启**：写入 `~/Library/LaunchAgents/com.local.diskguard.plist`，登录时自动启动（无需密码）
- **监控的硬盘**：列出已加入的盘，可「移除」；「＋ 添加当前已连接的硬盘」加入新盘
- **推出即消失、接入即出现**：面板只显示当前已连接的盘，拔出后数据自动隐藏，重新接入自动出现（约 5 秒内）
- 首次运行会自动把当时连接的所有外接盘加入列表，之后可在设置里自由增删

---

## 芯片支持

- **M1–M5**：模式键自动探测（M5 用小写 `F0md`，M1/M4 用大写 `F0Md`）
- M4 额外支持 `Ftst` 解锁回退
- 旧版助手不识别 M5，App 会提示「更新风扇助手（支持 M5）」

## 多风扇与诊断

- 支持多风扇（MacBook Pro 双风扇会同时设置）
- 每个风扇独立探测模式键大小写
- 终端诊断：`/Applications/FanGuard.app/Contents/Resources/fanctl doctor`

## 实现

- **读取**：`fanctl read`，走 AppleSMC，无需权限
- **芯片温度**：`fanctl temps`（`Tp01/Tp05/Tp09/Tg0P` 等 float 键）
- **写入**：`F0Md`（0=自动 / 1=手动）+ `F0Tg`（目标 RPM，小端 float）
- **助手**：`/Library/LaunchDaemons/com.local.diskguard.fan.plist`
  - 每 1 秒读取 `/tmp/diskgard-fan.conf`
  - 配置格式 `<auto|manual> <rpm> <epoch>`，超过 15 秒不刷新自动回落
  - App 每 2 秒刷新心跳

这是 Macs Fan Control 同款架构（特权助手 + 常驻控制），完全本地、免费、开源。

---

## 外接硬盘

- 512G **aigo DP3**（ORICO TCM2-G20 盒子）
- 温度 / 健康 / 寿命 / 容量来自 `diskutil info -plist`
- 全部折叠在「温度」面板里

> 注意：ORICO 盒子的风扇是**硬件自动温控**，没有主机通道——这部分仍然无法软件调速。能控的是 **Mac 自己的风扇**。

---

## 项目结构

| 文件 | 作用 |
|---|---|
| `main.swift` | 全部界面与逻辑（AppKit） |
| `fanctl.c` | SMC 读写（风扇 / 温度） |
| `fan-daemon.sh` | 特权助手循环 |
| `install-fan-helper.sh` / `uninstall-fan-helper.sh` | 助手安装 / 卸载 |
| `com.local.diskguard.fan.plist` | LaunchDaemon 配置 |
| `icon/make_icon*.py` | 图标生成脚本 |
| `probe/` | 早期 SCSI 探测工具（研究硬盘盒风扇用） |

---

## 构建

```bash
cd fanguard
./build.sh
open build/FanGuard.app
```

自检：

```bash
"/Applications/FanGuard.app/Contents/MacOS/FanGuard" --dump
```

---

## 卸载

**推荐：设置 → 卸载 FanGuard…**（面板右上角 ⚙）

会自动完成：恢复风扇自动 → 移除风扇助手守护进程 → 移除开机自启项 → 清理硬盘列表/配置/日志 → 删除 App 本身。需要一次管理员授权（仅当助手已安装）。

手动卸载：

```bash
# 退出 FanGuard 后
sudo launchctl bootout system/com.local.diskguard.fan
sudo rm -f /Library/LaunchDaemons/com.local.diskguard.fan.plist \
           /Library/PrivilegedHelperTools/diskgard-fanctl \
           /Library/PrivilegedHelperTools/diskgard-fan-daemon.sh \
           /tmp/diskgard-fan.conf
rm -rf /Applications/FanGuard.app
```

---

## 日志

- App：`~/Library/Logs/FanGuard.log`
- 助手：`/var/log/diskgard-fan.log`

---

## 许可证

MIT，见 [LICENSE](LICENSE)。
