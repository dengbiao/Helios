import Foundation
import CoreGraphics

// MARK: - Adaptive Layout Anchors & Visual Arrangement Math

public final class AdaptiveLayoutEngine: ObservableObject {
    @Published public var protectionRules: [String: LayoutProtectionRule] = [:]
    @Published public var autoApplyProtection: Bool = true
    public var gridSnapStep: CGFloat = 20.0

    public init() {}

    /// Compute exact origin for `movingRect` placed adjacent to `targetRect` according to all 16 BetterDisplay anchor directions!
    public static func computeAnchoredOrigin(
        movingSize: CGSize,
        targetBounds: CGRect,
        direction: AdaptiveAnchorDirection
    ) -> CGPoint {
        let w = movingSize.width
        let h = movingSize.height
        let tx = targetBounds.origin.x
        let ty = targetBounds.origin.y
        let tw = targetBounds.width
        let th = targetBounds.height

        // Note: CoreGraphics global display space has (0,0) at top-left of Main Display, Y grows downward!
        switch direction {
        case .topLeftCorner:
            return CGPoint(x: tx - w, y: ty - h)
        case .topLeft:
            return CGPoint(x: tx, y: ty - h)
        case .top:
            return CGPoint(x: tx + (tw - w) / 2.0, y: ty - h)
        case .topRight:
            return CGPoint(x: tx + tw - w, y: ty - h)
        case .topRightCorner:
            return CGPoint(x: tx + tw, y: ty - h)

        case .leftTop:
            return CGPoint(x: tx - w, y: ty)
        case .left:
            return CGPoint(x: tx - w, y: ty + (th - h) / 2.0)
        case .leftBottom:
            return CGPoint(x: tx - w, y: ty + th - h)

        case .rightTop:
            return CGPoint(x: tx + tw, y: ty)
        case .right:
            return CGPoint(x: tx + tw, y: ty + (th - h) / 2.0)
        case .rightBottom:
            return CGPoint(x: tx + tw, y: ty + th - h)

        case .bottomLeftCorner:
            return CGPoint(x: tx - w, y: ty + th)
        case .bottomLeft:
            return CGPoint(x: tx, y: ty + th)
        case .bottom:
            return CGPoint(x: tx + (tw - w) / 2.0, y: ty + th)
        case .bottomRight:
            return CGPoint(x: tx + tw - w, y: ty + th)
        case .bottomRightCorner:
            return CGPoint(x: tx + tw, y: ty + th)
        }
    }

    public func snapPointToGrid(_ point: CGPoint) -> CGPoint {
        guard gridSnapStep > 1 else { return point }
        return CGPoint(
            x: (point.x / gridSnapStep).rounded() * gridSnapStep,
            y: (point.y / gridSnapStep).rounded() * gridSnapStep
        )
    }

    /// Compute strictly screen-clamped AppKit window frame (bottom-left Cocoa screen coordinates) for the menu bar panel.
    /// Prevents the menu from ever drifting above the menu bar or outside `screenVisibleFrame` during display connect/disconnect!
    public static func computeClampedMenuPanelFrame(
        desiredSize: CGSize,
        buttonScreenRect: CGRect?,
        screenFrame: CGRect,
        screenVisibleFrame: CGRect
    ) -> CGRect {
        let margin: CGFloat = 8.0
        let topGap: CGFloat = 5.0
        let width = min(desiredSize.width, max(240.0, screenVisibleFrame.width - margin * 2))
        let maxAllowedHeight = max(200.0, screenVisibleFrame.height - margin - topGap)
        let height = min(max(120.0, desiredSize.height), maxAllowedHeight)

        let hasValidButtonAnchor: Bool = {
            guard let btn = buttonScreenRect, !btn.isEmpty else { return false }
            return screenFrame.insetBy(dx: -4, dy: -4).intersects(btn)
        }()

        var originX: CGFloat
        let anchorTopY: CGFloat

        if hasValidButtonAnchor, let btn = buttonScreenRect {
            originX = btn.midX - width / 2.0
            // Never allow anchorTopY above screenVisibleFrame.maxY - topGap (right below the menu bar)
            // and never allow a stale low Y to push the menu away from the top menu bar!
            let candidateTop = min(btn.minY - topGap, screenVisibleFrame.maxY - topGap)
            anchorTopY = (candidateTop < screenVisibleFrame.maxY - 60)
                ? (screenVisibleFrame.maxY - topGap)
                : candidateTop
        } else {
            // Fallback when NSStatusBarWindow is mid-migration across displays: pin cleanly to top-right under menu bar
            originX = screenVisibleFrame.maxX - width - 16.0
            anchorTopY = screenVisibleFrame.maxY - topGap
        }

        originX = max(screenVisibleFrame.minX + margin, min(originX, screenVisibleFrame.maxX - width - margin))
        var originY = anchorTopY - height
        originY = max(screenVisibleFrame.minY + margin, originY)
        if originY + height > screenVisibleFrame.maxY - topGap {
            originY = screenVisibleFrame.maxY - topGap - height
        }

        return CGRect(x: originX.rounded(), y: originY.rounded(), width: width.rounded(), height: height.rounded())
    }

    /// Move a display next to another display and optionally persist the adaptive anchor!
    public func moveDisplay(
        _ moving: DisplayDevice,
        relativeTo target: DisplayDevice,
        direction: AdaptiveAnchorDirection,
        persistAnchor: Bool = true,
        topology: DisplayTopologyManager
    ) throws {
        let origin = Self.computeAnchoredOrigin(
            movingSize: moving.bounds.size,
            targetBounds: target.bounds,
            direction: direction
        )
        try topology.backend.setDisplayOrigin(displayID: moving.displayID, origin: origin)
        if persistAnchor {
            var rule = protectionRules[moving.uuid] ?? LayoutProtectionRule(displayUUID: moving.uuid)
            rule.anchorTargetUUID = target.uuid
            rule.anchorDirection = direction
            protectionRules[moving.uuid] = rule
        }
        topology.refresh()
    }

    /// Swap positions (and main status if applicable) of two identical external displays!
    public func swapIdenticalDisplays(topology: DisplayTopologyManager) throws {
        let externals = topology.displays.filter { $0.isOnline && $0.kind == .external }
        var pair: (DisplayDevice, DisplayDevice)?
        for i in 0..<externals.count {
            for j in (i + 1)..<externals.count {
                if externals[i].vendorNumber == externals[j].vendorNumber &&
                   externals[i].modelNumber == externals[j].modelNumber {
                    pair = (externals[i], externals[j])
                    break
                }
            }
            if pair != nil { break }
        }
        if pair == nil && externals.count >= 2 {
            pair = (externals[0], externals[1])
        }
        guard let (first, second) = pair else { return }

        let firstOrigin = first.bounds.origin
        let secondOrigin = second.bounds.origin
        try topology.backend.setDisplayOrigin(displayID: first.displayID, origin: secondOrigin)
        try topology.backend.setDisplayOrigin(displayID: second.displayID, origin: firstOrigin)
        ConsoleLogger.shared.log(.info, category: "Layout", "已互换双屏位置: \(first.name) <-> \(second.name)")
        topology.refresh()
    }

    /// Record current configuration into protection lock rule for a display.
    public func setProtectionAll(for device: DisplayDevice, enabled: Bool) {
        if !enabled {
            protectionRules.removeValue(forKey: device.uuid)
            return
        }
        var rule = protectionRules[device.uuid] ?? LayoutProtectionRule(displayUUID: device.uuid)
        if let mode = device.currentMode {
            rule.protectResolution = true
            rule.lockedWidth = mode.width
            rule.lockedHeight = mode.height
            rule.lockedHiDPI = mode.isHiDPI
            rule.protectRefreshRate = true
            rule.lockedRefreshRate = mode.refreshRate
        }
        rule.protectRotation = true
        rule.lockedRotation = device.rotation
        if device.supportsHDR {
            rule.protectHDR = true
            rule.lockedHDR = device.isHDREnabled
        }
        if device.isMain {
            rule.protectAsMain = true
        }
        protectionRules[device.uuid] = rule
    }

    /// Re-apply all locked display modes, rotations, HDR states, main display, and adaptive layout anchors!
    public func enforceProtections(topology: DisplayTopologyManager, onProfileRestore: ((DisplayDevice, String) -> Void)? = nil) {
        let onlineByUUID = Dictionary(uniqueKeysWithValues: topology.displays.filter(\.isOnline).map { ($0.uuid, $0) })

        for (uuid, rule) in protectionRules {
            guard let dev = onlineByUUID[uuid] else { continue }

            if rule.protectAsMain && !dev.isMain {
                try? topology.setMain(for: dev)
            }
            if rule.protectRotation, let lockedRot = rule.lockedRotation, dev.rotation != lockedRot {
                try? topology.setRotation(for: dev, degrees: lockedRot)
            }
            if rule.protectHDR, let lockedHDR = rule.lockedHDR, dev.isHDREnabled != lockedHDR {
                try? topology.setHDR(for: dev, enabled: lockedHDR)
            }
            if rule.protectResolution || rule.protectRefreshRate {
                let needW = rule.protectResolution ? rule.lockedWidth : nil
                let needH = rule.protectResolution ? rule.lockedHeight : nil
                let needHiDPI = rule.protectResolution ? rule.lockedHiDPI : nil
                let needRate = rule.protectRefreshRate ? rule.lockedRefreshRate : nil

                let mismatch = (needW != nil && dev.currentMode?.width != needW) ||
                               (needH != nil && dev.currentMode?.height != needH) ||
                               (needHiDPI != nil && dev.currentMode?.isHiDPI != needHiDPI) ||
                               (needRate != nil && abs((dev.currentMode?.refreshRate ?? 0) - (needRate ?? 0)) > 0.5)
                if mismatch {
                    try? topology.selectMode(
                        for: dev,
                        width: needW,
                        height: needH,
                        hiDPI: needHiDPI,
                        refreshRate: needRate
                    )
                }
            }

            if let targetUUID = rule.anchorTargetUUID,
               let dir = rule.anchorDirection,
               let latestDev = topology.resolveDisplay(uuid: uuid),
               let targetDev = topology.resolveDisplay(uuid: targetUUID),
               targetDev.isOnline {
                let expectedOrigin = Self.computeAnchoredOrigin(
                    movingSize: latestDev.bounds.size,
                    targetBounds: targetDev.bounds,
                    direction: dir
                )
                if hypot(latestDev.bounds.origin.x - expectedOrigin.x, latestDev.bounds.origin.y - expectedOrigin.y) > 1.0 {
                    try? topology.backend.setDisplayOrigin(displayID: latestDev.displayID, origin: expectedOrigin)
                    topology.refresh()
                }
            }

            if dev.isHDREnabled, let hdrProfile = rule.protectHDRProfileURL {
                onProfileRestore?(dev, hdrProfile)
            } else if !dev.isHDREnabled, let sdrProfile = rule.protectSDRProfileURL {
                onProfileRestore?(dev, sdrProfile)
            }
        }
    }
}

// MARK: - Display Groups Engine (Nits Normalization & Automatic UI Scale Matching)

public final class DisplayGroupEngine: ObservableObject {
    @Published public var groups: [DisplayGroupConfig] = [DisplayGroupConfig()]

    public init() {}

    public func isGroupActive(_ group: DisplayGroupConfig, onlineUUIDs: Set<String>) -> Bool {
        guard group.enabled else { return false }
        let presentMembers = group.memberUUIDs.filter { onlineUUIDs.contains($0) }
        switch group.activationPolicy {
        case .always:
            return true
        case .allMembersPresent:
            return !group.memberUUIDs.isEmpty && presentMembers.count == group.memberUUIDs.count
        case .anyMembersPresent:
            return !presentMembers.isEmpty
        case .anyTwoMembersPresent:
            return presentMembers.count >= 2
        case .anySyncSourceWithTargetMembersPresent:
            guard let src = group.syncSourceUUID else { return presentMembers.count >= 2 }
            return onlineUUIDs.contains(src) && presentMembers.contains(where: { $0 != src })
        }
    }

    /// Convert a normalized slider value [0...1] on `source` into physical Nits, then map into normalized [0...1] for `target`!
    /// If target's minimum hardware nits is still brighter than desired nits, returns negative software dimming component via `combined` [-1...1].
    public static func mapNormalizedBrightnessViaNits(
        sourceSlider: Double,
        sourceMinNits: Double,
        sourceMaxNits: Double,
        targetMinNits: Double,
        targetMaxNits: Double
    ) -> (hardwareBrightness: Double, softwareScale: Double, targetNits: Double) {
        let clampedSlider = min(1.0, max(0.0, sourceSlider))
        // Perceptual Stevens/CIE power law (~gamma 2.2) maps slider to physical luminance
        let perceptualFactor = pow(clampedSlider, 2.2)
        let desiredNits = sourceMinNits + perceptualFactor * max(1.0, sourceMaxNits - sourceMinNits)

        if desiredNits >= targetMaxNits {
            return (1.0, 1.0, targetMaxNits)
        } else if desiredNits >= targetMinNits {
            let normLinear = (desiredNits - targetMinNits) / max(1.0, targetMinNits == targetMaxNits ? 1.0 : (targetMaxNits - targetMinNits))
            let targetHwSlider = pow(min(1.0, max(0.0, normLinear)), 1.0 / 2.2)
            return (targetHwSlider, 1.0, desiredNits)
        } else {
            // Desired nits is below target display's minimum hardware backlight -> set hardware to 0 and apply Gamma software dimming!
            let softScale = max(0.0, desiredNits / max(0.1, targetMinNits))
            return (0.0, softScale, desiredNits)
        }
    }

    /// Automatic UI Scale Matching: Pick the mode on `target` whose logical PPI matches `reference.logicalPPI`!
    public static func bestMatchingUIScaleMode(
        reference: DisplayDevice,
        target: DisplayDevice
    ) -> DisplayModeItem? {
        guard target.sizeInMillimeters.width > 0, !target.availableModes.isEmpty else {
            return target.currentMode
        }
        let refPPI = reference.logicalPPI
        let targetWidthInches = target.sizeInMillimeters.width / 25.4
        guard targetWidthInches > 1.0 else { return target.currentMode }

        let hiDPICandidates = target.availableModes.filter(\.isHiDPI)
        let pool = hiDPICandidates.isEmpty ? target.availableModes : hiDPICandidates

        return pool.min { a, b in
            let ppiA = Double(a.width) / targetWidthInches
            let ppiB = Double(b.width) / targetWidthInches
            let diffA = abs(ppiA - refPPI)
            let diffB = abs(ppiB - refPPI)
            if abs(diffA - diffB) > 1.5 {
                return diffA < diffB
            }
            return a.refreshRate > b.refreshRate
        }
    }

    public func applyUIScaleMatching(for group: DisplayGroupConfig, topology: DisplayTopologyManager) {
        let onlineSet = Set(topology.displays.filter(\.isOnline).map(\.uuid))
        guard isGroupActive(group, onlineUUIDs: onlineSet) else { return }

        let members = group.memberUUIDs.compactMap { topology.resolveDisplay(uuid: $0) }.filter(\.isOnline)
        guard let ref = (group.syncSourceUUID.flatMap { topology.resolveDisplay(uuid: $0) }) ?? members.first(where: \.isMain) ?? members.first else {
            return
        }

        for member in members where member.uuid != ref.uuid {
            if let bestMode = Self.bestMatchingUIScaleMode(reference: ref, target: member),
               bestMode.modeNumber != member.currentMode?.modeNumber {
                try? topology.backend.setDisplayMode(displayID: member.displayID, modeNumber: bestMode.modeNumber)
            }
        }
        topology.refresh()
    }
}
