import DrawstateCore

/// Connection is independent of battery flow: a connected Mac can still discharge.
enum DrawstateMenuPowerStatus: Equatable {
    case battery, charging, pluggedIn, full, paused, unavailable

    init(sample: PowerSample) {
        if sample.externalConnected {
            if sample.isCharging { self = .charging }
            else if sample.fullyCharged { self = .full }
            else if sample.state == .paused { self = .paused }
            else { self = .pluggedIn }
        } else {
            self = sample.state == .unavailable ? .unavailable : .battery
        }
    }

    var symbolName: String? {
        switch self {
        case .charging: return "bolt.fill"
        case .paused: return "pause.fill"
        case .pluggedIn, .full: return "powerplug.fill"
        case .battery, .unavailable: return nil
        }
    }

    var description: String {
        switch self {
        case .battery: return "On battery"
        case .charging: return "Plugged in, charging"
        case .pluggedIn: return "Plugged in, not charging"
        case .full: return "Plugged in, fully charged"
        case .paused: return "Plugged in, charging paused"
        case .unavailable: return "Power status unavailable"
        }
    }
}
