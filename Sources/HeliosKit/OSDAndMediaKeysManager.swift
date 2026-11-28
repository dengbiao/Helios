import Foundation
import AppKit
import SwiftUI
import ApplicationServices
import CHeliosBridge

// MARK: - Multi-Style OSD & Dynamic Island Capsule + Third-Party Notch Bus + Media Key Tap

public enum OSDPresentationStyle: String, Codable, CaseIterable, Sendable {
    case dynamicIslandCapsule = "dynamicIsland"
    case floatingLiquidGlass = "underMenuBar"
    case nativeMacOS = "nativeSystem"
}

public enum OSDControlKind: String, Codable, Sendable {
    case brightness
    case volume
    case mute
    case custom
}

public struct MediaKeyLogEvent: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let keyName: String
    public let targetDisplayName: String
    public let resultingValue: Double

    public init(keyName: String, targetDisplayName: String, resultingValue: Double) {
        self.id = UUID()
        self.timestamp = Date()
        self.keyName = keyName
        self.targetDisplayName = targetDisplayName
        self.resultingValue = resultingValue
    }
}

public final class OSDAndMediaKeysManager: ObservableObject {
    @Published public var style: OSDPresentationStyle = .dynamicIslandCapsule
    @Published public var showNativeBasicOSD: Bool = false
    @Published public var showCustomOSD: Bool = true
    @Published public var broadcastThirdPartyOSDNotifications: Bool = true
    @Published public var interceptMediaKeys: Bool = false
    @Published public private(set) var recentKeyEvents: [MediaKeyLogEvent] = []

    private var customOSDPanel: NSPanel?
    private var hideWorkItem: DispatchWorkItem?
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    public var onMediaKeyAction: ((_ keyType: Int32) -> Void)?

    public init() {}

    // MARK: Accessibility Check & Media Key Interception (NX_KEYTYPE_*)

    public var isAccessibilityTrusted: Bool {
        AXIsProcessTrusted()
    }

    public func setMediaKeyInterception(enabled: Bool) {
        if !enabled {
            stopMediaKeyTap()
            interceptMediaKeys = false
            return
        }
        guard isAccessibilityTrusted else {
            ConsoleLogger.shared.log(.warning, category: "Keyboard", "尚未授予辅助功能权限，暂不启用系统媒体键全局拦截。")
            interceptMediaKeys = false
            return
        }
        startMediaKeyTap()
    }

    private func startMediaKeyTap() {
        stopMediaKeyTap()
        // NSEvent.EventType.systemDefined == 14
        let systemDefinedMask: CGEventMask = (1 << 14)
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: systemDefinedMask,
            callback: { _, type, cgEvent, userInfo -> Unmanaged<CGEvent>? in
                guard let userInfo = userInfo else { return Unmanaged.passUnretained(cgEvent) }
                let mgr = Unmanaged<OSDAndMediaKeysManager>.fromOpaque(userInfo).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    if let t = mgr.eventTap { CGEvent.tapEnable(tap: t, enable: true) }
                    return Unmanaged.passUnretained(cgEvent)
                }
                guard type.rawValue == 14, let nsEvent = NSEvent(cgEvent: cgEvent), nsEvent.subtype.rawValue == 8 else {
                    return Unmanaged.passUnretained(cgEvent)
                }
                let data1 = nsEvent.data1
                let keyCode = Int32((data1 & 0xFFFF0000) >> 16)
                let keyFlags = data1 & 0x0000FFFF
                let isKeyDown = ((keyFlags & 0xFF00) >> 8) == 0x0A

                // 0=SoundUp, 1=SoundDown, 2=BrightnessUp, 3=BrightnessDown, 7=Mute
                if [0, 1, 2, 3, 7].contains(keyCode) {
                    if isKeyDown {
                        DispatchQueue.main.async {
                            mgr.onMediaKeyAction?(keyCode)
                        }
                    }
                    return nil // Swallow native event so Helios handles external monitor brightness/volume!
                }
                return Unmanaged.passUnretained(cgEvent)
            },
            userInfo: refcon
        ) else {
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.eventTap = tap
        self.runLoopSource = source
        self.interceptMediaKeys = true
        ConsoleLogger.shared.log(.info, category: "Keyboard", "已启动系统亮度/音量快捷键全局接管")
    }

    public func stopMediaKeyTap() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let src = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
    }

    public func recordKeyEvent(keyName: String, displayName: String, value: Double) {
        recentKeyEvents.append(MediaKeyLogEvent(keyName: keyName, targetDisplayName: displayName, resultingValue: value))
        if recentKeyEvents.count > 100 {
            recentKeyEvents.removeFirst(recentKeyEvents.count - 100)
        }
    }

    public func generateKeyboardReport() -> String {
        """
        === Helios Keyboard & OSD Integration Report ===
        Accessibility Permission Granted: \(isAccessibilityTrusted ? "YES" : "NO")
        Media Key Tap Active: \(eventTap != nil ? "ACTIVE" : "INACTIVE")
        OSD Presentation Style: \(style.rawValue)
        Third-Party Notch Broadcast (MediaMate/Alcove/BoringNotch): \(broadcastThirdPartyOSDNotifications ? "ON" : "OFF")
        Recent Intercepted Events (\(recentKeyEvents.count)):
        \(recentKeyEvents.suffix(10).map { "  - [\($0.keyName)] -> \($0.targetDisplayName): \(Int(($0.resultingValue * 100).rounded()))%" }.joined(separator: "\n"))
        """
    }

    // MARK: Present OSD + Broadcast Third-Party Notch Notifications

    @MainActor
    public func presentOSD(
        kind: OSDControlKind,
        value: Double,
        displayID: UInt32,
        deviceName: String,
        customText: String? = nil,
        iconSymbol: String? = nil
    ) {
        let clamped = min(1.0, max(0.0, value))

        // 1. Broadcast to Third-Party Notch / Dynamic Island Apps (MediaMate, Alcove, DynamicLake, BoringNotch)
        if broadcastThirdPartyOSDNotifications {
            let payload: [String: Any] = [
                "controlTarget": kind.rawValue,
                "value": clamped,
                "maxValue": 1.0,
                "displayID": Int(displayID),
                "displayName": deviceName,
                "customText": customText ?? ""
            ]
            if let jsonData = try? JSONSerialization.data(withJSONObject: payload),
               let jsonString = String(data: jsonData, encoding: .utf8) {
                DistributedNotificationCenter.default().postNotificationName(
                    Notification.Name("com.helios.OSDIntegrationNotification"),
                    object: jsonString,
                    userInfo: payload,
                    deliverImmediately: true
                )
            }
        }

        // 2. Native macOS OSD.framework HUD
        if style == .nativeMacOS || showNativeBasicOSD {
            let graphic: ODNativeOSDGraphic
            switch kind {
            case .brightness, .custom: graphic = .brightness
            case .volume: graphic = .volume
            case .mute: graphic = .mute
            }
            _ = ODShowNativeOSD(graphic, displayID, Float(clamped), false, customText)
            if style == .nativeMacOS { return }
        }

        // 3. Custom Liquid-Glass Pill / Menu-Bar Dynamic Island Capsule
        guard showCustomOSD else { return }

        let resolvedIcon: String = iconSymbol ?? {
            switch kind {
            case .brightness: return clamped < 0.35 ? "sun.min.fill" : "sun.max.fill"
            case .volume: return clamped < 0.01 ? "speaker.slash.fill" : (clamped < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.3.fill")
            case .mute: return "speaker.slash.fill"
            case .custom: return "sparkles.tv"
            }
        }()

        let label = customText ?? "\(Int((clamped * 100).rounded()))%"
        showFloatingCapsule(
            icon: resolvedIcon,
            title: deviceName,
            value: clamped,
            valueLabel: label,
            displayID: displayID,
            isTopDynamicIsland: style == .dynamicIslandCapsule
        )
    }

    @MainActor
    private func showFloatingCapsule(
        icon: String,
        title: String,
        value: Double,
        valueLabel: String,
        displayID: UInt32,
        isTopDynamicIsland: Bool
    ) {
        let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32) == displayID
        }) ?? NSScreen.main ?? NSScreen.screens.first

        guard let targetScreen = screen else { return }
        let width: CGFloat = 290
        let height: CGFloat = 54
        let posX = targetScreen.frame.midX - width / 2.0
        let posY = isTopDynamicIsland
            ? (targetScreen.visibleFrame.maxY - height - 10)
            : (targetScreen.visibleFrame.minY + 64)
        let frame = CGRect(x: posX, y: posY, width: width, height: height)

        let contentView = NSHostingView(rootView: HeliosOSDCapsuleView(
            iconSymbol: icon,
            deviceName: title,
            progress: value,
            valueText: valueLabel
        ))

        if customOSDPanel == nil {
            let panel = NSPanel(
                contentRect: frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.level = .statusBar
            panel.ignoresMouseEvents = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            customOSDPanel = panel
        }

        guard let panel = customOSDPanel else { return }
        panel.contentView = contentView
        panel.setFrame(frame, display: true)
        panel.alphaValue = 1.0
        panel.orderFrontRegardless()

        hideWorkItem?.cancel()
        let panelRef = panel
        let work = DispatchWorkItem {
            MainActor.assumeIsolated {
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.25
                    panelRef.animator().alphaValue = 0.0
                }, completionHandler: {
                    MainActor.assumeIsolated {
                        panelRef.orderOut(nil)
                    }
                })
            }
        }
        hideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.35, execute: work)
    }
}

private struct HeliosOSDCapsuleView: View {
    let iconSymbol: String
    let deviceName: String
    let progress: Double
    let valueText: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: iconSymbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(deviceName)
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                    Spacer()
                    Text(valueText)
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(0.15))
                        Capsule()
                            .fill(LinearGradient(colors: [.orange, .yellow], startPoint: .leading, endPoint: .trailing))
                            .frame(width: max(4, geo.size.width * CGFloat(min(1.0, max(0.0, progress)))))
                    }
                }
                .frame(height: 6)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.8))
    }
}
