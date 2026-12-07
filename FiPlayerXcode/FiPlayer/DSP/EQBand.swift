//
//  EQBand.swift
//  FiPlayer
//
//  Created by Codex on 14.06.2026.
//

import Foundation

enum EQFilterType: String, CaseIterable, Identifiable {
    case bell = "Bell"
    case lowShelf = "Low Shelf"
    case highShelf = "High Shelf"
    case lowPass = "Low Pass"
    case highPass = "High Pass"
    case notch = "Notch"

    var id: String { rawValue }
}

struct EQBand: Identifiable, Equatable {
    let id = UUID()
    var filterType: EQFilterType
    var frequency: Double
    var gain: Double
    var q: Double
    var isEnabled: Bool
}
