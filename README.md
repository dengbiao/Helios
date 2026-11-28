<div align="center">
  <a href="https://dengbiao.github.io/Helios/">
    <img src="./assets/logo.png" width="160" height="160" alt="Helios Display Engine" />
  </a>

  <h1>Helios Display Engine</h1>
  <p><b>解锁你的 Mac 显示器全部潜能 · Unlock the Full Potential of Your Mac Displays</b></p>
  <p>
    开盖息屏（软断开内建屏） · 灵活无级 HiDPI 缩放 · 虚拟屏幕 · 画中画与竖屏随航 · Apple Silicon DDC &amp; 免硬件盒原生 HDMI-CEC · 免驱动数字音频均衡器 · 自定义 3D LUT 与 ICC 精修 · XDR 激发提亮
  </p>

  <p>
    <a href="https://github.com/dengbiao/Helios/releases/latest/download/Helios-v1.0.0-macOS-arm64.zip">
      <img src="https://img.shields.io/badge/%E2%AC%87%EF%B8%8F_Download_for_macOS-v1.0.0_(Apple_Silicon)-ff6b2b?style=for-the-badge&logo=apple&logoColor=white" alt="Download Helios for macOS" />
    </a>
    &nbsp;
    <a href="https://dengbiao.github.io/Helios/">
      <img src="https://img.shields.io/badge/%F0%9F%8C%90_%E5%AE%98%E6%96%B9%E7%BD%91%E7%AB%99-Interactive_Gallery-0071e3?style=for-the-badge" alt="Official Website" />
    </a>
    &nbsp;
    <a href="https://github.com/dengbiao/Helios/tree/main">
      <img src="https://img.shields.io/badge/%F0%9F%92%BB_%E6%9F%A5%E7%9C%8B%E6%BA%90%E7%A0%81-Source_Code_(main)-24292f?style=for-the-badge&logo=github" alt="Browse Source Code" />
    </a>
  </p>

  <sub>
    <b>支持系统：</b>macOS 15 Sequoia、macOS 26 Tahoe、macOS 27 Golden Gate（Apple Silicon M1–M5 原生架构）<br/>
    <a href="https://dengbiao.github.io/Helios/#gallery">交互式高清画廊</a> ·
    <a href="https://dengbiao.github.io/Helios/#features">功能矩阵</a> ·
    <a href="https://dengbiao.github.io/Helios/#cli">CLI 与自动化手册</a> ·
    <a href="https://github.com/dengbiao/Helios/releases">Releases 下载</a>
  </sub>
</div>

<hr/>

## 界面实拍预览

> 💡 访问 **[Helios 官方网站 (dengbiao.github.io/Helios)](https://dengbiao.github.io/Helios/#gallery)** 体验 **3D 影院级流光画廊**、**熄灯观影模式**、深浅双色界面切换与 `@2x` Retina 灯箱放大检视。

<div align="center">
  <img src="./assets/studio-display-dark.png" width="900" alt="Helios Studio 屏幕工作台" />
  <br/><br/>
  <table>
    <tr>
      <td align="center" valign="top" width="50%">
        <b>菜单栏控制中心（完整展开态）</b><br/><br/>
        <img src="./assets/menu-expanded-dark.png" width="300" alt="Helios Expanded Menu" />
      </td>
      <td align="center" valign="top" width="50%">
        <b>极简收起态 &amp; 内联二级面板</b><br/><br/>
        <img src="./assets/menu-compact-dark.png" width="290" alt="Helios Compact Menu" /><br/><br/>
        <img src="./assets/menu-submenu-kvm.png" width="290" alt="Helios KVM Submenu" />
      </td>
    </tr>
  </table>
</div>

<details>
  <summary><b>📸 点击展开更多 Helios Studio 工作空间高清截图（虚拟屏幕 / 场景自动化 / 硬件寄存器实验室 / 三段均衡器）</b></summary>
  <br/>
  <div align="center">
    <p><b>01 · 虚拟屏幕与实时画面流（CGVirtualDisplay / 画中画 / 提词器 / 竖屏随航）</b></p>
    <img src="./assets/studio-virtual-streams.png" width="860" alt="Virtual Screens and Streaming" />
    <br/><br/>
    <p><b>02 · 场景预设与智能联动（软件 KVM / 跨屏 Nits 同步 / 灵动岛 OSD / 热插拔脚本钩子）</b></p>
    <img src="./assets/studio-scenes-automation.png" width="860" alt="Scenes and Automation" />
    <br/><br/>
    <p><b>03 · 硬件实验室与内建终端（物理 I2C EDID / DPCD 寄存器 / DSC 压缩报文）</b></p>
    <img src="./assets/studio-hardware-lab.png" width="860" alt="Hardware Lab" />
  </div>
</details>

---

## 核心特性全景

- 🔌 **显示器连接管理（免合盖开盖息屏）**：无需拔线或合盖即可彻底软断开 MacBook 内置屏（内置键盘、触控板与 Touch ID 照常可用），含 `BlackoutGuard` 防全黑拦截与外接拔线 100% 自动重连兜底。
- 🔍 **灵活无级 HiDPI 缩放与一键去刘海**：菜单栏无级分辨率滑块（松手生效防闪屏），支持高刷新率、ProMotion / VRR、HDR 与无刘海整数比例切换。
- 🧲 **16 向自适应布局锚点与配置锁定保护**：防休眠唤醒掉高刷，修改缩放时自动对齐屏幕边缘防鼠标卡墙，支持同款双屏一键互换。
- 🔆 **Display Groups 编组同步**：按物理尼特（Nits）曲线归一化同步跨屏亮度，并按屏幕物理尺寸自动匹配一致的逻辑 PPI 字号。
- 🖥 **`CGVirtualDisplay` 虚拟屏幕与画中画流**：动态创建任意比例高分虚拟屏，支持 `ScreenCaptureKit` 零拷贝画中画、提词器水平翻转与竖屏 iPad 随航。
- 📺 **Apple Silicon DDC/CI + 免硬件盒原生 HDMI-CEC + 智能电视联控**：I2C 直调亮度/信号源（一键软件 KVM），DisplayPort AUX `0x03000` 隧道直发 HDMI-CEC 指令，内置 LG webOS / 三星 / 飞利浦 / 雅马哈局域网控制。
- 🔊 **免驱动软件数字音量与三段均衡器**：基于 `CATapDescription` 免装虚拟声卡驱动接管 HDMI/DP 音量、低/中/高频 Biquad EQ 与软限幅。
- 🎨 **ICC 色彩精修、`.cube` 3D LUT 与电子墨水屏**：零 GPU 损耗动态生成 `ColorSync` 校验的 ICC 配置文件；调用 `IOMobileFramebuffer` 一键切换硬件电子墨水灰度与关闭像素抖动。
- 🔬 **专业链路诊断与全渠道自动化**：导出硬件 I2C EDID / DPCD / VESA DSC 1.2a 解码报告、软复位 `VMM7100` 芯片，支持 CLI、HTTP (`55778`)、`helios://` URL Scheme 与 `AppIntents` 快捷指令。

---

## 安装与构建

1. **直接安装**：前往 [Releases](https://github.com/dengbiao/Helios/releases/latest) 下载 `Helios-v1.0.0-macOS-arm64.zip`，解压后拖入 `/Applications` 即可。
2. **源码构建（`main` 分支）**：
   ```bash
   git clone -b main https://github.com/dengbiao/Helios.git && cd Helios
   swift run HeliosSelfTest
   ./scripts/build_app.sh
   ```
