import SwiftUI
import RealityKit
import simd

// MARK: - App Entry Point

@main
struct LostHarborApp: App {
    var body: some SwiftUI.Scene {
        WindowGroup {
            GameWorldView()
                .preferredColorScheme(.dark)
                .statusBarHidden(true)
        }
    }
}

// MARK: - Collision Groups (Isolate Wheel Raycasts from Chassis)

enum GameCollisionGroup {
    /// Static road meshes, raised curbs, terrain, bridges, highway decks, ramps, docks.
    static let worldGround = CollisionGroup(rawValue: 1 << 0)
    /// Static building facades, seawalls, retaining walls, guardrails, street props.
    static let worldWall = CollisionGroup(rawValue: 1 << 1)
    /// Vehicle chassis rigid bodies (excluded from wheel raycasts).
    static let vehicle = CollisionGroup(rawValue: 1 << 2)
    /// Player & NPC pedestrian capsules.
    static let character = CollisionGroup(rawValue: 1 << 3)
    /// Dynamic street props (hydrants, barriers, bollards).
    static let prop = CollisionGroup(rawValue: 1 << 4)

    /// Surfaces that vehicle wheels can drive and compress suspension over.
    static let drivableSurface: CollisionGroup = [worldGround, prop]
    /// Solid world geometry that blocks camera sightlines and vehicles.
    static let cameraOccluder: CollisionGroup = [worldGround, worldWall]
    /// Everything dynamic vehicles collide with physically.
    static let vehicleCollisionMask: CollisionGroup = [worldGround, worldWall, vehicle, character, prop]
    /// Everything on-foot characters collide with physically.
    static let characterCollisionMask: CollisionGroup = [worldGround, worldWall, vehicle, prop]
}

// MARK: - Weather & Time of Day

enum WeatherMode: String, CaseIterable, Identifiable, Sendable {
    case day = "day"
    case dusk = "dusk"
    case rainyNight = "rainyNight"

    var id: String { rawValue }

    var turkishTitle: String {
        switch self {
        case .day: return "Gündüz"
        case .dusk: return "Gün Batımı"
        case .rainyNight: return "Yağmurlu Gece"
        }
    }

    var symbolName: String {
        switch self {
        case .day: return "sun.max.fill"
        case .dusk: return "sunset.fill"
        case .rainyNight: return "cloud.rain.fill"
        }
    }

    var isRainy: Bool { self == .rainyNight }
    var isNight: Bool { self == .rainyNight }
    var headlightsRecommended: Bool { self != .day }

    var tireGripMultiplier: Float {
        switch self {
        case .day: return 1.0
        case .dusk: return 0.96
        case .rainyNight: return 0.76
        }
    }
}

// MARK: - Camera Modes

enum VehicleCameraMode: Int, CaseIterable, Sendable {
    case close = 0
    case far = 1
    case hood = 2

    var turkishTitle: String {
        switch self {
        case .close: return "Yakın"
        case .far: return "Uzak"
        case .hood: return "Kaput"
        }
    }

    func next() -> VehicleCameraMode {
        VehicleCameraMode(rawValue: (rawValue + 1) % Self.allCases.count) ?? .close
    }
}

// MARK: - Steering UI Mode

enum SteeringControlStyle: String, CaseIterable, Sendable {
    case buttons
    case wheel

    var turkishTitle: String {
        switch self {
        case .buttons: return "Tuşlar"
        case .wheel: return "Direksiyon"
        }
    }
}

// MARK: - Vehicle Classes & Specs

enum VehicleClass: String, CaseIterable, Identifiable, Sendable {
    case mafiaSedan = "car_sedan"
    case muscleCoupe = "car_muscle"
    case cityTaxi = "car_taxi"
    case policeCruiser = "car_police"
    case heavySUV = "car_suv"
    case sportsCoupe = "car_sports"

    var id: String { rawValue }

    var turkishName: String {
        switch self {
        case .mafiaSedan: return "Klasik Mafya Sedanı"
        case .muscleCoupe: return "Klasik Kaslı Coupe"
        case .cityTaxi: return "Sarı Şehir Taksisi"
        case .policeCruiser: return "Polis Devriye Aracı"
        case .heavySUV: return "Ağır Zırhlı SUV"
        case .sportsCoupe: return "Spor Coupe"
        }
    }

    var assetSlotKey: String { rawValue }

    var massKg: Float {
        switch self {
        case .mafiaSedan: return 1920
        case .muscleCoupe: return 1740
        case .cityTaxi: return 1810
        case .policeCruiser: return 1890
        case .heavySUV: return 2150
        case .sportsCoupe: return 1650
        }
    }

    var targetLength: Float {
        switch self {
        case .mafiaSedan: return 4.85
        case .muscleCoupe: return 4.68
        case .cityTaxi: return 4.72
        case .policeCruiser: return 4.82
        case .heavySUV: return 5.02
        case .sportsCoupe: return 4.52
        }
    }

    var targetWidth: Float {
        switch self {
        case .mafiaSedan: return 1.94
        case .muscleCoupe: return 1.92
        case .cityTaxi: return 1.88
        case .policeCruiser: return 1.94
        case .heavySUV: return 2.06
        case .sportsCoupe: return 1.96
        }
    }

    var targetHeight: Float {
        switch self {
        case .mafiaSedan: return 1.46
        case .muscleCoupe: return 1.34
        case .cityTaxi: return 1.50
        case .policeCruiser: return 1.52
        case .heavySUV: return 1.84
        case .sportsCoupe: return 1.24
        }
    }

    var engineForce: Float {
        switch self {
        case .mafiaSedan: return 11800
        case .muscleCoupe: return 14600
        case .cityTaxi: return 11200
        case .policeCruiser: return 15200
        case .heavySUV: return 14800
        case .sportsCoupe: return 16800
        }
    }

    var maxSpeedMS: Float {
        switch self {
        case .mafiaSedan: return 43.0    // ~155 km/h
        case .muscleCoupe: return 51.0   // ~184 km/h
        case .cityTaxi: return 41.0      // ~148 km/h
        case .policeCruiser: return 54.0 // ~194 km/h
        case .heavySUV: return 44.0      // ~158 km/h
        case .sportsCoupe: return 61.0   // ~220 km/h
        }
    }

    var isAllWheelDrive: Bool {
        self == .heavySUV || self == .policeCruiser
    }

    var wheelRadius: Float {
        switch self {
        case .heavySUV: return 0.41
        case .sportsCoupe: return 0.34
        default: return 0.36
        }
    }

    var suspensionRestLength: Float {
        switch self {
        case .heavySUV: return 0.56
        case .sportsCoupe: return 0.42
        default: return 0.50
        }
    }

    var suspensionStiffness: Float {
        switch self {
        case .mafiaSedan: return 34000
        case .muscleCoupe: return 39500
        case .cityTaxi: return 33000
        case .policeCruiser: return 41000
        case .heavySUV: return 43500
        case .sportsCoupe: return 48000
        }
    }

    var antiRollStiffness: Float {
        switch self {
        case .mafiaSedan: return 6200
        case .muscleCoupe: return 8500
        case .cityTaxi: return 6400
        case .policeCruiser: return 10500
        case .heavySUV: return 8800
        case .sportsCoupe: return 14500
        }
    }

    var rearGripBias: Float {
        switch self {
        case .mafiaSedan: return 0.94
        case .muscleCoupe: return 0.84
        case .cityTaxi: return 0.96
        case .policeCruiser: return 0.95
        case .heavySUV: return 0.98
        case .sportsCoupe: return 0.91
        }
    }

    var defaultPaintColor: SIMD3<Float> {
        switch self {
        case .mafiaSedan: return SIMD3<Float>(0.09, 0.10, 0.12)     // Gritty obsidian charcoal
        case .muscleCoupe: return SIMD3<Float>(0.48, 0.08, 0.08)    // Deep oxblood crimson
        case .cityTaxi: return SIMD3<Float>(0.88, 0.66, 0.08)       // Weathered NYC/Harbor yellow
        case .policeCruiser: return SIMD3<Float>(0.08, 0.11, 0.18)  // Midnight navy cruiser
        case .heavySUV: return SIMD3<Float>(0.18, 0.21, 0.19)       // Dark olive slate
        case .sportsCoupe: return SIMD3<Float>(0.68, 0.11, 0.09)    // Corsa metallic red
        }
    }

    static var civilianTrafficPool: [VehicleClass] {
        [.mafiaSedan, .muscleCoupe, .cityTaxi, .heavySUV, .sportsCoupe]
    }
}

// MARK: - Live Vehicle Tuning Settings ("Sürüş Ayarları")

struct DrivingTuning: Equatable, Sendable {
    /// Multiplier for suspension spring stiffness (0.6 = soft boaty GTA IV, 1.6 = stiff sport)
    var suspensionStiffnessScale: Float = 1.0
    /// Multiplier for body roll feel (higher = softer anti-roll bar -> deeper lean into turns)
    var bodyRollIntensity: Float = 1.0
    /// Rear tire drift / oversteer factor (higher = looser rear tail for controlled powerslides)
    var rearDriftFactor: Float = 1.0
    /// Engine output multiplier (0.7 ... 1.5)
    var enginePowerScale: Float = 1.0
}

// MARK: - Control Input State (Touch + GameController Unified)

@MainActor
final class ControlInputState {
    // On-foot virtual analog stick (-1...1, x = right, y = forward)
    var moveStick: SIMD2<Float> = .zero
    var sprintRequested: Bool = false
    var jumpPressed: Bool = false

    // Driving controls
    var throttle: Float = 0.0        // 0...1
    var brakeReverse: Float = 0.0    // 0...1
    var steerLeft: Float = 0.0       // 0...1
    var steerRight: Float = 0.0      // 0...1
    var wheelSteerAxis: Float = 0.0  // -1 (left) ... +1 (right)
    var handbrake: Bool = false
    var hornOrSirenPressed: Bool = false

    // Camera orbit delta accumulated from right-screen drag or right thumbstick
    var cameraYawDelta: Float = 0.0
    var cameraPitchDelta: Float = 0.0

    // One-shot action buttons
    var interactPressed: Bool = false        // [BİN / ÇAL] or [İN]
    var toggleHeadlightsPressed: Bool = false
    var cycleCameraPressed: Bool = false

    // GameController raw inputs (merged seamlessly each frame)
    var gamepadMoveStick: SIMD2<Float> = .zero
    var gamepadCameraStick: SIMD2<Float> = .zero
    var gamepadThrottle: Float = 0.0
    var gamepadBrake: Float = 0.0
    var gamepadSteer: Float = 0.0
    var gamepadHandbrake: Bool = false
    var gamepadSprint: Bool = false

    func effectiveSteer(style: SteeringControlStyle) -> Float {
        let touchSteer: Float
        if style == .wheel {
            touchSteer = wheelSteerAxis
        } else {
            touchSteer = steerRight - steerLeft
        }
        let combined = abs(gamepadSteer) > abs(touchSteer) ? gamepadSteer : touchSteer
        return max(-1.0, min(1.0, combined))
    }

    var effectiveThrottle: Float {
        max(throttle, gamepadThrottle)
    }

    var effectiveBrake: Float {
        max(brakeReverse, gamepadBrake)
    }

    var effectiveHandbrake: Bool {
        handbrake || gamepadHandbrake
    }

    var effectiveMoveStick: SIMD2<Float> {
        simd_length(gamepadMoveStick) > simd_length(moveStick) ? gamepadMoveStick : moveStick
    }

    func consumeOneShots() {
        jumpPressed = false
        interactPressed = false
        hornOrSirenPressed = false
        toggleHeadlightsPressed = false
        cycleCameraPressed = false
        cameraYawDelta = 0
        cameraPitchDelta = 0
    }
}

// MARK: - Minimap Snapshot Data (Lightweight Value Types for 60 FPS Canvas)

struct MinimapBlip: Identifiable, Sendable {
    enum Kind: Sendable {
        case civilianCar
        case parkedCar
        case policePatrol
        case policeChase
        case pedestrian
    }

    let id: Int
    let position: SIMD2<Float>
    let yaw: Float
    let kind: Kind
}

// MARK: - Observable HUD & Game State

@MainActor
final class GameHUDState: ObservableObject {
    @Published var isDriving: Bool = false
    @Published var speedKMH: Int = 0
    @Published var currentGearLabel: String = "N"
    @Published var rpmNormalized: Float = 0.12
    @Published var vehicleHealth: Float = 1.0
    @Published var vehicleName: String = ""
    @Published var isPoliceVehicle: Bool = false
    @Published var sirenActive: Bool = false
    @Published var headlightsOn: Bool = false

    @Published var districtName: String = "Downtown Finans Merkezi"
    @Published var wantedStars: Int = 0
    @Published var policeFlashPhase: Bool = false
    @Published var wantedCooldownProgress: Float = 0.0

    @Published var canEnterVehicle: Bool = false
    @Published var nearbyVehiclePrompt: String = ""
    @Published var statusToast: String? = nil
    @Published var loadingBanner: String? = nil

    @Published var weatherMode: WeatherMode = .dusk
    @Published var cameraMode: VehicleCameraMode = .close
    @Published var steeringStyle: SteeringControlStyle = .buttons
    @Published var tuning: DrivingTuning = DrivingTuning()

    @Published var fps: Int = 60
    @Published var activeChunkCount: Int = 0
    @Published var gamepadConnected: Bool = false

    // Minimap telemetry (updated at ~20 Hz to keep SwiftUI overhead minimal)
    @Published var playerPosition2D: SIMD2<Float> = SIMD2<Float>(68, 18)
    @Published var playerHeading: Float = 0
    @Published var minimapBlips: [MinimapBlip] = []

    // Drawers
    @Published var showTuningDrawer: Bool = false
    @Published var showAssetStudioDrawer: Bool = false

    // Asset Studio / GitHub Sync status
    @Published var githubManifestURL: String = GitHubAssetSyncManager.defaultManifestURL
    @Published var syncStatusMessage: String = "Hazır"
    @Published var isSyncingAssets: Bool = false
    @Published var loadedAssetSummary: [String: String] = [:]

    private var toastTask: Task<Void, Never>?

    func showToast(_ message: String, duration: Double = 2.6) {
        statusToast = message
        toastTask?.cancel()
        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.statusToast = nil
        }
    }
}

// MARK: - Deterministic Seeded PRNG

struct SeededGenerator: Sendable {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed == 0 ? 0x9E3779B97F4A7C15 : seed
    }

    mutating func nextUInt64() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    mutating func nextFloat() -> Float {
        Float(nextUInt64() & 0x00FFFFFF) / Float(0x01000000)
    }

    mutating func nextFloat(in range: ClosedRange<Float>) -> Float {
        range.lowerBound + (range.upperBound - range.lowerBound) * nextFloat()
    }

    mutating func nextInt(in range: ClosedRange<Int>) -> Int {
        let span = UInt64(range.upperBound - range.lowerBound + 1)
        return range.lowerBound + Int(nextUInt64() % span)
    }
}

// MARK: - Physics-Capable Entity Typealias (Uses Built-In ModelEntity: HasPhysics & HasCollision)

typealias PhysicsRigidEntity = ModelEntity

// MARK: - Math Helpers

@inline(__always)
func smoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
    let t = max(0.0, min(1.0, (x - edge0) / max(0.0001, edge1 - edge0)))
    return t * t * (3.0 - 2.0 * t)
}

@inline(__always)
func clampf(_ value: Float, _ low: Float, _ high: Float) -> Float {
    max(low, min(high, value))
}

@inline(__always)
func lerpf(_ a: Float, _ b: Float, _ t: Float) -> Float {
    a + (b - a) * t
}

@inline(__always)
func wrapAngle(_ radians: Float) -> Float {
    var a = radians
    while a > .pi { a -= 2 * .pi }
    while a < -.pi { a += 2 * .pi }
    return a
}
