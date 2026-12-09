# AxcyOS

> 当前版本 **1.2.3**（写在 `VERSION` 文件里，窗口标题与构建横幅都读它）。
>
> 一个用 Windows 10 内核、按 macOS 的克制感重新整备过的桌面系统方案。
> 保留 Windows 的软件兼容与驱动生态，去掉预装噪音、后台打扰和隐私外泄；
> 纯净、可复现，而且从"拿镜像"到"出成品 ISO"全在一个图形窗口里完成。

本项目不含任何 Windows 镜像，也不重新分发微软组件。它做的只有三件事：
**取一个正版 ISO**（UUP 或你自己的文件）、**往镜像里注入一份整备载荷**、
**打出干净的 ISO**。装好之后，首次登录自动执行整备。

---

## 快速开始

1. 解压到 **E 盘**（例如 `E:\AxcyOS-src`），路径不要带空格以外的怪字符。
   没有 E 盘也行，程序会回落到 `C:\Users\Public\AxcyOS`。
2. 双击 **`AxcyOS.cmd`**。
   首次运行会自动编译 `AxcyOS.exe`（几秒，用系统自带的 `csc.exe`），之后就双击 exe。
3. 窗口里选 ISO 来源：
   - **UUP dump** —— 任意 build、Insider 预览版；**目标架构**可选自动 / x64 / x86 / ARM64，
     直接从微软更新服务器拉；
   - **本地 ISO 文件** —— 列出库里的镜像（自动＝最新那个；多于一个时可「库里全部逐个构建」），
     或者点「浏览…」把任意位置的 ISO 导入库（同盘硬链接，零拷贝）。
4. 勾选要删除的预装应用（默认 16 项），点 **开始构建**。
   中途想停就点 **停止任务**：它会 `taskkill /T` 杀掉整棵子进程树，
   连 aria2 下载一起断掉，不会出现「窗口关了但还在后台下载」。
5. 成品：`E:\AxcyOS\<原镜像名>-AxcyOS.iso` + 同名 `.sha256.txt`；点「打开输出目录」直接看。

装系统时：首次登录请用管理员账户（家庭版默认就是），整备会自动跑 3–5 分钟。

---

## 界面

WinForms 自绘，无第三方 UI 库、无资源文件，全部由一个脚本渲染：

- **圆角卡片**：12px 圆角、1px 描边、卡片标题，替代 Windows 经典的凹陷 GroupBox；
- **按钮**：9px 圆角，区分主操作（蓝）/ 构建（绿）/ 危险（红）/ 次级（灰），带 hover、按下、禁用三态；
- **单选**：16px 圆环 + 强调色实心点，不再有系统立体边框；
- **日志区**：圆角容器 + 无边框文本框 + 等宽字体，20–60 分钟的构建输出不刺眼；
- 底色 `#16171A`、卡片 `#1E2024`、文字 `#E8EAED`、强调 `#8AB4F8`，深色下对比度稳定。

想改配色：`src/AxcyOS-Gui.ps1` 里 `$uiSource` 开头的 `Tok` 类，六个颜色值就是全部。

## 目录结构

```
AxcyOS/
├─ AxcyOS.cmd              启动器：首次自动编译 exe，之后直接起飞
├─ AxcyOS.exe              编译产物（不入库，.gitignore 已忽略）
├─ src/
│  ├─ AxcyOS-Gui.ps1       图形窗口（WinForms），所有按钮都在这里
│  ├─ AxcyOS-Get.ps1       取源：UUP dump / 本地 ISO
│  ├─ AxcyOS-Build.ps1     构建：复制镜像 → 注入载荷 → 打包 ISO
│  └─ AxcyOS-Setup.ps1     整备执行体，装完首启自动跑
├─ data/
│  ├─ AxcyOS-Apps.txt      20 个可删预装应用（编号|包名|英文名|中文名|d 或 -）
│  └─ ui.txt               界面文案（UTF-8，想改中文措辞改这里）
├─ tools/
│  ├─ Launcher.cs          exe 的最小外壳（无控制台，转交 GUI 脚本）
│  └─ build-exe.ps1        用系统 csc.exe 编译 Launcher.cs
├─ docs/
│  ├─ 快速上手.md
│  ├─ 设计白皮书.html
│  └─ 桌面原型.html
├─ README.md
├─ LICENSE
├─ CHANGELOG.md
├─ VERSION                 版本号（窗口标题、构建横幅都读这个文件）
└─ .gitignore
```

---

## 两条来源，为什么只有这两条

| 来源 | 能拿到什么 | 门槛 |
|---|---|---|
| **UUP dump** | 微软还在维护的任意 build、Insider（Canary/Dev/Beta）、ARM64/x86/amd64、Server 多语言多版本 | 需要 8–10 GB 空间、20–60 分钟、能访问 `uupdump.net` 与微软更新服务器 |
| **本地 ISO** | 你手里已有的镜像（含微软已停止分发的 Win7 / 8.1） | 一个文件 |

UUP 这条线的工作方式：窗口向 `uupdump.net` 取一个几 KB 的**下载包**（里面是
`uup_download_windows.cmd` 与转换配置），脚本自己下 aria2、7zr 和官方转换器，
然后从微软更新服务器拉 4–6 GB 的 UUP 包，本地合成 ISO。

它有两处特别省事：

- **不需要装 ADK**。转换器包里自带 `cdimage.exe`、`wimlib-imagex.exe`、`7z`，
  打包 ISO 不依赖 `oscdimg`。
- **不碰第三方镜像站**。文件全部来自微软更新服务器，转换器包的 SHA-256 由
  uupdump 的清单校验（本项目实测：`uup-converter-wimlib-v128m.7z`
  = `1597f39d614529843dcadf630ed6dd4543c955ea703b6b0d1fdbe65aa078a5f1`）。

来源只保留这两条：UUP 覆盖的 build 更多、架构更全；本地 ISO 适合手里已有镜像的情况，两条都不碰第三方镜像站。

---

## 构建做了什么（以及为什么镜像不会变小）

`AxcyOS-Build.ps1` 的流程是确定的：

1. 挂载 ISO，`robocopy` 把内容复制到工作区（`install.esd` 会先逐索引转成 `install.wim`）；
2. 用 DISM 读出 **build / 架构 / 全部索引**，写入 `meta.txt`；
3. 对 `install.wim` 的**每一个索引**（家庭版/专业版/教育版…）挂载并写入
   `C:\AxcyOS\`（整备脚本 + `remove-apps.txt`），然后 `commit`；
4. 写 `autounattend.xml`（`processorArchitecture` 按镜像自动取 `amd64/x86/arm64`），
   首启自动以管理员跑一次整备；
5. 用 `oscdimg` 双引导打包（BIOS `etfsboot.com` + UEFI `efisys.bin`），出 ISO 与 SHA-256。

所以**成品体积和原镜像基本一致**——精简发生在装完之后，不是压镜像。这是刻意的：
同一张 ISO 在任何机器上装完结果一致，也不会破坏组件存储导致后续更新失败。

Win7 / Win8.1（build < 10240）只有 PowerShell 2.0，装不了整备脚本，因此走
**原样重封装**：不改内容、保留引导，只换一个干净的外壳，方便注入驱动 / 带应答文件。

---

## 整备都改了什么

- **预装应用**：按 `data\AxcyOS-Apps.txt` 勾选结果删除，同时删
  `Remove-AppxProvisionedPackage`（新建账户也不会回来）。
- **后台服务**：`DiagTrack`、`dmwappushservice`、`RetailDemo`、`RemoteRegistry`、
  `wisvc` 关闭；`SysMain` 默认关（可用 `-KeepSysMain` 保留）；Xbox 三件套转手动。
- **隐私**：遥测 0、广告 ID 关、活动历史/剪贴板同步关、搜索不出网、Cortana 关。
- **安全**：SMBv1 关、远程桌面与远程协助默认关、自动播放关、LLMNR 关、SmartScreen 保持开启；
  **不动 Defender**（避免与篡改防护打架）。
- **外观**：深色模式、透明效果、显示扩展名、任务栏清爽化。
- **更新**：不关闭更新，只做功能更新延迟 30 天 + 登录时不自动重启。
- **留痕**：所有注册表改动前导出 `.reg`（21 个键全覆盖），服务原启动类型写
  `services-before.json`，整备前应用清单写 `appx-before.csv`；
  `AxcyOS-Setup.ps1 -Restore` 一键回滚。

---

## 要求与限制

- **只能在 Windows 10 / 11 上构建**：DISM、`oscdimg`、`cdimage.exe` 都是 Windows 程序。
- 构建需要**管理员权限**（GUI 启动时会自己请求 UAC）。
- 磁盘：单镜像构建约需 18 GB 空闲（复制 + 成品）。
- **Win11 镜像会被识别并拒绝整备**：`AxcyOS-Setup.ps1` 检测到 build ≥ 22000 会主动退出，
  避免按 Win10 的路径误改。ISO 仍然能打、能装，只是不精简。
- 本项目**不分发**任何微软镜像或组件；UUP 转换器是运行时从 `uupdump.net` 拉取的第三方工具，
  按其自身许可使用。

---

## 常见问题

**Q：为什么只提供 UUP 和本地文件两条来源？**
UUP 覆盖的 build 更多、ARM64 也能拿，转换器自带打包工具；本地文件适合已有镜像的场景。
两条来源都不碰第三方镜像站。

**Q：镜像能变小吗？**
不能。精简在装完之后，不压镜像。想更小只能自己裁 `install.wim`，那会牺牲可维护性。

**Q：UUP 报 `USER_RATE_LIMITED` 或连接抖动？**
程序会自动重试 3 次（3/6/9 秒）。仍失败就隔几分钟再点，或直接把已有 ISO 丢进库里走本地文件。

**Q：工作目录能带空格吗？**
UUP 这条不能——`uup_download_windows.cmd` 自己检查空格并拒绝执行，程序会提前拦你。
本地 ISO 那条不受限。

**Q：一次能构建多个镜像吗？**
可以。来源选「库里全部 ISO（逐个构建）」即可，每个镜像独立工作区、独立输出；
命令行等价于 `-Iso "a.iso","b.iso"`（或 `-All` 自动取库里全部）。

**Q：怎么换应用清单？**
改 `data\AxcyOS-Apps.txt`，格式 `编号|包名|英文名|中文名|d 或 -`（`d` 表示"默认"档会删）。
窗口里的「全选 / 默认」按钮上的数字会自动跟着变，不用改脚本。

**Q：跑到一半不想干了？**
点「停止任务」。它杀的是整棵进程树（powershell → cmd → aria2/7z/dism），
只是关窗口的话子进程会留在后台继续下载，这一点从 1.1.0 起在窗口里就能直接停。

**Q：日志太长会卡吗？**
不会。日志框只保留最近的内容（超过 4000 行自动裁到 2500 行），
完整的构建日志在 `E:\AxcyOS\build\build-<时间戳>.log`。

**Q：界面字发虚？**
1.1.0 起启用了高 DPI 感知，125% / 150% 缩放下不再整窗拉伸模糊。

---

## 许可

本项目代码采用 MIT（见 `LICENSE`）。Windows、UUP 转换器、aria2 等第三方组件归各自权利人所有，
本项目仅调用，不打包、不分发。
