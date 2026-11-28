# ROG-Battery-Tray

个人自用的小工具集合：能用、下载下来就能跑的那种。

---

## ROG 外设电量（ROG Battery Tray）

Windows 托盘小工具：常驻任务栏，读取华硕 ROG **键盘 / 鼠标 / 耳机**的电量与充电状态。

![托盘面板](rog-battery-tray/preview-tray.png)

**它解决什么问题**：华硕官方的 MyFinder Device Battery 读不到我这把键盘的电量（型号白名单里没有 RX 版的产品编号），这个工具按同一套 ROG HID 协议自己读，三件设备一起显示。

### 功能

- **托盘只有一个图标**，代表当前电量最低的那件设备；图标本体就是**电量数字**，充电时右上角带**闪电**，低于 20% 变红，颜色区分设备（键盘青 / 鼠标紫 / 耳机绿）。
- **点一下图标**弹出面板：三件设备各自的名称、型号、电量、状态（充电中 / 电池供电 / 休眠·上次读数）。
- 后台独立进程读取、界面不卡；每 30 秒自动刷新；支持开机自启。
- **全程只读**：只发 ROG 官方的 HID 查询帧，不改灯效、不改 DPI、不碰固件，不联网。

| 图标状态 | 说明 |
|---|---|
| ![状态](rog-battery-tray/preview-icon-styles.png) | 正常数字 / 充电带闪电 / 低于 20% 变红 |

![真实托盘里的充电图标](rog-battery-tray/preview-icon-charging.png)

### 下载

**安装包（免安装，含 Python 运行时，解压即用）**

👉 **[ROG-Battery-Tray-v1.1.zip](https://github.com/lckinger/ROG-Battery-Tray/raw/main/ROG-Battery-Tray-v1.1.zip)** （约 12 MB）

- 解压后双击 `启动 ROG 电量.bat`，托盘出现图标即可。
- 开机自启、卸载、协议说明见 [rog-battery-tray/README.md](rog-battery-tray/README.md)。
- SHA256：`598357C8E722880EABBC60A0FDF12DC46EC489C560E25B73472A8DC817B95011`

### 支持的设备

| 设备 | 型号 | 产品编号 |
|---|---|---|
| 键盘 | ROG Strix Scope II 96 RX Wireless（游侠 2 RX 96） | `0x1B7A` |
| 鼠标 | ROG Keris II Origin（月刃 2） | `0x1C0E` |
| 耳机 | ROG Delta II（棱镜 2） | `0x1AFA` |

同协议的其他 ROG Omni 接收器设备，改一下 `battery_backend.py` 里的 PID / 查询帧就能试；仓库源码在 [rog-battery-tray/](rog-battery-tray/)。

### 目录

```
rog-battery-tray/   源码（PowerShell 5.1 + Python，无第三方依赖以外的东西）
ROG-Battery-Tray-v1.1.zip   打包好的安装包（含 Python 运行时）
```

### 说明

- 仅个人使用、学习用途；协议是从设备实际回包里对着官方软件的行为反推出来的，不是官方 SDK。
- Windows 10/11，96 DPI 以上托盘图标为 16px，数字已经按 16px 原生绘制，不必放大系统缩放。
- 不读有线 / 蓝牙模式下的设备（蓝牙模式请直接看 Windows 设置里的电量）。
