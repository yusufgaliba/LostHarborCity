import SwiftUI
import RealityKit
import simd

// MARK: - Main Game World Orchestrator (@MainActor Isolated)

@MainActor
final class LostHarborWorldController: ObservableObject {
    let city = CityWorldData()
    let materials = MaterialCatalog()
    let atmosphere = AtmosphereController()
    let input = ControlInputState()
    let hud = GameHUDState()

    let chunkStreamer: ChunkStreamer
    let vehiclePhysics: VehiclePhysicsSystem
    let aiSystem: TrafficAndAISystem
    let audioEngine = ProceduralAudioEngine()
    let assetManager = AssetImporterManager()
    let githubSync: GitHubAssetSyncManager
    let gamepadManager = GameControllerManager()

    let worldRoot = Entity()
    let cameraEntity = PerspectiveCamera()
    private(set) var playerController: PlayerCharacterController?

    private var activePlayerVehicle: VehicleActor?
    private var updateSubscription: EventSubscription?
    private var collisionSubscription: EventSubscription?
    private var bootstrapTask: Task<Void, Never>?
    private var isBootstrapped = false

    // Camera state (framed behind player looking directly at starter Mafia Sedan & Downtown skyline)
    private var orbitYaw: Float = 1.20
    private var orbitPitch: Float = 0.24
    private var smoothedCameraPos: SIMD3<Float> = SIMD3<Float>(63.8, 3.6, 16.4)
    private var smoothedLookTarget: SIMD3<Float> = SIMD3<Float>(70.0, 2.7, 18.7)
    private var cameraShakeEnergy: Float = 0

    // Performance & UI throttling counters
    private var frameCounter: Int = 0
    private var fpsAccumTime: Float = 0
    private var hudSyncTimer: Float = 0
    private var hornHeldTimer: Float = 0
    private var flashTimer: Float = 0

    // Spawn near Downtown Roundabout Plaza overlooking Grand Ave & Harbor Bridge
    private let spawnPoint = SIMD3<Float>(68.0, 1.8, 18.0)
    private var safeSpawnPosition = SIMD3<Float>(68.0, 1.35, 18.0)

    init() {
        // Keep init() 100% free of RealityKit MeshResource/ShapeResource/ModelEntity allocations
        // so SwiftUI @StateObject creation never touches Metal before RealityView boots.
        chunkStreamer = ChunkStreamer(city: city, materials: materials)
        vehiclePhysics = VehiclePhysicsSystem(city: city)
        aiSystem = TrafficAndAISystem(city: city, vehiclePhysics: vehiclePhysics)
        githubSync = GitHubAssetSyncManager(assetManager: assetManager)

        worldRoot.name = "LostHarborWorldRoot"
        cameraEntity.name = "MainPerspectiveCamera"
        hud.githubManifestURL = githubSync.manifestURLString
        wireCallbacks()
    }

    private func wireCallbacks() {
        chunkStreamer.customBuildingTemplateProvider = { [weak assetManager] category, idx in
            assetManager?.buildingTemplate(categoryKey: category, index: idx)
        }

        aiSystem.vehicleAssetProvider = { [weak assetManager] vClass in
            assetManager?.vehicleAsset(for: vClass)
        }

        aiSystem.pedestrianAssetProvider = { [weak assetManager] isPolice, seed in
            assetManager?.pedestrianAsset(isPolice: isPolice, seed: seed)
        }

        aiSystem.onToastMessage = { [weak hud] msg in
            hud?.showToast(msg)
        }

        aiSystem.onImpactSound = { [weak audioEngine] intensity in
            audioEngine?.triggerImpact(intensity: intensity)
        }

        // Live hot-swap into the running RealityView scene whenever a .usdz loads from disk or GitHub!
        assetManager.onAssetUpdated = { [weak self] slotKey, asset in
            guard let self else { return }
            self.applyHotSwappedAsset(slotKey: slotKey, asset: asset)
            self.hud.loadedAssetSummary = self.assetManager.statusSummaryMap()
        }
    }

    private func applyHotSwappedAsset(slotKey: String, asset: NormalizedAsset) {
        if slotKey == "player" {
            playerController?.visualRig.applyCustomUSDZ(asset)
        } else if slotKey == "npc_police" {
            aiSystem.hotSwapPedestrianModels(isPolice: true, asset: asset)
        } else if slotKey == "npc_pool" {
            aiSystem.hotSwapPedestrianModels(isPolice: false, asset: asset)
        } else if let vClass = VehicleClass(rawValue: slotKey) {
            aiSystem.hotSwapVehicleModels(for: vClass, asset: asset)
        } else if slotKey.hasPrefix("building_") {
            chunkStreamer.refreshCustomBuildings()
        }
    }

    // MARK: Immediate Frame-1 Scene Mount + Non-Blocking Progressive Bootstrap

    /// Synchronously builds the live playable Frame-1 scene (sky, lighting, solid starter street pad, player & Mafia Sedan)
    /// so RealityView renders live 3D in <25ms with ZERO blocking awaits or infinite spinner hangs in Swift Playgrounds.
    func prepareImmediateScene() -> Bool {
        guard !isBootstrapped else { return false }
        isBootstrapped = true

        // 1. Configure virtual perspective camera
        var camComp = PerspectiveCameraComponent()
        camComp.near = 0.16
        camComp.far = 1650.0
        camComp.fieldOfViewInDegrees = 64.0
        cameraEntity.components.set(camComp)

        // 2. Allocate atmosphere lighting/sky & vehicle spark pool now that RealityView is active
        atmosphere.setupIfNeeded()
        atmosphere.apply(weather: hud.weatherMode, materials: materials)
        vehiclePhysics.prepareIfNeeded()

        // 3. Instantiate grounded player on Downtown Grand Avenue sidewalk overlooking Roundabout Monument & curb-parked Buick
        var safeSpawn = SIMD3<Float>(spawnPoint.x, city.fallbackDrivableHeight(at: spawnPoint) + 0.16, spawnPoint.z)
        if let grandAve = city.splines.first(where: { $0.kind == .grandBoulevard && $0.samples.count > 10 }) {
            // Find the sample ~92m from the Downtown Roundabout Plaza along Grand Avenue
            var bestIdx = 0
            var bestErr: Float = .greatestFiniteMagnitude
            for (idx, s) in grandAve.samples.enumerated() {
                let d = hypot(s.position.x - CityWorldData.roundaboutCenter.x, s.position.z - CityWorldData.roundaboutCenter.y)
                let err = abs(d - 92.0)
                if err < bestErr && s.position.x > 0 {
                    bestErr = err
                    bestIdx = idx
                }
            }
            let s = grandAve.samples[bestIdx]
            let sidewalkPt = s.position + s.right * (s.roadHalfWidth + s.sidewalkWidth * 0.48)
            safeSpawn = SIMD3<Float>(sidewalkPt.x, s.position.y + 0.12 + s.curbHeight + 0.06, sidewalkPt.z)
            orbitYaw = atan2(s.tangent.x, s.tangent.z)
        }
        safeSpawnPosition = safeSpawn

        let pc = PlayerCharacterController(city: city, spawnPosition: safeSpawn, initialYaw: orbitYaw)
        self.playerController = pc

        chunkStreamer.mountStarterPad(at: safeSpawn)
        aiSystem.spawnStarterHeroCar(near: safeSpawn, weather: hud.weatherMode)

        // 4. Assemble root scene hierarchy (cameraEntity is added directly to RealityView content)
        worldRoot.addChild(atmosphere.rootEntity)
        worldRoot.addChild(chunkStreamer.rootEntity)
        worldRoot.addChild(vehiclePhysics.vfxRootEntity)
        worldRoot.addChild(aiSystem.vehiclesRoot)
        worldRoot.addChild(aiSystem.pedestriansRoot)
        worldRoot.addChild(pc.body)

        // 5. Frame camera behind player overlooking starter Mafia Sedan & Downtown Plaza on Frame 1
        let pivot = safeSpawn + SIMD3<Float>(0, 1.58, 0)
        let dist: Float = 4.6
        let camOffset = SIMD3<Float>(
            -sin(orbitYaw) * cos(orbitPitch) * dist,
            sin(orbitPitch) * dist + 0.55,
            -cos(orbitYaw) * cos(orbitPitch) * dist
        )
        smoothedCameraPos = pivot + camOffset
        smoothedLookTarget = pivot + SIMD3<Float>(sin(orbitYaw) * 2.0, 0.05, cos(orbitYaw) * 2.0)
        cameraEntity.look(at: smoothedLookTarget, from: smoothedCameraPos, relativeTo: nil)
        atmosphere.update(playerPosition: safeSpawn, dt: 0)

        hud.loadedAssetSummary = assetManager.statusSummaryMap()
        hud.loadingBanner = "Şehir dokuları oluşturuluyor..."
        return true
    }

    /// Streams PBR textures, full 3D city chunks & colliders, AI traffic/pedestrians, audio, and optimized .usdz assets
    /// progressively in the background while the live 3D scene is already interactive at 60 FPS.
    func startProgressiveBootstrap() {
        bootstrapTask?.cancel()
        bootstrapTask = Task { @MainActor [weak self] in
            guard let self else { return }

            // Phase 1: Synthesize CoreGraphics PBR maps & upgrade sky/fog/chunk materials
            self.hud.loadingBanner = "Şehir dokuları oluşturuluyor..."
            await self.materials.buildAllTextures()
            guard !Task.isCancelled else { return }
            self.atmosphere.apply(weather: self.hud.weatherMode, materials: self.materials)
            self.chunkStreamer.refreshMaterials()

            // Phase 2: Build Downtown spawn chunk + sanitized static colliders, then queue 5x5 chunks 2-at-a-time
            self.hud.loadingBanner = "Şehir haritası yükleniyor..."
            await self.chunkStreamer.preloadSpawnArea(at: self.safeSpawnPosition)
            guard !Task.isCancelled else { return }

            // Phase 3: Populate 16 AI traffic/police cruisers + 28 sidewalk pedestrians + audio & controller
            self.hud.loadingBanner = "Trafik ve yayalar hazırlanıyor..."
            let currentFocus = self.activePlayerVehicle?.chassis.position(relativeTo: nil)
                ?? self.playerController?.body.position(relativeTo: nil)
                ?? self.safeSpawnPosition
            self.aiSystem.populateTrafficAndPedestrians(around: currentFocus, weather: self.hud.weatherMode)
            self.audioEngine.start()
            self.gamepadManager.startObserving { [weak self] connected in
                self?.hud.gamepadConnected = connected
            }

            // Phase 4: Asynchronously load & normalize optimized bundled/cached/imported .usdz models and hot-swap live
            self.hud.loadingBanner = "3D modeller yükleniyor..."
            await self.assetManager.loadInitialAssets()
            guard !Task.isCancelled else { return }
            if let playerAsset = self.assetManager.loadedSingleSlots["player"] {
                self.playerController?.visualRig.applyCustomUSDZ(playerAsset)
            }
            self.hud.loadedAssetSummary = self.assetManager.statusSummaryMap()
            self.hud.loadingBanner = nil

            self.hud.showToast("Lost Harbor'a Hoş Geldin — Araca binmek için yaklaş", duration: 3.4)

            // Phase 5: Silent non-blocking GitHub asset sync for any missing .usdz slots
            self.hud.isSyncingAssets = true
            _ = await self.githubSync.syncMissingAssetsInBackground(forceAll: false) { [weak self] status in
                self?.hud.syncStatusMessage = status
            }
            guard !Task.isCancelled else { return }
            self.hud.loadedAssetSummary = self.assetManager.statusSummaryMap()
            self.hud.isSyncingAssets = false
        }
    }

    func storeSubscriptions(update: EventSubscription, collision: EventSubscription) {
        updateSubscription = update
        collisionSubscription = collision
    }

    func handleUpdateEvent(_ event: SceneEvents.Update) {
        stepFrame(event: event)
    }

    func handleCollisionEvent(_ event: CollisionEvents.Began) {
        handleCollisionBegan(event)
    }

    func teardown() {
        bootstrapTask?.cancel()
        bootstrapTask = nil
        chunkStreamer.cancelAllWork()
        updateSubscription?.cancel()
        collisionSubscription?.cancel()
        updateSubscription = nil
        collisionSubscription = nil
        gamepadManager.stopObserving()
        audioEngine.stop()
    }

    // MARK: User UI Actions

    func setWeather(_ mode: WeatherMode) {
        hud.weatherMode = mode
        materials.rebuildBucketMaterials(for: mode)
        atmosphere.apply(weather: mode, materials: materials)
        chunkStreamer.refreshMaterials()
        aiSystem.updateWeatherForAI(mode)
        if let car = activePlayerVehicle {
            car.setHeadlights(mode.headlightsRecommended || car.headlightsOn)
            hud.headlightsOn = car.headlightsOn
        }
    }

    func importUserUSDZ(url: URL, slotKey: String) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.assetManager.importUserUSDZ(from: url, slotKey: slotKey)
                self.hud.loadedAssetSummary = self.assetManager.statusSummaryMap()
                self.hud.showToast("\(AssetImporterManager.turkishLabel(for: slotKey)) (.usdz) yüklendi!")
            } catch {
                self.hud.showToast("Model içe aktarılamadı: \(error.localizedDescription)")
            }
        }
    }

    func triggerManualGitHubSync(urlString: String) {
        githubSync.manifestURLString = urlString
        hud.githubManifestURL = githubSync.manifestURLString
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.hud.isSyncingAssets = true
            let count = await self.githubSync.syncMissingAssetsInBackground(forceAll: true) { status in
                self.hud.syncStatusMessage = status
            }
            self.hud.loadedAssetSummary = self.assetManager.statusSummaryMap()
            self.hud.isSyncingAssets = false
            if count > 0 {
                self.hud.showToast("GitHub'dan \(count) model güncellendi!")
            }
        }
    }

    func clearImportedModels() {
        assetManager.clearImportedOverrides()
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.assetManager.loadInitialAssets()
            self.hud.loadedAssetSummary = self.assetManager.statusSummaryMap()
            self.hud.showToast("Kullanıcı model geçersiz kılmaları temizlendi")
        }
    }

    func repairAndUnflipActiveVehicle() {
        guard let car = activePlayerVehicle else {
            hud.showToast("Önce bir araca binin")
            return
        }
        let pos = car.chassis.position(relativeTo: nil)
        let fwd = car.worldForward
        let yaw = atan2(fwd.x, fwd.z)
        car.chassis.position = SIMD3<Float>(pos.x, max(pos.y + 0.6, city.fallbackDrivableHeight(at: pos) + 0.55), pos.z)
        car.chassis.orientation = simd_quatf(angle: yaw, axis: [0, 1, 0])
        car.chassis.components.set(PhysicsMotionComponent(linearVelocity: .zero, angularVelocity: .zero))
        car.health = 1.0
        hud.vehicleHealth = 1.0
        hud.showToast("Araç onarıldı ve düzeltildi")
    }

    // MARK: Per-Frame Simulation Loop (SceneEvents.Update)

    private func stepFrame(event: SceneEvents.Update) {
        guard let playerController else { return }

        let dt = clampf(Float(event.deltaTime), 1.0 / 120.0, 1.0 / 30.0)
        let scene = event.scene

        // Poll external Bluetooth/USB Xbox or PlayStation controller
        gamepadManager.poll(into: input, dt: dt)

        // Apply camera orbit deltas from touch drag or right thumbstick
        orbitYaw = wrapAngle(orbitYaw + input.cameraYawDelta)
        orbitPitch = clampf(orbitPitch + input.cameraPitchDelta, -0.05, 0.72)

        // Handle contextual [BİN / ÇAL] and [İN] transitions
        if input.interactPressed {
            if let car = activePlayerVehicle {
                aiSystem.exitVehicle(car, player: playerController)
                activePlayerVehicle = nil
                hud.isDriving = false
                hud.isPoliceVehicle = false
                hud.sirenActive = false
                orbitPitch = 0.24
                input.steerLeft = 0
                input.steerRight = 0
                input.wheelSteerAxis = 0
                input.throttle = 0
                input.brake = 0
                input.handbrake = false
            } else if let target = aiSystem.nearestEnterableVehicle(to: playerController.body.position(relativeTo: nil)) {
                aiSystem.enterOrCarjackVehicle(target, player: playerController, weather: hud.weatherMode)
                activePlayerVehicle = target
                hud.isDriving = true
                hud.vehicleName = target.vehicleClass.turkishName
                hud.isPoliceVehicle = target.vehicleClass == .policeCruiser
                hud.headlightsOn = target.headlightsOn
                hud.sirenActive = target.sirenActive
                let carFwd = target.worldForward
                orbitYaw = atan2(carFwd.x, carFwd.z)
                orbitPitch = 0.19
            }
        }

        // Handle driving utility toggles
        if input.cycleCameraPressed {
            hud.cameraMode = hud.cameraMode.next()
            hud.showToast("Kamera: \(hud.cameraMode.turkishTitle)", duration: 1.4)
        }
        if input.toggleHeadlightsPressed, let car = activePlayerVehicle {
            car.setHeadlights(!car.headlightsOn)
            hud.headlightsOn = car.headlightsOn
        }
        if input.hornOrSirenPressed, let car = activePlayerVehicle {
            if car.vehicleClass == .policeCruiser {
                car.sirenActive.toggle()
                hud.sirenActive = car.sirenActive
                aiSystem.triggerHornPanic(around: car.chassis.position(relativeTo: nil))
            } else {
                hornHeldTimer = 0.45
                aiSystem.triggerHornPanic(around: car.chassis.position(relativeTo: nil))
            }
        }
        if hornHeldTimer > 0 {
            hornHeldTimer = max(0, hornHeldTimer - dt)
        }

        // Step active player vehicle OR on-foot character physics
        let focusWorldPos: SIMD3<Float>
        let focusHeading: Float

        if let car = activePlayerVehicle {
            let cmd = VehicleDriveCommand(
                throttle: input.effectiveThrottle,
                brakeReverse: input.effectiveBrake,
                steer: input.effectiveSteer(style: hud.steeringStyle),
                handbrake: input.effectiveHandbrake
            )
            vehiclePhysics.stepVehicle(
                car,
                command: cmd,
                scene: scene,
                tuning: hud.tuning,
                weather: hud.weatherMode,
                dt: dt
            )
            focusWorldPos = car.chassis.position(relativeTo: nil)
            let fwd = car.worldForward
            focusHeading = atan2(fwd.x, fwd.z)

            // Responsively align chase camera behind rear bumper (NEVER flip 180 deg in front of hood while reversing!)
            if abs(input.cameraYawDelta) < 0.001 && car.speedMS > 0.7 {
                let alignRate: Float = car.forwardSpeedMS >= -0.4 ? 4.8 : 1.6
                let yawDiff = wrapAngle(focusHeading - orbitYaw)
                orbitYaw = wrapAngle(orbitYaw + yawDiff * (1.0 - exp(-alignRate * dt)))
            }
        } else {
            playerController.update(
                moveStick: input.effectiveMoveStick,
                cameraYaw: orbitYaw,
                sprintRequested: input.sprintRequested || input.gamepadSprint,
                jumpPressed: input.jumpPressed,
                scene: scene,
                dt: dt
            )
            focusWorldPos = playerController.body.position(relativeTo: nil)
            focusHeading = playerController.facingYaw
        }

        // Step AI traffic, police pursuit, sidewalk pedestrians, sparks & atmosphere
        let aiTick = aiSystem.update(
            playerPosition: focusWorldPos,
            playerVehicle: activePlayerVehicle,
            scene: scene,
            tuning: hud.tuning,
            weather: hud.weatherMode,
            dt: dt
        )
        vehiclePhysics.updateVFX(dt: dt)
        chunkStreamer.update(playerPosition: focusWorldPos)
        atmosphere.update(playerPosition: focusWorldPos, dt: dt)

        // Update Camera with Raycast Wall Collision & Impact Shake
        updateCamera(scene: scene, dt: dt)

        // Update Procedural AVAudioEngine telemetry
        audioEngine.update(
            isDriving: activePlayerVehicle != nil,
            rpm: activePlayerVehicle?.rpm ?? 850,
            throttle: input.effectiveThrottle,
            tireSlip: activePlayerVehicle?.tireSlipIntensity ?? 0,
            sirenActive: aiTick.anyNearbyPoliceSiren || (activePlayerVehicle?.sirenActive ?? false),
            hornActive: hornHeldTimer > 0,
            isRaining: hud.weatherMode.isRainy
        )

        // Sync SwiftUI HUD at ~20 Hz (plus FPS every 0.5s) to preserve locked 60 FPS on iPad
        updateHUDState(focusPos: focusWorldPos, focusHeading: focusHeading, blips: aiTick.blips, dt: dt)

        input.consumeOneShots()
    }

    private var collisionShakeCooldown: Float = 0

    // MARK: Collision Events (Sparks, Impact Audio, Camera Shake, Police Ramming Wanted)

    private func handleCollisionBegan(_ event: CollisionEvents.Began) {
        let eA = event.entityA
        let eB = event.entityB

        if let playerCar = activePlayerVehicle, (eA === playerCar.chassis || eB === playerCar.chassis) {
            let other = (eA === playerCar.chassis) ? eB : eA
            let otherGroup = other.components[CollisionComponent.self]?.filter.group ?? []

            // Wake any ambient AI car on impact so crashes react physically!
            if otherGroup.contains(GameCollisionGroup.vehicle) {
                aiSystem.wakeVehicleOnCollision(entity: other)
            }

            let vA = playerCar.chassis.components[PhysicsMotionComponent.self]?.linearVelocity ?? .zero
            let vB = other.components[PhysicsMotionComponent.self]?.linearVelocity ?? .zero

            // NEVER trigger camera shake or crash damage from normal road/ground driving contacts!
            let isGroundContact = otherGroup.contains(GameCollisionGroup.worldGround)
            if isGroundContact {
                // Only register a hard landing if dropping vertically > 7.5 m/s
                if abs(vA.y) > 7.5 && collisionShakeCooldown <= 0 {
                    collisionShakeCooldown = 0.45
                    vehiclePhysics.pendingCameraShake = max(vehiclePhysics.pendingCameraShake, 0.25)
                    audioEngine.triggerImpact(intensity: 0.35)
                }
                return
            }

            let relSpeed = simd_length(vA - vB)
            if relSpeed > 6.5 && collisionShakeCooldown <= 0 {
                collisionShakeCooldown = 0.38
                let contactApprox = playerCar.chassis.position(relativeTo: nil) + playerCar.worldForward * 1.4 + SIMD3<Float>(0, 0.5, 0)
                vehiclePhysics.registerImpact(vehicle: playerCar, impactSpeed: relSpeed, contactPoint: contactApprox, isPlayer: true)
                vehiclePhysics.pendingCameraShake = min(vehiclePhysics.pendingCameraShake, 0.42)
                audioEngine.triggerImpact(intensity: clampf(relSpeed / 26.0, 0.15, 0.9))

                if other.name.contains("car_police") && relSpeed > 7.5 {
                    aiSystem.addWantedStars(2, reason: "Polis aracına çarpıldı!")
                }
            }
        }
    }

    // MARK: Silky Chase / Hood / On-Foot Camera (Zero Micro-Jitter, Wall-Only Occlusion Raycast)

    private func updateCamera(scene: RealityKit.Scene, dt: Float) {
        if collisionShakeCooldown > 0 {
            collisionShakeCooldown = max(0, collisionShakeCooldown - dt)
        }
        if vehiclePhysics.pendingCameraShake > 0 {
            cameraShakeEnergy = max(cameraShakeEnergy, min(0.45, vehiclePhysics.pendingCameraShake))
            vehiclePhysics.pendingCameraShake = 0
        }
        cameraShakeEnergy = max(0, cameraShakeEnergy - dt * 3.6)

        let shakeOffset: SIMD3<Float>
        if cameraShakeEnergy > 0.015 {
            let t = Float(Date().timeIntervalSinceReferenceDate * 36.0)
            let amp = cameraShakeEnergy * 0.14
            shakeOffset = SIMD3<Float>(sin(t * 1.3) * amp, cos(t * 1.9) * amp * 0.65, sin(t * 2.3) * amp * 0.4)
        } else {
            shakeOffset = .zero
        }

        if let car = activePlayerVehicle {
            let carPos = car.chassis.position(relativeTo: nil)
            let carFwd = car.worldForward
            let carUp = car.worldUp

            if hud.cameraMode == .hood {
                let hoodEye = carPos + carFwd * (car.vehicleClass.targetLength * 0.16) + carUp * (car.vehicleClass.targetHeight * 0.88)
                let hoodTarget = hoodEye + carFwd * 24.0 - SIMD3<Float>(0, 1.0, 0)
                let smoothPos = simd_mix(smoothedCameraPos, hoodEye, SIMD3<Float>(repeating: 1.0 - exp(-22.0 * dt)))
                let smoothLook = simd_mix(smoothedLookTarget, hoodTarget, SIMD3<Float>(repeating: 1.0 - exp(-22.0 * dt)))
                smoothedCameraPos = smoothPos
                smoothedLookTarget = smoothLook
                cameraEntity.look(at: smoothLook + shakeOffset, from: smoothPos + shakeOffset * 0.3, upVector: SIMD3<Float>(0, 1, 0), relativeTo: nil)
                return
            }

            let dist: Float = hud.cameraMode == .close ? 6.6 : 9.4
            let height: Float = hud.cameraMode == .close ? 2.35 : 3.30
            let pivot = carPos + SIMD3<Float>(0, 1.48, 0)

            // Flatten forward vector horizontally so suspension pitch never makes the camera horizon bob!
            let flatFwdRaw = SIMD3<Float>(carFwd.x, 0, carFwd.z)
            let flatFwd = simd_length_squared(flatFwdRaw) > 0.001
                ? simd_normalize(flatFwdRaw)
                : SIMD3<Float>(sin(orbitYaw), 0, cos(orbitYaw))

            let desiredOffset = SIMD3<Float>(
                -sin(orbitYaw) * cos(orbitPitch) * dist,
                sin(orbitPitch) * dist + height * 0.46,
                -cos(orbitYaw) * cos(orbitPitch) * dist
            )
            let safeCamPos = resolveCameraOcclusion(from: pivot, to: pivot + desiredOffset, scene: scene)
            let lookAhead = pivot + flatFwd * clampf(car.speedMS * 0.12, 1.4, 4.8)

            // Frame-rate independent exponential damping (slower Y damping removes vertical road-bump chatter!)
            let xzAlpha: Float = 1.0 - exp(-11.0 * dt)
            let yAlpha: Float = 1.0 - exp(-6.0 * dt)
            let lookAlpha: Float = 1.0 - exp(-13.0 * dt)

            smoothedCameraPos.x = lerpf(smoothedCameraPos.x, safeCamPos.x, xzAlpha)
            smoothedCameraPos.y = lerpf(smoothedCameraPos.y, safeCamPos.y, yAlpha)
            smoothedCameraPos.z = lerpf(smoothedCameraPos.z, safeCamPos.z, xzAlpha)
            smoothedLookTarget = simd_mix(smoothedLookTarget, lookAhead, SIMD3<Float>(repeating: lookAlpha))

            cameraEntity.look(at: smoothedLookTarget + shakeOffset, from: smoothedCameraPos + shakeOffset, relativeTo: nil)
        } else if let playerController {
            let pPos = playerController.body.position(relativeTo: nil)
            let pivot = pPos + SIMD3<Float>(0, 1.56, 0)
            let dist: Float = 4.4
            let desiredOffset = SIMD3<Float>(
                -sin(orbitYaw) * cos(orbitPitch) * dist,
                sin(orbitPitch) * dist + 0.52,
                -cos(orbitYaw) * cos(orbitPitch) * dist
            )
            let safeCamPos = resolveCameraOcclusion(from: pivot, to: pivot + desiredOffset, scene: scene)
            let posAlpha: Float = 1.0 - exp(-12.0 * dt)
            let lookAlpha: Float = 1.0 - exp(-14.0 * dt)
            smoothedCameraPos = simd_mix(smoothedCameraPos, safeCamPos, SIMD3<Float>(repeating: posAlpha))
            smoothedLookTarget = simd_mix(smoothedLookTarget, pivot + SIMD3<Float>(sin(orbitYaw) * 2.0, 0.05, cos(orbitYaw) * 2.0), SIMD3<Float>(repeating: lookAlpha))
            cameraEntity.look(at: smoothedLookTarget + shakeOffset, from: smoothedCameraPos + shakeOffset, relativeTo: nil)
        }
    }

    private func resolveCameraOcclusion(from pivot: SIMD3<Float>, to desired: SIMD3<Float>, scene: RealityKit.Scene) -> SIMD3<Float> {
        let delta = desired - pivot
        let length = simd_length(delta)
        guard length > 0.25 else { return desired }
        let dir = delta / length
        // Cast ONLY against walls/buildings so road/curb triangles behind the car never snap the camera!
        let hits = scene.raycast(
            origin: pivot,
            direction: dir,
            length: length,
            query: .nearest,
            mask: GameCollisionGroup.worldWall,
            relativeTo: nil
        )
        var resolved = desired
        if let hit = hits.first, hit.distance < length {
            let safeDist = max(1.1, hit.distance - 0.40)
            resolved = pivot + dir * safeDist
        }
        let minCamY = city.fallbackDrivableHeight(at: resolved) + 0.95
        if resolved.y < minCamY {
            resolved.y = minCamY
        }
        return resolved
    }

    // MARK: Throttled SwiftUI HUD Sync

    private func updateHUDState(
        focusPos: SIMD3<Float>,
        focusHeading: Float,
        blips: [MinimapBlip],
        dt: Float
    ) {
        frameCounter += 1
        fpsAccumTime += dt
        if fpsAccumTime >= 0.5 {
            hud.fps = max(1, Int(round(Float(frameCounter) / fpsAccumTime)))
            frameCounter = 0
            fpsAccumTime = 0
        }

        flashTimer += dt
        if flashTimer >= 0.28 {
            flashTimer = 0
            if aiSystem.wantedStars > 0 {
                hud.policeFlashPhase.toggle()
            }
        }

        hudSyncTimer += dt
        guard hudSyncTimer >= 0.083 else { return } // 12 Hz UI updates keep RealityKit silky at 60 FPS
        hudSyncTimer = 0

        let pos2D = SIMD2<Float>(focusPos.x, focusPos.z)
        hud.playerPosition2D = pos2D
        hud.playerHeading = activePlayerVehicle != nil ? focusHeading : orbitYaw
        hud.minimapBlips = blips

        let distName = city.district(at: pos2D).turkishName
        if hud.districtName != distName { hud.districtName = distName }
        let chunkCnt = chunkStreamer.activeChunkCount
        if hud.activeChunkCount != chunkCnt { hud.activeChunkCount = chunkCnt }
        if hud.wantedStars != aiSystem.wantedStars { hud.wantedStars = aiSystem.wantedStars }
        let coolProg = aiSystem.wantedCooldownProgress
        if abs(hud.wantedCooldownProgress - coolProg) > 0.01 { hud.wantedCooldownProgress = coolProg }

        if let car = activePlayerVehicle {
            let kmh = Int(round(car.speedMS * 3.6))
            if hud.speedKMH != kmh { hud.speedKMH = kmh }
            hud.rpmNormalized = clampf((car.rpm - 800.0) / 6000.0, 0.06, 1.0)
            let gearStr = car.currentGear == -1 ? "R" : (car.currentGear == 0 ? "N" : "\(car.currentGear)")
            if hud.currentGearLabel != gearStr { hud.currentGearLabel = gearStr }
            if abs(hud.vehicleHealth - car.health) > 0.01 { hud.vehicleHealth = car.health }
            if hud.canEnterVehicle { hud.canEnterVehicle = false }
        } else {
            if hud.speedKMH != 0 { hud.speedKMH = 0 }
            if let near = aiSystem.nearestEnterableVehicle(to: focusPos) {
                if !hud.canEnterVehicle { hud.canEnterVehicle = true }
                let verb = near.hasAIDriver ? "Çal" : "Bin"
                let prompt = "\(verb): \(near.vehicleClass.turkishName)"
                if hud.nearbyVehiclePrompt != prompt { hud.nearbyVehiclePrompt = prompt }
            } else if hud.canEnterVehicle {
                hud.canEnterVehicle = false
            }
        }
    }
}

// MARK: - Root SwiftUI RealityView Screen

struct GameWorldView: View {
    @StateObject private var controller = LostHarborWorldController()

    var body: some View {
        ZStack {
            RealityView { content in
                content.camera = .virtual
                let world = controller
                if world.prepareImmediateScene() {
                    content.add(world.worldRoot)
                    content.add(world.cameraEntity)
                    let updateSub = content.subscribe(to: SceneEvents.Update.self) { [weak world] event in
                        world?.handleUpdateEvent(event)
                    }
                    let collisionSub = content.subscribe(to: CollisionEvents.Began.self) { [weak world] event in
                        world?.handleCollisionEvent(event)
                    }
                    world.storeSubscriptions(update: updateSub, collision: collisionSub)
                    world.startProgressiveBootstrap()
                }
            } placeholder: {
                Color(red: 0.08, green: 0.09, blue: 0.12).ignoresSafeArea()
            }
            .ignoresSafeArea()

            HUDAndControlsView(
                hud: controller.hud,
                input: controller.input,
                city: controller.city,
                onWeatherSelected: { mode in
                    controller.setWeather(mode)
                },
                onImportUSDZ: { url, slotKey in
                    controller.importUserUSDZ(url: url, slotKey: slotKey)
                },
                onSyncGitHub: { manifestURL in
                    controller.triggerManualGitHubSync(urlString: manifestURL)
                },
                onClearImports: {
                    controller.clearImportedModels()
                },
                onRepairAndUnflip: {
                    controller.repairAndUnflipActiveVehicle()
                }
            )
        }
        .onDisappear {
            controller.teardown()
        }
    }
}

#Preview {
    GameWorldView()
}
