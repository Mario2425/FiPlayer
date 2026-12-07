//
//  OutputDeviceManager.swift
//  FiPlayer
//
//  Created by Codex on 14.06.2026.
//

import CoreAudio
import Darwin
import Foundation

enum ExclusiveModeState: Equatable {
    case unlocked
    case locked
    case ownedByAnotherProcess(pid_t)
    case unsupported
    case failed(String)

    var description: String {
        switch self {
        case .unlocked:
            "Unlocked"
        case .locked:
            "Locked by FiPlayer"
        case let .ownedByAnotherProcess(pid):
            "In use by process \(pid)"
        case .unsupported:
            "Not supported"
        case let .failed(message):
            "Failed: \(message)"
        }
    }
}

@MainActor
final class OutputDeviceManager: ObservableObject {
    @Published private(set) var devices: [AudioOutputDevice] = []
    @Published private(set) var selectedDeviceID: AudioObjectID?
    @Published private(set) var exclusiveModeEnabled = false
    @Published private(set) var exclusiveModeState: ExclusiveModeState = .unlocked
    @Published private(set) var lastError: String?

    private var preferredDeviceUID: String?
    private let listenerQueue = DispatchQueue(label: "FiPlayer.CoreAudioListeners")
    private var systemListener: AudioObjectPropertyListenerBlock?
    private var selectedDeviceListener: AudioObjectPropertyListenerBlock?
    private var observedDeviceID: AudioObjectID?
    private var originalNominalSampleRates: [String: Double] = [:]

    init(preferredDeviceUID: String? = nil) {
        self.preferredDeviceUID = preferredDeviceUID
        refreshDevices()
        installSystemListeners()
    }

    var selectedDevice: AudioOutputDevice? {
        devices.first { $0.id == selectedDeviceID }
    }

    var exclusiveModeStatus: String {
        exclusiveModeState.description
    }

    func selectDevice(_ id: AudioObjectID?) {
        if let id, let device = devices.first(where: { $0.id == id }) {
            preferredDeviceUID = device.uid
        }
        guard selectedDeviceID != id else { return }

        if exclusiveModeEnabled {
            releaseExclusiveAccess()
        }

        selectedDeviceID = id
        installSelectedDeviceListeners()
        refreshExclusiveModeState()
    }

    func selectPreferredDevice(withUID uid: String?) {
        preferredDeviceUID = uid
        guard let uid, let device = devices.first(where: { $0.uid == uid }) else {
            refreshDevices()
            return
        }
        selectDevice(device.id)
    }

    func refreshDevices() {
        let defaultID = Self.defaultOutputDeviceID()
        devices = Self.outputDeviceIDs().compactMap { id in
            guard
                let uid = Self.stringProperty(id, selector: kAudioDevicePropertyDeviceUID),
                let name = Self.stringProperty(id, selector: kAudioObjectPropertyName),
                let channels = Self.outputChannelCount(id),
                channels > 0
            else {
                return nil
            }

            return AudioOutputDevice(
                id: id,
                uid: uid,
                name: name,
                nominalSampleRate: Self.doubleProperty(id, selector: kAudioDevicePropertyNominalSampleRate) ?? 0,
                actualSampleRate: Self.doubleProperty(id, selector: kAudioDevicePropertyActualSampleRate) ?? 0,
                channelCount: channels,
                bufferFrameSize: Self.uint32Property(id, selector: kAudioDevicePropertyBufferFrameSize) ?? 0,
                availableSampleRateRanges: Self.availableSampleRateRanges(id),
                hogModePID: Self.hogModePID(id),
                isDefault: id == defaultID
            )
        }
        .sorted { lhs, rhs in
            if lhs.isDefault != rhs.isDefault {
                return lhs.isDefault
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        let preferredID = preferredDeviceUID.flatMap { uid in
            devices.first(where: { $0.uid == uid })?.id
        }
        let existingID = selectedDeviceID.flatMap { selectedID in
            devices.contains(where: { $0.id == selectedID }) ? selectedID : nil
        }
        let nextSelectedID = preferredID ?? existingID ?? defaultID ?? devices.first?.id

        if selectedDeviceID != nextSelectedID {
            if exclusiveModeEnabled {
                releaseExclusiveAccess(refreshDevicesAfter: false)
            }
            selectedDeviceID = nextSelectedID
            installSelectedDeviceListeners()
        }

        refreshExclusiveModeState()
    }

    @discardableResult
    func matchSelectedDeviceSampleRate(to sampleRate: Double) -> Bool {
        guard let device = selectedDevice else {
            lastError = "No output device is selected."
            return false
        }

        guard device.supports(sampleRate: sampleRate) else {
            lastError = "\(device.name) does not advertise \(Int(sampleRate)) Hz output."
            return false
        }

        if originalNominalSampleRates[device.uid] == nil {
            originalNominalSampleRates[device.uid] = device.nominalSampleRate
        }

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var isSettable = DarwinBoolean(false)
        guard AudioObjectIsPropertySettable(device.id, &address, &isSettable) == noErr, isSettable.boolValue else {
            lastError = "\(device.name) does not allow its sample rate to be changed."
            return false
        }

        var requestedRate = Float64(sampleRate)
        let status = AudioObjectSetPropertyData(
            device.id,
            &address,
            0,
            nil,
            UInt32(MemoryLayout<Float64>.size),
            &requestedRate
        )
        guard status == noErr else {
            lastError = Self.describe(status: status, operation: "set sample rate")
            return false
        }

        lastError = nil
        refreshDevices()
        return true
    }

    func setExclusiveMode(_ enabled: Bool) {
        guard enabled != exclusiveModeEnabled else { return }

        if enabled {
            acquireExclusiveAccess()
        } else {
            releaseExclusiveAccess()
        }
    }

    func shutdown() {
        releaseExclusiveAccess()

        if let systemListener {
            var devicesAddress = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var defaultAddress = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &devicesAddress,
                listenerQueue,
                systemListener
            )
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &defaultAddress,
                listenerQueue,
                systemListener
            )
        }
        systemListener = nil

        if let observedDeviceID, let selectedDeviceListener {
            for var address in Self.observedDeviceAddresses {
                AudioObjectRemovePropertyListenerBlock(observedDeviceID, &address, listenerQueue, selectedDeviceListener)
            }
        }
        selectedDeviceListener = nil
        observedDeviceID = nil
    }

    private func acquireExclusiveAccess() {
        guard let deviceID = selectedDeviceID else {
            exclusiveModeEnabled = false
            exclusiveModeState = .failed("No output device is selected.")
            return
        }

        guard Self.hasHogModeProperty(deviceID) else {
            exclusiveModeEnabled = false
            exclusiveModeState = .unsupported
            return
        }

        let currentOwner = Self.hogModePID(deviceID) ?? -1
        if currentOwner == getpid() {
            exclusiveModeEnabled = true
            exclusiveModeState = .locked
            return
        }
        guard currentOwner == -1 else {
            exclusiveModeEnabled = false
            exclusiveModeState = .ownedByAnotherProcess(currentOwner)
            return
        }

        var address = Self.hogModeAddress
        var owner = getpid()
        let status = AudioObjectSetPropertyData(
            deviceID,
            &address,
            0,
            nil,
            UInt32(MemoryLayout<pid_t>.size),
            &owner
        )
        guard status == noErr, owner == getpid() else {
            exclusiveModeEnabled = false
            exclusiveModeState = .failed(Self.describe(status: status, operation: "lock device"))
            return
        }

        exclusiveModeEnabled = true
        exclusiveModeState = .locked
        refreshDevices()
    }

    private func releaseExclusiveAccess(refreshDevicesAfter: Bool = true) {
        guard let deviceID = selectedDeviceID else {
            exclusiveModeEnabled = false
            exclusiveModeState = .unlocked
            return
        }

        restoreOriginalSampleRate(for: deviceID)

        if Self.hogModePID(deviceID) == getpid() {
            var address = Self.hogModeAddress
            var owner = getpid()
            let status = AudioObjectSetPropertyData(
                deviceID,
                &address,
                0,
                nil,
                UInt32(MemoryLayout<pid_t>.size),
                &owner
            )
            if status != noErr {
                exclusiveModeState = .failed(Self.describe(status: status, operation: "unlock device"))
                return
            }
        }

        exclusiveModeEnabled = false
        exclusiveModeState = .unlocked
        if refreshDevicesAfter {
            refreshDevices()
        }
    }

    private func restoreOriginalSampleRate(for deviceID: AudioObjectID) {
        guard
            let device = devices.first(where: { $0.id == deviceID }),
            let originalRate = originalNominalSampleRates.removeValue(forKey: device.uid),
            abs(device.nominalSampleRate - originalRate) > 0.5
        else {
            return
        }

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var rate = Float64(originalRate)
        let status = AudioObjectSetPropertyData(
            deviceID,
            &address,
            0,
            nil,
            UInt32(MemoryLayout<Float64>.size),
            &rate
        )
        if status != noErr {
            lastError = Self.describe(status: status, operation: "restore the device sample rate")
        }
    }

    private func refreshExclusiveModeState() {
        guard let deviceID = selectedDeviceID else {
            exclusiveModeEnabled = false
            exclusiveModeState = .unlocked
            return
        }
        guard Self.hasHogModeProperty(deviceID) else {
            exclusiveModeEnabled = false
            exclusiveModeState = .unsupported
            return
        }

        let owner = Self.hogModePID(deviceID) ?? -1
        if owner == getpid() {
            exclusiveModeEnabled = true
            exclusiveModeState = .locked
        } else if owner == -1 {
            exclusiveModeEnabled = false
            exclusiveModeState = .unlocked
        } else {
            exclusiveModeEnabled = false
            exclusiveModeState = .ownedByAnotherProcess(owner)
        }
    }

    private func installSystemListeners() {
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async {
                self?.refreshDevices()
            }
        }
        systemListener = block

        var devicesAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var defaultAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &devicesAddress,
            listenerQueue,
            block
        )
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &defaultAddress,
            listenerQueue,
            block
        )
    }

    private func installSelectedDeviceListeners() {
        if let observedDeviceID, let selectedDeviceListener {
            for var address in Self.observedDeviceAddresses {
                AudioObjectRemovePropertyListenerBlock(observedDeviceID, &address, listenerQueue, selectedDeviceListener)
            }
        }

        guard let selectedDeviceID else {
            observedDeviceID = nil
            selectedDeviceListener = nil
            return
        }

        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async {
                self?.refreshDevices()
            }
        }
        observedDeviceID = selectedDeviceID
        selectedDeviceListener = block
        for var address in Self.observedDeviceAddresses where AudioObjectHasProperty(selectedDeviceID, &address) {
            AudioObjectAddPropertyListenerBlock(selectedDeviceID, &address, listenerQueue, block)
        }
    }

    private static let hogModeAddress = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyHogMode,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )

    private static let observedDeviceAddresses = [
        AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        ),
        AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyActualSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        ),
        AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        ),
        hogModeAddress
    ]

    private static func outputDeviceIDs() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize) == noErr else {
            return []
        }

        let count = Int(dataSize) / MemoryLayout<AudioObjectID>.size
        var ids = Array(repeating: AudioObjectID(), count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize, &ids) == noErr else {
            return []
        }
        return ids
    }

    private static func defaultOutputDeviceID() -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var id = AudioObjectID()
        var dataSize = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize,
            &id
        )
        return status == noErr ? id : nil
    }

    private static func stringProperty(_ id: AudioObjectID, selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: CFString = "" as CFString
        var dataSize = UInt32(MemoryLayout<CFString>.size)
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(id, &address, 0, nil, &dataSize, pointer)
        }
        return status == noErr ? value as String : nil
    }

    private static func doubleProperty(_ id: AudioObjectID, selector: AudioObjectPropertySelector) -> Double? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value = Float64(0)
        var dataSize = UInt32(MemoryLayout<Float64>.size)
        let status = AudioObjectGetPropertyData(id, &address, 0, nil, &dataSize, &value)
        return status == noErr ? value : nil
    }

    private static func uint32Property(_ id: AudioObjectID, selector: AudioObjectPropertySelector) -> UInt32? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value = UInt32(0)
        var dataSize = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(id, &address, 0, nil, &dataSize, &value)
        return status == noErr ? value : nil
    }

    private static func hogModePID(_ id: AudioObjectID) -> pid_t? {
        var address = hogModeAddress
        guard AudioObjectHasProperty(id, &address) else { return nil }
        var owner = pid_t(-1)
        var dataSize = UInt32(MemoryLayout<pid_t>.size)
        let status = AudioObjectGetPropertyData(id, &address, 0, nil, &dataSize, &owner)
        return status == noErr ? owner : nil
    }

    private static func hasHogModeProperty(_ id: AudioObjectID) -> Bool {
        var address = hogModeAddress
        return AudioObjectHasProperty(id, &address)
    }

    private static func availableSampleRateRanges(_ id: AudioObjectID) -> [ClosedRange<Double>] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyAvailableNominalSampleRates,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &dataSize) == noErr else {
            return []
        }

        let count = Int(dataSize) / MemoryLayout<AudioValueRange>.size
        var values = Array(repeating: AudioValueRange(), count: count)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &dataSize, &values) == noErr else {
            return []
        }
        return values.map { $0.mMinimum...$0.mMaximum }
    }

    private static func outputChannelCount(_ id: AudioObjectID) -> Int? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &dataSize) == noErr else {
            return nil
        }

        let rawBufferList = UnsafeMutableRawPointer.allocate(
            byteCount: Int(dataSize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawBufferList.deallocate() }

        let audioBufferList = rawBufferList.bindMemory(to: AudioBufferList.self, capacity: 1)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &dataSize, audioBufferList) == noErr else {
            return nil
        }

        return UnsafeMutableAudioBufferListPointer(audioBufferList).reduce(0) { count, buffer in
            count + Int(buffer.mNumberChannels)
        }
    }

    private static func describe(status: OSStatus, operation: String) -> String {
        let raw = UInt32(bitPattern: status)
        let scalars = [raw >> 24, raw >> 16, raw >> 8, raw].map { UnicodeScalar($0 & 0xFF) ?? "?" }
        let characters = scalars.map(Character.init)
        let printable = characters.allSatisfy { $0.isASCII && !$0.isWhitespace }
        let code = printable ? String(characters) : String(status)
        return "Could not \(operation) (Core Audio \(code))."
    }
}
