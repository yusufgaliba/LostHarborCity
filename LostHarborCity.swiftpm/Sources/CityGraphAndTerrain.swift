import Foundation
import simd

// MARK: - Districts (Turkish Display Names)

enum DistrictType: Int, CaseIterable, Sendable {
    case downtown = 0
    case oldBrickMafia
    case harborShipyard
    case heavyIndustrial
    case northwestHills
    case coastalHighway

    var turkishName: String {
        switch self {
        case .downtown: return "Downtown Finans Merkezi"
        case .oldBrickMafia: return "Eski Tuğla Mahallesi"
        case .harborShipyard: return "Liman & Tersane"
        case .heavyIndustrial: return "Ağır Sanayi Bölgesi"
        case .northwestHills: return "Kuzeybatı Tepe Seyir Yolu"
        case .coastalHighway: return "Sahil Çevre Otoyolu"
        }
    }
}

// MARK: - Road Spline Types

enum RoadKind: Sendable {
    case grandBoulevard
    case roundabout
    case urbanAvenue
    case mafiaAlley
    case coastalBoulevard
    case hillsideSwitchback
    case elevatedHighway
    case highwayRamp
    case suspensionBridge
    case archBridge
    case industrialFreight
}

struct RoadSample: Sendable {
    let position: SIMD3<Float>
    let tangent: SIMD3<Float>       // Normalized 3D forward tangent
    let right: SIMD3<Float>         // Normalized horizontal right vector (cross(tangent, up))
    let distanceAlong: Float
    let roadHalfWidth: Float
    let sidewalkWidth: Float
    let curbHeight: Float
}

struct RoadSpline: Identifiable, Sendable {
    let id: Int
    let name: String
    let kind: RoadKind
    let samples: [RoadSample]
    let isClosedLoop: Bool
    let isOneWay: Bool
    let laneCount: Int
    let speedLimitMS: Float
    let isElevated: Bool
    let isBridge: Bool
    let hasGuardrails: Bool
    let hasRetainingWall: Bool
    let boundsMin: SIMD2<Float>
    let boundsMax: SIMD2<Float>

    var totalLength: Float {
        samples.last?.distanceAlong ?? 0
    }
}

struct RoadSegmentRef: Sendable {
    let splineIndex: Int
    let sampleIndex: Int
}

struct DockPierSpec: Sendable {
    let center: SIMD3<Float>
    let forward: SIMD2<Float>       // Direction jutting into water
    let length: Float
    let width: Float
    let hasCrane: Bool
    let containerRows: Int
}

struct ChunkCoord: Hashable, Sendable {
    let x: Int
    let z: Int
}

// MARK: - Master 10,000m x 10,000m City Graph & Continuous Heightfield

final class CityWorldData: @unchecked Sendable {
    static let worldHalfExtent: Float = 5000.0
    static let chunkSize: Float = 400.0
    static let waterLevelY: Float = -2.5
    static let quayElevationY: Float = 1.15
    static let elevatedHighwayY: Float = 7.5
    static let roundaboutCenter = SIMD2<Float>(0, 0)
    static let roundaboutRadius: Float = 52.0
    static let overlookCenter = SIMD2<Float>(-2140, -2080)

    let splines: [RoadSpline]
    let docksAndPiers: [DockPierSpec]
    let minimapSplines: [[SIMD2<Float>]]
    let minimapRiverCenterline: [SIMD2<Float>]
    let minimapRiverHalfWidths: [Float]

    private let spatialCellSize: Float = 200.0
    private let spatialGrid: [ChunkCoord: [RoadSegmentRef]]
    private let chunkRoadMap: [ChunkCoord: [Int]]
    private let chunkDockMap: [ChunkCoord: [Int]]

    init() {
        var builtSplines: [RoadSpline] = []
        var nextID = 0

        Self.appendDowntownAndBridges(into: &builtSplines, nextID: &nextID)
        Self.appendCoastalAndElevatedRoads(into: &builtSplines, nextID: &nextID)
        Self.appendDistrictAndHillRoads(into: &builtSplines, nextID: &nextID)

        let builtDocks = Self.buildHarborDocks()
        let spatial = Self.buildSpatialIndices(splines: builtSplines, docks: builtDocks, cellSize: 200.0)

        self.splines = builtSplines
        self.docksAndPiers = builtDocks
        self.spatialGrid = spatial.spatialGrid
        self.chunkRoadMap = spatial.chunkRoadMap
        self.chunkDockMap = spatial.chunkDockMap
        self.minimapSplines = spatial.minimapSplines
        self.minimapRiverCenterline = spatial.riverCenterline
        self.minimapRiverHalfWidths = spatial.riverHalfWidths
    }

    private static func appendSpline(
        into builtSplines: inout [RoadSpline],
        nextID: inout Int,
        name: String,
        kind: RoadKind,
        controlPoints: [SIMD3<Float>],
        closed: Bool = false,
        oneWay: Bool = false,
        roadWidth: Float,
        sidewalkWidth: Float,
        curbHeight: Float = 0.14,
        laneCount: Int = 2,
        speedLimitMS: Float = 16.0,
        isElevated: Bool = false,
        isBridge: Bool = false,
        hasGuardrails: Bool = false,
        hasRetainingWall: Bool = false,
        stepMeters: Float = 10.0,
        useExplicitY: Bool = false
    ) {
        let samples = sampleCatmullRom(
            controlPoints: controlPoints,
            closed: closed,
            roadHalfWidth: roadWidth * 0.5,
            sidewalkWidth: sidewalkWidth,
            curbHeight: curbHeight,
            stepMeters: stepMeters,
            useExplicitY: useExplicitY
        )
        guard samples.count >= 2 else { return }
        var minP = SIMD2<Float>(Float.greatestFiniteMagnitude, Float.greatestFiniteMagnitude)
        var maxP = SIMD2<Float>(-Float.greatestFiniteMagnitude, -Float.greatestFiniteMagnitude)
        let pad = roadWidth * 0.5 + sidewalkWidth + 8.0
        for s in samples {
            minP.x = min(minP.x, s.position.x - pad)
            minP.y = min(minP.y, s.position.z - pad)
            maxP.x = max(maxP.x, s.position.x + pad)
            maxP.y = max(maxP.y, s.position.z + pad)
        }
        builtSplines.append(
            RoadSpline(
                id: nextID,
                name: name,
                kind: kind,
                samples: samples,
                isClosedLoop: closed,
                isOneWay: oneWay,
                laneCount: laneCount,
                speedLimitMS: speedLimitMS,
                isElevated: isElevated,
                isBridge: isBridge,
                hasGuardrails: hasGuardrails,
                hasRetainingWall: hasRetainingWall,
                boundsMin: minP,
                boundsMax: maxP
            )
        )
        nextID += 1
    }

    private static func appendDowntownAndBridges(into builtSplines: inout [RoadSpline], nextID: inout Int) {
        // 1. Downtown Multi-Lane Roundabout + Central Monument Plaza (0, 0)
        var roundaboutPts: [SIMD3<Float>] = []
        let rbSteps = 24
        for i in 0..<rbSteps {
            let angle = (Float(i) / Float(rbSteps)) * Float.pi * 2.0
            let rx = cos(angle) * roundaboutRadius
            let rz = sin(angle) * roundaboutRadius
            roundaboutPts.append(SIMD3<Float>(rx, baseTerrainHeight(x: rx, z: rz), rz))
        }
        appendSpline(
            into: &builtSplines, nextID: &nextID,
            name: "Anıt Meydanı Kavşağı",
            kind: .roundabout,
            controlPoints: roundaboutPts,
            closed: true,
            oneWay: true,
            roadWidth: 16.0,
            sidewalkWidth: 3.6,
            curbHeight: 0.14,
            laneCount: 3,
            speedLimitMS: 13.0,
            stepMeters: 7.0
        )

        // 2. Diagonal Downtown Grand Avenue (SW <-> Roundabout <-> NE)
        let grandSouthWest: [SIMD3<Float>] = [
            SIMD3<Float>(-2850, 0, 2100),
            SIMD3<Float>(-2180, 0, 1620),
            SIMD3<Float>(-1520, 0, 1140),
            SIMD3<Float>(-920, 0, 680),
            SIMD3<Float>(-460, 0, 340),
            SIMD3<Float>(-140, 0, 102),
            SIMD3<Float>(-44, 0, 32)
        ]
        appendSpline(
            into: &builtSplines, nextID: &nextID,
            name: "Büyük Liman Bulvarı Güneybatı",
            kind: .grandBoulevard,
            controlPoints: grandSouthWest,
            roadWidth: 15.0,
            sidewalkWidth: 3.8,
            laneCount: 4,
            speedLimitMS: 20.0,
            stepMeters: 10.0
        )

        let grandNorthEast: [SIMD3<Float>] = [
            SIMD3<Float>(44, 0, -32),
            SIMD3<Float>(180, 0, -130),
            SIMD3<Float>(520, 0, -390),
            SIMD3<Float>(980, 0, -720),
            SIMD3<Float>(1520, 0, -1120),
            SIMD3<Float>(2140, 0, -1580),
            SIMD3<Float>(2860, 0, -2140),
            SIMD3<Float>(3600, 0, -2780)
        ]
        appendSpline(
            into: &builtSplines, nextID: &nextID,
            name: "Büyük Liman Bulvarı Kuzeydoğu",
            kind: .grandBoulevard,
            controlPoints: grandNorthEast,
            roadWidth: 15.0,
            sidewalkWidth: 3.8,
            laneCount: 4,
            speedLimitMS: 20.0,
            stepMeters: 10.0
        )

        // 3. Cross-Harbor Artery & Liman Asma Köprüsü (Suspension Bridge)
        let nwApproach: [SIMD3<Float>] = [
            SIMD3<Float>(-1220, 0, -1020),
            SIMD3<Float>(-820, 0, -680),
            SIMD3<Float>(-460, 0, -390),
            SIMD3<Float>(-160, 0, -140),
            SIMD3<Float>(-38, 0, -36)
        ]
        appendSpline(
            into: &builtSplines, nextID: &nextID,
            name: "Kuzeybatı Merkez Caddesi",
            kind: .grandBoulevard,
            controlPoints: nwApproach,
            roadWidth: 14.0,
            sidewalkWidth: 3.5,
            laneCount: 4,
            speedLimitMS: 18.0,
            stepMeters: 10.0
        )

        let bridgeWestApproach: [SIMD3<Float>] = [
            SIMD3<Float>(38, 0, 36),
            SIMD3<Float>(240, 0, 235),
            SIMD3<Float>(520, 0, 515),
            SIMD3<Float>(820, 0, 815),
            SIMD3<Float>(960, 0, 955)
        ]
        appendSpline(
            into: &builtSplines, nextID: &nextID,
            name: "Köprü Batı Bağlantısı",
            kind: .grandBoulevard,
            controlPoints: bridgeWestApproach,
            roadWidth: 14.0,
            sidewalkWidth: 3.2,
            laneCount: 4,
            speedLimitMS: 20.0,
            stepMeters: 10.0
        )

        let suspensionBridgePts: [SIMD3<Float>] = [
            SIMD3<Float>(955, baseTerrainHeight(x: 955, z: 950), 950),
            SIMD3<Float>(1055, 5.2, 1055),
            SIMD3<Float>(1165, 10.8, 1165),
            SIMD3<Float>(1280, 13.5, 1280),
            SIMD3<Float>(1395, 10.8, 1395),
            SIMD3<Float>(1505, 5.2, 1505),
            SIMD3<Float>(1605, baseTerrainHeight(x: 1605, z: 1605), 1605)
        ]
        appendSpline(
            into: &builtSplines, nextID: &nextID,
            name: "Liman Asma Köprüsü",
            kind: .suspensionBridge,
            controlPoints: suspensionBridgePts,
            roadWidth: 14.5,
            sidewalkWidth: 2.2,
            curbHeight: 0.14,
            laneCount: 4,
            speedLimitMS: 24.0,
            isElevated: true,
            isBridge: true,
            hasGuardrails: true,
            stepMeters: 9.0,
            useExplicitY: true
        )

        let eastIndustrialBoulevard: [SIMD3<Float>] = [
            SIMD3<Float>(1600, 0, 1600),
            SIMD3<Float>(1960, 0, 1980),
            SIMD3<Float>(2420, 0, 2320),
            SIMD3<Float>(2920, 0, 2520),
            SIMD3<Float>(3450, 0, 2400),
            SIMD3<Float>(3750, 0, 1850)
        ]
        appendSpline(
            into: &builtSplines, nextID: &nextID,
            name: "Ağır Sanayi Ana Bulvarı",
            kind: .industrialFreight,
            controlPoints: eastIndustrialBoulevard,
            roadWidth: 14.0,
            sidewalkWidth: 2.8,
            laneCount: 4,
            speedLimitMS: 20.0,
            stepMeters: 12.0
        )

        // 4. Kuzey Kemer Köprüsü (North Arch Bridge) + East Shipyard Loop
        let northBridgeApproachW: [SIMD3<Float>] = [
            SIMD3<Float>(980, 0, -720),
            SIMD3<Float>(1420, 0, -540),
            SIMD3<Float>(1860, 0, -300),
            SIMD3<Float>(2140, 0, -145)
        ]
        appendSpline(
            into: &builtSplines, nextID: &nextID,
            name: "Kuzey Tersane Bağlantısı",
            kind: .urbanAvenue,
            controlPoints: northBridgeApproachW,
            roadWidth: 13.0,
            sidewalkWidth: 3.0,
            laneCount: 4,
            speedLimitMS: 18.0,
            stepMeters: 10.0
        )

        let northArchBridgePts: [SIMD3<Float>] = [
            SIMD3<Float>(2135, baseTerrainHeight(x: 2135, z: -148), -148),
            SIMD3<Float>(2250, 4.8, -68),
            SIMD3<Float>(2380, 9.2, 22),
            SIMD3<Float>(2505, 10.5, 110),
            SIMD3<Float>(2635, 9.0, 200),
            SIMD3<Float>(2765, 4.6, 290),
            SIMD3<Float>(2885, baseTerrainHeight(x: 2885, z: 375), 375)
        ]
        appendSpline(
            into: &builtSplines, nextID: &nextID,
            name: "Kuzey Kemer Köprüsü",
            kind: .archBridge,
            controlPoints: northArchBridgePts,
            roadWidth: 13.5,
            sidewalkWidth: 2.0,
            curbHeight: 0.14,
            laneCount: 4,
            speedLimitMS: 22.0,
            isElevated: true,
            isBridge: true,
            hasGuardrails: true,
            stepMeters: 9.0,
            useExplicitY: true
        )

        let shipyardRingPts: [SIMD3<Float>] = [
            SIMD3<Float>(2880, 0, 372),
            SIMD3<Float>(3320, 0, 740),
            SIMD3<Float>(3660, 0, 1280),
            SIMD3<Float>(3750, 0, 1850),
            SIMD3<Float>(3260, 0, 1920),
            SIMD3<Float>(2740, 0, 1520),
            SIMD3<Float>(2460, 0, 980),
            SIMD3<Float>(2620, 0, 540),
            SIMD3<Float>(2880, 0, 372)
        ]
        appendSpline(
            into: &builtSplines, nextID: &nextID,
            name: "Konteyner Terminali Çevre Yolu",
            kind: .industrialFreight,
            controlPoints: shipyardRingPts,
            closed: true,
            roadWidth: 13.0,
            sidewalkWidth: 2.6,
            laneCount: 2,
            speedLimitMS: 18.0,
            stepMeters: 12.0
        )
    }

    private static func appendCoastalAndElevatedRoads(into builtSplines: inout [RoadSpline], nextID: inout Int) {
        // 5. Sahil Çevre Otoyolu (Winding Coastal Boulevard Following Shore)
        var westCoastalPts: [SIMD3<Float>] = []
        let coastalUValues: [Float] = stride(from: -3200.0, through: 3200.0, by: 260.0).map { Float($0) }
        for u in coastalUValues {
            let vCenter = riverCenterV(u: u)
            let halfW = riverHalfWidth(u: u)
            let vShore = vCenter - halfW - 38.0
            let worldPos = uvToXZ(u: u, v: vShore)
            westCoastalPts.append(SIMD3<Float>(worldPos.x, 0, worldPos.y))
        }
        appendSpline(
            into: &builtSplines, nextID: &nextID,
            name: "Sahil Çevre Otoyolu",
            kind: .coastalBoulevard,
            controlPoints: westCoastalPts,
            roadWidth: 14.0,
            sidewalkWidth: 3.6,
            laneCount: 4,
            speedLimitMS: 24.0,
            hasGuardrails: false,
            stepMeters: 11.0
        )

        var eastCoastalPts: [SIMD3<Float>] = []
        for u in stride(from: -2400.0, through: 2400.0, by: 300.0) {
            let uf = Float(u)
            let vCenter = riverCenterV(u: uf)
            let halfW = riverHalfWidth(u: uf)
            let vShore = vCenter + halfW + 42.0
            let worldPos = uvToXZ(u: uf, v: vShore)
            eastCoastalPts.append(SIMD3<Float>(worldPos.x, 0, worldPos.y))
        }
        appendSpline(
            into: &builtSplines, nextID: &nextID,
            name: "Tersane Rıhtım Caddesi",
            kind: .industrialFreight,
            controlPoints: eastCoastalPts,
            roadWidth: 12.5,
            sidewalkWidth: 2.8,
            laneCount: 2,
            speedLimitMS: 18.0,
            stepMeters: 12.0
        )

        // 6. Elevated Highway Overpass Loop (Y = +7.5m) + 4 Sloped Ramps
        let elevY = elevatedHighwayY
        let elevatedLoopPts: [SIMD3<Float>] = [
            SIMD3<Float>(520, elevY, -540),
            SIMD3<Float>(820, elevY, -140),
            SIMD3<Float>(760, elevY, 390),
            SIMD3<Float>(340, elevY, 760),
            SIMD3<Float>(-280, elevY, 820),
            SIMD3<Float>(-820, elevY, 520),
            SIMD3<Float>(-960, elevY, -60),
            SIMD3<Float>(-740, elevY, -640),
            SIMD3<Float>(-190, elevY, -820),
            SIMD3<Float>(260, elevY, -740)
        ]
        appendSpline(
            into: &builtSplines, nextID: &nextID,
            name: "Yükseltilmiş Çevre Viyadüğü",
            kind: .elevatedHighway,
            controlPoints: elevatedLoopPts,
            closed: true,
            oneWay: false,
            roadWidth: 14.5,
            sidewalkWidth: 1.2,
            curbHeight: 0.14,
            laneCount: 4,
            speedLimitMS: 28.0,
            isElevated: true,
            isBridge: false,
            hasGuardrails: true,
            stepMeters: 10.0,
            useExplicitY: true
        )

        func makeSmoothRamp(
            name: String,
            groundStart: SIMD2<Float>,
            mid1: SIMD2<Float>,
            mid2: SIMD2<Float>,
            elevatedEnd: SIMD2<Float>
        ) {
            let y0 = baseTerrainHeight(x: groundStart.x, z: groundStart.y)
            let y1 = lerpf(y0, elevY, 0.28)
            let y2 = lerpf(y0, elevY, 0.74)
            let pts: [SIMD3<Float>] = [
                SIMD3<Float>(groundStart.x, y0, groundStart.y),
                SIMD3<Float>(mid1.x, y1, mid1.y),
                SIMD3<Float>(mid2.x, y2, mid2.y),
                SIMD3<Float>(elevatedEnd.x, elevY, elevatedEnd.y)
            ]
            appendSpline(
                into: &builtSplines, nextID: &nextID,
                name: name,
                kind: .highwayRamp,
                controlPoints: pts,
                roadWidth: 8.5,
                sidewalkWidth: 0.9,
                curbHeight: 0.14,
                laneCount: 2,
                speedLimitMS: 18.0,
                isElevated: true,
                isBridge: false,
                hasGuardrails: true,
                stepMeters: 7.0,
                useExplicitY: true
            )
        }

        makeSmoothRamp(
            name: "Doğu Viyadük Rampası",
            groundStart: SIMD2<Float>(430, 140),
            mid1: SIMD2<Float>(570, 210),
            mid2: SIMD2<Float>(690, 280),
            elevatedEnd: SIMD2<Float>(760, 390)
        )
        makeSmoothRamp(
            name: "Kuzey Viyadük Rampası",
            groundStart: SIMD2<Float>(210, -165),
            mid1: SIMD2<Float>(300, -320),
            mid2: SIMD2<Float>(390, -450),
            elevatedEnd: SIMD2<Float>(520, -540)
        )
        makeSmoothRamp(
            name: "Batı Viyadük Rampası",
            groundStart: SIMD2<Float>(-1280, -40),
            mid1: SIMD2<Float>(-1170, -55),
            mid2: SIMD2<Float>(-1060, -60),
            elevatedEnd: SIMD2<Float>(-960, -60)
        )
        makeSmoothRamp(
            name: "Güney Viyadük Rampası",
            groundStart: SIMD2<Float>(-580, 440),
            mid1: SIMD2<Float>(-490, 590),
            mid2: SIMD2<Float>(-390, 720),
            elevatedEnd: SIMD2<Float>(-280, 820)
        )
    }

    private static func appendDistrictAndHillRoads(into builtSplines: inout [RoadSpline], nextID: inout Int) {
        // 7. Eski Tuğla Mahallesi (Angled Old Brick Mafia Quarter & Alleys)
        appendSpline(
            into: &builtSplines, nextID: &nextID,
            name: "Eski Tuğla Caddesi",
            kind: .urbanAvenue,
            controlPoints: [
                SIMD3<Float>(-2250, 0, -420),
                SIMD3<Float>(-1740, 0, -210),
                SIMD3<Float>(-1260, 0, -35),
                SIMD3<Float>(-740, 0, 160),
                SIMD3<Float>(-360, 0, 290)
            ],
            roadWidth: 11.5,
            sidewalkWidth: 3.4,
            laneCount: 2,
            speedLimitMS: 14.0,
            stepMeters: 9.0
        )

        appendSpline(
            into: &builtSplines, nextID: &nextID,
            name: "Kızıl Avlu Sokağı",
            kind: .mafiaAlley,
            controlPoints: [
                SIMD3<Float>(-1680, 0, 760),
                SIMD3<Float>(-1440, 0, 420),
                SIMD3<Float>(-1180, 0, 120),
                SIMD3<Float>(-980, 0, -260),
                SIMD3<Float>(-820, 0, -680)
            ],
            roadWidth: 8.6,
            sidewalkWidth: 2.8,
            laneCount: 2,
            speedLimitMS: 12.0,
            stepMeters: 8.5
        )

        appendSpline(
            into: &builtSplines, nextID: &nextID,
            name: "Rıhtım Arka Sokağı",
            kind: .mafiaAlley,
            controlPoints: [
                SIMD3<Float>(-2080, 0, 320),
                SIMD3<Float>(-1840, 0, 560),
                SIMD3<Float>(-1560, 0, 820),
                SIMD3<Float>(-1240, 0, 1080),
                SIMD3<Float>(-860, 0, 1340),
                SIMD3<Float>(-420, 0, 1520)
            ],
            roadWidth: 9.2,
            sidewalkWidth: 2.8,
            laneCount: 2,
            speedLimitMS: 13.0,
            stepMeters: 9.5
        )

        appendSpline(
            into: &builtSplines, nextID: &nextID,
            name: "Finans Kulesi Kavşağı Yolu",
            kind: .urbanAvenue,
            controlPoints: [
                SIMD3<Float>(-440, 0, -400),
                SIMD3<Float>(-120, 0, -520),
                SIMD3<Float>(280, 0, -480),
                SIMD3<Float>(520, 0, -390),
                SIMD3<Float>(690, 0, -120),
                SIMD3<Float>(660, 0, 260),
                SIMD3<Float>(520, 0, 515)
            ],
            roadWidth: 12.0,
            sidewalkWidth: 3.6,
            laneCount: 2,
            speedLimitMS: 15.0,
            stepMeters: 9.5
        )

        appendSpline(
            into: &builtSplines, nextID: &nextID,
            name: "Gümrük Meydanı Caddesi",
            kind: .urbanAvenue,
            controlPoints: [
                SIMD3<Float>(-620, 0, 480),
                SIMD3<Float>(-260, 0, 580),
                SIMD3<Float>(160, 0, 560),
                SIMD3<Float>(520, 0, 515),
                SIMD3<Float>(960, 0, 380),
                SIMD3<Float>(1280, 0, 120)
            ],
            roadWidth: 12.0,
            sidewalkWidth: 3.4,
            laneCount: 2,
            speedLimitMS: 16.0,
            stepMeters: 9.5
        )

        // 8. Kuzeybatı Tepe Seyir Yolu (Winding Hillside Switchbacks to +32m)
        let switchbackPts: [SIMD3<Float>] = [
            SIMD3<Float>(-1220, 0, -1020),
            SIMD3<Float>(-1560, 0, -1120),
            SIMD3<Float>(-1860, 0, -1260),
            SIMD3<Float>(-1620, 0, -1520),
            SIMD3<Float>(-1340, 0, -1720),
            SIMD3<Float>(-1680, 0, -1960),
            SIMD3<Float>(-2140, 0, -2080),
            SIMD3<Float>(-2560, 0, -2340),
            SIMD3<Float>(-2880, 0, -1960),
            SIMD3<Float>(-3120, 0, -1480),
            SIMD3<Float>(-2780, 0, -960),
            SIMD3<Float>(-2250, 0, -420)
        ]
        appendSpline(
            into: &builtSplines, nextID: &nextID,
            name: "Kuzeybatı Tepe Seyir Yolu",
            kind: .hillsideSwitchback,
            controlPoints: switchbackPts,
            roadWidth: 10.5,
            sidewalkWidth: 2.0,
            curbHeight: 0.14,
            laneCount: 2,
            speedLimitMS: 16.0,
            hasGuardrails: true,
            hasRetainingWall: true,
            stepMeters: 9.0
        )

        appendSpline(
            into: &builtSplines, nextID: &nextID,
            name: "Tepe Sırtı Bağlantı Yolu",
            kind: .hillsideSwitchback,
            controlPoints: [
                SIMD3<Float>(-2140, 0, -2080),
                SIMD3<Float>(-1740, 0, -2640),
                SIMD3<Float>(-1120, 0, -2960),
                SIMD3<Float>(-380, 0, -2680),
                SIMD3<Float>(340, 0, -2140),
                SIMD3<Float>(980, 0, -1560),
                SIMD3<Float>(1520, 0, -1120)
            ],
            roadWidth: 11.0,
            sidewalkWidth: 2.2,
            laneCount: 2,
            speedLimitMS: 18.0,
            hasGuardrails: true,
            hasRetainingWall: true,
            stepMeters: 11.0
        )

        // 9. Outer Metropolis Ring (10,000m x 10,000m)
        appendSpline(
            into: &builtSplines, nextID: &nextID,
            name: "Büyük Çevre Otoyolu",
            kind: .coastalBoulevard,
            controlPoints: [
                SIMD3<Float>(-3850, 0, -2800),
                SIMD3<Float>(-3980, 0, -600),
                SIMD3<Float>(-3620, 0, 1520),
                SIMD3<Float>(-2120, 0, 3260),
                SIMD3<Float>(-240, 0, 3780),
                SIMD3<Float>(1920, 0, 3640),
                SIMD3<Float>(3680, 0, 2740),
                SIMD3<Float>(4120, 0, 740),
                SIMD3<Float>(3640, 0, -1620),
                SIMD3<Float>(2140, 0, -3460),
                SIMD3<Float>(-260, 0, -3920),
                SIMD3<Float>(-2480, 0, -3640)
            ],
            closed: true,
            roadWidth: 15.0,
            sidewalkWidth: 2.5,
            laneCount: 4,
            speedLimitMS: 28.0,
            hasGuardrails: true,
            stepMeters: 18.0
        )
    }

    private static func buildHarborDocks() -> [DockPierSpec] {
        var builtDocks: [DockPierSpec] = []
        let dockUList: [(u: Float, side: Float, crane: Bool, containers: Int)] = [
            (-1100, -1, true, 3),
            (-520, -1, false, 2),
            (460, -1, true, 3),
            (1080, -1, true, 4),
            (-760, 1, true, 4),
            (320, 1, true, 4),
            (920, 1, true, 3),
            (1540, 1, false, 2)
        ]
        for entry in dockUList {
            let vCenter = riverCenterV(u: entry.u)
            let halfW = riverHalfWidth(u: entry.u)
            let vEdge = vCenter + entry.side * (halfW - 6.0)
            let edgeXZ = uvToXZ(u: entry.u, v: vEdge)
            let towardWaterXZ = simd_normalize(uvToXZ(u: entry.u, v: vCenter) - edgeXZ)
            builtDocks.append(
                DockPierSpec(
                    center: SIMD3<Float>(edgeXZ.x, quayElevationY, edgeXZ.y),
                    forward: towardWaterXZ,
                    length: 56.0,
                    width: 24.0,
                    hasCrane: entry.crane,
                    containerRows: entry.containers
                )
            )
        }
        return builtDocks
    }

    private struct BuiltSpatialIndices {
        let spatialGrid: [ChunkCoord: [RoadSegmentRef]]
        let chunkRoadMap: [ChunkCoord: [Int]]
        let chunkDockMap: [ChunkCoord: [Int]]
        let minimapSplines: [[SIMD2<Float>]]
        let riverCenterline: [SIMD2<Float>]
        let riverHalfWidths: [Float]
    }

    private static func buildSpatialIndices(
        splines: [RoadSpline],
        docks: [DockPierSpec],
        cellSize: Float
    ) -> BuiltSpatialIndices {
        var grid: [ChunkCoord: [RoadSegmentRef]] = [:]
        var cRoads: [ChunkCoord: Set<Int>] = [:]
        var miniLines: [[SIMD2<Float>]] = []
        let cSize = chunkSize

        for (sIdx, spline) in splines.enumerated() {
            var simplified: [SIMD2<Float>] = []
            let strideStep = max(1, spline.samples.count / 90)
            for i in stride(from: 0, to: spline.samples.count, by: strideStep) {
                let p = spline.samples[i].position
                simplified.append(SIMD2<Float>(p.x, p.z))
            }
            if let last = spline.samples.last?.position {
                simplified.append(SIMD2<Float>(last.x, last.z))
            }
            if spline.isClosedLoop, let first = spline.samples.first?.position {
                simplified.append(SIMD2<Float>(first.x, first.z))
            }
            miniLines.append(simplified)

            let minCX = Int(floor(spline.boundsMin.x / cSize))
            let maxCX = Int(floor(spline.boundsMax.x / cSize))
            let minCZ = Int(floor(spline.boundsMin.y / cSize))
            let maxCZ = Int(floor(spline.boundsMax.y / cSize))
            for cx in minCX...maxCX {
                for cz in minCZ...maxCZ {
                    cRoads[ChunkCoord(x: cx, z: cz), default: []].insert(sIdx)
                }
            }

            let segCount = spline.samples.count - 1
            for i in 0..<segCount {
                let a = spline.samples[i].position
                let b = spline.samples[i + 1].position
                let margin = spline.samples[i].roadHalfWidth + spline.samples[i].sidewalkWidth + 14.0
                let x0 = Int(floor((min(a.x, b.x) - margin) / cellSize))
                let x1 = Int(floor((max(a.x, b.x) + margin) / cellSize))
                let z0 = Int(floor((min(a.z, b.z) - margin) / cellSize))
                let z1 = Int(floor((max(a.z, b.z) + margin) / cellSize))
                for gx in x0...x1 {
                    for gz in z0...z1 {
                        grid[ChunkCoord(x: gx, z: gz), default: []].append(
                            RoadSegmentRef(splineIndex: sIdx, sampleIndex: i)
                        )
                    }
                }
            }
        }

        var cDocks: [ChunkCoord: [Int]] = [:]
        for (dIdx, dock) in docks.enumerated() {
            let cx = Int(floor(dock.center.x / cSize))
            let cz = Int(floor(dock.center.z / cSize))
            for dx in -1...1 {
                for dz in -1...1 {
                    cDocks[ChunkCoord(x: cx + dx, z: cz + dz), default: []].append(dIdx)
                }
            }
        }

        var riverPts: [SIMD2<Float>] = []
        var riverWidths: [Float] = []
        for u in stride(from: -4800.0, through: 4800.0, by: 160.0) {
            let uf = Float(u)
            let v = riverCenterV(u: uf)
            riverPts.append(uvToXZ(u: uf, v: v))
            riverWidths.append(riverHalfWidth(u: uf))
        }

        return BuiltSpatialIndices(
            spatialGrid: grid,
            chunkRoadMap: cRoads.mapValues { Array($0).sorted() },
            chunkDockMap: cDocks,
            minimapSplines: miniLines,
            riverCenterline: riverPts,
            riverHalfWidths: riverWidths
        )
    }

    // MARK: - River / Harbor Channel Analytical Geometry

    @inline(__always)
    static func xzToUV(x: Float, z: Float) -> SIMD2<Float> {
        let invSqrt2: Float = 0.70710678
        return SIMD2<Float>((x - z) * invSqrt2, (x + z) * invSqrt2)
    }

    @inline(__always)
    static func uvToXZ(u: Float, v: Float) -> SIMD2<Float> {
        let invSqrt2: Float = 0.70710678
        return SIMD2<Float>((u + v) * invSqrt2, (v - u) * invSqrt2)
    }

    @inline(__always)
    static func riverCenterV(u: Float) -> Float {
        let waveA: Float = 290.0 * sin(u * 0.00085)
        let waveB: Float = 140.0 * cos(u * 0.0019 - 0.45)
        return 1720.0 + waveA + waveB
    }

    @inline(__always)
    static func riverHalfWidth(u: Float) -> Float {
        let ratio: Float = (u - 300.0) / 1100.0
        let harborBasin: Float = exp(-(ratio * ratio)) * 55.0
        let ripple: Float = 18.0 * sin(u * 0.0014)
        return 125.0 + harborBasin + ripple
    }

    /// Signed distance to river/harbor shoreline: negative inside water, positive on land.
    @inline(__always)
    static func riverSignedDistance(x: Float, z: Float) -> Float {
        let uv = xzToUV(x: x, z: z)
        let centerV = riverCenterV(u: uv.x)
        let halfW = riverHalfWidth(u: uv.x)
        let distFromChannel = abs(uv.y - centerV) - halfW
        // Outer open bay in far southeast
        let distFromBay = 4250.0 - uv.y
        return min(distFromChannel, distFromBay)
    }

    // MARK: - Continuous Terrain Heightfield

    /// Deterministic continuous heightfield across the 10,000m x 10,000m metropolis.
    static func baseTerrainHeight(x: Float, z: Float) -> Float {
        let riverD = riverSignedDistance(x: x, z: z)

        // Urban base elevation (slightly above harbor quay)
        let urbanA: Float = 0.65 * sin(x * 0.0011) * cos(z * 0.0011)
        let urbanB: Float = 0.35 * cos((x - z) * 0.0017)
        let gentleUrban: Float = urbanA + urbanB
        var height: Float = 1.25 + gentleUrban * 0.5

        // Keep Downtown Roundabout & core flat and grounded around Y = 1.2m
        let distFromCenter = hypot(x, z)
        let downtownFlat: Float = 1.0 - smoothstep(140.0, 680.0, distFromCenter)
        height = lerpf(height, 1.2, downtownFlat)

        // Northwest Hillside rising cleanly to +32.0m at Kuzeybatı Tepe Seyir Yolu
        let hillDx: Float = x - overlookCenter.x
        let hillDz: Float = z - overlookCenter.y
        let hillDist: Float = hypot(hillDx, hillDz)
        let hillRatio: Float = hillDist / 1380.0
        let mainPeak: Float = exp(-(hillRatio * hillRatio)) * 31.2

        // Secondary NW coastal ridges
        let nwMask: Float = smoothstep(-500.0, -1700.0, x) * smoothstep(-450.0, -1650.0, z)
        let ridgeA: Float = sin(x * 0.0016 + 0.8) * cos(z * 0.0014 - 0.3) * 6.5
        let ridgeB: Float = sin((x + z) * 0.0009) * 4.5
        let ridgeUndulation: Float = (ridgeA + ridgeB + 9.5) * nwMask

        // Smooth overlook plateau right around the viewing terrace
        let overlookPlateau: Float = 1.0 - smoothstep(55.0, 185.0, hillDist)
        let rawHill: Float = mainPeak + max(0.0, ridgeUndulation) * 0.42
        height += lerpf(rawHill, 30.8, overlookPlateau)

        // Harbor channel & seawall carving
        if riverD < 14.0 {
            let quayBlend = smoothstep(14.0, 4.0, riverD)
            height = lerpf(height, quayElevationY, quayBlend)
            if riverD < 2.0 {
                // Sharp concrete seawall drop into deep harbor water (-5.6m riverbed)
                let wallT = smoothstep(2.0, -6.5, riverD)
                height = lerpf(height, -5.6, wallT)
            }
        }

        return height
    }

    // MARK: - Surface & Road Queries

    func roadIndices(in chunk: ChunkCoord) -> [Int] {
        chunkRoadMap[chunk] ?? []
    }

    func dockIndices(in chunk: ChunkCoord) -> [Int] {
        chunkDockMap[chunk] ?? []
    }

    struct RoadQueryResult: Sendable {
        let distanceToEdge: Float       // < 0 if inside roadway+sidewalk footprint
        let distanceToCenterline: Float
        let nearestPoint: SIMD3<Float>
        let splineIndex: Int
        let sampleIndex: Int
        let isElevatedOrBridge: Bool
    }

    /// Queries the closest road segment near (x, z) using the 200m spatial hash grid.
    func nearestRoad(x: Float, z: Float, includeElevated: Bool = false) -> RoadQueryResult? {
        let gx = Int(floor(x / spatialCellSize))
        let gz = Int(floor(z / spatialCellSize))
        guard let refs = spatialGrid[ChunkCoord(x: gx, z: gz)], !refs.isEmpty else {
            return nil
        }

        let p = SIMD2<Float>(x, z)
        var bestDistSq: Float = Float.greatestFiniteMagnitude
        var bestResult: RoadQueryResult?

        for ref in refs {
            let spline = splines[ref.splineIndex]
            if !includeElevated && (spline.isElevated || spline.isBridge) {
                continue
            }
            let sA = spline.samples[ref.sampleIndex]
            let sB = spline.samples[ref.sampleIndex + 1]
            let a = SIMD2<Float>(sA.position.x, sA.position.z)
            let b = SIMD2<Float>(sB.position.x, sB.position.z)
            let ab = b - a
            let lenSq = max(0.0001, simd_length_squared(ab))
            let t = clampf(simd_dot(p - a, ab) / lenSq, 0, 1)
            let closest2D = a + ab * t
            let dSq = simd_length_squared(p - closest2D)
            if dSq < bestDistSq {
                bestDistSq = dSq
                let dist = sqrt(dSq)
                let y = lerpf(sA.position.y, sB.position.y, t)
                let halfTotal = sA.roadHalfWidth + sA.sidewalkWidth
                bestResult = RoadQueryResult(
                    distanceToEdge: dist - halfTotal,
                    distanceToCenterline: dist,
                    nearestPoint: SIMD3<Float>(closest2D.x, y, closest2D.y),
                    splineIndex: ref.splineIndex,
                    sampleIndex: ref.sampleIndex,
                    isElevatedOrBridge: spline.isElevated || spline.isBridge
                )
            }
        }
        return bestResult
    }

    /// Returns true if (x, z) falls inside the asphalt roadway of a DIFFERENT surface spline (prevents curbs/sidewalks cutting across intersections & roundabout entries!).
    func isPointInsideOtherRoadway(x: Float, z: Float, excludingSpline: Int) -> Bool {
        let gx = Int(floor(x / spatialCellSize))
        let gz = Int(floor(z / spatialCellSize))
        guard let refs = spatialGrid[ChunkCoord(x: gx, z: gz)], !refs.isEmpty else {
            return false
        }
        let p = SIMD2<Float>(x, z)
        for ref in refs where ref.splineIndex != excludingSpline {
            let spline = splines[ref.splineIndex]
            if spline.isElevated || spline.isBridge { continue }
            let sA = spline.samples[ref.sampleIndex]
            let sB = spline.samples[ref.sampleIndex + 1]
            let a = SIMD2<Float>(sA.position.x, sA.position.z)
            let b = SIMD2<Float>(sB.position.x, sB.position.z)
            let ab = b - a
            let lenSq = max(0.0001, simd_length_squared(ab))
            let t = clampf(simd_dot(p - a, ab) / lenSq, 0, 1)
            let closest2D = a + ab * t
            let d = simd_distance(p, closest2D)
            if d < sA.roadHalfWidth + 0.65 {
                return true
            }
        }
        return false
    }

    /// Terrain height depressed cleanly well beyond surface road corridors (11.5m margin) so coarse terrain triangles NEVER bridge above asphalt!
    func gradedTerrainHeight(x: Float, z: Float) -> Float {
        let baseH = CityWorldData.baseTerrainHeight(x: x, z: z)
        guard let road = nearestRoad(x: x, z: z, includeElevated: false) else {
            return baseH
        }
        if road.distanceToEdge <= 11.5 {
            return road.nearestPoint.y - 0.52
        } else if road.distanceToEdge < 28.0 {
            let blend = smoothstep(11.5, 28.0, road.distanceToEdge)
            return lerpf(road.nearestPoint.y - 0.46, baseH, blend)
        }
        return baseH
    }

    /// Analytical fallback surface height (roads + bridges + elevated decks if close in height).
    func fallbackDrivableHeight(at pos: SIMD3<Float>) -> Float {
        let terrainY = gradedTerrainHeight(x: pos.x, z: pos.z)
        var bestY = terrainY
        if let surf = nearestRoad(x: pos.x, z: pos.z, includeElevated: false),
           surf.distanceToEdge <= 1.5 {
            bestY = max(bestY, surf.nearestPoint.y + 0.12)
        }
        if let anyRoad = nearestRoad(x: pos.x, z: pos.z, includeElevated: true),
           anyRoad.isElevatedOrBridge,
           anyRoad.distanceToEdge <= 0.5,
           abs(pos.y - anyRoad.nearestPoint.y) < 4.5 {
            bestY = anyRoad.nearestPoint.y + 0.12
        }
        return max(bestY, CityWorldData.waterLevelY - 0.5)
    }

    /// Checks whether a building footprint centered at (x, z) with given radius is safe from roads, water, and plazas.
    func isBuildableSpot(x: Float, z: Float, footprintRadius: Float) -> Bool {
        // Keep away from water & seawall promenade
        let riverD = CityWorldData.riverSignedDistance(x: x, z: z)
        if riverD < footprintRadius + 22.0 { return false }

        // Keep Downtown Monument Plaza clear
        if hypot(x - Self.roundaboutCenter.x, z - Self.roundaboutCenter.y) < Self.roundaboutRadius + 20.0 + footprintRadius {
            return false
        }

        // Keep Overlook Terrace clear
        if hypot(x - Self.overlookCenter.x, z - Self.overlookCenter.y) < 36.0 + footprintRadius {
            return false
        }

        // Keep clear of surface roads AND elevated viaduct piers/ramps while letting storefronts hug avenues
        if let r = nearestRoad(x: x, z: z, includeElevated: true) {
            if r.distanceToEdge < footprintRadius + 2.2 {
                return false
            }
        }
        return true
    }

    /// Returns the Turkish district classification for any 2D position across Lost Harbor.
    func district(at pos: SIMD2<Float>) -> DistrictType {
        let riverD = CityWorldData.riverSignedDistance(x: pos.x, z: pos.y)
        let uv = CityWorldData.xzToUV(x: pos.x, z: pos.y)
        let riverCenter = CityWorldData.riverCenterV(u: uv.x)

        // Coastal highway strip hugging the western shore
        if riverD >= 0 && riverD < 95 && uv.y < riverCenter {
            return .coastalHighway
        }
        // Harbor & Shipyard along the channel and east piers
        if riverD < 260 && pos.x > 400 {
            return .harborShipyard
        }
        // Heavy Industrial on the SE peninsula across the channel
        if uv.y > riverCenter + 120 {
            return pos.y > 1100 ? .heavyIndustrial : .harborShipyard
        }
        // Northwest Hillside Switchbacks
        if pos.x < -820 && pos.y < -820 {
            return .northwestHills
        }
        // Downtown Financial Core around Grand Ave & Roundabout
        if hypot(pos.x - 100, pos.y + 40) < 920 {
            return .downtown
        }
        // Old Brick Mafia Quarter west & southwest of Downtown
        if pos.x < -300 && pos.y > -950 && pos.y < 1650 {
            return .oldBrickMafia
        }
        // Industrial south
        if pos.y >= 1500 {
            return .heavyIndustrial
        }
        return .coastalHighway
    }

    // MARK: - Catmull-Rom Spline Sampler

    private static func sampleCatmullRom(
        controlPoints: [SIMD3<Float>],
        closed: Bool,
        roadHalfWidth: Float,
        sidewalkWidth: Float,
        curbHeight: Float,
        stepMeters: Float,
        useExplicitY: Bool
    ) -> [RoadSample] {
        guard controlPoints.count >= 2 else { return [] }

        var rawPts: [SIMD3<Float>] = []
        let n = controlPoints.count
        let segmentCount = closed ? n : (n - 1)

        func pt(_ i: Int) -> SIMD3<Float> {
            if closed {
                return controlPoints[((i % n) + n) % n]
            } else {
                return controlPoints[max(0, min(n - 1, i))]
            }
        }

        for i in 0..<segmentCount {
            let p0 = pt(i - 1)
            let p1 = pt(i)
            let p2 = pt(i + 1)
            let p3 = pt(i + 2)
            let approxLen = simd_distance(SIMD2<Float>(p1.x, p1.z), SIMD2<Float>(p2.x, p2.z))
            let subSteps = max(2, Int(ceil(approxLen / stepMeters)))
            for s in 0..<subSteps {
                let t = Float(s) / Float(subSteps)
                let t2 = t * t
                let t3 = t2 * t
                let c0: SIMD3<Float> = p1 * 2.0
                let c1: SIMD3<Float> = (p2 - p0) * t
                let c2a: SIMD3<Float> = p0 * 2.0 - p1 * 5.0
                let c2b: SIMD3<Float> = p2 * 4.0 - p3
                let c2: SIMD3<Float> = (c2a + c2b) * t2
                let c3a: SIMD3<Float> = p1 * 3.0 - p0
                let c3b: SIMD3<Float> = p3 - p2 * 3.0
                let c3: SIMD3<Float> = (c3a + c3b) * t3
                let sum01: SIMD3<Float> = c0 + c1
                let sum23: SIMD3<Float> = c2 + c3
                let pos: SIMD3<Float> = (sum01 + sum23) * 0.5
                let y = useExplicitY ? pos.y : baseTerrainHeight(x: pos.x, z: pos.z)
                rawPts.append(SIMD3<Float>(pos.x, y, pos.z))
            }
        }
        if closed, let first = rawPts.first {
            rawPts.append(first)
        } else if let last = controlPoints.last {
            let y = useExplicitY ? last.y : baseTerrainHeight(x: last.x, z: last.z)
            rawPts.append(SIMD3<Float>(last.x, y, last.z))
        }

        // Smooth elevation slightly on hillside roads so grades are realistic & driveable
        if !useExplicitY && rawPts.count > 4 {
            var smoothedY = rawPts.map(\.y)
            for _ in 0..<3 {
                var nextY = smoothedY
                for i in 1..<(rawPts.count - 1) {
                    let prevTerm: Float = smoothedY[i - 1] * 0.25
                    let currTerm: Float = smoothedY[i] * 0.5
                    let nextTerm: Float = smoothedY[i + 1] * 0.25
                    nextY[i] = prevTerm + currTerm + nextTerm
                }
                smoothedY = nextY
            }
            for i in 0..<rawPts.count {
                rawPts[i].y = max(quayElevationY, smoothedY[i])
            }
        }

        var samples: [RoadSample] = []
        samples.reserveCapacity(rawPts.count)
        var accumDist: Float = 0

        for i in 0..<rawPts.count {
            if i > 0 {
                accumDist += simd_distance(rawPts[i - 1], rawPts[i])
            }
            let prev = rawPts[max(0, i - 1)]
            let next = rawPts[min(rawPts.count - 1, i + 1)]
            let rawTan = next - prev
            let tangent = simd_length_squared(rawTan) > 1e-6 ? simd_normalize(rawTan) : SIMD3<Float>(0, 0, 1)
            let flatRaw = SIMD3<Float>(tangent.x, 0, tangent.z)
            let flatTan = simd_length_squared(flatRaw) > 1e-6 ? simd_normalize(flatRaw) : SIMD3<Float>(0, 0, 1)
            // Right-handed: cross(forward, up) -> right when forward = +Z, up = +Y -> (-1, 0, 0)
            let right = simd_normalize(simd_cross(flatTan, SIMD3<Float>(0, 1, 0)))

            samples.append(
                RoadSample(
                    position: rawPts[i],
                    tangent: tangent,
                    right: right,
                    distanceAlong: accumDist,
                    roadHalfWidth: roadHalfWidth,
                    sidewalkWidth: sidewalkWidth,
                    curbHeight: curbHeight
                )
            )
        }

        return samples
    }
}
