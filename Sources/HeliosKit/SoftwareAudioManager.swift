import Foundation
import CoreAudio
import CHeliosBridge

public struct AudioOutputDeviceItem: Identifiable, Codable, Equatable, Sendable {
    public var id: String { uid }
    public let deviceID: UInt32
    public let uid: String
    public let name: String
    public let isDisplayTransport: Bool
}

public struct DisplayAudioState: Codable, Equatable, Sendable {
    public var volume: Double = 0.75   // 0.0 ... 1.0 (or up to 1.5 boost in software mode)
    public var isMuted: Bool = false
    public var useDriverlessSoftwareTap: Bool = false
    public var bassGainDB: Double = 0.0
    public var midGainDB: Double = 0.0
    public var trebleGainDB: Double = 0.0

    public init() {}
}

/// Coordinates Volume, Mute, and 3-Band EQ across DDC/CI, HDMI-CEC, Network TV, and Driverless CoreAudio Process Tap!
public final class SoftwareAudioManager: ObservableObject {
    @Published public private(set) var outputDevices: [AudioOutputDeviceItem] = []
    @Published public private(set) var audioStateByDisplayUUID: [String: DisplayAudioState] = [:]

    private var activeProcessorsByUID: [String: ODDriverlessAudioProcessor] = [:]

    public init() {
        refreshOutputDevices()
    }

    public var isDriverlessTapSupported: Bool {
        ODDriverlessAudioProcessor.isTapAPIAvailable()
    }

    @discardableResult
    public func refreshOutputDevices() -> [AudioOutputDeviceItem] {
        let raw = ODDriverlessAudioProcessor.listOutputAudioDevices()
        let items: [AudioOutputDeviceItem] = raw.compactMap { dict in
            guard let uid = dict["uid"] as? String, !uid.isEmpty else { return nil }
            let id = (dict["deviceID"] as? NSNumber)?.uint32Value ?? 0
            let name = (dict["name"] as? String) ?? "Output"
            let disp = (dict["isDisplayTransport"] as? Bool) ?? false
            return AudioOutputDeviceItem(deviceID: id, uid: uid, name: name, isDisplayTransport: disp)
        }
        outputDevices = items
        return items
    }

    public func matchingAudioDevice(for display: DisplayDevice) -> AudioOutputDeviceItem? {
        if let exact = outputDevices.first(where: {
            $0.name.localizedCaseInsensitiveContains(display.name) ||
            $0.name.localizedCaseInsensitiveContains(display.originalName)
        }) {
            return exact
        }
        if display.kind == .external {
            return outputDevices.first(where: \.isDisplayTransport)
        }
        return nil
    }

    public func state(for displayUUID: String) -> DisplayAudioState {
        audioStateByDisplayUUID[displayUUID] ?? DisplayAudioState()
    }

    public func setVolume(
        for display: DisplayDevice,
        volume: Double,
        ddc: DDCCIController,
        cec: DPCDCECController,
        asyncHardware: Bool = false
    ) {
        let clamped = min(1.5, max(0.0, volume))
        var st = state(for: display.uuid)
        let previousVol = st.volume
        st.volume = clamped
        if clamped > 0.001 { st.isMuted = false }
        audioStateByDisplayUUID[display.uuid] = st

        // 1. If driverless software audio tap is active or preferred, update software gain immediately
        if st.useDriverlessSoftwareTap, let audioDev = matchingAudioDevice(for: display) {
            let proc = ensureSoftwareTap(for: audioDev.uid)
            proc?.volume = Float(clamped)
            proc?.muted = false
            return
        }

        // 2. Try DDC/CI VCP 0x62 hardware speaker volume
        if display.kind == .external {
            let vcpVal = UInt16((min(1.0, clamped) * 100.0).rounded())
            if asyncHardware {
                ddc.setVCPAsync(displayID: display.displayID, vcp: DDCVCPCode.audioSpeakerVolume.rawValue, value: vcpVal)
                return
            }
            if ddc.setVCP(displayID: display.displayID, vcp: DDCVCPCode.audioSpeakerVolume.rawValue, value: vcpVal) {
                return
            }
            // 3. Fallback: Try DP-AUX HDMI-CEC step commands if connected to a CEC TV/AVR
            let deltaSteps = Int(((clamped - previousVol) * 20.0).rounded())
            if deltaSteps > 0 {
                if cec.sendCEC(displayID: display.displayID, action: .volumeUp(steps: min(5, deltaSteps))) { return }
            } else if deltaSteps < 0 {
                if cec.sendCEC(displayID: display.displayID, action: .volumeDown(steps: min(5, abs(deltaSteps)))) { return }
            }

            // 4. Automatic fallback to Driverless Software Audio Tap when monitor lacks DDC & CEC volume!
            if let audioDev = matchingAudioDevice(for: display), let proc = ensureSoftwareTap(for: audioDev.uid) {
                st.useDriverlessSoftwareTap = true
                audioStateByDisplayUUID[display.uuid] = st
                proc.volume = Float(clamped)
                proc.muted = false
            }
        }
    }

    public func setMuted(
        for display: DisplayDevice,
        muted: Bool,
        ddc: DDCCIController,
        cec: DPCDCECController
    ) {
        var st = state(for: display.uuid)
        st.isMuted = muted
        audioStateByDisplayUUID[display.uuid] = st

        if let audioDev = matchingAudioDevice(for: display), let proc = activeProcessorsByUID[audioDev.uid] {
            proc.muted = muted
        }
        if display.kind == .external {
            // VESA MCCS VCP 0x8D: 0x01 = Mute, 0x02 = Unmute
            if !ddc.setVCP(displayID: display.displayID, vcp: DDCVCPCode.audioMuteScreenBlank.rawValue, value: muted ? 0x01 : 0x02) {
                _ = cec.sendCEC(displayID: display.displayID, action: .mute)
            }
        }
    }

    public func setEqualizer(
        for display: DisplayDevice,
        bassDB: Double,
        midDB: Double,
        trebleDB: Double
    ) {
        var st = state(for: display.uuid)
        st.bassGainDB = min(12.0, max(-12.0, bassDB))
        st.midGainDB = min(12.0, max(-12.0, midDB))
        st.trebleGainDB = min(12.0, max(-12.0, trebleDB))
        st.useDriverlessSoftwareTap = true
        audioStateByDisplayUUID[display.uuid] = st

        if let audioDev = matchingAudioDevice(for: display), let proc = ensureSoftwareTap(for: audioDev.uid) {
            proc.bassGainDB = Float(st.bassGainDB)
            proc.midGainDB = Float(st.midGainDB)
            proc.trebleGainDB = Float(st.trebleGainDB)
        }
    }

    private func ensureSoftwareTap(for deviceUID: String) -> ODDriverlessAudioProcessor? {
        if let existing = activeProcessorsByUID[deviceUID] {
            if !existing.isRunning {
                try? existing.start()
            }
            return existing
        }
        guard let proc = ODDriverlessAudioProcessor(targetDeviceUID: deviceUID) else { return nil }
        do {
            try proc.start()
            activeProcessorsByUID[deviceUID] = proc
            ConsoleLogger.shared.log(.info, category: "Audio", "已启动免驱动软件音频 Tap (UID=\(deviceUID))")
            return proc
        } catch {
            ConsoleLogger.shared.log(.warning, category: "Audio", "启动软件音频 Tap 失败: \(error.localizedDescription)")
            return proc
        }
    }

    public func stopAllTaps() {
        for (_, proc) in activeProcessorsByUID {
            proc.stop()
        }
        activeProcessorsByUID.removeAll()
    }
}
