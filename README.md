# Youmi FX（有米灯效工坊）

**Youmi FX** 是由 [有米电子 (youmidianzi.com)](https://youmidianzi.com) 发布的第三方 Windows 灯效工坊，面向 Alienware Area-51 与 Dell G16 游戏本，通过本地网页控制键盘与机身灯光。

**Youmi FX** is a third-party Windows lighting studio by [Youmi Electronics (youmidianzi.com)](https://youmidianzi.com) for Alienware Area-51 and Dell G16 laptops, controlled from a local web page.

> 版本 / Version: **v1.0.0** · 许可证 / License: MIT
> 本项目为第三方工具，与 Dell / Alienware 官方无隶属关系。This is a third-party project, not affiliated with Dell or Alienware.

---

## 亮点 / Highlights

- **纯脚本，无新增编译程序**：主体为 PowerShell 脚本 + 本地网页，不新增任何编译的 `.exe`，下载解压后即可直接运行。
  *Pure scripts*: PowerShell + a local web UI, with no newly compiled `.exe`.
- **三机型自动识别 / Auto-detects three models**:

  | 机型 Model | 代号 Code | 灯珠 LEDs |
  | :--- | :--- | ---: |
  | Alienware 16 Area-51 | `AA16250` | 133 |
  | Alienware 18 Area-51 | `AA18250` | 147 |
  | Dell G16 7630 | `0BFA` | 88 |

- **8 套软件与游戏快捷键分色灯 / 8 shortcut color-map presets**：剪映专业版、剪映专业版 · Premiere Pro 预设、Premiere、Photoshop、Excel、浏览器（Chrome / Edge）、英雄联盟 · 经典 QWER、英雄联盟 · 2026 WASD。按功能给按键分区上色，按住 `Ctrl` / `Shift` / `Alt` 时实时切换到对应组合键配色。
  Jianying Pro (two presets), Premiere, Photoshop, Excel, Browser, League of Legends classic QWER and 2026 WASD. Holding `Ctrl` / `Shift` / `Alt` switches to combo-key colors live.
- **英雄联盟官方本地接口全套对局联动 / League of Legends live match sync**（官方 Live Client Data API，`https://127.0.0.1:2999`）：
  - 血蓝双条：`F1–F6` 血量、`F7–F12` 蓝量/能量，后灯条同步；
  - 阵亡白幕与复活倒计时提醒，复活瞬间提示；
  - 金币达到阈值时商店键 `P` 闪金提醒回城出装；
  - 升级闪光，6 / 11 / 16 级大招解锁提示；
  - 击杀、助攻、多杀、一血、推塔、小龙、大龙、先锋、虚空巢虫、团灭、破水晶、胜负等事件灯效。
- **屏幕动作条取点冷却与氛围光 / On-screen skill cooldown sampling & ambilight**：在屏幕上标记技能图标位置，按图标亮暗提示冷却/就绪；也可让机身灯跟随屏幕主色变化。只读取屏幕像素，不读取游戏内存。
  Samples screen pixels only; never reads game memory.

## 快速启动（3 步）/ Quick Start

1. **解压** `Youmi-FX-v1.0.0-win.zip` 到任意文件夹。
   *Extract* the zip to any folder.
2. **双击** `Start-Youmi-FX.cmd`。
   *Double-click* `Start-Youmi-FX.cmd`.
3. 浏览器会自动打开 **http://127.0.0.1:18751/**；若未自动打开，手动在浏览器输入该地址即可。
   Your browser opens **http://127.0.0.1:18751/** automatically; otherwise open it manually.

停止：关闭启动窗口，或在网页中使用停止功能。首次运行会在本目录生成 `custom_config.json` 保存你的设置，该文件属于个人配置，请勿随包分享。

To stop: close the launcher window or use the stop control in the web page. On first run `custom_config.json` is created locally for your settings; do not share it.

## 安全说明 / Safety

- 网页服务**只监听本机** `127.0.0.1`，不对外网或局域网开放。
  The web server listens on `127.0.0.1` only.
- 只通过随包的 `alienrgb-cli.exe` 发送灯光颜色指令，**不控制风扇、不写 ACPI、不修改 AWCC**。
  Sends lighting color commands only; no fan control, no ACPI writes, no AWCC changes.
- **不读取、不修改游戏内存**；英雄联盟联动只使用官方本地对局接口，屏幕取点只读取屏幕像素。
  Never reads or modifies game memory.
- 需要 Windows 10 / 11 与系统自带的 Windows PowerShell 5.1。
  Requires Windows 10/11 with the built-in Windows PowerShell 5.1.

## 文件说明 / Files

| 文件 File | 说明 Description |
| :--- | :--- |
| `Start-Youmi-FX.cmd` | 启动脚本 / Launcher |
| `AlienFX-Studio.ps1` | 本地网页服务与灯效引擎 / Local web server and lighting engine |
| `AlienFX-AA16250.ps1` | 底层点灯封装（三机型）/ Low-level lighting wrapper (three models) |
| `studio_ui.html` | 网页界面 / Web UI |
| `shortcut_profiles.json` | 8 套快捷键分色灯预设 / Shortcut presets |
| `aa16250_zones.json` | 16 寸灯区映射 / AA16250 zone map |
| `alienrgb-cli.exe` | 来自 T-Troll/alienfx-tools 的底层控制程序 / CLI from T-Troll/alienfx-tools |
| `mappings/` | AA16250 开源映射包（CSV / JSON）/ AA16250 mapping pack |
| `tests/studio-regression.mjs` | 回归测试（Windows + Node 18+）/ Regression tests |
| `LICENSE` / `THIRD_PARTY_NOTICES.md` | 许可证与第三方声明 / License and third-party notices |

## 致谢 / Credits

- 底层灯光控制程序 `alienrgb-cli.exe`（v10.2.1）来自开源项目 [T-Troll/alienfx-tools](https://github.com/T-Troll/alienfx-tools)（MIT 许可证），Alienware 18 Area-51 映射参考了该项目社区资料。感谢原作者。
  `alienrgb-cli.exe` comes from [T-Troll/alienfx-tools](https://github.com/T-Troll/alienfx-tools) (MIT). See `THIRD_PARTY_NOTICES.md`.
- 发布 / Published by **有米电子 · [youmidianzi.com](https://youmidianzi.com)** · GitHub [@youmidianzi](https://github.com/youmidianzi)

## 许可证 / License

MIT License，见 `LICENSE`。第三方组件见 `THIRD_PARTY_NOTICES.md`。
