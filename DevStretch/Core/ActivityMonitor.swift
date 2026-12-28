import Combine
import CoreAudio
import CoreGraphics
import CoreMediaIO
import Foundation
import Intents

enum ReminderHoldReason: String, Equatable, Sendable {
    case meeting = "In a meeting"
    case screenSharing = "Sharing screen"
    case focusMode = "Focus active"
}

@MainActor
final class SystemActivityDetector: ObservableObject {
    static let shared = SystemActivityDetector()

    @Published private(set) var focusFilterHeld = false
    @Published private(set) var automationFocusHeld = false
    @Published private(set) var systemDNDActive = false

    private var cancellables = Set<AnyCancellable>()

    var changePublisher: AnyPublisher<Void, Never> {
        Publishers.Merge3(
            $focusFilterHeld.dropFirst().map { _ in () },
            $automationFocusHeld.dropFirst().map { _ in () },
            $systemDNDActive.dropFirst().map { _ in () }
        )
        .eraseToAnyPublisher()
    }

    init() {
        let center = DistributedNotificationCenter.default()
        center.publisher(for: Notification.Name("_NSDoNotDisturbEnabledNotification"))
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.systemDNDActive = true }
            .store(in: &cancellables)
        center.publisher(for: Notification.Name("_NSDoNotDisturbDisabledNotification"))
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.systemDNDActive = false }
            .store(in: &cancellables)
    }

    func setFocusFilterHeld(_ held: Bool) {
        if focusFilterHeld != held {
            focusFilterHeld = held
        }
    }

    func setAutomationFocusHeld(_ held: Bool) {
        if automationFocusHeld != held {
            automationFocusHeld = held
        }
    }

    func activeReasons() -> Set<ReminderHoldReason> {
        var reasons = Set<ReminderHoldReason>()
        let inFocusCenter = INFocusStatusCenter.default.authorizationStatus == .authorized
            && INFocusStatusCenter.default.focusStatus.isFocused == true
        if focusFilterHeld || automationFocusHeld || systemDNDActive || inFocusCenter {
            reasons.insert(.focusMode)
        }
        if Self.isCameraRunning() || Self.isMicrophoneRunning() {
            reasons.insert(.meeting)
        }
        if Self.isScreenSharingOrMirrored() {
            reasons.insert(.screenSharing)
        }
        return reasons
    }

    nonisolated static func isCameraRunning() -> Bool {
        var property = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(CMIOObjectID(kCMIOObjectSystemObject), &property, 0, nil, &size) == noErr,
              size >= UInt32(MemoryLayout<CMIODeviceID>.size) else { return false }

        let count = Int(size) / MemoryLayout<CMIODeviceID>.size
        var devices = [CMIODeviceID](repeating: 0, count: count)
        var dataUsed: UInt32 = 0
        guard CMIOObjectGetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &property, 0, nil, size, &dataUsed, &devices) == noErr else {
            return false
        }

        var runningProp = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
        for device in devices {
            guard CMIOObjectHasProperty(device, &runningProp) else { continue }
            var running: UInt32 = 0
            var runningSize = UInt32(MemoryLayout<UInt32>.size)
            var used: UInt32 = 0
            if CMIOObjectGetPropertyData(device, &runningProp, 0, nil, runningSize, &used, &running) == noErr,
               running != 0 {
                return true
            }
        }
        return false
    }

    nonisolated static func isMicrophoneRunning() -> Bool {
        var devicesProp = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &devicesProp, 0, nil, &size) == noErr,
              size >= UInt32(MemoryLayout<AudioDeviceID>.size) else { return false }

        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var devices = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &devicesProp, 0, nil, &size, &devices) == noErr else {
            return false
        }

        var inputConfigProp = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var runningProp = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )

        for device in devices {
            var configSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(device, &inputConfigProp, 0, nil, &configSize) == noErr,
                  configSize >= UInt32(MemoryLayout<AudioBufferList>.size) else { continue }

            let rawBuffer = UnsafeMutableRawPointer.allocate(
                byteCount: Int(configSize),
                alignment: MemoryLayout<AudioBufferList>.alignment
            )
            defer { rawBuffer.deallocate() }
            let listPtr = rawBuffer.assumingMemoryBound(to: AudioBufferList.self)
            guard AudioObjectGetPropertyData(device, &inputConfigProp, 0, nil, &configSize, listPtr) == noErr else {
                continue
            }
            let buffers = UnsafeMutableAudioBufferListPointer(listPtr)
            let inputChannels = buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
            guard inputChannels > 0 else { continue }

            var running: UInt32 = 0
            var runningSize = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(device, &runningProp, 0, nil, &runningSize, &running) == noErr,
               running != 0 {
                return true
            }
        }
        return false
    }

    private nonisolated static let screenSharingOwners: Set<String> = [
        "Screen Sharing",
        "screensharingd",
        "SSMenuAgent"
    ]

    private nonisolated static let conferencingOwners: Set<String> = [
        "zoom.us",
        "Microsoft Teams",
        "Microsoft Teams (work or school)",
        "Webex",
        "Slack",
        "Discord"
    ]

    nonisolated static func isScreenSharingOrMirrored() -> Bool {
        if CGDisplayIsInMirrorSet(CGMainDisplayID()) != 0 {
            return true
        }
        guard let windowList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return false
        }

        let floatingLayer = Int(CGWindowLevelForKey(.floatingWindow))
        for info in windowList {
            guard let owner = info[kCGWindowOwnerName as String] as? String else { continue }
            if screenSharingOwners.contains(owner) {
                return true
            }
            if conferencingOwners.contains(owner),
               let layer = info[kCGWindowLayer as String] as? Int,
               layer >= floatingLayer {
                return true
            }
        }
        return false
    }
}
