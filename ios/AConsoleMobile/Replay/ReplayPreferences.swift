import Foundation
import TrackCore

/// Restores daily choices without starting a location session automatically.
public struct ReplayPreferences: Codable, Equatable, Sendable {
    var pace: String
    var laps: String
    var kilometers: String
    var lengthMode: String
    var coordinates: String
    var alignment: String
    var east: Double
    var north: Double
    var centerline: Bool

    @MainActor public init(_ engine: ReplayEngine) {
        pace = engine.paceInput; laps = engine.lapsInput; kilometers = engine.targetKilometers
        lengthMode = engine.lengthMode.rawValue; coordinates = engine.coordinateSystem.rawValue
        alignment = engine.reportAlignment.rawValue; east = engine.calibration.eastMeters
        north = engine.calibration.northMeters; centerline = engine.useCenterline
    }
    public static func load(from defaults: UserDefaults = .standard) -> Self? {
        defaults.data(forKey: "ac.mobile.replay.preferences").flatMap { try? JSONDecoder().decode(Self.self, from: $0) }
    }
    public func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: "ac.mobile.replay.preferences") }
    }
    @MainActor public func apply(to engine: ReplayEngine) {
        engine.paceInput = pace; engine.lapsInput = laps; engine.targetKilometers = kilometers
        engine.lengthMode = LengthMode(rawValue: lengthMode) ?? .laps
        engine.coordinateSystem = CoordinateSystem(rawValue: coordinates) ?? .wgs84
        engine.reportAlignment = ReportAlignment(rawValue: alignment) ?? .asIs
        engine.calibration = CalibrationOffset(eastMeters: east, northMeters: north)
        engine.useCenterline = centerline
        engine.rebuildRoute()
    }
}
