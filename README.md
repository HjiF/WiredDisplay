# WiredDisplay (Intel x86_64 & Hackintosh Fork)

> **把你的 iPad 变成 Mac 的低延迟高刷有线副屏（Intel Mac / 黑苹果适配版）**  
> 本分支基于 [sibawono/WiredDisplay](https://github.com) 修改，移除了原版对 Apple Silicon (`arm64`) 的硬编码限制，让 **Intel Mac 与黑苹果（Hackintosh）** 也能完整运行虚拟扩展屏与双向音频驱动。

---

## ✨ 本分支核心改动 (What Changed in This Fork)

原版项目在底层接口校验与脚本中默认仅支持 M 系列芯片。本分支通过以下三项改动打通了 `x86_64` 架构支持：

1. **解锁 Intel (`x86_64`) 虚拟显示器接口**
   * 修正了 `WDVirtualDisplayShim.m` 中 `applySettings:` 的 Objective-C 运行时签名校验（将 `arm64` 的 `B24@0:8@16` 适配为 `x86_64` 的 `c24@0:8@16`），解决在 Intel 机型上直接报错 `virtual display API unavailable` 的问题。
   * 内置自动降级保底逻辑：若部分老旧显卡帧缓冲驱动无法创建 `CGVirtualDisplay`，会自动回退捕获现有的外接副屏（如显卡欺骗器）或主显示器。
2. **原生编译 `x86_64` 虚拟声卡驱动**
   * 修改了 `scripts/build-audio-driver.sh` 的编译目标架构，使其在 Intel 环境下生成原生 `x86_64` 版本的 `WiredDisplayAudio.driver`，支持将 Mac 音频输出至 iPad 扬声器或将 iPad 作为 Mac 麦克风。
3. **提供 GitHub Actions 云端一键编译**
   * 内置 `.github/workflows/build-intel.yml` 工作流，无需本地安装 Xcode，直接在 `macos-15-intel` 云端环境一键打包完整的 `WiredDisplayHost.app` 与音频插件。

---

## 🛠️ 实测环境与性能表现 (Tested Setup)

* **主机配置**：Intel NUC9（UHD 630 核显 + AMD Radeon R9 Nano 独显，OCLP 补丁）
* **主机系统**：macOS 14.8.7 Sonoma
* **平板设备**：iPad Pro 12.9 英寸（第二代，Lightning 接口，iPadOS 17，官方 [TestFlight](https://apple.com) 客户端）
* **连接方式**：USB-C 转 Lightning 数据线（`USB 2.0 · 480 Mb/s` 通道）
* **实测表现**：
  * 完美开启 `2732 × 2048 @ 120 Hz` 视网膜扩展副屏
  * `Ultra` 画质档位（`HEVC · 10-bit · 4:4:4`、`110 Mb/s` 动态码率）下实现 **零丢帧（0 Drops）**，触控往返延迟 `< 1 ms`
  * iPad 四扬声器音频输出与麦克风输入均正常激活

---

## 🚀 安装与使用指南 (Quick Start)

### 第一步：获取 Mac 端主程序
* **方式 A（云端自动编译）**：Fork 本仓库后，进入顶部 **Actions** 页面，选择 **Build Intel WiredDisplayHost** 并点击 **Run workflow**，等待约 5 分钟即可在底部 **Artifacts** 下载打包好的 `WiredDisplayHost-Intel.zip`。
* **方式 B（本地编译）**：在 Intel Mac 上克隆本仓库后，赋予 `scripts/build-host-app.sh` 与 `scripts/build-audio-driver.sh` 执行权限并依次运行即可。

### 第二步：首次启动与权限授权
1. 将解压出来的 `WiredDisplayHost.app` 拖入 **`/Applications`（应用程序）** 文件夹。
2. 首次启动请**右键点击 App -> 选择「打开」**以跳过未公证签名拦截。
3. 在弹出的设置引导中，前往「系统设置 -> 隐私与安全性」依次勾选授予以下权限：
   * **屏幕录制（Screen Recording）**：用于采集画面并传输至 iPad（必选）。
   * **辅助功能（Accessibility）**：用于支持 iPad 触控、Apple Pencil 与键盘操控 Mac（按需开启）。

### 第三步：安装 iPad 客户端并连接
1. 在 iPad 上安装苹果官方 **TestFlight**，通过 [WiredDisplay 测试邀请链接](https://apple.com) 安装客户端。
2. 用数据线将 iPad 连接至 Mac，同时打开两端应用，在 iPad 上确认 6 位配对码即可进入扩展副屏。

### 第四步：（可选）激活 iPad 虚拟声卡与空间声场
1. 在 Mac 端 WiredDisplay 设置中切到 **Audio** 标签页，点击 **Install / Repair...** 安装驱动。
2. 由于云端编出的驱动为临时自签名，若安装后状态仍未激活，请在终端运行以下命令清除隔离属性、本地重签并重启核心音频服务：
   ```bash
   sudo xattr -cr /Library/Audio/Plug-Ins/HAL/WiredDisplayAudio.driver && \
   sudo codesign --force --deep --sign - /Library/Audio/Plug-Ins/HAL/WiredDisplayAudio.driver && \
   sudo killall coreaudiod
   ```
3. 返回 Audio 设置页点击 **Re-check** 即可变为绿色激活状态（支持双端空间声场协同与延迟微调）。

---

## ⚠️ 已知限制 (Known Limitations)

* **摄像头扩展（Camera Extension）与 Touch ID（Biometrics）**：这两项高级系统扩展强依赖苹果付费开发者账号的专属 Entitlements 证书与系统级签名公证，自编译版本无法启用，建议保持默认关闭（切勿在黑苹果上强行修改 PAM 认证链）。
* **传输带宽上限**：受限于 Lightning 线缆的 USB 2.0 物理规格，自动码率最高稳定在 `110 Mb/s`（已足够日常高刷与 `4:4:4` 文字锐度）；若使用带 USB-C 接口的现代 iPad Pro 搭配 10Gbps 数据线，可进一步解锁 `200 Mb/s` 档位。

---

## 📄 开源协议与致谢 (License & Credits)

* 本项目基于原作者 [sibawono/WiredDisplay](https://github.com) 修改，完整代码遵循 **[GNU General Public License v3.0 (GPL-3.0)](LICENSE)** 开源协议。
* Apple、Mac、iPad、macOS、iPadOS 与 Sidecar 均为 Apple Inc. 的注册商标。
