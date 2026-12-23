import Foundation
import RealityKit
import UIKit
import simd

// MARK: - Articulated Procedural Humanoid Builder (Replaceable by .usdz)

@MainActor
final class HumanoidVisualRig {
    let root = Entity()
    private let proceduralRoot = Entity()
    private var torsoPivot = Entity()
    private var leftArmPivot = Entity()
    private var rightArmPivot = Entity()
    private var leftLegPivot = Entity()
    private var rightLegPivot = Entity()

    private enum LocomotionClipState {
        case none
        case idle
        case walk
        case run
    }

    private var customUSDZEntity: Entity?
    private var animatedHostEntity: Entity?
    private var idleAnimation: AnimationResource?
    private var walkAnimation: AnimationResource?
    private var runAnimation: AnimationResource?
    private var activePlayback: AnimationPlaybackController?
    private var currentClipState: LocomotionClipState = .none
    private var stridePhase: Float = 0

    init(coatColor: UIColor, pantsColor: UIColor, isPolice: Bool = false) {
        root.name = "HumanoidVisual"
        proceduralRoot.name = "ProceduralHumanoid"
        root.addChild(proceduralRoot)
        buildArticulatedBody(coatColor: coatColor, pantsColor: pantsColor, isPolice: isPolice)
    }

    private func buildArticulatedBody(coatColor: UIColor, pantsColor: UIColor, isPolice: Bool) {
        var coatMat = PhysicallyBasedMaterial()
        coatMat.baseColor = .init(tint: coatColor)
        coatMat.roughness = .init(floatLiteral: 0.78)

        var pantsMat = PhysicallyBasedMaterial()
        pantsMat.baseColor = .init(tint: pantsColor)
        pantsMat.roughness = .init(floatLiteral: 0.85)

        var skinMat = PhysicallyBasedMaterial()
        skinMat.baseColor = .init(tint: UIColor(red: 0.80, green: 0.63, blue: 0.50, alpha: 1.0))
        skinMat.roughness = .init(floatLiteral: 0.65)

        var shoeMat = PhysicallyBasedMaterial()
        shoeMat.baseColor = .init(tint: UIColor(white: 0.10, alpha: 1.0))
        shoeMat.roughness = .init(floatLiteral: 0.55)

        var badgeMat = PhysicallyBasedMaterial()
        badgeMat.baseColor = .init(tint: UIColor(red: 0.90, green: 0.75, blue: 0.25, alpha: 1.0))
        badgeMat.metallic = .init(floatLiteral: 0.9)
        badgeMat.roughness = .init(floatLiteral: 0.2)

        // Pelvis / Torso Pivot at hip height (Y = 0.88m)
        torsoPivot.position = SIMD3<Float>(0, 0.88, 0)
        proceduralRoot.addChild(torsoPivot)

        // Jacket / Trenchcoat Torso
        let torso = ModelEntity(
            mesh: MeshResource.generateBox(width: 0.44, height: 0.58, depth: 0.25, cornerRadius: 0.06),
            materials: [coatMat]
        )
        torso.position = SIMD3<Float>(0, 0.28, 0)
        torsoPivot.addChild(torso)

        // Coat tails / lower jacket hem
        let coatSkirt = ModelEntity(
            mesh: MeshResource.generateBox(width: 0.45, height: 0.22, depth: 0.26, cornerRadius: 0.04),
            materials: [coatMat]
        )
        coatSkirt.position = SIMD3<Float>(0, -0.05, 0)
        torsoPivot.addChild(coatSkirt)

        // Head & Fedora / Police Cap
        let head = ModelEntity(mesh: MeshResource.generateSphere(radius: 0.125), materials: [skinMat])
        head.position = SIMD3<Float>(0, 0.70, 0.01)
        torsoPivot.addChild(head)

        if isPolice {
            let capBrim = ModelEntity(mesh: MeshResource.generateCylinder(height: 0.03, radius: 0.155), materials: [shoeMat])
            capBrim.position = SIMD3<Float>(0, 0.78, 0.03)
            let capTop = ModelEntity(mesh: MeshResource.generateCylinder(height: 0.09, radius: 0.13), materials: [coatMat])
            capTop.position = SIMD3<Float>(0, 0.83, 0.01)
            let badge = ModelEntity(mesh: MeshResource.generateBox(width: 0.06, height: 0.06, depth: 0.02), materials: [badgeMat])
            badge.position = SIMD3<Float>(0.11, 0.38, 0.13)
            torsoPivot.addChild(capBrim)
            torsoPivot.addChild(capTop)
            torsoPivot.addChild(badge)
        } else {
            // Classic Mafia hair / cap silhouette
            let hair = ModelEntity(mesh: MeshResource.generateBox(width: 0.23, height: 0.10, depth: 0.24, cornerRadius: 0.04), materials: [shoeMat])
            hair.position = SIMD3<Float>(0, 0.78, -0.01)
            torsoPivot.addChild(hair)
        }

        // Articulated Arms (pivoted at shoulders)
        let armMesh = MeshResource.generateBox(width: 0.12, height: 0.56, depth: 0.13, cornerRadius: 0.04)
        let handMesh = MeshResource.generateSphere(radius: 0.055)

        leftArmPivot.position = SIMD3<Float>(0.29, 0.52, 0)
        let lArm = ModelEntity(mesh: armMesh, materials: [coatMat])
        lArm.position = SIMD3<Float>(0, -0.25, 0)
        let lHand = ModelEntity(mesh: handMesh, materials: [skinMat])
        lHand.position = SIMD3<Float>(0, -0.55, 0)
        leftArmPivot.addChild(lArm)
        leftArmPivot.addChild(lHand)
        torsoPivot.addChild(leftArmPivot)

        rightArmPivot.position = SIMD3<Float>(-0.29, 0.52, 0)
        let rArm = ModelEntity(mesh: armMesh, materials: [coatMat])
        rArm.position = SIMD3<Float>(0, -0.25, 0)
        let rHand = ModelEntity(mesh: handMesh, materials: [skinMat])
        rHand.position = SIMD3<Float>(0, -0.55, 0)
        rightArmPivot.addChild(rArm)
        rightArmPivot.addChild(rHand)
        torsoPivot.addChild(rightArmPivot)

        // Articulated Legs (pivoted at hips)
        let legMesh = MeshResource.generateBox(width: 0.15, height: 0.76, depth: 0.16, cornerRadius: 0.04)
        let shoeMesh = MeshResource.generateBox(width: 0.15, height: 0.10, depth: 0.26, cornerRadius: 0.03)

        leftLegPivot.position = SIMD3<Float>(0.11, 0.84, 0)
        let lLeg = ModelEntity(mesh: legMesh, materials: [pantsMat])
        lLeg.position = SIMD3<Float>(0, -0.38, 0)
        let lShoe = ModelEntity(mesh: shoeMesh, materials: [shoeMat])
        lShoe.position = SIMD3<Float>(0, -0.79, 0.04)
        leftLegPivot.addChild(lLeg)
        leftLegPivot.addChild(lShoe)
        proceduralRoot.addChild(leftLegPivot)

        rightLegPivot.position = SIMD3<Float>(-0.11, 0.84, 0)
        let rLeg = ModelEntity(mesh: legMesh, materials: [pantsMat])
        rLeg.position = SIMD3<Float>(0, -0.38, 0)
        let rShoe = ModelEntity(mesh: shoeMesh, materials: [shoeMat])
        rShoe.position = SIMD3<Float>(0, -0.79, 0.04)
        rightLegPivot.addChild(rLeg)
        rightLegPivot.addChild(rShoe)
        proceduralRoot.addChild(rightLegPivot)
    }

    private func findAnimatedHost(in entity: Entity) -> Entity? {
        if !entity.availableAnimations.isEmpty {
            return entity
        }
        for child in entity.children {
            if let found = findAnimatedHost(in: child) {
                return found
            }
        }
        return nil
    }

    func applyCustomUSDZ(_ asset: NormalizedAsset) {
        customUSDZEntity?.removeFromParent()
        animatedHostEntity = nil
        idleAnimation = nil
        walkAnimation = nil
        runAnimation = nil
        activePlayback = nil
        currentClipState = .none

        let clone = asset.rootEntity.clone(recursive: true)
        customUSDZEntity = clone
        proceduralRoot.isEnabled = false
        root.addChild(clone)

        // Locate the actual loaded USDZ entity that holds UsdSkel availableAnimations (child of AlignPivot)
        if let host = findAnimatedHost(in: clone), let masterAnim = host.availableAnimations.first {
            animatedHostEntity = host
            let totalDuration = masterAnim.definition.duration

            if totalDuration >= 3.8 {
                // Bundled Rocketbox timeline: [0.00..2.65s] idle_breathe, [3.00..4.18s] in-place walk
                let idleView = AnimationView(source: masterAnim.definition, trimStart: 0.0, trimEnd: 2.65)
                let walkView = AnimationView(source: masterAnim.definition, trimStart: 3.00, trimEnd: 4.18, speed: 1.08)
                let runView  = AnimationView(source: masterAnim.definition, trimStart: 3.00, trimEnd: 4.18, speed: 1.72)

                idleAnimation = (try? AnimationResource.generate(with: idleView))?.repeat() ?? masterAnim.repeat()
                walkAnimation = (try? AnimationResource.generate(with: walkView))?.repeat() ?? masterAnim.repeat()
                runAnimation  = (try? AnimationResource.generate(with: runView))?.repeat() ?? masterAnim.repeat()
            } else {
                // Single-clip user-imported USDZ fallback
                let loopClip = masterAnim.repeat()
                idleAnimation = loopClip
                walkAnimation = loopClip
                runAnimation = loopClip
            }

            // Immediately enter relaxed breathing idle pose when already mounted in the live RealityKit scene
            if host.scene != nil && host.isEnabledInHierarchy, let idle = idleAnimation {
                activePlayback = host.playAnimation(idle, transitionDuration: 0.0)
                currentClipState = .idle
            }
        }
    }

    func animateLocomotion(speedMS: Float, isGrounded: Bool, dt: Float) {
        let normalized = clampf(speedMS / 6.5, 0, 1.15)
        if let host = animatedHostEntity {
            guard host.scene != nil && host.isEnabledInHierarchy else {
                currentClipState = .none
                activePlayback = nil
                return
            }

            let desired: LocomotionClipState
            if !isGrounded || speedMS > 4.2 {
                desired = .run
            } else if speedMS > 0.28 {
                desired = .walk
            } else {
                desired = .idle
            }

            let needsRestart = (activePlayback?.isPlaying != true)
            if desired != currentClipState || needsRestart {
                let blendDur: TimeInterval = (currentClipState == .none || needsRestart) ? 0.0 : 0.18
                currentClipState = desired
                let clip: AnimationResource?
                switch desired {
                case .idle, .none: clip = idleAnimation
                case .walk: clip = walkAnimation
                case .run: clip = runAnimation
                }
                if let clip {
                    activePlayback = host.playAnimation(clip, transitionDuration: blendDur)
                }
            }
            return
        }

        if customUSDZEntity != nil {
            if normalized > 0.05 && isGrounded {
                stridePhase += dt * (4.5 + normalized * 7.5)
                customUSDZEntity?.position.y = abs(sin(stridePhase)) * 0.04 * normalized
            } else {
                customUSDZEntity?.position.y = 0
            }
            return
        }

        if normalized > 0.04 && isGrounded {
            stridePhase += dt * (4.6 + normalized * 7.2)
            let swing = sin(stridePhase) * (0.28 + normalized * 0.64)
            leftLegPivot.orientation = simd_quatf(angle: swing, axis: [1, 0, 0])
            rightLegPivot.orientation = simd_quatf(angle: -swing, axis: [1, 0, 0])
            leftArmPivot.orientation = simd_quatf(angle: -swing * 0.78, axis: [1, 0, 0])
            rightArmPivot.orientation = simd_quatf(angle: swing * 0.78, axis: [1, 0, 0])
            torsoPivot.orientation = simd_quatf(angle: normalized * 0.14, axis: [1, 0, 0])
            torsoPivot.position.y = 0.88 + abs(sin(stridePhase)) * 0.045 * normalized
        } else if !isGrounded {
            leftLegPivot.orientation = simd_quatf(angle: 0.35, axis: [1, 0, 0])
            rightLegPivot.orientation = simd_quatf(angle: -0.25, axis: [1, 0, 0])
            leftArmPivot.orientation = simd_quatf(angle: -0.45, axis: [1, 0, 0])
            rightArmPivot.orientation = simd_quatf(angle: -0.45, axis: [1, 0, 0])
        } else {
            let decay = clampf(10.0 * dt, 0, 1)
            leftLegPivot.orientation = simd_slerp(leftLegPivot.orientation, simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), decay)
            rightLegPivot.orientation = simd_slerp(rightLegPivot.orientation, simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), decay)
            leftArmPivot.orientation = simd_slerp(leftArmPivot.orientation, simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), decay)
            rightArmPivot.orientation = simd_slerp(rightArmPivot.orientation, simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), decay)
            torsoPivot.orientation = simd_slerp(torsoPivot.orientation, simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), decay)
            torsoPivot.position.y = lerpf(torsoPivot.position.y, 0.88, decay)
        }
    }
}

// MARK: - Grounded Weighted GTA IV / Mafia On-Foot Player Controller

@MainActor
final class PlayerCharacterController {
    let body: PhysicsRigidEntity
    let visualRig: HumanoidVisualRig

    var facingYaw: Float = 0
    var horizontalVelocity: SIMD2<Float> = .zero
    var isGrounded: Bool = true
    var jumpCooldown: Float = 0
    var isInVehicle: Bool = false

    private let city: CityWorldData

    init(city: CityWorldData, spawnPosition: SIMD3<Float>, initialYaw: Float) {
        self.city = city
        self.facingYaw = initialYaw

        body = PhysicsRigidEntity()
        body.name = "PlayerCharacter"
        body.position = spawnPosition
        body.orientation = simd_quatf(angle: initialYaw, axis: [0, 1, 0])

        visualRig = HumanoidVisualRig(
            coatColor: UIColor(red: 0.16, green: 0.13, blue: 0.11, alpha: 1.0), // Classic dark leather Mafia jacket
            pantsColor: UIColor(red: 0.14, green: 0.16, blue: 0.20, alpha: 1.0)
        )
        body.addChild(visualRig.root)

        let capsule = ShapeResource.generateCapsule(height: 1.78, radius: 0.30)
            .offsetBy(translation: SIMD3<Float>(0, 0.89, 0))
        body.components.set(CollisionComponent(
            shapes: [capsule],
            mode: .default,
            filter: CollisionFilter(
                group: GameCollisionGroup.character,
                mask: GameCollisionGroup.characterCollisionMask
            )
        ))

        let massProps = PhysicsMassProperties(
            mass: 82.0,
            inertia: SIMD3<Float>(12, 12, 12),
            centerOfMass: (position: SIMD3<Float>(0, 0.85, 0), orientation: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1))
        )
        var pb = PhysicsBodyComponent(
            massProperties: massProps,
            material: .generate(staticFriction: 0.02, dynamicFriction: 0.02, restitution: 0.0),
            mode: .dynamic
        )
        pb.isRotationLocked = (x: true, y: true, z: true)
        pb.linearDamping = 0.05
        pb.isContinuousCollisionDetectionEnabled = true
        body.components.set(pb)
        body.components.set(PhysicsMotionComponent())
    }

    func setVisibleAndActive(_ active: Bool, at worldPos: SIMD3<Float>? = nil, launchVelocity: SIMD3<Float> = .zero) {
        isInVehicle = !active
        body.isEnabled = active
        if active {
            if let pos = worldPos {
                body.position = pos
            }
            if var pb = body.components[PhysicsBodyComponent.self] {
                pb.mode = .dynamic
                body.components.set(pb)
            }
            body.components.set(PhysicsMotionComponent(linearVelocity: launchVelocity, angularVelocity: .zero))
            horizontalVelocity = SIMD2<Float>(launchVelocity.x, launchVelocity.z)
        } else {
            if var pb = body.components[PhysicsBodyComponent.self] {
                pb.mode = .kinematic
                body.components.set(pb)
            }
            body.components.set(PhysicsMotionComponent(linearVelocity: .zero, angularVelocity: .zero))
            horizontalVelocity = .zero
        }
    }

    func update(
        moveStick: SIMD2<Float>,
        cameraYaw: Float,
        sprintRequested: Bool,
        jumpPressed: Bool,
        scene: RealityKit.Scene,
        dt rawDt: Float
    ) {
        guard !isInVehicle else { return }
        let dt = clampf(rawDt, 1.0 / 120.0, 1.0 / 30.0)
        if jumpCooldown > 0 { jumpCooldown = max(0, jumpCooldown - dt) }

        let pos = body.position(relativeTo: nil)
        guard var motion = body.components[PhysicsMotionComponent.self] else { return }

        // Ground check raycast from hip down to feet
        let rayStart = pos + SIMD3<Float>(0, 0.65, 0)
        let groundHits = scene.raycast(
            origin: rayStart,
            direction: SIMD3<Float>(0, -1, 0),
            length: 0.84,
            query: .nearest,
            mask: GameCollisionGroup.drivableSurface,
            relativeTo: nil
        )
        let fallbackY = city.fallbackDrivableHeight(at: pos)
        if let hit = groundHits.first, hit.distance <= 0.78 {
            isGrounded = true
        } else if pos.y <= fallbackY + 0.14 {
            isGrounded = true
            if pos.y < fallbackY - 0.15 {
                body.position = SIMD3<Float>(pos.x, fallbackY + 0.05, pos.z)
                motion.linearVelocity.y = max(0, motion.linearVelocity.y)
            }
        } else {
            isGrounded = false
        }

        // Convert analog joystick relative to camera orbit yaw
        // Camera forward on XZ plane: (sin(cameraYaw), cos(cameraYaw))? Wait:
        // Let's keep camera convention clean: camera looks along camForwardXZ!
        let camForward = SIMD2<Float>(sin(cameraYaw), cos(cameraYaw))
        let camRight = SIMD2<Float>(-cos(cameraYaw), sin(cameraYaw))

        let stickMag = min(1.0, simd_length(moveStick))
        var desiredVel = SIMD2<Float>.zero
        if stickMag > 0.08 {
            let dir2D = simd_normalize(camForward * moveStick.y + camRight * moveStick.x)
            // Progressive Walk -> Jog -> Sprint curve
            let targetSpeed: Float
            if sprintRequested || stickMag > 0.85 {
                targetSpeed = 6.85
            } else if stickMag > 0.45 {
                targetSpeed = lerpf(2.2, 4.7, (stickMag - 0.45) / 0.40)
            } else {
                targetSpeed = lerpf(0.8, 2.2, (stickMag - 0.08) / 0.37)
            }
            desiredVel = dir2D * targetSpeed

            // Weighted GTA IV turn rate (smooth momentum turn instead of instant snap)
            let desiredYaw = atan2(dir2D.x, dir2D.y)
            let deltaAngle = wrapAngle(desiredYaw - facingYaw)
            let turnSpeed: Float = isGrounded ? 7.8 : 3.2
            facingYaw = wrapAngle(facingYaw + deltaAngle * clampf(turnSpeed * dt, 0, 1))
            visualRig.root.orientation = simd_quatf(angle: facingYaw, axis: [0, 1, 0])
        }

        // Weighted start/stop inertia (heavy grounded feel)
        let accelRate: Float = isGrounded ? (stickMag > 0.08 ? 6.8 : 5.4) : 1.8
        let currentHoriz = SIMD2<Float>(motion.linearVelocity.x, motion.linearVelocity.z)
        horizontalVelocity = simd_mix(currentHoriz, desiredVel, SIMD2<Float>(repeating: clampf(accelRate * dt, 0, 1)))
        motion.linearVelocity.x = horizontalVelocity.x
        motion.linearVelocity.z = horizontalVelocity.y

        // Jump or Vault over low barriers
        if jumpPressed && isGrounded && jumpCooldown <= 0 {
            let fwd3 = SIMD3<Float>(sin(facingYaw), 0, cos(facingYaw))
            let lowBarrierHits = scene.raycast(
                origin: pos + SIMD3<Float>(0, 0.55, 0),
                direction: fwd3,
                length: 1.1,
                query: .nearest,
                mask: GameCollisionGroup.cameraOccluder,
                relativeTo: nil
            )
            let highClearHits = scene.raycast(
                origin: pos + SIMD3<Float>(0, 1.35, 0),
                direction: fwd3,
                length: 1.15,
                query: .nearest,
                mask: GameCollisionGroup.cameraOccluder,
                relativeTo: nil
            )
            let isVault = !lowBarrierHits.isEmpty && highClearHits.isEmpty
            motion.linearVelocity.y = isVault ? 6.4 : 5.2
            if isVault {
                motion.linearVelocity.x += fwd3.x * 3.2
                motion.linearVelocity.z += fwd3.z * 3.2
            }
            isGrounded = false
            jumpCooldown = 0.45
        }

        body.components.set(motion)
        visualRig.animateLocomotion(speedMS: simd_length(horizontalVelocity), isGrounded: isGrounded, dt: dt)
    }
}

// MARK: - AI Pedestrian Entity

@MainActor
final class PedestrianActor: Identifiable {
    enum BehaviorState {
        case strolling
        case fleeing
        case tumbled
    }

    let id: Int
    let isPolice: Bool
    let root: Entity
    let visualRig: HumanoidVisualRig

    var splineIndex: Int
    var sampleIndex: Int
    var direction: Int
    var sidewalkSide: Float
    var state: BehaviorState = .strolling
    var yaw: Float = 0
    var velocity: SIMD3<Float> = .zero
    var stateTimer: Float = 0
    var tumbleSpinAxis: SIMD3<Float> = SIMD3<Float>(1, 0, 0)
    var tumbleAngle: Float = 0

    init(
        id: Int,
        isPolice: Bool,
        splineIndex: Int,
        sampleIndex: Int,
        direction: Int,
        sidewalkSide: Float,
        position: SIMD3<Float>,
        coatColor: UIColor,
        pantsColor: UIColor,
        customAsset: NormalizedAsset?
    ) {
        self.id = id
        self.isPolice = isPolice
        self.splineIndex = splineIndex
        self.sampleIndex = sampleIndex
        self.direction = direction
        self.sidewalkSide = sidewalkSide

        root = Entity()
        root.name = "Ped_\(id)"
        root.position = position

        visualRig = HumanoidVisualRig(coatColor: coatColor, pantsColor: pantsColor, isPolice: isPolice)
        if let asset = customAsset {
            visualRig.applyCustomUSDZ(asset)
        }
        root.addChild(visualRig.root)
    }
}

// MARK: - AI Traffic, Pedestrians, Carjacking & 3-Star Wanted Police System

@MainActor
final class TrafficAndAISystem {
    let vehiclesRoot = Entity()
    let pedestriansRoot = Entity()

    private(set) var vehicles: [VehicleActor] = []
    private(set) var pedestrians: [PedestrianActor] = []

    // Wanted System ("Aranma Seviyesi": 0...3 stars)
    private(set) var wantedStars: Int = 0
    private(set) var wantedEscapeTimer: Float = 0
    private let escapeDuration: Float = 18.0
    var wantedCooldownProgress: Float {
        wantedStars > 0 ? clampf(wantedEscapeTimer / escapeDuration, 0, 1) : 0
    }

    private let city: CityWorldData
    private let vehiclePhysics: VehiclePhysicsSystem
    private var nextVehicleID: Int = 1
    private var nextPedID: Int = 1
    private var rng = SeededGenerator(seed: 202612)

    private let targetTrafficCount = 10 // Lively local traffic (incl. 3 police cruisers) tuned for locked 60 FPS
    private let targetPedCount = 12     // Animated skeletal pedestrians kept close to player for 60 FPS
    private let desiredPoliceCount = 3
    private var dynamicWakeTimers: [Int: Float] = [:]

    /// Asset lookup callbacks injected from AssetImporterManager / GitHub Sync
    var vehicleAssetProvider: ((VehicleClass) -> NormalizedAsset?)?
    var pedestrianAssetProvider: ((Bool, Int) -> NormalizedAsset?)?

    var onToastMessage: ((String) -> Void)?
    var onImpactSound: ((Float) -> Void)?

    init(city: CityWorldData, vehiclePhysics: VehiclePhysicsSystem) {
        self.city = city
        self.vehiclePhysics = vehiclePhysics
        vehiclesRoot.name = "VehiclesRoot"
        pedestriansRoot.name = "PedestriansRoot"
    }

    /// Wakes a kinematically cruising AI vehicle into full dynamic 4-wheel physics when struck by the player.
    func wakeVehicleOnCollision(entity: Entity) {
        if let v = vehicles.first(where: { $0.chassis === entity && !$0.isPlayerControlled }) {
            v.setPhysicsMode(.dynamic)
            dynamicWakeTimers[v.id] = 4.5
        }
    }

    // MARK: Initial Population Around Spawn Point

    /// Spawns the hero starter Classic Heavy Mafia Sedan parked curb-side right beside the player on Downtown Grand Ave.
    func spawnStarterHeroCar(near playerPos: SIMD3<Float>, weather: WeatherMode) {
        guard vehicles.isEmpty else { return }
        var starterPos = SIMD3<Float>(
            playerPos.x + 5.2,
            city.fallbackDrivableHeight(at: SIMD3<Float>(playerPos.x + 5.2, playerPos.y, playerPos.z + 1.5)) + 0.24,
            playerPos.z + 1.5
        )
        var starterYaw: Float = -0.78
        if let near = city.nearestRoad(x: playerPos.x, z: playerPos.z, includeElevated: false) {
            let sample = city.splines[near.splineIndex].samples[near.sampleIndex]
            let lanePt = sample.position + sample.right * (sample.roadHalfWidth * 0.56) + sample.tangent * 3.5
            starterPos = SIMD3<Float>(lanePt.x, sample.position.y + 0.24, lanePt.z)
            starterYaw = atan2(sample.tangent.x, sample.tangent.z)
        }
        let starterCar = spawnVehicle(
            vehicleClass: .mafiaSedan,
            position: starterPos,
            yaw: starterYaw,
            isParked: true,
            hasAIDriver: false,
            weather: weather
        )
        starterCar.isParked = true
    }

    /// Populates active AI traffic & police vehicles and sidewalk pedestrians progressively after Frame 1 renders.
    func populateTrafficAndPedestrians(around playerPos: SIMD3<Float>, weather: WeatherMode) {
        // 1. Spawn active AI traffic vehicles (including patrolling Police Cruisers)
        for idx in 0..<targetTrafficCount {
            let vClass: VehicleClass
            if idx < desiredPoliceCount {
                vClass = .policeCruiser
            } else {
                let pool = VehicleClass.civilianTrafficPool
                vClass = pool[rng.nextInt(in: 0...(pool.count - 1))]
            }
            if let spawn = pickTrafficSpawn(near: playerPos, minDist: 36, maxDist: 205) {
                let car = spawnVehicle(
                    vehicleClass: vClass,
                    position: spawn.pos,
                    yaw: spawn.yaw,
                    isParked: false,
                    hasAIDriver: true,
                    weather: weather
                )
                car.aiSplineIndex = spawn.splineIndex
                car.aiSampleIndex = spawn.sampleIndex
                car.aiDirection = spawn.dir
                car.aiLaneSign = spawn.laneSign
                car.aiTargetSpeedMS = rng.nextFloat(in: 11.5...16.5)
            }
        }

        // 2. Spawn active pedestrians walking sidewalks near the player
        for _ in 0..<targetPedCount {
            spawnPedestrianNear(playerPos, minDist: 14, maxDist: 115)
        }
    }

    private func spawnVehicle(
        vehicleClass: VehicleClass,
        position: SIMD3<Float>,
        yaw: Float,
        isParked: Bool,
        hasAIDriver: Bool,
        weather: WeatherMode
    ) -> VehicleActor {
        let palette: [SIMD3<Float>] = [
            vehicleClass.defaultPaintColor,
            SIMD3<Float>(0.14, 0.16, 0.19),
            SIMD3<Float>(0.28, 0.24, 0.20),
            SIMD3<Float>(0.10, 0.20, 0.26),
            SIMD3<Float>(0.42, 0.12, 0.11),
            SIMD3<Float>(0.54, 0.56, 0.58)
        ]
        let color: SIMD3<Float> = (vehicleClass == .cityTaxi || vehicleClass == .policeCruiser)
            ? vehicleClass.defaultPaintColor
            : palette[rng.nextInt(in: 0...(palette.count - 1))]

        let asset = vehicleAssetProvider?(vehicleClass)
        let actor = VehicleActor(
            id: nextVehicleID,
            vehicleClass: vehicleClass,
            paintRGB: color,
            spawnPosition: position,
            spawnYaw: yaw,
            normalizedAsset: asset
        )
        nextVehicleID += 1
        actor.isParked = isParked
        actor.hasAIDriver = hasAIDriver
        actor.setHeadlights(weather.headlightsRecommended && hasAIDriver)

        vehiclesRoot.addChild(actor.chassis)
        vehicles.append(actor)
        return actor
    }

    func hotSwapVehicleModels(for vehicleClass: VehicleClass, asset: NormalizedAsset) {
        for v in vehicles where v.vehicleClass == vehicleClass {
            v.applyNormalizedUSDZ(asset)
        }
    }

    func hotSwapPedestrianModels(isPolice: Bool, asset: NormalizedAsset) {
        for p in pedestrians where p.isPolice == isPolice {
            p.visualRig.applyCustomUSDZ(asset)
        }
    }

    func updateWeatherForAI(_ weather: WeatherMode) {
        for v in vehicles where !v.isPlayerControlled {
            v.setHeadlights(weather.headlightsRecommended && v.hasAIDriver)
        }
    }

    // MARK: Wanted Stars Escalation & Cooling

    func addWantedStars(_ delta: Int, reason: String) {
        let newLevel = min(3, max(wantedStars, wantedStars + delta))
        if newLevel > wantedStars {
            wantedStars = newLevel
            onToastMessage?("ARANMA SEVİYESİ \(wantedStars)★ — \(reason)")
        }
        wantedEscapeTimer = 0
    }

    func clearWanted() {
        wantedStars = 0
        wantedEscapeTimer = 0
        for v in vehicles where v.vehicleClass == .policeCruiser && !v.isPlayerControlled {
            v.isPolicePursuing = false
            v.sirenActive = false
        }
    }

    // MARK: Carjacking & Enter / Exit Flow

    func nearestEnterableVehicle(to position: SIMD3<Float>, maxDistance: Float = 5.2) -> VehicleActor? {
        var best: VehicleActor?
        var bestDist = maxDistance
        for v in vehicles where !v.isPlayerControlled {
            let d = simd_distance(position, v.chassis.position(relativeTo: nil))
            if d < bestDist {
                bestDist = d
                best = v
            }
        }
        return best
    }

    /// Executes GTA IV / Mafia carjacking: halts vehicle, pulls AI driver onto pavement stumbling away, hands control to player.
    func enterOrCarjackVehicle(
        _ vehicle: VehicleActor,
        player: PlayerCharacterController,
        weather: WeatherMode
    ) {
        let wasOccupied = vehicle.hasAIDriver
        let wasPolice = vehicle.vehicleClass == .policeCruiser

        vehicle.setPhysicsMode(.dynamic)
        dynamicWakeTimers.removeValue(forKey: vehicle.id)
        vehicle.isPlayerControlled = true
        vehicle.hasAIDriver = false
        vehicle.isParked = false
        vehicle.isPolicePursuing = false
        vehicle.carjackGraceTimer = 1.5
        vehicle.setHeadlights(weather.headlightsRecommended || vehicle.headlightsOn)

        // Dampen rolling speed briefly so player doesn't instantly crash on hijack
        if var motion = vehicle.chassis.components[PhysicsMotionComponent.self] {
            motion.linearVelocity *= 0.25
            vehicle.chassis.components.set(motion)
        }

        if wasOccupied {
            // Pull AI driver out onto the driver-side pavement stumbling/fleeing!
            let ejectPos = vehicle.driverDoorWorldPosition
            let groundY = city.fallbackDrivableHeight(at: ejectPos)
            let driverPos = SIMD3<Float>(ejectPos.x, groundY + 0.05, ejectPos.z)
            let fleeDir = simd_normalize(vehicle.worldRight * -1.0 + SIMD3<Float>(0, 0, 0.2))
            spawnEjectedDriver(at: driverPos, fleeDirection: fleeDir, isPolice: wasPolice)

            if wasPolice {
                addWantedStars(2, reason: "Polis aracı gasp edildi!")
            } else {
                addWantedStars(1, reason: "Araç gasp edildi!")
            }
        } else {
            onToastMessage?("\(vehicle.vehicleClass.turkishName) sürücüsüne geçildi")
        }

        player.setVisibleAndActive(false)
    }

    func exitVehicle(
        _ vehicle: VehicleActor,
        player: PlayerCharacterController
    ) {
        let exitPos = vehicle.driverDoorWorldPosition
        let groundY = city.fallbackDrivableHeight(at: exitPos)
        let safePos = SIMD3<Float>(exitPos.x, max(exitPos.y, groundY + 0.15), exitPos.z)

        let carVel = vehicle.chassis.components[PhysicsMotionComponent.self]?.linearVelocity ?? .zero
        let speed = simd_length(carVel)
        var launchVel = SIMD3<Float>.zero

        if speed > 8.5 {
            // High-speed dive out of moving car!
            launchVel = carVel * 0.55 + vehicle.worldRight * -3.5 + SIMD3<Float>(0, 2.4, 0)
            onToastMessage?("Yüksek hızda araçtan atladın!")
        }

        vehicle.isPlayerControlled = false
        vehicle.isParked = speed < 2.0
        vehicle.setHeadlights(false)
        player.facingYaw = atan2(vehicle.worldForward.x, vehicle.worldForward.z)
        player.setVisibleAndActive(true, at: safePos, launchVelocity: launchVel)
    }

    func triggerHornPanic(around origin: SIMD3<Float>) {
        for ped in pedestrians where ped.state == .strolling {
            if simd_distance(ped.root.position, origin) < 22.0 {
                ped.state = .fleeing
                ped.stateTimer = rng.nextFloat(in: 5.0...9.0)
                let away = ped.root.position - origin
                let flat = SIMD3<Float>(away.x, 0, away.z)
                if simd_length_squared(flat) > 0.01 {
                    let dir = simd_normalize(flat)
                    ped.yaw = atan2(dir.x, dir.z)
                }
            }
        }
    }

    // MARK: Frame Update (Traffic Physics, Police Pursuit, Pedestrian AI)

    func update(
        playerPosition: SIMD3<Float>,
        playerVehicle: VehicleActor?,
        scene: RealityKit.Scene,
        tuning: DrivingTuning,
        weather: WeatherMode,
        dt rawDt: Float
    ) -> (anyNearbyPoliceSiren: Bool, blips: [MinimapBlip]) {
        let dt = clampf(rawDt, 1.0 / 120.0, 1.0 / 30.0)
        var anyPoliceSiren = false
        var closestPursuingPoliceDist: Float = Float.greatestFiniteMagnitude
        var activePursuers = 0
        let maxPursuers = wantedStars == 0 ? 0 : (wantedStars == 1 ? 1 : (wantedStars == 2 ? 2 : 4))

        // Tick down post-collision dynamic wake timers
        if !dynamicWakeTimers.isEmpty {
            for key in Array(dynamicWakeTimers.keys) {
                let remaining = (dynamicWakeTimers[key] ?? 0) - dt
                if remaining <= 0 {
                    dynamicWakeTimers.removeValue(forKey: key)
                } else {
                    dynamicWakeTimers[key] = remaining
                }
            }
        }

        // 1. Update All Non-Player Vehicles (Hybrid Kinematic Cruising + Full Dynamic Pursuing / Collided / Nearby Parked)
        for v in vehicles {
            if v.isPlayerControlled {
                v.setPhysicsMode(.dynamic)
                if v.sirenActive { anyPoliceSiren = true }
                continue
            }

            let vPos = v.chassis.position(relativeTo: nil)
            let distToPlayer = simd_distance(vPos, playerPosition)

            // Recycle far-away AI traffic cleanly ahead of the player so local streets stay busy at 60 FPS
            if distToPlayer > 255.0 && !v.isParked {
                if let spawn = pickTrafficSpawn(near: playerPosition, minDist: 95, maxDist: 205) {
                    teleportVehicle(v, to: spawn.pos, yaw: spawn.yaw)
                    v.aiSplineIndex = spawn.splineIndex
                    v.aiSampleIndex = spawn.sampleIndex
                    v.aiDirection = spawn.dir
                    v.aiLaneSign = spawn.laneSign
                    v.aiStuckTimer = 0
                    v.health = 1.0
                    dynamicWakeTimers.removeValue(forKey: v.id)
                }
                continue
            }

            // Assign Police Cruisers to chase player when Wanted Stars > 0
            if v.vehicleClass == .policeCruiser && v.hasAIDriver {
                if wantedStars > 0 && activePursuers < maxPursuers {
                    v.isPolicePursuing = true
                    v.sirenActive = true
                    activePursuers += 1
                } else {
                    v.isPolicePursuing = false
                    v.sirenActive = false
                }
            }

            if v.sirenActive && distToPlayer < 160 {
                anyPoliceSiren = true
            }

            let isAwakeFromCrash = (dynamicWakeTimers[v.id] ?? 0) > 0
            let needsFullPhysics = v.isPolicePursuing || isAwakeFromCrash || (!v.hasAIDriver && distToPlayer < 85.0)

            if needsFullPhysics {
                v.setPhysicsMode(.dynamic)
                var cmd = VehicleDriveCommand()
                if v.hasAIDriver {
                    if v.isPolicePursuing {
                        closestPursuingPoliceDist = min(closestPursuingPoliceDist, distToPlayer)
                        cmd = computePolicePursuitCommand(police: v, targetPos: playerPosition, targetVehicle: playerVehicle, dt: dt)
                    } else {
                        cmd = computeSplineTrafficCommand(vehicle: v, playerPos: playerPosition, dt: dt)
                    }
                } else {
                    // Parked car holds handbrake gently
                    cmd.handbrake = true
                }
                vehiclePhysics.stepVehicle(v, command: cmd, scene: scene, tuning: tuning, weather: weather, dt: dt)
            } else if v.hasAIDriver {
                // Ambient cruising traffic runs kinematically along splines with live spinning/steering wheels (zero raycast cost -> 60 FPS!)
                v.setPhysicsMode(.kinematic)
                advanceAIVehicleKinematically(v, playerPos: playerPosition, dt: dt)
            } else {
                // Distant parked car sleeps kinematically until player approaches within 85m
                v.setPhysicsMode(.kinematic)
            }
        }

        // Wanted Escape Cooldown: if out of police visual range (> 145m) for 18 seconds, clear stars!
        if wantedStars > 0 {
            if closestPursuingPoliceDist > 145.0 {
                wantedEscapeTimer += dt
                if wantedEscapeTimer >= escapeDuration {
                    clearWanted()
                    onToastMessage?("Polis takibinden kurtuldun!")
                }
            } else {
                wantedEscapeTimer = max(0, wantedEscapeTimer - dt * 2.5)
            }
        }

        // 2. Update All Sidewalk Pedestrians + Vehicle Impact Detection
        updatePedestrians(playerPosition: playerPosition, playerVehicle: playerVehicle, dt: dt)

        // 3. Build lightweight Minimap Blips
        var blips: [MinimapBlip] = []
        blips.reserveCapacity(vehicles.count)
        for v in vehicles where !v.isPlayerControlled {
            let p = v.chassis.position(relativeTo: nil)
            if hypot(p.x - playerPosition.x, p.z - playerPosition.z) < 420 {
                let kind: MinimapBlip.Kind
                if v.vehicleClass == .policeCruiser {
                    kind = v.isPolicePursuing ? .policeChase : .policePatrol
                } else {
                    kind = v.isParked ? .parkedCar : .civilianCar
                }
                let fwd = v.worldForward
                blips.append(MinimapBlip(
                    id: v.id,
                    position: SIMD2<Float>(p.x, p.z),
                    yaw: atan2(fwd.x, fwd.z),
                    kind: kind
                ))
            }
        }

        return (anyPoliceSiren, blips)
    }

    // MARK: AI Steering & Police Pursuit Algorithms

    private func computeSplineTrafficCommand(vehicle: VehicleActor, playerPos: SIMD3<Float>, dt: Float) -> VehicleDriveCommand {
        guard vehicle.aiSplineIndex < city.splines.count else { return VehicleDriveCommand() }
        let spline = city.splines[vehicle.aiSplineIndex]
        let samples = spline.samples
        guard samples.count >= 2 else { return VehicleDriveCommand() }

        let pos = vehicle.chassis.position(relativeTo: nil)
        let currentSample = samples[max(0, min(samples.count - 1, vehicle.aiSampleIndex))]
        let laneOffset = currentSample.roadHalfWidth * 0.48 * vehicle.aiLaneSign
        let targetPt = currentSample.position + currentSample.right * laneOffset

        if simd_distance(SIMD2<Float>(pos.x, pos.z), SIMD2<Float>(targetPt.x, targetPt.z)) < 15.0 {
            var nextIdx = vehicle.aiSampleIndex + vehicle.aiDirection
            if spline.isClosedLoop {
                nextIdx = ((nextIdx % samples.count) + samples.count) % samples.count
            } else if nextIdx >= samples.count || nextIdx < 0 {
                // Reverse lane neatly at spline boundary
                vehicle.aiDirection *= -1
                vehicle.aiLaneSign *= -1
                nextIdx = max(0, min(samples.count - 1, vehicle.aiSampleIndex + vehicle.aiDirection))
            }
            vehicle.aiSampleIndex = nextIdx
        }

        // Look slightly ahead for smooth spline cornering
        let lookAheadIdx: Int
        if spline.isClosedLoop {
            lookAheadIdx = ((vehicle.aiSampleIndex + vehicle.aiDirection * 2) % samples.count + samples.count) % samples.count
        } else {
            lookAheadIdx = max(0, min(samples.count - 1, vehicle.aiSampleIndex + vehicle.aiDirection * 2))
        }
        let aimSample = samples[lookAheadIdx]
        let aimPos = aimSample.position + aimSample.right * (aimSample.roadHalfWidth * 0.48 * vehicle.aiLaneSign)

        let toTarget = aimPos - pos
        let flatDir = SIMD3<Float>(toTarget.x, 0, toTarget.z)
        guard simd_length_squared(flatDir) > 0.01 else { return VehicleDriveCommand() }
        let desiredDir = simd_normalize(flatDir)

        let fwd = vehicle.worldForward
        let right = vehicle.worldRight
        let crossSteer = simd_dot(desiredDir, right)
        let dotFwd = simd_dot(desiredDir, fwd)

        var cmd = VehicleDriveCommand()
        cmd.steer = clampf(crossSteer * 2.1, -1, 1)

        // Obstacle / Intersection braking: slow down if another vehicle or the player is directly ahead
        var desiredSpeed = min(vehicle.aiTargetSpeedMS, spline.speedLimitMS)
        if abs(crossSteer) > 0.35 {
            desiredSpeed *= 0.62 // Slow smoothly into tight turns & roundabout
        }

        for other in vehicles where other.id != vehicle.id {
            let delta = other.chassis.position(relativeTo: nil) - pos
            let d = simd_length(delta)
            if d < 18.0 && d > 0.1 {
                let dirOther = delta / d
                if simd_dot(dirOther, fwd) > 0.78 {
                    desiredSpeed = d < 9.0 ? 0.0 : min(desiredSpeed, 4.5)
                    break
                }
            }
        }

        if simd_distance(pos, playerPos) < 12.0 {
            let toP = simd_normalize(playerPos - pos)
            if simd_dot(toP, fwd) > 0.80 {
                desiredSpeed = 0.0
            }
        }

        if dotFwd < -0.25 {
            cmd.brakeReverse = 0.7
            cmd.steer = crossSteer >= 0 ? -1.0 : 1.0
        } else if vehicle.forwardSpeedMS < desiredSpeed - 1.0 {
            cmd.throttle = clampf((desiredSpeed - vehicle.forwardSpeedMS) * 0.16, 0.18, 0.72)
        } else if vehicle.forwardSpeedMS > desiredSpeed + 1.5 {
            cmd.brakeReverse = clampf((vehicle.forwardSpeedMS - desiredSpeed) * 0.20, 0.15, 0.85)
        }

        // Unstick recovery if wedged after a crash
        if vehicle.speedMS < 0.6 && desiredSpeed > 3.0 {
            vehicle.aiStuckTimer += dt
            if vehicle.aiStuckTimer > 2.2 {
                cmd.throttle = 0
                cmd.brakeReverse = 0.85
                cmd.steer = -cmd.steer
                if vehicle.aiStuckTimer > 3.8 {
                    vehicle.aiStuckTimer = 0
                }
            }
        } else {
            vehicle.aiStuckTimer = 0
        }

        return cmd
    }

    private func computePolicePursuitCommand(
        police: VehicleActor,
        targetPos: SIMD3<Float>,
        targetVehicle: VehicleActor?,
        dt: Float
    ) -> VehicleDriveCommand {
        let pos = police.chassis.position(relativeTo: nil)
        // Predictive intercept lead point for aggressive PIT maneuver / ramming!
        var interceptTarget = targetPos
        if let tv = targetVehicle, let tMotion = tv.chassis.components[PhysicsMotionComponent.self] {
            let leadTime = clampf(simd_distance(pos, targetPos) / 36.0, 0.15, 1.4)
            interceptTarget += tMotion.linearVelocity * leadTime
        }

        let toTarget = interceptTarget - pos
        let flat = SIMD3<Float>(toTarget.x, 0, toTarget.z)
        guard simd_length_squared(flat) > 0.1 else { return VehicleDriveCommand() }
        let desiredDir = simd_normalize(flat)
        let fwd = police.worldForward
        let right = police.worldRight

        let steerErr = simd_dot(desiredDir, right)
        let dotFwd = simd_dot(desiredDir, fwd)

        var cmd = VehicleDriveCommand()
        if dotFwd < -0.2 {
            // 3-point turn / reverse whip around to face fleeing suspect
            cmd.brakeReverse = 0.85
            cmd.steer = steerErr >= 0 ? -1.0 : 1.0
        } else {
            cmd.steer = clampf(steerErr * 2.4, -1.0, 1.0)
            let pursuitTopSpeed: Float = wantedStars >= 3 ? 38.0 : (wantedStars == 2 ? 31.0 : 25.0)
            if police.forwardSpeedMS < pursuitTopSpeed {
                cmd.throttle = abs(steerErr) > 0.55 ? 0.52 : 0.92
            }
        }

        // Unstick if pinned against wall or vehicle
        if police.speedMS < 0.8 {
            police.aiStuckTimer += dt
            if police.aiStuckTimer > 1.6 {
                cmd.throttle = 0
                cmd.brakeReverse = 0.9
                cmd.steer = steerErr >= 0 ? -1.0 : 1.0
                if police.aiStuckTimer > 3.0 {
                    police.aiStuckTimer = 0
                }
            }
        } else {
            police.aiStuckTimer = 0
        }
        return cmd
    }

    private func advanceAIVehicleKinematically(_ vehicle: VehicleActor, playerPos: SIMD3<Float>, dt: Float) {
        guard vehicle.aiSplineIndex < city.splines.count else { return }
        let spline = city.splines[vehicle.aiSplineIndex]
        let samples = spline.samples
        guard samples.count >= 2 else { return }

        let pos = vehicle.chassis.position(relativeTo: nil)
        let curIdx = max(0, min(samples.count - 1, vehicle.aiSampleIndex))
        let targetSample = samples[curIdx]
        let laneOffset = targetSample.roadHalfWidth * 0.48 * vehicle.aiLaneSign
        let targetPt = targetSample.position + targetSample.right * laneOffset + SIMD3<Float>(0, 0.10, 0)

        let flatDist = hypot(targetPt.x - pos.x, targetPt.z - pos.z)
        if flatDist < 12.0 {
            if spline.isClosedLoop {
                vehicle.aiSampleIndex = ((vehicle.aiSampleIndex + vehicle.aiDirection) % samples.count + samples.count) % samples.count
            } else {
                let next = vehicle.aiSampleIndex + vehicle.aiDirection
                if next < 0 || next >= samples.count {
                    vehicle.aiDirection *= -1
                    vehicle.aiLaneSign *= -1
                } else {
                    vehicle.aiSampleIndex = next
                }
            }
        }

        let aimIdx: Int
        if spline.isClosedLoop {
            aimIdx = ((vehicle.aiSampleIndex + vehicle.aiDirection) % samples.count + samples.count) % samples.count
        } else {
            aimIdx = max(0, min(samples.count - 1, vehicle.aiSampleIndex + vehicle.aiDirection))
        }
        let aimSample = samples[aimIdx]
        let aimPt = aimSample.position + aimSample.right * (aimSample.roadHalfWidth * 0.48 * vehicle.aiLaneSign) + SIMD3<Float>(0, 0.10, 0)

        let delta = aimPt - pos
        let flatDelta = SIMD3<Float>(delta.x, 0, delta.z)
        let flatLen = simd_length(flatDelta)
        guard flatLen > 0.05 else {
            vehiclePhysics.animateWheelsKinematically(vehicle, speedMS: 0, steerAngle: 0, dt: dt)
            return
        }

        let dirXZ = flatDelta / flatLen
        let fwd = vehicle.worldForward
        let right = vehicle.worldRight
        let crossSteer = simd_dot(dirXZ, right)

        // Yield smoothly for vehicles or the player directly ahead
        var desiredSpeed = min(vehicle.aiTargetSpeedMS, spline.speedLimitMS)
        if abs(crossSteer) > 0.30 {
            desiredSpeed *= 0.65
        }
        for other in vehicles where other.id != vehicle.id {
            let dVec = other.chassis.position(relativeTo: nil) - pos
            let d = simd_length(dVec)
            if d < 16.5 && d > 0.1 {
                if simd_dot(dVec / d, fwd) > 0.78 {
                    desiredSpeed = d < 9.0 ? 0.0 : min(desiredSpeed, 4.0)
                    break
                }
            }
        }
        let dPlayer = simd_distance(pos, playerPos)
        if dPlayer < 13.0 && dPlayer > 0.1 {
            if simd_dot((playerPos - pos) / dPlayer, fwd) > 0.78 {
                desiredSpeed = 0.0
            }
        }

        let accelRate: Float = desiredSpeed < vehicle.forwardSpeedMS ? 6.5 : 3.2
        let nextSpeed = lerpf(vehicle.forwardSpeedMS, desiredSpeed, clampf(accelRate * dt, 0, 1))
        vehicle.brakeLightsLit = (desiredSpeed < vehicle.forwardSpeedMS - 1.2) || (desiredSpeed < 0.5)

        // Smoothly follow spline position + road elevation & gentle slope pitch
        let nextXZ = SIMD2<Float>(pos.x, pos.z) + SIMD2<Float>(dirXZ.x, dirXZ.z) * (nextSpeed * dt)
        let roadY = targetSample.position.y + 0.10
        let nextY = lerpf(pos.y, roadY, clampf(10.0 * dt, 0, 1))
        vehicle.chassis.position = SIMD3<Float>(nextXZ.x, nextY, nextXZ.y)

        let targetYaw = atan2(dirXZ.x, dirXZ.z)
        let slopePitch = clampf(-atan2(delta.y, max(flatLen, 1.0)), -0.22, 0.22)
        let targetOrient = simd_quatf(angle: targetYaw, axis: [0, 1, 0]) * simd_quatf(angle: slopePitch, axis: [1, 0, 0])
        vehicle.chassis.orientation = simd_slerp(vehicle.chassis.orientation, targetOrient, clampf(6.5 * dt, 0, 1))

        let visualSteer = clampf(-crossSteer * 0.65, -0.45, 0.45)
        vehiclePhysics.animateWheelsKinematically(vehicle, speedMS: nextSpeed, steerAngle: visualSteer, dt: dt)
    }

    // MARK: Sidewalk Pedestrians AI & Impact Physics

    private func spawnPedestrianNear(_ origin: SIMD3<Float>, minDist: Float, maxDist: Float) {
        guard let spot = pickSidewalkSpawn(near: origin, minDist: minDist, maxDist: maxDist) else { return }
        let isPolice = (nextPedID % 9 == 0)
        let coatPalette: [UIColor] = [
            UIColor(red: 0.24, green: 0.22, blue: 0.20, alpha: 1.0),
            UIColor(red: 0.38, green: 0.28, blue: 0.20, alpha: 1.0),
            UIColor(red: 0.16, green: 0.20, blue: 0.26, alpha: 1.0),
            UIColor(red: 0.34, green: 0.16, blue: 0.15, alpha: 1.0),
            UIColor(red: 0.28, green: 0.30, blue: 0.26, alpha: 1.0)
        ]
        let coat = isPolice
            ? UIColor(red: 0.08, green: 0.14, blue: 0.26, alpha: 1.0)
            : coatPalette[rng.nextInt(in: 0...(coatPalette.count - 1))]
        let pants = UIColor(red: 0.13, green: 0.14, blue: 0.17, alpha: 1.0)
        let asset = pedestrianAssetProvider?(isPolice, nextPedID)

        let ped = PedestrianActor(
            id: nextPedID,
            isPolice: isPolice,
            splineIndex: spot.splineIndex,
            sampleIndex: spot.sampleIndex,
            direction: spot.dir,
            sidewalkSide: spot.side,
            position: spot.pos,
            coatColor: coat,
            pantsColor: pants,
            customAsset: asset
        )
        nextPedID += 1
        pedestriansRoot.addChild(ped.root)
        pedestrians.append(ped)
    }

    private func spawnEjectedDriver(at pos: SIMD3<Float>, fleeDirection: SIMD3<Float>, isPolice: Bool) {
        let coat = isPolice
            ? UIColor(red: 0.08, green: 0.14, blue: 0.26, alpha: 1.0)
            : UIColor(red: 0.32, green: 0.26, blue: 0.20, alpha: 1.0)
        let asset = pedestrianAssetProvider?(isPolice, nextPedID)
        let ped = PedestrianActor(
            id: nextPedID,
            isPolice: isPolice,
            splineIndex: 0,
            sampleIndex: 0,
            direction: 1,
            sidewalkSide: 1.0,
            position: pos,
            coatColor: coat,
            pantsColor: UIColor(white: 0.15, alpha: 1.0),
            customAsset: asset
        )
        nextPedID += 1
        ped.state = .fleeing
        ped.stateTimer = 10.0
        ped.yaw = atan2(fleeDirection.x, fleeDirection.z)
        ped.velocity = fleeDirection * 4.2
        pedestriansRoot.addChild(ped.root)
        pedestrians.append(ped)

        // Cap extra ejected drivers so pedestrian count stays steady for 60 FPS
        if pedestrians.count > 24, let oldest = pedestrians.first {
            oldest.root.removeFromParent()
            pedestrians.removeFirst()
        }
    }

    private func updatePedestrians(playerPosition: SIMD3<Float>, playerVehicle: VehicleActor?, dt: Float) {
        for ped in pedestrians {
            let pPos = ped.root.position
            let distToPlayer = simd_distance(pPos, playerPosition)

            if distToPlayer > 145.0 {
                if let spot = pickSidewalkSpawn(near: playerPosition, minDist: 42, maxDist: 118) {
                    ped.splineIndex = spot.splineIndex
                    ped.sampleIndex = spot.sampleIndex
                    ped.direction = spot.dir
                    ped.sidewalkSide = spot.side
                    ped.root.position = spot.pos
                    ped.root.orientation = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
                    ped.state = .strolling
                    ped.tumbleAngle = 0
                }
                continue
            }

            let visibleNow = distToPlayer < 115.0
            if ped.root.isEnabled != visibleNow {
                ped.root.isEnabled = visibleNow
            }
            if !visibleNow { continue }

            // Check vehicle impact against upright pedestrians
            if ped.state != .tumbled {
                for v in vehicles {
                    let vPos = v.chassis.position(relativeTo: nil)
                    let dx = pPos.x - vPos.x
                    let dz = pPos.z - vPos.z
                    let distSq = dx * dx + dz * dz
                    if distSq < 4.4 && abs(pPos.y - vPos.y) < 2.2 {
                        if v.speedMS > 3.2 {
                            // Physics tumble impulse on vehicle impact!
                            let carVel = v.chassis.components[PhysicsMotionComponent.self]?.linearVelocity ?? (v.worldForward * v.speedMS)
                            let away = simd_normalize(SIMD3<Float>(dx, 0, dz) + SIMD3<Float>(0.01, 0, 0.01))
                            ped.state = .tumbled
                            ped.stateTimer = 4.5
                            ped.velocity = carVel * 0.75 + away * 3.8 + SIMD3<Float>(0, clampf(v.speedMS * 0.35, 3.0, 7.5), 0)
                            ped.tumbleSpinAxis = simd_normalize(SIMD3<Float>(-away.z, 0.25, away.x))
                            onImpactSound?(clampf(v.speedMS / 18.0, 0.25, 0.9))

                            if v.isPlayerControlled {
                                addWantedStars(1, reason: ped.isPolice ? "Polis memuruna çarpıldı!" : "Yayaya çarpıldı!")
                                triggerHornPanic(around: pPos)
                            }
                            break
                        } else if v.speedMS > 1.0 && distSq < 9.0 {
                            // Nearby vehicle scares pedestrian into fleeing
                            ped.state = .fleeing
                            ped.stateTimer = 5.0
                            ped.yaw = atan2(dx, dz)
                        }
                    }
                }
            }

            switch ped.state {
            case .strolling:
                guard ped.splineIndex < city.splines.count else { continue }
                let spline = city.splines[ped.splineIndex]
                let samples = spline.samples
                guard !samples.isEmpty else { continue }
                let s = samples[max(0, min(samples.count - 1, ped.sampleIndex))]
                let targetXZ = s.position + s.right * (ped.sidewalkSide * (s.roadHalfWidth + s.sidewalkWidth * 0.52))
                let targetY = s.position.y + s.curbHeight + 0.04
                let target = SIMD3<Float>(targetXZ.x, targetY, targetXZ.z)

                let toT = target - pPos
                let flatDist = hypot(toT.x, toT.z)
                if flatDist < 2.2 {
                    var next = ped.sampleIndex + ped.direction
                    if spline.isClosedLoop {
                        next = ((next % samples.count) + samples.count) % samples.count
                    } else if next < 0 || next >= samples.count {
                        ped.direction *= -1
                        next = max(0, min(samples.count - 1, ped.sampleIndex + ped.direction))
                    }
                    ped.sampleIndex = next
                } else {
                    let walkSpeed: Float = 1.45
                    let dir = SIMD3<Float>(toT.x / flatDist, 0, toT.z / flatDist)
                    let newPos = SIMD3<Float>(
                        pPos.x + dir.x * walkSpeed * dt,
                        lerpf(pPos.y, targetY, clampf(8.0 * dt, 0, 1)),
                        pPos.z + dir.z * walkSpeed * dt
                    )
                    ped.root.position = newPos
                    ped.yaw = atan2(dir.x, dir.z)
                    ped.visualRig.root.orientation = simd_quatf(angle: ped.yaw, axis: [0, 1, 0])
                    ped.visualRig.animateLocomotion(speedMS: walkSpeed, isGrounded: true, dt: dt)
                }

            case .fleeing:
                ped.stateTimer -= dt
                let runSpeed: Float = 5.4
                let dir = SIMD3<Float>(sin(ped.yaw), 0, cos(ped.yaw))
                let nextX = pPos.x + dir.x * runSpeed * dt
                let nextZ = pPos.z + dir.z * runSpeed * dt
                let groundY = city.fallbackDrivableHeight(at: SIMD3<Float>(nextX, pPos.y, nextZ))
                ped.root.position = SIMD3<Float>(nextX, lerpf(pPos.y, groundY + 0.08, clampf(10.0 * dt, 0, 1)), nextZ)
                ped.visualRig.root.orientation = simd_quatf(angle: ped.yaw, axis: [0, 1, 0])
                ped.visualRig.animateLocomotion(speedMS: runSpeed, isGrounded: true, dt: dt)
                if ped.stateTimer <= 0 {
                    ped.state = .strolling
                }

            case .tumbled:
                ped.stateTimer -= dt
                ped.velocity.y -= 15.5 * dt
                var nextPos = pPos + ped.velocity * dt
                let floorY = city.fallbackDrivableHeight(at: nextPos) + 0.22
                if nextPos.y <= floorY {
                    nextPos.y = floorY
                    ped.velocity.y = abs(ped.velocity.y) > 2.0 ? -ped.velocity.y * 0.25 : 0
                    ped.velocity.x *= max(0, 1.0 - 5.5 * dt)
                    ped.velocity.z *= max(0, 1.0 - 5.5 * dt)
                } else {
                    ped.tumbleAngle += dt * 7.5
                }
                ped.root.position = nextPos
                ped.visualRig.root.orientation = simd_quatf(angle: min(ped.tumbleAngle, Float.pi * 0.5), axis: ped.tumbleSpinAxis)
                if ped.stateTimer <= 0 {
                    // Get back up and flee
                    ped.tumbleAngle = 0
                    ped.state = .fleeing
                    ped.stateTimer = 6.0
                }
            }
        }
    }

    // MARK: Spawn Location Helpers

    private struct TrafficSpawnPoint {
        let pos: SIMD3<Float>
        let yaw: Float
        let splineIndex: Int
        let sampleIndex: Int
        let dir: Int
        let laneSign: Float
    }

    private func pickTrafficSpawn(near center: SIMD3<Float>, minDist: Float, maxDist: Float) -> TrafficSpawnPoint? {
        for _ in 0..<45 {
            let sIdx = rng.nextInt(in: 0...(city.splines.count - 1))
            let spline = city.splines[sIdx]
            guard spline.samples.count >= 4 else { continue }
            let idx = rng.nextInt(in: 1...(spline.samples.count - 2))
            let sample = spline.samples[idx]
            let dist = simd_distance(SIMD2<Float>(sample.position.x, sample.position.z), SIMD2<Float>(center.x, center.z))
            guard dist >= minDist && dist <= maxDist else { continue }

            let dir = spline.isOneWay ? 1 : (rng.nextFloat() < 0.5 ? 1 : -1)
            let laneSign: Float = dir == 1 ? 1.0 : -1.0
            let pos = sample.position + sample.right * (sample.roadHalfWidth * 0.48 * laneSign) + SIMD3<Float>(0, 0.36, 0)

            // Ensure not overlapping an existing car
            let clear = vehicles.allSatisfy { simd_distance($0.chassis.position(relativeTo: nil), pos) > 14.0 }
            guard clear else { continue }

            let tan = sample.tangent * Float(dir)
            let yaw = atan2(tan.x, tan.z)
            return TrafficSpawnPoint(pos: pos, yaw: yaw, splineIndex: sIdx, sampleIndex: idx, dir: dir, laneSign: laneSign)
        }
        return nil
    }

    private struct SidewalkSpawnPoint {
        let pos: SIMD3<Float>
        let splineIndex: Int
        let sampleIndex: Int
        let dir: Int
        let side: Float
    }

    private func pickSidewalkSpawn(near center: SIMD3<Float>, minDist: Float, maxDist: Float) -> SidewalkSpawnPoint? {
        for _ in 0..<40 {
            let sIdx = rng.nextInt(in: 0...(city.splines.count - 1))
            let spline = city.splines[sIdx]
            guard !spline.isElevated && !spline.isBridge && spline.samples.count >= 4 else { continue }
            let idx = rng.nextInt(in: 1...(spline.samples.count - 2))
            let sample = spline.samples[idx]
            let dist = simd_distance(SIMD2<Float>(sample.position.x, sample.position.z), SIMD2<Float>(center.x, center.z))
            guard dist >= minDist && dist <= maxDist else { continue }

            let side: Float = rng.nextFloat() < 0.5 ? 1.0 : -1.0
            let offset = sample.right * (side * (sample.roadHalfWidth + sample.sidewalkWidth * 0.55))
            let pos = SIMD3<Float>(sample.position.x + offset.x, sample.position.y + sample.curbHeight + 0.06, sample.position.z + offset.z)
            let dir = rng.nextFloat() < 0.5 ? 1 : -1
            return SidewalkSpawnPoint(pos: pos, splineIndex: sIdx, sampleIndex: idx, dir: dir, side: side)
        }
        return nil
    }

    private func teleportVehicle(_ vehicle: VehicleActor, to pos: SIMD3<Float>, yaw: Float) {
        vehicle.chassis.position = pos
        vehicle.chassis.orientation = simd_quatf(angle: yaw, axis: [0, 1, 0])
        vehicle.chassis.components.set(PhysicsMotionComponent(linearVelocity: .zero, angularVelocity: .zero))
    }
}
