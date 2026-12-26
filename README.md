# YMCC（有米控制中心 · Youmi Command Center）

原名 Youmi FX（有米灯效工坊）。

**YMCC（有米控制中心，Youmi Command Center）** 是由 [有米电子 (youmidianzi.com)](https://youmidianzi.com) 发布的第三方 Windows 灯效控制工具，面向 Alienware Area-51 与 Dell G16 游戏本，通过本地网页控制键盘与机身灯光。

**YMCC (Youmi Command Center)** is a third-party Windows lighting control tool by [Youmi Electronics (youmidianzi.com)](https://youmidianzi.com) for Alienware Area-51 and Dell G16 laptops, controlled from a local web page.

> 版本 / Version: **v1.1.3** · 许可证 / License: MIT
> **第三方工具，非 Dell / Alienware 官方产品，与 AWCC 无隶属关系。**
> **Third-party tool, not a Dell / Alienware official product, and not affiliated with AWCC.**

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

- **123 套软件与游戏快捷键分色灯 / 123 shortcut color-map presets**：剪映专业版、剪映专业版 · Premiere Pro 预设、Premiere、Photoshop、Excel、浏览器（Chrome / Edge）、英雄联盟 · 经典 QWER、英雄联盟 · 2026 WASD。按功能给按键分区上色，按住 `Ctrl` / `Shift` / `Alt` 时实时切换到对应组合键配色。
  Jianying Pro (two presets), Premiere, Photoshop, Excel, Browser, League of Legends classic QWER and 2026 WASD, plus 115 more game and software presets in 12 categories. Holding `Ctrl` / `Shift` / `Alt` switches to combo-key colors live.
- **首页快捷键下拉菜单 / Shortcut menu on the home page**：「光效」页顶部的「快捷键」下拉菜单按分类列出全部预设，选中即应用；可重新应用、退出快捷键，也可在键帽下方显示或隐藏功能名。「快捷键」页改为下拉菜单，保留导入和图例。
  The shortcut menu at the top of the lighting page lists every preset by category. Function names can be shown under the keycaps.
- **快捷键与机身彩虹共存 / Shortcuts alongside chassis rainbow**：快捷键灯效只写键盘。触摸板、后边灯条、外星人头 logo、风扇灯的彩虹波动可以和快捷键配色同时使用；打开键盘彩虹时仍会退出快捷键。
  Shortcut lighting writes the keyboard only, so chassis rainbow zones can keep playing. Turning on the keyboard rainbow still leaves shortcut mode.
- **游戏事件灯效 / Game event lighting**：CS2、Dota 2 和英雄联盟的事件按七类节奏播放。闪光弹等强光事件改为亮一次后逐段变暗，不再黑白反复闪。在 Alienware 16 Area-51 上，键盘整帧一次提交；游戏灯效不写电源键。
  CS2, Dota 2 and League of Legends events use seven rhythm styles. On Alienware 16 Area-51 the keyboard frame is committed at once; game effects do not write the power button.
- **英雄联盟官方本地接口全套对局联动 / League of Legends live match sync**（官方 Live Client Data API，`https://127.0.0.1:2999`）：
  - 血蓝双条：`F1–F6` 血量、`F7–F12` 蓝量/能量，后灯条同步；
  - 阵亡白幕与复活倒计时提醒，复活瞬间提示；
  - 金币达到阈值时商店键 `P` 闪金提醒回城出装；
  - 升级闪光，6 / 11 / 16 级大招解锁提示；
  - 击杀、助攻、多杀、一血、推塔、小龙、大龙、先锋、虚空巢虫、团灭、破水晶、胜负等事件灯效。
- **屏幕动作条取点冷却与氛围光 / On-screen skill cooldown sampling & ambilight**：在屏幕上标记技能图标位置，按图标亮暗提示冷却/就绪；也可让机身灯跟随屏幕主色变化。只读取屏幕像素，不读取游戏内存。
  Samples screen pixels only; never reads game memory.

## 快速启动 / Quick Start

图示说明见 `使用说明.html`（双击即可用浏览器打开）。

1. **解压** `YMCC-v1.1.3-win.zip` 到任意文件夹。请不要在压缩包里直接双击。
   *Extract* the zip to any folder first.
2. 打开解压后的 `YMCC-v1.1.3` 文件夹，**双击** `双击启动 YMCC.cmd`。
   *Double-click* `双击启动 YMCC.cmd`.
3. 浏览器会自动打开 **http://127.0.0.1:18751/**；若未自动打开，手动在浏览器输入该地址即可。
   Your browser opens **http://127.0.0.1:18751/** automatically; otherwise open it manually.

- 已经在运行时，再双击 `双击启动 YMCC.cmd` 只会打开页面，不会重复启动。
- 第二天或软件停止后，再双击同一个 `双击启动 YMCC.cmd` 即可。软件不会定时自动退出。
- 退出：在页面右上角点「**一键退出**」。YMCC 的全部灯效停止，程序退出，启动窗口会自己关闭。
- 退出后灯光停在 YMCC 最后写下的颜色，不会自动变回 AWCC 的主题；要用 AWCC 时，请在 AWCC 里重新应用主题。

To exit, click **一键退出** at the top right of the page. Lights keep the last colors YMCC wrote; re-apply your theme in AWCC if needed.

首次运行会在 `app` 目录生成 `custom_config.json` 保存你的设置，该文件属于个人配置，请勿随包分享。

## 安全说明 / Safety

- 网页服务**只监听本机** `127.0.0.1`，不对外网或局域网开放。
  The web server listens on `127.0.0.1` only.
- 只通过随包的 `alienrgb-cli.exe` 发送灯光颜色指令，**不控制风扇、不写 ACPI、不修改 AWCC**。
  Sends lighting color commands only; no fan control, no ACPI writes, no AWCC changes.
- **不读取、不修改游戏内存**；英雄联盟联动只使用官方本地对局接口，屏幕取点只读取屏幕像素。
  Never reads or modifies game memory.
- 需要 Windows 10 / 11 与系统自带的 Windows PowerShell 5.1。
  Requires Windows 10/11 with the built-in Windows PowerShell 5.1.

## 本地语音与外部助手控制接口 / Local voice & assistant command API

软件在本机提供一个本地指令接口，本机上的语音助手或外部助手可以把听到的话转成一条请求，用来切换灯效。软件本身不做语音识别。

- `GET /api/voice`：返回支持的口令清单、示例说法、请求格式、安全限制和调用示例。快捷键软件列表会读取当前的 `shortcut_profiles.json`。
- `POST /api/voice`：发送 `Content-Type: application/json`，内容为 `{"text":"切到剪映"}`（也可用 `command` 字段）。

```powershell
Invoke-RestMethod -Method Post -Uri http://127.0.0.1:18751/api/voice -ContentType 'application/json; charset=utf-8' -Body ([Text.Encoding]::UTF8.GetBytes('{"text":"切到剪映"}'))
```

```bash
curl -X POST http://127.0.0.1:18751/api/voice -H "Content-Type: application/json" --data-binary '{"text":"切到剪映"}'
```

常用口令举例：「切到剪映」「剪映PR」「PR快捷键」「英雄联盟快捷键」「英雄联盟 WASD」「开启英雄联盟联动」「跟随前台软件」「彩虹波浪」「帮我换成冰蓝色」「当前什么状态」「关灯」。无法识别的口令返回 400，并提示先查看口令清单。

The studio exposes a local command endpoint so a voice assistant or another assistant on the same computer can switch lighting by sending the recognized phrase. The studio itself does not do speech recognition.

安全保障 / Security guarantees:

1. **只在本机 / Local only**：服务只监听 `127.0.0.1`，局域网和外部网络无法访问；`Host` 不是本机地址的请求会被拒绝（403）。
2. **防止网页跨站调用 / Cross-site guard**：带 `Origin` 的请求只接受本页面自身来源，其他网页来源返回 403；`POST` 必须使用 `Content-Type: application/json`，否则返回 415。本机脚本和命令行工具不带 `Origin`，可以正常调用。
3. **只认白名单口令 / Allowlist only**：只执行预先列出的灯效口令（查看状态、关灯、快捷键预设、灯效模式、固定颜色），口令长度最多 200 个字符。
4. **不执行系统命令 / No system commands**：口令只用来在内部对照表中查找对应灯效，不会拼接或执行任何系统命令；退出程序、保存配置、导入文件、屏幕取点都不在口令范围内。

## 更新日志 / Changelog

### v1.1.3（2026-12-26）

- **首页快捷键下拉菜单**：在「光效」页顶部直接选择软件或游戏，两个下拉菜单按 12 个分类列出预设。选中后可以重新应用或退出快捷键；键帽下方显示功能名，长名称悬停时显示全称，也可以隐藏功能名。
- **123 套快捷键预设**：保留原来的 8 套，新增游戏 57 套、软件 58 套，共 123 套。新增项附参考网址，是 Windows 默认键位的节选；版本、模式和自定义键位可能不同。只改变灯色和功能提示，不代替按键。部分游戏预设在按住修饰键时保留基础键位，有组合键的键位优先显示组合功能。
- **快捷键与机身彩虹共存**：快捷键模式只写键盘。机身分区（触摸板、后边灯条、外星人头 logo、风扇灯）的彩虹波动启动、调速和同步时保留快捷键配色；打开键盘彩虹仍会退出快捷键。写入失败后不反复重试，再选一次当前预设可以重发。
- **首页键盘显示**：快捷键模式下首页按实际键盘颜色绘制键帽。补齐 A51 空格和上下方向键的点选，修复点击任意键都选到最后一个键的问题。
- **首页机身联动和机型布局**：首页点机身或分区会联动视角、高亮和调色面板；Shift + 点键帽或用下拉菜单选择键组进行多选。支持的分区可在右侧直接开关彩虹，速度共用。18 寸的数字区并入键盘图；G16 只显示键盘。原来的键区快捷涂色按钮改为「选取方式」下拉菜单，键盘预设的保存与载入收进下方的折叠栏。
- **游戏事件整帧与提示节奏**：CS2、Dota 2 和英雄联盟共用七类节奏。闪光弹按原配置颜色亮一次后逐段变暗（默认 3 段），英雄联盟实战阵亡仍用专用动画。游戏页的「模拟特效」按当前编辑的数值播放，不改保存的配置。仅 Alienware 16 Area-51 在键盘上整帧一次提交，失败时改用原来的逐键写入；其它机型用原来的写入方式。游戏灯效不写电源键。
- 测试：`tests/rainbow-zones.mjs` 改为读取同目录下的 `tests/rainbow-zones-ref/`，下载后可以直接运行。新增 `tests/shortcut-panel.mjs`、`tests/shortcut-coexist.ps1`、`tests/shortcut-library.ps1`、`tests/game-fx.ps1`。

### v1.1.2（2026-12-25）

- **小白启动入口**：解压后的文件夹顶层只需要双击 `双击启动 YMCC.cmd`，并附 `使用说明.html` 图示。程序文件移到 `app` 文件夹。在压缩包里直接双击时，会提示先解压。
- **不再定时自动退出**：默认不限时运行；测试仍可使用 `-MaxMinutes`。
- **重复双击**：已经在运行时只打开页面；先确认 127.0.0.1:18751 上回应的是 YMCC，端口被其它程序占用时给出中文提示。
- **一键退出**：页面右上角新增「一键退出」，停止 YMCC 的灯效并退出程序，启动窗口随之关闭。
- **退出时交还灯光**：退出时不再把整机灯光写成黑色，只熄灭适配工具点亮过的测试灯珠。
- 页面开着而软件已停止时，页面会提示再双击「双击启动 YMCC」。
- **彩虹波动（原版）**：「模式」页的 AWCC 原版彩虹波动可以按分区开关：键盘、触摸板、后边灯条、外星人头 logo、风扇灯，各分区单独打开或关闭。速度三档（快 / 中 / 慢，默认中）对所有打开的分区共用；「同步」让所有打开的分区同时从头开始。关掉一个分区时，它回到 YMCC 上次写下的颜色（YMCC 没写过时为黑色），其它分区继续流动。只在 Alienware 16 Area-51（键盘 0D62:2BBC、机身灯控制器 187C:0551）上显示对应分区。打开分区前先停止 YMCC 正在运行的灯效；之后 YMCC 改某个分区的颜色时，只结束那个分区的彩虹。一键退出不会改动灯光，彩虹会继续播放。

### v1.1.1（2026-12-24）

- **改名 / Rename**：软件由 Youmi FX（有米灯效工坊）改名为 **YMCC（有米控制中心，Youmi Command Center）**。安装包改为 `YMCC-v1.1.1-win.zip`，启动文件改为 `Start-YMCC.cmd`，适配工具导出的文件名改为 `ymcc-adapter-*.json`。只改名称和显示文字，灯效功能不变。
  Renamed from Youmi FX to YMCC (Youmi Command Center). Name and displayed text only; lighting features are unchanged.

### v1.1.0（2026-12-23）

- **舞台界面 / Stage view**：16 寸 Area-51 舞台按实机外观重做，可在「俯视」「后视」之间切换，后视可直接点选 A 面顶盖的外星人头灯区。
  The AA16250 stage was redrawn from the real machine and can switch between top view and rear view.
- **显卡名称动态读取 / GPU name detection**：顶栏与适配页显示本机实际显卡型号（先读 nvidia-smi，读不到再读系统显卡信息），不再固定显示 5090；此前在 G16 上会误显示为 5090。
  The header shows the GPU actually installed instead of a hardcoded model.
- **机型适配测试工具 / Model adapter tool**：新增「适配」页和 `机型适配工具.cmd`。可查看本机识别到的电脑型号、显卡和灯控设备列表，逐颗点亮灯珠并标记它的位置，最后导出适配文件（v1.1.1 起文件名为 `ymcc-adapter-*.json`），方便尚未适配的机型自行记录灯位。
  A new Adapter tab lights one LED at a time and exports a JSON file describing which LED is where.
- **本地指令接口 / Local command API**：新增本机 `GET/POST /api/voice`，本机上的语音输入或其它程序可以发送文字口令切换灯效；软件本身不做语音识别。只监听 `127.0.0.1`，详见下文。
- **设备编号重新识别 / Device rebinding**：写灯前按 VID/PID 重新确认内置键盘和机身灯控的当前编号（最多每秒检查一次），修复插拔 USB 外设后编号重排导致灯光写错设备的问题。找不到内置键盘或机身灯控时暂停对该设备写灯，不再退回写死的 0/1 号。外接 Alienware 510K 键盘、610M 鼠标和外星人显示器的 USB 设备（187C:1020）不会被写入。
  Before writing, the studio re-identifies the built-in keyboard and chassis controller by VID/PID, so renumbering after plugging USB peripherals no longer sends colors to the wrong device.
- 新增回归测试 `tests/device-binding.mjs`（设备重排、外设排除、适配接口）。
- **设备识别与写灯结果修正 / Device safety fixes**：内置键盘只认列出的 VID/PID（A51 0D62:2BBC、AA18250 0D62:6ABC、G16 7630 0D62:CCBC），机身灯控只认 AW-ELC 187C:0551，不再按名称里的 Keyboard 或 AW-ELC 猜测，普通外接 USB 键盘不会被当成内置键盘。读取设备列表失败（报错、超时、空输出、无法解析）时立即停止写灯，不沿用旧编号，读取恢复后自动重新绑定。没有写成灯的请求返回失败和中文原因，只写入一部分时会说明写入了多少颗。点「全部熄灭」或退出程序时，会一并熄灭适配工具点亮过的灯珠；熄灭失败会保留记录并报告。直接在命令行运行 `AlienFX-AA16250.ps1` 时也会先确认设备，确认不了就不写灯。
- 新增回归测试 `tests/device-safety.mjs`。

### v1.0.0（2026-12-22）

- 首版：三机型灯区映射、8 套软件与游戏快捷键分色灯、英雄联盟本地接口对局联动、屏幕取点冷却与氛围光、16 寸映射包与回归测试。

## 已知限制 / Known limitations

- 外接 USB 设备刚插拔、设备编号刚重排后的最多约 1 秒内，仍可能按旧编号写灯（编号检查最多每秒一次）。
  For up to about 1 second right after devices are renumbered, colors may still go to the old device number.
- 外接 Alienware 510K 键盘、610M 鼠标和外星人显示器暂不随本软件同步变色。
  External 510K keyboard, 610M mouse and Alienware monitors are not synced.
- 「彩虹波浪」由软件逐帧计算颜色，尚无键盘硬件自带的彩虹波动效果。
  The rainbow wave is software-driven; there is no hardware-native rainbow wave yet.
- Alienware 18 Area-51（AA18250）的映射来自开源社区资料，尚未在 18 寸真机逐灯核对。
- v1.1.3 的首页快捷键、机型布局和游戏灯效在 Alienware 16 Area-51 上做过部分实机核对；18 寸和 G16 的新布局、123 套预设没有逐款在真机上轮换验证。

## 文件说明 / Files

| 文件 File | 说明 Description |
| :--- | :--- |
| `双击启动 YMCC.cmd` | 启动入口，双击即可 / Main launcher |
| `使用说明.html` | 图示说明 / Picture guide |
| `app/Start-YMCC.cmd` | 旧启动脚本，功能相同 / Legacy launcher |
| `app/机型适配工具.cmd` | 启动本软件并直接打开「适配」页 / Opens the Adapter tab |
| `app/AlienFX-Studio.ps1` | 本地网页服务与灯效引擎 / Local web server and lighting engine |
| `app/AlienFX-AA16250.ps1` | 底层点灯封装（三机型）/ Low-level lighting wrapper (three models) |
| `app/studio_ui.html` | 网页界面 / Web UI |
| `app/shortcut_profiles.json` | 123 套快捷键分色灯预设 / Shortcut presets |
| `app/aa16250_zones.json` | 16 寸灯区映射 / AA16250 zone map |
| `app/alienrgb-cli.exe` | 来自 T-Troll/alienfx-tools 的底层控制程序 / CLI from T-Troll/alienfx-tools |
| `app/mappings/` | AA16250 开源映射包（CSV / JSON）/ AA16250 mapping pack |
| `app/tests/rainbow-zones-ref/` | 分区彩虹测试用的参考报文 / Reference packets for the zone rainbow test |
| `app/tests/studio-regression.mjs` | 回归测试（Windows + Node 18+）/ Regression tests |
| `app/tests/device-binding.mjs` | 设备编号重排与适配接口测试（Windows + Node 18+）/ Device rebinding tests |
| `app/tests/device-safety.mjs` | 设备识别、读取失败、写灯结果与适配灯珠清理测试（Windows + Node 18+）/ Device safety tests |
| `LICENSE` / `THIRD_PARTY_NOTICES.md` | 许可证与第三方声明 / License and third-party notices |

## 致谢 / Credits

- 底层灯光控制程序 `alienrgb-cli.exe`（v10.2.1）来自开源项目 [T-Troll/alienfx-tools](https://github.com/T-Troll/alienfx-tools)（MIT 许可证），Alienware 18 Area-51 映射参考了该项目社区资料。感谢原作者。
  `alienrgb-cli.exe` comes from [T-Troll/alienfx-tools](https://github.com/T-Troll/alienfx-tools) (MIT). See `THIRD_PARTY_NOTICES.md`.
- 发布 / Published by **有米电子 · [youmidianzi.com](https://youmidianzi.com)** · GitHub [@youmidianzi](https://github.com/youmidianzi)

## 许可证 / License

MIT License，见 `LICENSE`。第三方组件见 `THIRD_PARTY_NOTICES.md`。
