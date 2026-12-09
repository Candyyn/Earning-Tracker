//
//  ShiftType.swift
//  LiveTracker
//
//  Created by Emil Magnusson on 2026-06-25.
//

import Foundation

public enum ShiftType: String, Codable, CaseIterable, Sendable {
    case day = "day"
    case evening = "evening"
    case night = "night"
    case weekend = "weekend"
    case holiday = "holiday"
    case holidayMajor = "holiday (major)"
    
    public var displayName: String {
        switch self {
        case .day: return String(localized: "Dag")
        case .evening: return String(localized: "Kväll")
        case .night: return String(localized: "Natt")
        case .weekend: return String(localized: "Helg")
        case .holiday: return String(localized: "Storhelg A")
        case .holidayMajor: return String(localized: "Storhelg B")
        }
    }
}
