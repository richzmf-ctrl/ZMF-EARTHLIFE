// iPhone optimisation: graphics presets, dynamic resolution, thermal/battery response,
// memory budgets and NPC limits. Pure logic so it is unit-testable; the app feeds it
// measured frame times and ProcessInfo thermal state.
import Foundation
import simd

public enum GraphicsPreset: String, Codable, CaseIterable, Sendable {
    case batterySaver, balanced, high, cinematic

    public var displayName: String {
        switch self {
        case .batterySaver: return "Battery Saver"
        case .balanced: return "Balanced"
        case .high: return "High"
        case .cinematic: return "Cinematic"
        }
    }
}

public struct GraphicsSettings: Codable, Equatable, Sendable {
    public var preset: GraphicsPreset
    public var targetFPS: Int
    public var renderScale: Float           // fraction of native resolution
    public var shadowMapSize: Int
    public var shadowsEnabled: Bool
    public var maxDrawDistance: Float       // metres
    public var fullDetailChunkRadius: Int32
    public var lowDetailChunkRadius: Int32
    public var maxActiveNPCs: Int
    public var maxTrafficVehicles: Int
    public var ambientOcclusion: Bool
    public var reflections: Bool
    public var weatherParticles: Int
    public var msaaSamples: Int
    public var dynamicResolution: Bool

    public static func preset(_ p: GraphicsPreset) -> GraphicsSettings {
        switch p {
        case .batterySaver:
            return GraphicsSettings(preset: p, targetFPS: 30, renderScale: 0.6, shadowMapSize: 1024, shadowsEnabled: true,
                                    maxDrawDistance: 600, fullDetailChunkRadius: 1, lowDetailChunkRadius: 2, maxActiveNPCs: 8,
                                    maxTrafficVehicles: 6, ambientOcclusion: false, reflections: false, weatherParticles: 1500,
                                    msaaSamples: 1, dynamicResolution: true)
        case .balanced:
            return GraphicsSettings(preset: p, targetFPS: 30, renderScale: 0.75, shadowMapSize: 2048, shadowsEnabled: true,
                                    maxDrawDistance: 1000, fullDetailChunkRadius: 1, lowDetailChunkRadius: 3, maxActiveNPCs: 14,
                                    maxTrafficVehicles: 12, ambientOcclusion: true, reflections: false, weatherParticles: 4000,
                                    msaaSamples: 1, dynamicResolution: true)
        case .high:
            return GraphicsSettings(preset: p, targetFPS: 60, renderScale: 0.85, shadowMapSize: 2048, shadowsEnabled: true,
                                    maxDrawDistance: 1500, fullDetailChunkRadius: 2, lowDetailChunkRadius: 4, maxActiveNPCs: 18,
                                    maxTrafficVehicles: 18, ambientOcclusion: true, reflections: true, weatherParticles: 8000,
                                    msaaSamples: 1, dynamicResolution: true)
        case .cinematic:
            return GraphicsSettings(preset: p, targetFPS: 30, renderScale: 1.0, shadowMapSize: 4096, shadowsEnabled: true,
                                    maxDrawDistance: 2200, fullDetailChunkRadius: 2, lowDetailChunkRadius: 5, maxActiveNPCs: 20,
                                    maxTrafficVehicles: 20, ambientOcclusion: true, reflections: true, weatherParticles: 12000,
                                    msaaSamples: 4, dynamicResolution: false)
        }
    }
}

public enum DeviceThermalState: Int, Codable, Sendable { case nominal = 0, fair, serious, critical }

/// Adapts render scale to hold the target frame time, and degrades settings under thermal
/// pressure or low-power mode. Every change is recorded so the user can see why.
public final class PerformanceGovernor {
    public private(set) var settings: GraphicsSettings
    public let userSettings: GraphicsSettings
    public private(set) var smoothedFrameMs: Double = 0
    public private(set) var reductions: [String] = []
    private var frameCount = 0
    private var cooldown = 0

    public init(settings: GraphicsSettings) {
        self.settings = settings
        userSettings = settings
    }

    public var targetFrameMs: Double { 1000 / Double(settings.targetFPS) }

    /// Feed a measured GPU+CPU frame time. Returns true when settings changed.
    @discardableResult
    public func record(frameMs: Double) -> Bool {
        frameCount += 1
        smoothedFrameMs = smoothedFrameMs == 0 ? frameMs : smoothedFrameMs * 0.92 + frameMs * 0.08
        if cooldown > 0 { cooldown -= 1; return false }
        guard settings.dynamicResolution, frameCount > 30 else { return false }
        let ratio = smoothedFrameMs / targetFrameMs
        if ratio > 1.08 && settings.renderScale > 0.5 {
            settings.renderScale = max(0.5, settings.renderScale - 0.05)
            cooldown = 20
            return true
        }
        if ratio < 0.8 && settings.renderScale < userSettings.renderScale {
            settings.renderScale = min(userSettings.renderScale, settings.renderScale + 0.05)
            cooldown = 40
            return true
        }
        return false
    }

    /// Applies automatic reductions for thermal state and Low Power Mode.
    public func apply(thermal: DeviceThermalState, lowPowerMode: Bool) {
        var s = userSettings
        s.renderScale = min(s.renderScale, settings.renderScale)
        reductions = []
        if lowPowerMode {
            s.targetFPS = 30; s.weatherParticles = min(s.weatherParticles, 1500); s.reflections = false
            reductions.append("Low Power Mode: 30 FPS, fewer particles, no reflections")
        }
        switch thermal {
        case .nominal: break
        case .fair:
            s.shadowMapSize = min(s.shadowMapSize, 2048); s.msaaSamples = 1
            reductions.append("Device warm: reduced shadow resolution")
        case .serious:
            s.targetFPS = 30; s.shadowMapSize = 1024; s.ambientOcclusion = false; s.reflections = false
            s.maxActiveNPCs = min(s.maxActiveNPCs, 10); s.renderScale = min(s.renderScale, 0.65)
            s.lowDetailChunkRadius = min(s.lowDetailChunkRadius, 2)
            reductions.append("Device hot: 30 FPS, reduced effects and NPCs")
        case .critical:
            s.targetFPS = 30; s.shadowsEnabled = false; s.ambientOcclusion = false; s.reflections = false
            s.maxActiveNPCs = min(s.maxActiveNPCs, 6); s.maxTrafficVehicles = min(s.maxTrafficVehicles, 4)
            s.renderScale = 0.5; s.lowDetailChunkRadius = 1; s.weatherParticles = 500
            reductions.append("Device critical temperature: minimum quality")
        }
        settings = s
    }
}

public struct MemoryBudget: Sendable {
    public var totalMB: Int
    public var meshesMB: Int { totalMB * 40 / 100 }
    public var texturesMB: Int { totalMB * 35 / 100 }
    public var simulationMB: Int { totalMB * 10 / 100 }
    public var audioMB: Int { totalMB * 5 / 100 }
    public init(totalMB: Int) { self.totalMB = totalMB }

    /// Budget for an 8 GB device such as iPhone 16 Pro: stay well below jetsam limits.
    public static func forPhysicalMemory(_ bytes: UInt64) -> MemoryBudget {
        let gb = Double(bytes) / 1_073_741_824
        return MemoryBudget(totalMB: gb >= 7.5 ? 1800 : (gb >= 5.5 ? 1300 : 900))
    }

    /// Chunks that fit in the mesh budget at an estimated cost per full-detail chunk.
    public func maxChunks(estimatedMBPerChunk: Double = 6) -> Int { max(9, Int(Double(meshesMB) / estimatedMBPerChunk)) }
}

/// Rolling frame statistics for the on-screen performance monitor.
public struct FrameStats: Sendable {
    private var samples: [Double] = []
    private let capacity: Int
    public init(capacity: Int = 120) { self.capacity = capacity }
    public mutating func add(_ ms: Double) { samples.append(ms); if samples.count > capacity { samples.removeFirst() } }
    public var averageMs: Double { samples.isEmpty ? 0 : samples.reduce(0, +) / Double(samples.count) }
    public var fps: Double { averageMs > 0 ? 1000 / averageMs : 0 }
    public var p95Ms: Double {
        guard !samples.isEmpty else { return 0 }
        let s = samples.sorted()
        return s[min(s.count - 1, Int(Double(s.count) * 0.95))]
    }
}
