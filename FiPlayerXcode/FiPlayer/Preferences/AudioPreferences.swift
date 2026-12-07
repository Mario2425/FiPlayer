//
//  AudioPreferences.swift
//  FiPlayer
//

import Foundation

@MainActor
final class AudioPreferences: ObservableObject {
    @Published var preferredOutputDeviceUID: String? {
        didSet { defaults.set(preferredOutputDeviceUID, forKey: Keys.preferredOutputDeviceUID) }
    }

    @Published var requestsExclusiveMode: Bool {
        didSet { defaults.set(requestsExclusiveMode, forKey: Keys.requestsExclusiveMode) }
    }

    @Published var automaticallyMatchesSampleRate: Bool {
        didSet { defaults.set(automaticallyMatchesSampleRate, forKey: Keys.automaticallyMatchesSampleRate) }
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        preferredOutputDeviceUID = defaults.string(forKey: Keys.preferredOutputDeviceUID)
        requestsExclusiveMode = defaults.bool(forKey: Keys.requestsExclusiveMode)
        automaticallyMatchesSampleRate = defaults.object(forKey: Keys.automaticallyMatchesSampleRate) as? Bool ?? true
    }

    private enum Keys {
        static let preferredOutputDeviceUID = "audio.preferredOutputDeviceUID"
        static let requestsExclusiveMode = "audio.requestsExclusiveMode"
        static let automaticallyMatchesSampleRate = "audio.automaticallyMatchesSampleRate"
    }
}

