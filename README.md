<div align="center">
  <a href="https://dengbiao.github.io/Helios/">
    <img src="https://raw.githubusercontent.com/dengbiao/Helios/landing/assets/logo.png" width="140" height="140" alt="Helios" />
  </a>
  <h1>Helios Display Engine for macOS</h1>
  <p>
    <a href="https://dengbiao.github.io/Helios/"><b>🌐 官方网站 (GitHub Pages)</b></a> ·
    <a href="https://github.com/dengbiao/Helios/tree/landing"><b>🚀 产品介绍着陆页 (landing 分支)</b></a> ·
    <a href="https://github.com/dengbiao/Helios/releases/latest"><b>⬇️ 下载安装包 (Releases)</b></a>
  </p>
</div>

**Helios** 是一款原生基于 Swift + Objective-C/C 底层框架桥接构建的 macOS 全能显示器管理与色彩控制应用（无需内核扩展 `kext` / `DriverKit`，无需虚拟声卡驱动）。

## 已实现的完整能力矩阵

1. **物理显示器软断开与重连（开盖息屏）**：基于 `CGSConfigureDisplayEnabled` 实现免合盖软断开内建屏，内置 `BlackoutGuard` 防全黑保护（严禁断开最后一块活跃屏幕）及热插拔拔线 100% 自动恢复兜底。
2. **灵活 HiDPI 缩放、高刷 VRR、旋转与一键去刘海**：枚举并切换全量 HiDPI/LoDPI 模式、ProMotion/VRR、0°/90°/180°/270° 旋转、内置屏去刘海模式及自定义缩放 Override Plist 导出。
3. **16 向自适应布局锚点与防篡改配置保护**：支持全部 16 种相对方位对齐锚点、同型号双屏一键互换（`swapIdenticalDisplays`），自动纠偏唤醒掉高刷与主副屏错乱。
4. **Display Groups 显示器编组**：支持按**物理尼特（Nits）归一化曲线同步跨屏亮度**，以及按真实物理尺寸自动匹配多屏逻辑 PPI 字号（`Automatic UI Scale Matching`）。
5. **虚拟屏幕（`CGVirtualDisplay`）与 2K 屏硬件镜像 HiDPI**：动态创建/销毁任意长宽比高分虚拟屏，支持与物理屏幕关联启停。
6. **Apple Silicon DDC/CI 硬件控制**：基于 `DCPAVServiceProxy` / `IOAVService` 读写硬件亮度、对比度、音量、静音、硬件待机及一键切换输入信号源（USB-C / DP / HDMI）。
7. **免硬件盒原生 HDMI-CEC 控制**：基于 `IODPDeviceWriteDPCD` 通过 DisplayPort AUX `0x03000` 隧道直发 HDMI-CEC 指令控制电视/回音壁。
8. **局域网智能电视与功放控制**：支持 LG webOS、Samsung Tizen、Philips Android TV、Yamaha AV 功放以及 Wake-on-LAN 唤醒包。
9. **免驱动软件数字音量与三段均衡器**：基于 macOS `CATapDescription` + `AudioHardwareCreateProcessTap` 实时处理增益、静音、低/中/高频 Biquad EQ 与防削波软限幅。
10. **Color Profile Retouch 与自定义 `.cube` 3D LUT**：解析 `.cube` 3D LUT，直接生成通过 `ColorSyncProfileVerify` 校验的 ICC v2.4（含 `vcgt` 与 `A2B0` `mft2` 3D CLUT）配置文件，零合成损耗调节饱和度/色相/对比度/Gamma/色温。
11. **全局图像滤镜与底层帧缓冲黑科技**：CoreImage 全局滤镜链 + `IOMobileFramebuffer` 零开销**电子墨水硬件灰度**、反色与关闭 Apple GPU 时域像素抖动（`enableDither`）。
12. **XDR 1600nits 激发亮度与苹果生态开关**：EDR `CAMetalLayer` Headroom 激发、夜览（含进入 HDR 自动关夜览防偏色）、原彩显示、深色模式及新款 MacBook 发光 Apple Logo 律动控制。
13. **画中画实时流与竖屏 iPad 随航**：基于 `ScreenCaptureKit` 零拷贝 `IOSurface` 实时流、提词器水平翻转及 `SidecarCore` 竖屏随航工作流。
14. **EDID / DPCD / VESA DSC 1.2a 专业诊断与 VMM7100 软复位**：二进制解析 EDID 1.4/CTA-861 与 128 字节 DSC PPS 压缩参数，支持一键软复位假死转换器。
15. **多媒体键拦截、灵动岛胶囊 OSD 与第三方刘海屏联动**：支持系统原生 OSD、顶部灵动岛胶囊浮窗，并向 MediaMate / Alcove / BoringNotch 广播通知。
16. **一键软件 KVM 场景预设、生命周期脚本钩子与全渠道 API**：内置菜单栏快捷场景切换、每显示器连接/断开/睡眠/唤醒 Shell 脚本触发，同时提供 CLI、HTTP (`55778`)、URL Scheme (`helios://`) 与 macOS 快捷指令 (`AppIntents`)。

## 编译、自测与打包

```bash
# 运行全量自动化自测套件（含单元测试 + 真机硬件集成验证）
swift run HeliosSelfTest

# 构建并打包签名版 macOS 应用 (输出至 dist/Helios.app)
chmod +x scripts/build_app.sh
./scripts/build_app.sh

# 命令行直接调用
./dist/Helios.app/Contents/MacOS/Helios get -identifiers
./dist/Helios.app/Contents/MacOS/Helios get -nameLike=MateView -EDIDReport
```
