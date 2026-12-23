import Foundation
import RealityKit
import AVFoundation
import UIKit
import os
import simd

// MARK: - Wheel Slot & Live Suspension State

enum WheelCorner: Int, CaseIterable, Sendable {
    case frontLeft = 0
    case frontRight = 1
    case rearLeft = 2
    case rearRight = 3

    var isFront: Bool { self == .frontLeft || self == .frontRight }
    var isLeft: Bool { self == .frontLeft || self == .rearLeft }
}

@MainActor
final class VehicleWheelState {
    let corner: WheelCorner
    let attachmentLocal: SIMD3<Float>
    let radius: Float
    let restLength: Float
    let isDriven: Bool

    var visualEntity: Entity
    var isExternalUSDZWheel: Bool = false
    var baseVisualPosition: SIMD3<Float>
    var baseVisualOrientation: simd_quatf

    var previousCompression: Float = 0.0
    var currentCompression: Float = 0.0
    var spinAngle: Float = 0.0
    var steerAngle: Float = 0.0
    var isGrounded: Bool = false
    var lateralSlip: Float = 0.0
    var normalLoad: Float = 0.0
    var contactPointWorld: SIMD3<Float> = .zero

    init(
        corner: WheelCorner,
        attachmentLocal: SIMD3<Float>,
        radius: Float,
        restLength: Float,
        isDriven: Bool,
        visualEntity: Entity
    ) {
        self.corner = corner
        self.attachmentLocal = attachmentLocal
        self.radius = radius
        self.restLength = restLength
        self.isDriven = isDriven
        self.visualEntity = visualEntity
        self.baseVisualPosition = visualEntity.position
        self.baseVisualOrientation = visualEntity.orientation
    }
}

// MARK: - Vehicle Control Input Frame

struct VehicleDriveCommand: Sendable {
    var throttle: Float = 0       // 0...1
    var brakeReverse: Float = 0   // 0...1
    var steer: Float = 0          // -1 (left) ... +1 (right)
    var handbrake: Bool = false
}

// MARK: - Live Vehicle Entity Controller

@MainActor
final class VehicleActor: Identifiable {
    let id: Int
    let vehicleClass: VehicleClass
    let paintRGB: SIMD3<Float>

    /// Dynamic RealityKit physics rigid body conforming to HasPhysics & HasCollision.
    let chassis: PhysicsRigidEntity
    /// Visual container child (swappable between multi-part procedural mesh and normalized .usdz).
    let visualContainer = Entity()
    /// Fallback procedural wheel container (hidden when a loaded .usdz supplies its own wheel children).
    let proceduralWheelsRoot = Entity()

    var wheels: [VehicleWheelState] = []

    // Emissive lights & police lightbar
    var headlightMeshes: [ModelEntity] = []
    var taillightMeshes: [ModelEntity] = []
    var headlightBeamEntity: Entity?
    var policeRedBar: ModelEntity?
    var policeBlueBar: ModelEntity?
    var policeStrobeLight: Entity?

    // Collision / Damage Smoke & Sparks
    var health: Float = 1.0
    var smokePuffs: [ModelEntity] = []
    var smokeTimer: Float = 0

    // Telemetry
    var speedMS: Float = 0
    var forwardSpeedMS: Float = 0
    var rpm: Float = 850
    var currentGear: Int = 1 // -1 = R, 0 = N, 1...5 = D
    var gearShiftCooldown: Float = 0
    var smoothedSteer: Float = 0
    var tireSlipIntensity: Float = 0

    // State Flags
    var isPlayerControlled: Bool = false
    var hasAIDriver: Bool = false
    var isParked: Bool = false
    var isPolicePursuing: Bool = false
    var sirenActive: Bool = false
    var headlightsOn: Bool = false
    var brakeLightsLit: Bool = false
    var carjackGraceTimer: Float = 0

    // AI spline tracking (used by CharacterAndAISystem)
    var aiSplineIndex: Int = 0
    var aiSampleIndex: Int = 0
    var aiDirection: Int = 1
    var aiLaneSign: Float = 1.0
    var aiTargetSpeedMS: Float = 13.0
    var aiStuckTimer: Float = 0

    private var policeStrobeTimer: Float = 0
    private var lastBrakeLightState: Bool = false

    init(
        id: Int,
        vehicleClass: VehicleClass,
        paintRGB: SIMD3<Float>? = nil,
        spawnPosition: SIMD3<Float>,
        spawnYaw: Float,
        normalizedAsset: NormalizedAsset? = nil
    ) {
        self.id = id
        self.vehicleClass = vehicleClass
        self.paintRGB = paintRGB ?? vehicleClass.defaultPaintColor

        self.chassis = PhysicsRigidEntity()
        chassis.name = "Vehicle_\(id)_\(vehicleClass.rawValue)"
        chassis.position = spawnPosition
        chassis.orientation = simd_quatf(angle: spawnYaw, axis: [0, 1, 0])

        visualContainer.name = "VehicleVisuals"
        proceduralWheelsRoot.name = "ProceduralWheels"
        chassis.addChild(visualContainer)
        chassis.addChild(proceduralWheelsRoot)

        setupPhysicsBody()
        setupWheels()
        buildProceduralBody()
        setupDamageSmokePool()

        if let asset = normalizedAsset {
            applyNormalizedUSDZ(asset)
        }
    }

    private var currentPhysicsMode: PhysicsBodyMode = .dynamic

    func setPhysicsMode(_ mode: PhysicsBodyMode) {
        guard mode != currentPhysicsMode else { return }
        currentPhysicsMode = mode
        if var pb = chassis.components[PhysicsBodyComponent.self] {
            pb.mode = mode
            chassis.components.set(pb)
        }
    }

    private func setupPhysicsBody() {
        let w = vehicleClass.targetWidth
        let h = vehicleClass.targetHeight
        let l = vehicleClass.targetLength
        let mass = vehicleClass.massKg

        // Raised & beveled-clearance lower hull box with ultra-low friction so bumpers NEVER snag curbs, intersections, or bridge seams
        let lowerHull = ShapeResource.generateBox(width: w * 0.86, height: h * 0.34, depth: l * 0.80)
            .offsetBy(translation: SIMD3<Float>(0, h * 0.54, 0))
        let cabinShape = ShapeResource.generateBox(width: w * 0.76, height: h * 0.32, depth: l * 0.44)
            .offsetBy(translation: SIMD3<Float>(0, h * 0.82, -l * 0.04))

        chassis.components.set(CollisionComponent(
            shapes: [lowerHull, cabinShape],
            mode: .default,
            filter: CollisionFilter(
                group: GameCollisionGroup.vehicle,
                mask: GameCollisionGroup.vehicleCollisionMask
            )
        ))

        // Realistic automotive inertia tensor (balanced for responsive GTA IV / Mafia turn-in)
        let ix = (mass / 12.0) * (h * h + l * l) * 1.18
        let iy = (mass / 12.0) * (w * w + l * l) * 1.02
        let iz = (mass / 12.0) * (w * w + h * h) * 1.18

        // Lowered center of mass yields grounded planted handling with natural body roll (never flips easily)
        let massProps = PhysicsMassProperties(
            mass: mass,
            inertia: SIMD3<Float>(ix, iy, iz),
            centerOfMass: (position: SIMD3<Float>(0, 0.22, 0.05), orientation: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1))
        )

        var body = PhysicsBodyComponent(
            massProperties: massProps,
            material: .generate(staticFriction: 0.04, dynamicFriction: 0.04, restitution: 0.04),
            mode: .dynamic
        )
        body.linearDamping = 0.03
        body.angularDamping = 0.45
        body.isContinuousCollisionDetectionEnabled = true
        chassis.components.set(body)
        chassis.components.set(PhysicsMotionComponent())
    }

    private func setupWheels() {
        let halfTrack = vehicleClass.targetWidth * 0.46
        let frontAxleZ = vehicleClass.targetLength * 0.30
        let rearAxleZ = -vehicleClass.targetLength * 0.31
        let attachY: Float = 0.42
        let radius = vehicleClass.wheelRadius
        let restLen = vehicleClass.suspensionRestLength

        // +Z forward, +Y up -> +X is driver's LEFT, -X is passenger's RIGHT
        let defs: [(WheelCorner, SIMD3<Float>, Bool)] = [
            (.frontLeft,  SIMD3<Float>( halfTrack, attachY, frontAxleZ), vehicleClass.isAllWheelDrive),
            (.frontRight, SIMD3<Float>(-halfTrack, attachY, frontAxleZ), vehicleClass.isAllWheelDrive),
            (.rearLeft,   SIMD3<Float>( halfTrack, attachY, rearAxleZ),  true),
            (.rearRight,  SIMD3<Float>(-halfTrack, attachY, rearAxleZ),  true)
        ]

        let tireMat = MaterialCatalog.makeRubberTire()
        let rimMat = MaterialCatalog.makeAlloyRim()
        let tireMesh = MeshResource.generateCylinder(height: 0.26, radius: radius)
        let rimMesh = MeshResource.generateCylinder(height: 0.275, radius: radius * 0.62)

        wheels.removeAll()
        for (corner, attach, driven) in defs {
            let wheelPivot = Entity()
            wheelPivot.name = "WheelPivot_\(corner.rawValue)"
            wheelPivot.position = SIMD3<Float>(attach.x, attach.y - restLen * 0.6, attach.z)

            let tireEntity = ModelEntity(mesh: tireMesh, materials: [tireMat])
            tireEntity.orientation = simd_quatf(angle: Float.pi * 0.5, axis: [0, 0, 1])
            let rimEntity = ModelEntity(mesh: rimMesh, materials: [rimMat])
            rimEntity.orientation = simd_quatf(angle: Float.pi * 0.5, axis: [0, 0, 1])
            // Spoke bar so wheel rotation is visibly crisp
            let spoke = ModelEntity(
                mesh: MeshResource.generateBox(width: 0.285, height: radius * 1.15, depth: 0.06),
                materials: [rimMat]
            )
            wheelPivot.addChild(tireEntity)
            wheelPivot.addChild(rimEntity)
            wheelPivot.addChild(spoke)
            proceduralWheelsRoot.addChild(wheelPivot)

            wheels.append(VehicleWheelState(
                corner: corner,
                attachmentLocal: attach,
                radius: radius,
                restLength: restLen,
                isDriven: driven,
                visualEntity: wheelPivot
            ))
        }
    }

    // MARK: Multi-Part Procedural Vehicle Silhouette (Distinct per VehicleClass)

    private func buildProceduralBody() {
        visualContainer.children.removeAll()
        headlightMeshes.removeAll()
        taillightMeshes.removeAll()
        policeRedBar = nil
        policeBlueBar = nil
        policeStrobeLight = nil

        let w = vehicleClass.targetWidth
        let h = vehicleClass.targetHeight
        let l = vehicleClass.targetLength

        let bodyMat = MaterialCatalog.makeVehiclePaint(rgb: paintRGB, metallic: vehicleClass == .cityTaxi ? 0.25 : 0.62)
        let secondaryMat = MaterialCatalog.makeVehiclePaint(rgb: SIMD3<Float>(0.90, 0.91, 0.92), metallic: 0.35)
        let glassMat = MaterialCatalog.makeDarkGlass()
        let chromeMat = MaterialCatalog.makeAlloyRim()
        let trimMat = MaterialCatalog.makeRubberTire()

        let baseClearance: Float = vehicleClass == .heavySUV ? 0.36 : 0.26
        let lowerBodyH = h * (vehicleClass == .heavySUV ? 0.42 : 0.40)
        let cabinH = h * (vehicleClass == .sportsCoupe ? 0.36 : 0.44)

        // Main lower body chassis
        let lowerMesh = MeshResource.generateBox(width: w, height: lowerBodyH, depth: l, cornerRadius: 0.12)
        let lowerEntity = ModelEntity(mesh: lowerMesh, materials: [bodyMat])
        lowerEntity.position = SIMD3<Float>(0, baseClearance + lowerBodyH * 0.5, 0)
        visualContainer.addChild(lowerEntity)

        // Hood / front nose sculpture
        let noseH = lowerBodyH * 0.24
        let noseLen = l * 0.30
        let nose = ModelEntity(
            mesh: MeshResource.generateBox(width: w * 0.92, height: noseH, depth: noseLen, cornerRadius: 0.08),
            materials: [bodyMat]
        )
        nose.position = SIMD3<Float>(0, baseClearance + lowerBodyH + noseH * 0.32, l * 0.31)
        visualContainer.addChild(nose)

        // Cabin greenhouse (distinct proportions per class)
        let cabinDepth: Float
        let cabinZ: Float
        switch vehicleClass {
        case .heavySUV:
            cabinDepth = l * 0.64
            cabinZ = -l * 0.08
        case .sportsCoupe:
            cabinDepth = l * 0.44
            cabinZ = -l * 0.06
        case .muscleCoupe:
            cabinDepth = l * 0.48
            cabinZ = -l * 0.09
        default:
            cabinDepth = l * 0.52
            cabinZ = -l * 0.05
        }

        let cabinOuter = ModelEntity(
            mesh: MeshResource.generateBox(width: w * 0.85, height: cabinH, depth: cabinDepth, cornerRadius: 0.14),
            materials: [vehicleClass == .policeCruiser ? secondaryMat : bodyMat]
        )
        cabinOuter.position = SIMD3<Float>(0, baseClearance + lowerBodyH + cabinH * 0.46, cabinZ)
        visualContainer.addChild(cabinOuter)

        // Tinted wrap-around windshield & side windows
        let windowBand = ModelEntity(
            mesh: MeshResource.generateBox(width: w * 0.87, height: cabinH * 0.66, depth: cabinDepth * 0.92, cornerRadius: 0.06),
            materials: [glassMat]
        )
        windowBand.position = SIMD3<Float>(0, baseClearance + lowerBodyH + cabinH * 0.48, cabinZ)
        visualContainer.addChild(windowBand)

        // Chrome/rubber bumpers + radiator grille
        let bumperMat = (vehicleClass == .mafiaSedan || vehicleClass == .muscleCoupe) ? chromeMat : trimMat
        let frontBumper = ModelEntity(
            mesh: MeshResource.generateBox(width: w * 1.02, height: 0.22, depth: 0.18, cornerRadius: 0.04),
            materials: [bumperMat]
        )
        frontBumper.position = SIMD3<Float>(0, baseClearance + 0.12, l * 0.5 + 0.04)
        visualContainer.addChild(frontBumper)

        let rearBumper = ModelEntity(
            mesh: MeshResource.generateBox(width: w * 1.02, height: 0.22, depth: 0.18, cornerRadius: 0.04),
            materials: [bumperMat]
        )
        rearBumper.position = SIMD3<Float>(0, baseClearance + 0.12, -l * 0.5 - 0.04)
        visualContainer.addChild(rearBumper)

        let grille = ModelEntity(
            mesh: MeshResource.generateBox(width: w * 0.52, height: lowerBodyH * 0.45, depth: 0.08),
            materials: [trimMat]
        )
        grille.position = SIMD3<Float>(0, baseClearance + lowerBodyH * 0.52, l * 0.5 + 0.01)
        visualContainer.addChild(grille)

        // Class-specific signature parts
        switch vehicleClass {
        case .policeCruiser:
            // White doors side stripe
            let doorStripe = ModelEntity(
                mesh: MeshResource.generateBox(width: w * 1.01, height: lowerBodyH * 0.78, depth: l * 0.44),
                materials: [secondaryMat]
            )
            doorStripe.position = SIMD3<Float>(0, baseClearance + lowerBodyH * 0.50, -l * 0.02)
            visualContainer.addChild(doorStripe)

            // Steel front ram push-bar
            let pushBar = ModelEntity(
                mesh: MeshResource.generateBox(width: w * 0.56, height: 0.48, depth: 0.14),
                materials: [trimMat]
            )
            pushBar.position = SIMD3<Float>(0, baseClearance + 0.34, l * 0.5 + 0.12)
            visualContainer.addChild(pushBar)

            // Twin Red & Blue Lightbar on roof
            let roofY = baseClearance + lowerBodyH + cabinH * 0.94
            let barBase = ModelEntity(
                mesh: MeshResource.generateBox(width: 1.15, height: 0.09, depth: 0.24),
                materials: [trimMat]
            )
            barBase.position = SIMD3<Float>(0, roofY, cabinZ + 0.1)
            visualContainer.addChild(barBase)

            let redPod = ModelEntity(
                mesh: MeshResource.generateBox(width: 0.46, height: 0.14, depth: 0.22, cornerRadius: 0.03),
                materials: [MaterialCatalog.makeEmissive(color: .red, intensity: 0.35)]
            )
            redPod.position = SIMD3<Float>(0.30, roofY + 0.09, cabinZ + 0.1)
            visualContainer.addChild(redPod)
            policeRedBar = redPod

            let bluePod = ModelEntity(
                mesh: MeshResource.generateBox(width: 0.46, height: 0.14, depth: 0.22, cornerRadius: 0.03),
                materials: [MaterialCatalog.makeEmissive(color: .systemBlue, intensity: 0.35)]
            )
            bluePod.position = SIMD3<Float>(-0.30, roofY + 0.09, cabinZ + 0.1)
            visualContainer.addChild(bluePod)
            policeBlueBar = bluePod

            let strobe = Entity()
            strobe.position = SIMD3<Float>(0, roofY + 0.65, cabinZ + 0.1)
            strobe.components.set(PointLightComponent(color: .red, intensity: 0, attenuationRadius: 24))
            visualContainer.addChild(strobe)
            policeStrobeLight = strobe

        case .cityTaxi:
            // Illuminated yellow rooftop TAKSİ sign
            let roofY = baseClearance + lowerBodyH + cabinH * 0.95
            let sign = ModelEntity(
                mesh: MeshResource.generateBox(width: 0.58, height: 0.18, depth: 0.22, cornerRadius: 0.03),
                materials: [MaterialCatalog.makeEmissive(color: UIColor(red: 1.0, green: 0.85, blue: 0.22, alpha: 1.0), intensity: 1.8)]
            )
            sign.position = SIMD3<Float>(0, roofY + 0.08, cabinZ + 0.15)
            visualContainer.addChild(sign)

        case .sportsCoupe:
            // Rear GT Spoiler Wing
            let wingY = baseClearance + lowerBodyH + 0.28
            let wing = ModelEntity(
                mesh: MeshResource.generateBox(width: w * 0.92, height: 0.06, depth: 0.26),
                materials: [trimMat]
            )
            wing.position = SIMD3<Float>(0, wingY, -l * 0.44)
            visualContainer.addChild(wing)
            for sx: Float in [-0.48, 0.48] {
                let strut = ModelEntity(mesh: MeshResource.generateBox(width: 0.06, height: 0.26, depth: 0.18), materials: [trimMat])
                strut.position = SIMD3<Float>(sx, wingY - 0.14, -l * 0.44)
                visualContainer.addChild(strut)
            }

        case .muscleCoupe:
            // Hood supercharger scoop
            let scoop = ModelEntity(
                mesh: MeshResource.generateBox(width: 0.56, height: 0.14, depth: 0.92),
                materials: [trimMat]
            )
            scoop.position = SIMD3<Float>(0, baseClearance + lowerBodyH + noseH * 0.72, l * 0.26)
            visualContainer.addChild(scoop)

        case .heavySUV:
            // Roof expedition rails & rear spare wheel
            let roofY = baseClearance + lowerBodyH + cabinH * 0.96
            for sx: Float in [-w * 0.36, w * 0.36] {
                let rail = ModelEntity(mesh: MeshResource.generateBox(width: 0.07, height: 0.08, depth: cabinDepth * 0.86), materials: [trimMat])
                rail.position = SIMD3<Float>(sx, roofY + 0.04, cabinZ)
                visualContainer.addChild(rail)
            }
            let spare = ModelEntity(mesh: MeshResource.generateCylinder(height: 0.24, radius: 0.36), materials: [trimMat])
            spare.orientation = simd_quatf(angle: Float.pi * 0.5, axis: [1, 0, 0])
            spare.position = SIMD3<Float>(0, baseClearance + lowerBodyH * 0.65, -l * 0.5 - 0.12)
            visualContainer.addChild(spare)

        case .mafiaSedan:
            // Chrome side beltline trim along both flanks
            for sx: Float in [-1, 1] {
                let strip = ModelEntity(mesh: MeshResource.generateBox(width: 0.04, height: 0.05, depth: l * 0.90), materials: [chromeMat])
                strip.position = SIMD3<Float>(sx * (w * 0.5 + 0.01), baseClearance + lowerBodyH * 0.72, 0)
                visualContainer.addChild(strip)
            }
        }

        // Emissive Headlights (+Z front) & Taillights (-Z rear)
        let hlMat = MaterialCatalog.makeEmissive(color: UIColor(red: 1.0, green: 0.95, blue: 0.82, alpha: 1.0), intensity: 0.4)
        let tlMat = MaterialCatalog.makeEmissive(color: UIColor(red: 0.95, green: 0.10, blue: 0.08, alpha: 1.0), intensity: 0.5)
        for sx: Float in [-1, 1] {
            let hl = ModelEntity(mesh: MeshResource.generateBox(width: 0.32, height: 0.16, depth: 0.06), materials: [hlMat])
            hl.position = SIMD3<Float>(sx * (w * 0.36), baseClearance + lowerBodyH * 0.58, l * 0.5 + 0.01)
            visualContainer.addChild(hl)
            headlightMeshes.append(hl)

            let tl = ModelEntity(mesh: MeshResource.generateBox(width: 0.36, height: 0.15, depth: 0.06), materials: [tlMat])
            tl.position = SIMD3<Float>(sx * (w * 0.36), baseClearance + lowerBodyH * 0.62, -l * 0.5 - 0.01)
            visualContainer.addChild(tl)
            taillightMeshes.append(tl)
        }

        // Front SpotLight beam (enabled on player's active vehicle when headlights are switched on)
        let beam = Entity()
        beam.position = SIMD3<Float>(0, baseClearance + lowerBodyH * 0.62, l * 0.52)
        // RealityKit SpotLight points along local -Z, so rotate 180 deg around Y to point +Z forward!
        beam.orientation = simd_quatf(angle: Float.pi, axis: [0, 1, 0]) * simd_quatf(angle: -0.14, axis: [1, 0, 0])
        beam.components.set(SpotLightComponent(
            color: UIColor(red: 1.0, green: 0.95, blue: 0.82, alpha: 1.0),
            intensity: 0,
            innerAngleInDegrees: 24,
            outerAngleInDegrees: 54,
            attenuationRadius: 48
        ))
        visualContainer.addChild(beam)
        headlightBeamEntity = beam
    }

    private func setupDamageSmokePool() {
        var smokeMat = PhysicallyBasedMaterial()
        smokeMat.baseColor = .init(tint: UIColor(white: 0.16, alpha: 1.0))
        smokeMat.roughness = .init(floatLiteral: 0.95)
        smokeMat.blending = .transparent(opacity: .init(floatLiteral: 0.55))

        let sphere = MeshResource.generateSphere(radius: 0.34)
        for i in 0..<5 {
            let puff = ModelEntity(mesh: sphere, materials: [smokeMat])
            puff.name = "SmokePuff_\(i)"
            puff.isEnabled = false
            chassis.addChild(puff)
            smokePuffs.append(puff)
        }
    }

    // MARK: Hot-Swap Loaded USDZ Model & Auto-Bind Detected Wheel Entities

    func applyNormalizedUSDZ(_ asset: NormalizedAsset) {
        let clone = asset.rootEntity.clone(recursive: true)
        visualContainer.children.removeAll()
        headlightMeshes.removeAll()
        taillightMeshes.removeAll()
        visualContainer.addChild(clone)

        // Re-create dynamic headlight spotlight beam so headlights cast a broad warm road glow at night
        let beam = Entity()
        beam.position = SIMD3<Float>(0, 0.78, vehicleClass.targetLength * 0.48)
        // RealityKit SpotLight points along local -Z, so rotate 180 deg around Y to point +Z forward!
        beam.orientation = simd_quatf(angle: Float.pi, axis: [0, 1, 0]) * simd_quatf(angle: -0.07, axis: [1, 0, 0])
        beam.components.set(SpotLightComponent(
            color: UIColor(red: 1.0, green: 0.97, blue: 0.90, alpha: 1.0),
            intensity: 0,
            innerAngleInDegrees: 38,
            outerAngleInDegrees: 72,
            attenuationRadius: 40
        ))
        visualContainer.addChild(beam)
        headlightBeamEntity = beam

        // Bind auto-detected wheel children from the cloned USDZ hierarchy to the 4-wheel raycast engine
        let detected = AssetImporterManager.detectWheelsInEntity(clone)
        if detected.count >= 2 {
            proceduralWheelsRoot.isEnabled = false
            for wheel in wheels {
                if let matched = detected[wheel.corner] {
                    wheel.visualEntity = matched
                    wheel.isExternalUSDZWheel = true
                    wheel.baseVisualPosition = matched.position
                    wheel.baseVisualOrientation = matched.orientation
                }
            }
        } else {
            // Keep procedural wheels visible only if USDZ didn't include distinct wheel sub-entities
            proceduralWheelsRoot.isEnabled = false
        }

        // Preserve police roof lightbar if this is a police cruiser (emissive pods only — zero dynamic PointLight overhead!)
        if vehicleClass == .policeCruiser {
            let roofY = vehicleClass.targetHeight + 0.04
            let redPod = ModelEntity(
                mesh: MeshResource.generateBox(width: 0.44, height: 0.12, depth: 0.20, cornerRadius: 0.03),
                materials: [Self.cachedPoliceRedOffMat]
            )
            redPod.position = SIMD3<Float>(0.28, roofY, 0.05)
            visualContainer.addChild(redPod)
            policeRedBar = redPod

            let bluePod = ModelEntity(
                mesh: MeshResource.generateBox(width: 0.44, height: 0.12, depth: 0.20, cornerRadius: 0.03),
                materials: [Self.cachedPoliceBlueOffMat]
            )
            bluePod.position = SIMD3<Float>(-0.28, roofY, 0.05)
            visualContainer.addChild(bluePod)
            policeBlueBar = bluePod
            policeStrobeLight = nil
        }

        setHeadlights(headlightsOn)
    }

    // Shared static cached emissive materials (ZERO per-frame material allocations during 3-star chases!)
    private static let cachedHeadlightOnMat = MaterialCatalog.makeEmissive(color: UIColor(red: 1.0, green: 0.96, blue: 0.86, alpha: 1.0), intensity: 4.0)
    private static let cachedHeadlightOffMat = MaterialCatalog.makeEmissive(color: UIColor(red: 1.0, green: 0.96, blue: 0.86, alpha: 1.0), intensity: 0.25)
    private static let cachedBrakeOnMat = MaterialCatalog.makeEmissive(color: UIColor(red: 0.98, green: 0.08, blue: 0.06, alpha: 1.0), intensity: 4.6)
    private static let cachedBrakeDimMat = MaterialCatalog.makeEmissive(color: UIColor(red: 0.98, green: 0.08, blue: 0.06, alpha: 1.0), intensity: 1.4)
    private static let cachedBrakeOffMat = MaterialCatalog.makeEmissive(color: UIColor(red: 0.98, green: 0.08, blue: 0.06, alpha: 1.0), intensity: 0.25)
    private static let cachedPoliceRedOnMat = MaterialCatalog.makeEmissive(color: .red, intensity: 8.0)
    private static let cachedPoliceRedOffMat = MaterialCatalog.makeEmissive(color: .red, intensity: 0.35)
    private static let cachedPoliceBlueOnMat = MaterialCatalog.makeEmissive(color: .systemBlue, intensity: 8.0)
    private static let cachedPoliceBlueOffMat = MaterialCatalog.makeEmissive(color: .systemBlue, intensity: 0.35)
    private var lastStrobePhase: Int = -1

    func setHeadlights(_ on: Bool) {
        headlightsOn = on
        let hlMat = on ? Self.cachedHeadlightOnMat : Self.cachedHeadlightOffMat
        for m in headlightMeshes {
            m.model?.materials = [hlMat]
        }
        if let beam = headlightBeamEntity {
            let spotIntensity: Float = (on && isPlayerControlled) ? 14500 : 0
            beam.components.set(SpotLightComponent(
                color: UIColor(red: 1.0, green: 0.97, blue: 0.90, alpha: 1.0),
                intensity: spotIntensity,
                innerAngleInDegrees: 38,
                outerAngleInDegrees: 72,
                attenuationRadius: 40
            ))
        }
    }

    func updateLightsAndDamageVFX(dt: Float) {
        // Taillight brightness reacts to braking & headlights (zero allocation)
        if brakeLightsLit != lastBrakeLightState {
            lastBrakeLightState = brakeLightsLit
            let mat = brakeLightsLit ? Self.cachedBrakeOnMat : (headlightsOn ? Self.cachedBrakeDimMat : Self.cachedBrakeOffMat)
            for m in taillightMeshes {
                m.model?.materials = [mat]
            }
        }

        // Flashing Red / Blue Police Lightbar (swap cached materials ONLY when strobe phase changes!)
        if vehicleClass == .policeCruiser, let redBar = policeRedBar, let blueBar = policeBlueBar {
            if sirenActive {
                policeStrobeTimer += dt * 10.0
                let phase = Int(policeStrobeTimer) % 2
                if phase != lastStrobePhase {
                    lastStrobePhase = phase
                    let redOn = (phase == 0)
                    redBar.model?.materials = [redOn ? Self.cachedPoliceRedOnMat : Self.cachedPoliceRedOffMat]
                    blueBar.model?.materials = [redOn ? Self.cachedPoliceBlueOffMat : Self.cachedPoliceBlueOnMat]
                }
            } else if lastStrobePhase != -1 {
                lastStrobePhase = -1
                policeStrobeTimer = 0
                redBar.model?.materials = [Self.cachedPoliceRedOffMat]
                blueBar.model?.materials = [Self.cachedPoliceBlueOffMat]
            }
        }

        // Engine Hood Damage Smoke when health < 0.50
        let damaged = health < 0.50
        if damaged {
            smokeTimer += dt
            let l = vehicleClass.targetLength
            for (idx, puff) in smokePuffs.enumerated() {
                puff.isEnabled = true
                let phase = (smokeTimer * 1.4 + Float(idx) * 0.2).truncatingRemainder(dividingBy: 1.0)
                let yOff = 1.05 + phase * 1.9
                let zOff = l * 0.34 - phase * (0.4 + min(abs(forwardSpeedMS) * 0.08, 1.5))
                let xOff = sin(smokeTimer * 3.0 + Float(idx) * 1.7) * 0.22
                puff.position = SIMD3<Float>(xOff, yOff, zOff)
                let s = 0.55 + phase * 1.65
                puff.scale = SIMD3<Float>(repeating: s)
            }
        } else {
            for puff in smokePuffs where puff.isEnabled {
                puff.isEnabled = false
            }
        }
    }

    var driverDoorWorldPosition: SIMD3<Float> {
        // Left-hand drive: driver exits on +X (left side) in +Z forward local frame
        let localDoor = SIMD3<Float>(vehicleClass.targetWidth * 0.5 + 0.85, 0.2, 0.15)
        return chassis.convert(position: localDoor, to: nil)
    }

    var worldForward: SIMD3<Float> {
        simd_normalize(chassis.orientation.act(SIMD3<Float>(0, 0, 1)))
    }

    var worldRight: SIMD3<Float> {
        simd_normalize(chassis.orientation.act(SIMD3<Float>(-1, 0, 0)))
    }

    var worldUp: SIMD3<Float> {
        simd_normalize(chassis.orientation.act(SIMD3<Float>(0, 1, 0)))
    }
}

// MARK: - 4-Wheel Raycast Suspension & Pacejka Tire Physics Engine

@MainActor
final class VehiclePhysicsSystem {
    private let city: CityWorldData
    private let effectsRoot = Entity()
    private var sparkBurstEntities: [(entity: ModelEntity, velocity: SIMD3<Float>, life: Float)] = []
    private var isPrepared: Bool = false

    /// Accumulated camera impact shake intensity (0...1), consumed by GameWorldView camera rig.
    var pendingCameraShake: Float = 0

    init(city: CityWorldData) {
        self.city = city
        effectsRoot.name = "VehicleVFXRoot"
    }

    var vfxRootEntity: Entity { effectsRoot }

    /// Allocates RealityKit spark pool meshes only after RealityView has mounted its Metal context.
    func prepareIfNeeded() {
        guard !isPrepared else { return }
        isPrepared = true
        buildSparkPool()
    }

    private func buildSparkPool() {
        let sparkMat = MaterialCatalog.makeEmissive(color: UIColor(red: 1.0, green: 0.72, blue: 0.20, alpha: 1.0), intensity: 6.5)
        let sparkMesh = MeshResource.generateBox(width: 0.05, height: 0.05, depth: 0.24)
        for _ in 0..<24 {
            let e = ModelEntity(mesh: sparkMesh, materials: [sparkMat])
            e.isEnabled = false
            effectsRoot.addChild(e)
            sparkBurstEntities.append((e, .zero, 0))
        }
    }

    func spawnCollisionSparks(at worldPosition: SIMD3<Float>, intensity: Float) {
        var rng = SeededGenerator(seed: UInt64(bitPattern: Int64(worldPosition.x * 100)) ^ UInt64(Date().timeIntervalSinceReferenceDate * 1000))
        let count = min(14, max(4, Int(intensity * 10)))
        var spawned = 0
        for i in 0..<sparkBurstEntities.count where spawned < count {
            if sparkBurstEntities[i].life <= 0 {
                let dir = SIMD3<Float>(
                    rng.nextFloat(in: -1...1),
                    rng.nextFloat(in: 0.3...1.4),
                    rng.nextFloat(in: -1...1)
                )
                sparkBurstEntities[i].entity.position = worldPosition
                sparkBurstEntities[i].entity.isEnabled = true
                sparkBurstEntities[i].velocity = simd_normalize(dir) * rng.nextFloat(in: 4.0...11.0)
                sparkBurstEntities[i].life = rng.nextFloat(in: 0.22...0.48)
                spawned += 1
            }
        }
    }

    func registerImpact(vehicle: VehicleActor, impactSpeed: Float, contactPoint: SIMD3<Float>, isPlayer: Bool) {
        guard impactSpeed > 3.2 else { return }
        let normalized = clampf((impactSpeed - 3.0) / 22.0, 0.08, 1.0)
        vehicle.health = max(0.08, vehicle.health - normalized * 0.14)
        spawnCollisionSparks(at: contactPoint, intensity: normalized)
        if isPlayer {
            pendingCameraShake = max(pendingCameraShake, normalized)
        }
    }

    func updateVFX(dt: Float) {
        for i in 0..<sparkBurstEntities.count where sparkBurstEntities[i].life > 0 {
            sparkBurstEntities[i].life -= dt
            if sparkBurstEntities[i].life <= 0 {
                sparkBurstEntities[i].entity.isEnabled = false
            } else {
                sparkBurstEntities[i].velocity.y -= 16.0 * dt
                let vel = sparkBurstEntities[i].velocity
                sparkBurstEntities[i].entity.position += vel * dt
                if simd_length_squared(vel) > 0.1 {
                    sparkBurstEntities[i].entity.look(
                        at: sparkBurstEntities[i].entity.position + vel,
                        from: sparkBurstEntities[i].entity.position,
                        relativeTo: nil
                    )
                }
            }
        }
    }

    /// Steps one vehicle through 4-wheel raycast suspension, anti-roll stabilization, Pacejka tire forces, and transmission.
    func stepVehicle(
        _ vehicle: VehicleActor,
        command: VehicleDriveCommand,
        scene: RealityKit.Scene,
        tuning: DrivingTuning,
        weather: WeatherMode,
        dt rawDt: Float
    ) {
        let dt = clampf(rawDt, 1.0 / 120.0, 1.0 / 30.0)
        let chassis = vehicle.chassis
        guard let motion = chassis.components[PhysicsMotionComponent.self] else { return }

        if vehicle.carjackGraceTimer > 0 {
            vehicle.carjackGraceTimer = max(0, vehicle.carjackGraceTimer - dt)
        }

        let linVel = motion.linearVelocity
        let angVel = motion.angularVelocity
        let forward = vehicle.worldForward
        let right = vehicle.worldRight
        let up = vehicle.worldUp
        let chassisPos = chassis.position(relativeTo: nil)

        // Analytical terrain floor safety guard if a distant chunk collider is still building
        let safeGroundY = city.fallbackDrivableHeight(at: chassisPos)
        if chassisPos.y < safeGroundY - 1.2 {
            chassis.position = SIMD3<Float>(chassisPos.x, safeGroundY + 0.35, chassisPos.z)
            var fixedMotion = motion
            fixedMotion.linearVelocity.y = max(0, fixedMotion.linearVelocity.y)
            chassis.components.set(fixedMotion)
        }

        let forwardSpeed = simd_dot(linVel, forward)
        let speedMag = simd_length(linVel)
        vehicle.forwardSpeedMS = forwardSpeed
        vehicle.speedMS = speedMag

        // Responsive speed-sensitive steering (crisp turn-in at city speed + confident highway lane changes)
        let speedFactor = clampf(speedMag / 38.0, 0.0, 1.0)
        let maxSteerAngle = lerpf(0.66, 0.34, speedFactor * 0.72)
        let targetSteer = -command.steer * maxSteerAngle // +steer = right = negative angle around +Y
        let steerRate: Float = abs(command.steer) > 0.05 ? 12.5 : 14.0
        vehicle.smoothedSteer = lerpf(vehicle.smoothedSteer, targetSteer, clampf(steerRate * dt, 0, 1))

        // Automatic 5-speed transmission + RPM calculation
        updateTransmission(vehicle: vehicle, command: command, dt: dt)

        // Suspension parameters modulated by live "Sürüş Ayarları"
        let baseStiffness = vehicle.vehicleClass.suspensionStiffness * tuning.suspensionStiffnessScale
        let mass = vehicle.vehicleClass.massKg
        let criticalDamping = 2.0 * sqrt(baseStiffness * (mass * 0.25))
        let bumpDamping = criticalDamping * 0.42
        let reboundDamping = criticalDamping * 0.56
        let maxSpringForce = mass * 9.81 * 1.42

        // World Center of Mass for accurate contact point velocity
        let comWorld = chassis.convert(position: SIMD3<Float>(0, 0.26, 0.06), to: nil)

        var groundedCount = 0
        var frontGroundedCount = 0
        var maxSlip: Float = 0

        // Pass 1: 4 Independent Wheel Raycasts (using drivableSurface mask so chassis NEVER blocks rays)
        for wheel in vehicle.wheels {
            let attachWorld = chassis.convert(position: wheel.attachmentLocal, to: nil)
            let maxRayLen = wheel.restLength + wheel.radius + 0.08

            let hits = scene.raycast(
                origin: attachWorld,
                direction: -up,
                length: maxRayLen,
                query: .nearest,
                mask: GameCollisionGroup.drivableSurface,
                relativeTo: nil
            )

            var hitDist: Float?
            var hitNormal = SIMD3<Float>(0, 1, 0)
            var hitPoint = attachWorld - up * maxRayLen

            if let first = hits.first, first.distance <= maxRayLen {
                hitDist = first.distance
                hitNormal = first.normal
                hitPoint = first.position
            } else {
                // Analytical fallback when chunk mesh collider is still streaming asynchronously
                let fallbackY = city.fallbackDrivableHeight(at: attachWorld)
                let distToFallback = attachWorld.y - fallbackY
                if distToFallback > 0.05 && distToFallback <= maxRayLen && up.y > 0.55 {
                    hitDist = distToFallback
                    hitNormal = SIMD3<Float>(0, 1, 0)
                    hitPoint = SIMD3<Float>(attachWorld.x, fallbackY, attachWorld.z)
                }
            }

            wheel.previousCompression = wheel.currentCompression
            if let dist = hitDist {
                let currentLen = max(0.06, dist - wheel.radius)
                let compression = clampf(wheel.restLength - currentLen, 0.0, wheel.restLength)
                let compressionVel = (compression - wheel.previousCompression) / dt
                let damping = compressionVel >= 0 ? bumpDamping : reboundDamping
                let rawSpring = baseStiffness * compression + damping * compressionVel
                let clampedForce = clampf(rawSpring, 0.0, maxSpringForce)

                wheel.currentCompression = compression
                wheel.isGrounded = true
                wheel.normalLoad = clampedForce
                wheel.contactPointWorld = hitPoint
                groundedCount += 1
                if wheel.corner.isFront {
                    frontGroundedCount += 1
                }

                // Apply suspension spring force at wheel world attachment -> produces authentic body roll, squat & dive!
                let suspForceVec = hitNormal * clampedForce
                chassis.addForce(suspForceVec, at: attachWorld, relativeTo: nil)
            } else {
                wheel.currentCompression = lerpf(wheel.currentCompression, 0.0, clampf(12.0 * dt, 0, 1))
                wheel.isGrounded = false
                wheel.normalLoad = 0
                wheel.lateralSlip = 0
            }
        }

        // Pass 2: Anti-Roll Bar (Sway Bar) — controlled by live "Gövde Yatması" tuning slider!
        let rollBarFactor = 1.0 / max(0.45, tuning.bodyRollIntensity)
        let antiRollK = vehicle.vehicleClass.antiRollStiffness * rollBarFactor

        func applyAxleAntiRoll(_ leftIdx: Int, _ rightIdx: Int) {
            let wL = vehicle.wheels[leftIdx]
            let wR = vehicle.wheels[rightIdx]
            let travelDiff = wL.currentCompression - wR.currentCompression
            let antiRollForce = clampf(travelDiff * antiRollK, -mass * 4.5, mass * 4.5)
            if wL.isGrounded {
                let posL = chassis.convert(position: wL.attachmentLocal, to: nil)
                chassis.addForce(-up * antiRollForce, at: posL, relativeTo: nil)
            }
            if wR.isGrounded {
                let posR = chassis.convert(position: wR.attachmentLocal, to: nil)
                chassis.addForce(up * antiRollForce, at: posR, relativeTo: nil)
            }
        }
        applyAxleAntiRoll(0, 1) // Front axle
        applyAxleAntiRoll(2, 3) // Rear axle

        // Pass 3: Pacejka-Inspired Longitudinal & Lateral Tire Friction Forces
        let drivenWheelCount = Float(vehicle.wheels.filter(\.isDriven).count)
        let totalEngineForce = computeEngineForce(vehicle: vehicle, command: command, tuning: tuning)
        let weatherGrip = weather.tireGripMultiplier

        // Determine brake vs reverse intent
        let isReversing = command.brakeReverse > 0.08 && forwardSpeed < 1.2 && command.throttle < 0.05
        let isBraking = command.brakeReverse > 0.08 && forwardSpeed >= 1.2
        vehicle.brakeLightsLit = isBraking || command.handbrake || isReversing

        for wheel in vehicle.wheels {
            wheel.steerAngle = wheel.corner.isFront ? vehicle.smoothedSteer : 0.0
            let steerQuat = simd_quatf(angle: wheel.steerAngle, axis: up)
            let wheelFwd = simd_normalize(steerQuat.act(forward))
            let wheelRight = simd_normalize(steerQuat.act(right))

            // Spin wheel mesh proportionally to longitudinal ground velocity
            let vPoint = linVel + simd_cross(angVel, wheel.contactPointWorld - comWorld)
            let vLong = simd_dot(vPoint, wheelFwd)
            let vLat = simd_dot(vPoint, wheelRight)

            if wheel.isGrounded {
                let spinRate: Float = (command.handbrake && !wheel.corner.isFront) ? 0.0 : (vLong / max(0.2, wheel.radius))
                wheel.spinAngle += spinRate * dt

                let fz = wheel.normalLoad
                // Peak friction coefficient D: modulated by weather, rear drift setting, and handbrake
                var peakGrip: Float = 1.24 * weatherGrip
                if !wheel.corner.isFront {
                    peakGrip *= vehicle.vehicleClass.rearGripBias
                    peakGrip /= clampf(0.65 + tuning.rearDriftFactor * 0.35, 0.65, 1.55)
                    if command.handbrake {
                        peakGrip *= 0.28
                    }
                } else {
                    // Slight front-axle bite bonus for authoritative steering turn-in
                    peakGrip *= 1.15
                }

                // Pacejka Magic Formula lateral curve: F_y = -Fz * D * sin(C * atan(B * alpha))
                let lateralForceMag: Float
                if abs(vLong) < 1.2 && abs(vLat) < 0.9 {
                    lateralForceMag = clampf(-vLat * mass * 2.2, -fz * peakGrip, fz * peakGrip)
                    wheel.lateralSlip = 0
                } else {
                    let slipAngle = atan2(vLat, max(abs(vLong), 1.4))
                    let stiffnessB: Float = wheel.corner.isFront ? 9.2 : 7.0
                    let shapeC: Float = 1.45
                    let muLat = peakGrip * sin(shapeC * atan(stiffnessB * slipAngle))
                    lateralForceMag = -fz * muLat
                    wheel.lateralSlip = clampf(abs(slipAngle) * 1.45, 0, 1)
                }

                // Longitudinal force: Drive / Brake / Handbrake / Rolling resistance
                var longForceMag: Float = 0
                if isReversing && wheel.isDriven {
                    if forwardSpeed > -14.0 {
                        longForceMag -= (vehicle.vehicleClass.engineForce * 0.60 * tuning.enginePowerScale) / max(1, drivenWheelCount)
                    }
                } else if command.throttle > 0.02 && wheel.isDriven {
                    longForceMag += totalEngineForce / max(1, drivenWheelCount)
                }

                if isBraking {
                    let brakePower: Float = wheel.corner.isFront ? 7200 : 4800
                    let signV: Float = vLong >= 0 ? 1.0 : -1.0
                    longForceMag -= signV * brakePower * command.brakeReverse
                }

                if command.handbrake && !wheel.corner.isFront {
                    if abs(vLong) > 0.3 {
                        let hbSign: Float = vLong >= 0 ? 1.0 : -1.0
                        longForceMag -= hbSign * 6400.0
                    } else {
                        longForceMag -= vLong * 3500.0
                    }
                }

                // Natural engine braking & rolling resistance
                if command.throttle < 0.02 && command.brakeReverse < 0.02 {
                    if vehicle.isParked || (abs(vLong) < 0.45 && !vehicle.isPlayerControlled && !vehicle.hasAIDriver) {
                        longForceMag -= vLong * 2600
                    } else {
                        longForceMag -= vLong * 38.0
                    }
                }

                // Friction circle clamp (combined longitudinal + lateral traction envelope)
                let maxTireForce = fz * (peakGrip * 1.12)
                let combinedMag = hypot(longForceMag, lateralForceMag)
                if combinedMag > maxTireForce && combinedMag > 1e-3 {
                    let scale = maxTireForce / combinedMag
                    longForceMag *= scale
                    let clampedLat = lateralForceMag * scale
                    let tireForce = wheelFwd * longForceMag + wheelRight * clampedLat
                    let applyPos = wheel.contactPointWorld + up * 0.24
                    chassis.addForce(tireForce, at: applyPos, relativeTo: nil)
                    maxSlip = max(maxSlip, clampf((combinedMag - maxTireForce) / max(1, maxTireForce) + wheel.lateralSlip, 0, 1))
                } else {
                    let tireForce = wheelFwd * longForceMag + wheelRight * lateralForceMag
                    let applyPos = wheel.contactPointWorld + up * 0.24
                    chassis.addForce(tireForce, at: applyPos, relativeTo: nil)
                    maxSlip = max(maxSlip, wheel.lateralSlip)
                }
            } else {
                // Free-spinning airborne wheel
                wheel.spinAngle += (forwardSpeed / max(0.2, wheel.radius)) * dt * 0.8
            }

            // Animate wheel visual entity (vertical suspension travel + steering + roll spin)
            updateWheelVisualTransform(wheel)
        }

        // Front-axle steering yaw assist (ensures crisp, authoritative left/right response at all speeds while preserving body roll & drift)
        if frontGroundedCount > 0 && abs(vehicle.smoothedSteer) > 0.015 && abs(forwardSpeed) > 0.4 {
            let dirSign: Float = forwardSpeed >= 0 ? 1.0 : -1.0
            let speedGain = clampf(abs(forwardSpeed) / 9.0, 0.25, 1.0)
            let desiredYawRate = vehicle.smoothedSteer * dirSign * 2.55 * speedGain
            let currentYawRate = simd_dot(angVel, up)
            let yawError = desiredYawRate - currentYawRate
            let yawTorqueScale: Float = command.handbrake ? (mass * 2.9) : (mass * 2.2)
            let yawTorque = clampf(yawError * yawTorqueScale, -mass * 4.8, mass * 4.8)
            chassis.addTorque(up * yawTorque, relativeTo: nil)
        }

        // Aerodynamic drag & downforce
        if speedMag > 2.0 {
            let dragMag = 0.42 * speedMag * speedMag
            let dragForce = -simd_normalize(linVel) * dragMag
            chassis.addForce(dragForce, relativeTo: nil)

            if groundedCount >= 2 {
                let downforce = -up * (1.8 * speedMag * speedMag)
                chassis.addForce(downforce, relativeTo: nil)
            }
        }

        // Anti-flip stabilizer & roll/pitch angular velocity clamp (keeps heavy GTA IV crashes grounded instead of barrel-rolling!)
        if up.y < 0.78 {
            let rightingAxis = simd_cross(up, SIMD3<Float>(0, 1, 0))
            if simd_length_squared(rightingAxis) > 1e-4 {
                let strength: Float = up.y < 0.45 ? 24.0 : 14.5
                chassis.addTorque(simd_normalize(rightingAxis) * (mass * strength), relativeTo: nil)
            }
        }
        let rollPitchSpeed = hypot(simd_dot(angVel, forward), simd_dot(angVel, right))
        if rollPitchSpeed > 2.2 {
            var dampedMotion = motion
            let yawComp = up * simd_dot(angVel, up)
            let rpComp = angVel - yawComp
            dampedMotion.angularVelocity = yawComp + rpComp * (2.2 / rollPitchSpeed)
            chassis.components.set(dampedMotion)
        }

        vehicle.tireSlipIntensity = lerpf(vehicle.tireSlipIntensity, speedMag > 4.5 ? maxSlip : 0, clampf(8.0 * dt, 0, 1))
        vehicle.updateLightsAndDamageVFX(dt: dt)
    }

    /// Lightweight kinematic wheel spin & visual update for cruising ambient AI traffic (zero raycast cost!).
    func animateWheelsKinematically(_ vehicle: VehicleActor, speedMS: Float, steerAngle: Float, dt: Float) {
        vehicle.speedMS = abs(speedMS)
        vehicle.forwardSpeedMS = speedMS
        for wheel in vehicle.wheels {
            wheel.steerAngle = wheel.corner.isFront ? steerAngle : 0.0
            wheel.spinAngle += (speedMS / max(0.2, wheel.radius)) * dt
            wheel.currentCompression = wheel.restLength * 0.45
            updateWheelVisualTransform(wheel)
        }
        vehicle.updateLightsAndDamageVFX(dt: dt)
    }

    private func computeEngineForce(vehicle: VehicleActor, command: VehicleDriveCommand, tuning: DrivingTuning) -> Float {
        let maxSpd = vehicle.vehicleClass.maxSpeedMS * clampf(0.85 + tuning.enginePowerScale * 0.15, 0.8, 1.35)
        if vehicle.forwardSpeedMS >= maxSpd {
            return 0
        }
        // Torque curve: punchy low-to-mid torque like a heavy V8 sedan, tapering gently near top speed
        let speedRatio = clampf(vehicle.forwardSpeedMS / maxSpd, 0, 1)
        let torqueCurve: Float = 1.18 - 0.55 * speedRatio * speedRatio
        let healthFactor: Float = vehicle.health < 0.25 ? 0.65 : 1.0
        return vehicle.vehicleClass.engineForce * tuning.enginePowerScale * command.throttle * torqueCurve * healthFactor
    }

    private func updateTransmission(vehicle: VehicleActor, command: VehicleDriveCommand, dt: Float) {
        if vehicle.gearShiftCooldown > 0 {
            vehicle.gearShiftCooldown = max(0, vehicle.gearShiftCooldown - dt)
        }

        let speed = vehicle.forwardSpeedMS
        let maxSpd = vehicle.vehicleClass.maxSpeedMS

        if command.brakeReverse > 0.08 && speed < 0.6 && command.throttle < 0.05 {
            vehicle.currentGear = -1
        } else if abs(speed) < 0.35 && command.throttle < 0.05 {
            vehicle.currentGear = 0
        } else {
            let thresholds: [Float] = [0.0, 0.18, 0.36, 0.56, 0.78]
            var desiredGear = 1
            for g in 1...5 {
                if speed / maxSpd >= thresholds[g - 1] {
                    desiredGear = g
                }
            }
            if desiredGear != vehicle.currentGear && vehicle.gearShiftCooldown <= 0 {
                vehicle.currentGear = desiredGear
                vehicle.gearShiftCooldown = 0.32
            }
        }

        let gearRatios: [Float] = [3.6, 2.35, 1.62, 1.18, 0.92]
        let targetRPM: Float
        if vehicle.currentGear == -1 {
            targetRPM = 1100 + abs(speed) * 260 + command.brakeReverse * 900
        } else if vehicle.currentGear == 0 {
            targetRPM = 850 + command.throttle * 2800
        } else {
            let ratio = gearRatios[clampfIndex(vehicle.currentGear - 1, count: gearRatios.count)]
            let wheelRPM = abs(speed) * 48.0 * ratio
            targetRPM = clampf(920 + wheelRPM + command.throttle * 780, 880, 6800)
        }
        vehicle.rpm = lerpf(vehicle.rpm, targetRPM, clampf(9.0 * dt, 0, 1))
    }

    private func clampfIndex(_ i: Int, count: Int) -> Int {
        max(0, min(count - 1, i))
    }

    private func updateWheelVisualTransform(_ wheel: VehicleWheelState) {
        let droop = wheel.restLength - wheel.currentCompression
        if wheel.isExternalUSDZWheel {
            // Preserve USDZ native wheel origin & add vertical suspension travel delta
            let restDroop = wheel.restLength * 0.55
            let verticalOffset = restDroop - droop
            wheel.visualEntity.position = wheel.baseVisualPosition + SIMD3<Float>(0, verticalOffset, 0)
            let steerQ = simd_quatf(angle: wheel.steerAngle, axis: [0, 1, 0])
            let spinQ = simd_quatf(angle: wheel.spinAngle, axis: [1, 0, 0])
            wheel.visualEntity.orientation = steerQ * wheel.baseVisualOrientation * spinQ
        } else {
            wheel.visualEntity.position = SIMD3<Float>(
                wheel.attachmentLocal.x,
                wheel.attachmentLocal.y - droop,
                wheel.attachmentLocal.z
            )
            let steerQ = simd_quatf(angle: wheel.steerAngle, axis: [0, 1, 0])
            let spinQ = simd_quatf(angle: wheel.spinAngle, axis: [1, 0, 0])
            wheel.visualEntity.orientation = steerQ * spinQ
        }
    }
}

// MARK: - Procedural AVAudioEngine Vehicle & Ambience Synthesizer

final class ProceduralAudioEngine: @unchecked Sendable {
    private struct SynthParams {
        var isDriving: Bool = false
        var rpm: Float = 850
        var throttle: Float = 0
        var tireSlip: Float = 0
        var sirenActive: Bool = false
        var hornActive: Bool = false
        var isRaining: Bool = false
        var impactImpulse: Float = 0
        var muted: Bool = false
    }

    private let lock = OSAllocatedUnfairLock(initialState: SynthParams())
    private var engine: AVAudioEngine?
    private var sourceNode: AVAudioSourceNode?
    private var isStarted = false

    func start() {
        guard !isStarted else { return }

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            // Continue gracefully if simulator/sandbox audio session denies activation
        }

        let audioEngine = engine ?? AVAudioEngine()
        engine = audioEngine

        let sampleRate = audioEngine.outputNode.outputFormat(forBus: 0).sampleRate
        let actualRate = sampleRate > 8000 ? sampleRate : 44100.0
        guard let format = AVAudioFormat(standardFormatWithSampleRate: actualRate, channels: 1) else {
            return
        }

        var phaseEngine: Double = 0
        var phaseHarm2: Double = 0
        var phaseHarm3: Double = 0
        var phaseScreech: Double = 0
        var phaseSiren: Double = 0
        var sirenLFO: Double = 0
        var phaseHornA: Double = 0
        var phaseHornB: Double = 0
        var impactEnv: Float = 0
        var impactPhase: Double = 0
        var noiseState: UInt32 = 0x12345678
        var rainFilter: Float = 0
        var smoothedRPM: Float = 850

        let sharedLock = self.lock

        let node = AVAudioSourceNode(format: format) { _, _, frameCount, audioBufferList -> OSStatus in
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard let buf = abl.first?.mData?.assumingMemoryBound(to: Float.self) else {
                return noErr
            }

            let params: SynthParams = sharedLock.withLock { state in
                let snapshot = state
                if state.impactImpulse > 0 {
                    state.impactImpulse = 0
                }
                return snapshot
            }

            if params.impactImpulse > 0 {
                impactEnv = max(impactEnv, min(1.0, params.impactImpulse))
            }

            if params.muted {
                for i in 0..<Int(frameCount) { buf[i] = 0 }
                return noErr
            }

            let invSR = 1.0 / actualRate
            let twoPi = Double.pi * 2.0

            for i in 0..<Int(frameCount) {
                smoothedRPM += (params.rpm - smoothedRPM) * 0.0025

                // Fast xorshift white noise
                noiseState ^= noiseState << 13
                noiseState ^= noiseState >> 17
                noiseState ^= noiseState << 5
                let white = (Float(noiseState & 0xFFFF) / 32768.0) - 1.0

                var sample: Float = 0

                // 1. Multi-harmonic V8 Engine Rumble
                if params.isDriving {
                    let baseFreq = Double(max(26.0, smoothedRPM * 0.032))
                    phaseEngine += baseFreq * invSR
                    phaseHarm2 += (baseFreq * 2.0) * invSR
                    phaseHarm3 += (baseFreq * 3.0) * invSR
                    if phaseEngine > 1.0 { phaseEngine -= 1.0 }
                    if phaseHarm2 > 1.0 { phaseHarm2 -= 1.0 }
                    if phaseHarm3 > 1.0 { phaseHarm3 -= 1.0 }

                    let f1 = Float(sin(phaseEngine * twoPi))
                    let f2 = Float(sin(phaseHarm2 * twoPi))
                    let f3 = Float(sin(phaseHarm3 * twoPi))
                    let rawEng = f1 * 0.56 + f2 * 0.30 + f3 * 0.14
                    // Soft tanh saturation for warm exhaust grit
                    let grit = tanh(rawEng * (1.6 + params.throttle * 1.4))
                    let engGain = 0.085 + params.throttle * 0.075
                    sample += grit * engGain
                }

                // 2. Tire Screech on Drift / Hard Braking
                if params.tireSlip > 0.16 {
                    let slipGain = min(1.0, (params.tireSlip - 0.16) * 1.35) * 0.08
                    let screechFreq = 1120.0 + Double(params.tireSlip) * 340.0
                    phaseScreech += screechFreq * invSR
                    if phaseScreech > 1.0 { phaseScreech -= 1.0 }
                    let tone = Float(sin(phaseScreech * twoPi)) * 0.65 + white * 0.35
                    sample += tone * slipGain
                }

                // 3. Police Siren (Wail)
                if params.sirenActive {
                    sirenLFO += 0.62 * invSR
                    if sirenLFO > 1.0 { sirenLFO -= 1.0 }
                    let sweep = 0.5 - 0.5 * cos(sirenLFO * twoPi)
                    let sirenFreq = 640.0 + sweep * 620.0
                    phaseSiren += sirenFreq * invSR
                    if phaseSiren > 1.0 { phaseSiren -= 1.0 }
                    let wave = Float(sin(phaseSiren * twoPi))
                    sample += tanh(wave * 1.8) * 0.095
                }

                // 4. Dual-Tone Classic Automotive Horn
                if params.hornActive {
                    phaseHornA += 415.0 * invSR
                    phaseHornB += 512.0 * invSR
                    if phaseHornA > 1.0 { phaseHornA -= 1.0 }
                    if phaseHornB > 1.0 { phaseHornB -= 1.0 }
                    let h = Float(sin(phaseHornA * twoPi) + sin(phaseHornB * twoPi)) * 0.5
                    sample += tanh(h * 2.1) * 0.11
                }

                // 5. Collision Impact Thud & Crunch
                if impactEnv > 0.002 {
                    impactPhase += (72.0 + Double(impactEnv) * 45.0) * invSR
                    if impactPhase > 1.0 { impactPhase -= 1.0 }
                    let thud = Float(sin(impactPhase * twoPi)) * 0.72 + white * 0.28
                    sample += thud * impactEnv * 0.32
                    impactEnv *= 0.9994
                }

                // 6. Soft Rain Ambience
                if params.isRaining {
                    rainFilter = rainFilter * 0.86 + white * 0.14
                    sample += rainFilter * 0.045
                }

                buf[i] = clampf(sample, -0.85, 0.85)
            }
            return noErr
        }

        self.sourceNode = node
        audioEngine.attach(node)
        audioEngine.connect(node, to: audioEngine.mainMixerNode, format: format)

        do {
            try audioEngine.start()
            isStarted = true
        } catch {
            isStarted = false
        }
    }

    func stop() {
        guard isStarted else { return }
        engine?.stop()
        if let node = sourceNode {
            engine?.detach(node)
        }
        sourceNode = nil
        isStarted = false
    }

    func update(
        isDriving: Bool,
        rpm: Float,
        throttle: Float,
        tireSlip: Float,
        sirenActive: Bool,
        hornActive: Bool,
        isRaining: Bool
    ) {
        lock.withLock { state in
            state.isDriving = isDriving
            state.rpm = rpm
            state.throttle = throttle
            state.tireSlip = tireSlip
            state.sirenActive = sirenActive
            state.hornActive = hornActive
            state.isRaining = isRaining
        }
    }

    func triggerImpact(intensity: Float) {
        lock.withLock { state in
            state.impactImpulse = max(state.impactImpulse, clampf(intensity, 0.1, 1.0))
        }
    }
}
