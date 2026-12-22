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
    let playerController: PlayerCharacterController

    private var activePlayerVehicle: VehicleActor?
    private var updateSubscription: EventSubscription?
    private var collisionSubscription: EventSubscription?
    private var isBootstrapped = false

    // Camera state
    private var orbitYaw: Float = 2.45
    private var orbitPitch: Float = 0.28
    private var smoothedCameraPos: SIMD3<Float> = SIMD3<Float>(62, 6, 12)
    private var smoothedLookTarget: SIMD3<Float> = SIMD3<Float>(68, 2.5, 18)
    private var cameraShakeEnergy: Float = 0

    // Performance & UI throttling counters
    private var frameCounter: Int = 0
    private var fpsAccumTime: Float = 0
    private var hudSyncTimer: Float = 0
    private var hornHeldTimer: Float = 0
    private var flashTimer: Float = 0

    // Spawn near Downtown Roundabout Plaza overlooking Grand Ave & Harbor Bridge
    private let spawnPoint = SIMD3<Float>(68.0, 1.8, 18.0)

    init() {
        chunkStreamer = ChunkStreamer(city: city, materials: materials)
        vehiclePhysics = VehiclePhysicsSystem(city: city)
        aiSystem = TrafficAndAISystem(city: city, vehiclePhysics: vehiclePhysics)
        githubSync = GitHubAssetSyncManager(assetManager: assetManager)
        playerController = PlayerCharacterController(city: city, spawnPosition: spawnPoint, initialYaw: -0.65)

        worldRoot.name = "LostHarborWorldRoot"
        cameraEntity.name = "MainPerspectiveCamera"
        var camComp = PerspectiveCameraComponent()
        camComp.near = 0.16
        camComp.far = 1650.0
        camComp.fieldOfViewInDegrees = 64.0
        cameraEntity.components.set(camComp)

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
            playerController.visualRig.applyCustomUSDZ(asset)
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

    // MARK: RealityView Async Preparation & Scene Binding

    func prepareAsyncWorld() async -> Bool {
        guard !isBootstrapped else { return false }
        isBootstrapped = true

        // 1. Synthesize CoreGraphics PBR textures once at startup
        await materials.buildAllTextures()
        atmosphere.apply(weather: hud.weatherMode, materials: materials)

        // 2. Discover & normalize bundled GameAssets/, cached, and imported .usdz models
        await assetManager.loadInitialAssets()
        if let playerAsset = assetManager.loadedSingleSlots["player"] {
            playerController.visualRig.applyCustomUSDZ(playerAsset)
        }
        hud.loadedAssetSummary = assetManager.statusSummaryMap()

        // 3. Assemble world entity tree
        worldRoot.addChild(atmosphere.rootEntity)
        worldRoot.addChild(chunkStreamer.rootEntity)
        worldRoot.addChild(vehiclePhysics.vfxRootEntity)
        worldRoot.addChild(aiSystem.vehiclesRoot)
        worldRoot.addChild(aiSystem.pedestriansRoot)
        worldRoot.addChild(playerController.body)
        worldRoot.addChild(cameraEntity)

        // 4. Prime the spawn chunk & static mesh collider BEFORE simulation begins
        let exactSpawnY = city.fallbackDrivableHeight(at: spawnPoint) + 0.15
        let safeSpawn = SIMD3<Float>(spawnPoint.x, exactSpawnY, spawnPoint.z)
        playerController.body.position = safeSpawn
        await chunkStreamer.preloadSpawnArea(at: safeSpawn)

        // 5. Populate starter Mafia Sedan, 16 active AI traffic/police vehicles & 28 pedestrians
        aiSystem.populateInitialWorld(around: safeSpawn, weather: hud.weatherMode)

        // Position camera cleanly behind player on frame 0
        smoothedCameraPos = safeSpawn + SIMD3<Float>(-4.5, 2.4, -3.5)
        smoothedLookTarget = safeSpawn + SIMD3<Float>(0, 1.4, 0)
        cameraEntity.look(at: smoothedLookTarget, from: smoothedCameraPos, relativeTo: nil)

        // 6. Start procedural AVAudioEngine & GameController listener
        audioEngine.start()
        gamepadManager.startObserving { [weak hud] connected in
            hud?.gamepadConnected = connected
        }

        hud.showToast("Lost Harbor'a Hoş Geldin — Araca binmek için yaklaş", duration: 3.4)

        // 7. Kick off non-blocking background GitHub asset sync for any missing .usdz slots
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.hud.isSyncingAssets = true
            _ = await self.githubSync.syncMissingAssetsInBackground(forceAll: false) { status in
                self.hud.syncStatusMessage = status
            }
            self.hud.loadedAssetSummary = self.assetManager.statusSummaryMap()
            self.hud.isSyncingAssets = false
        }
        return true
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
        updateSubscription?.cancel()
        collisionSubscription?.cancel()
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
            } else if let target = aiSystem.nearestEnterableVehicle(to: playerController.body.position(relativeTo: nil)) {
                aiSystem.enterOrCarjackVehicle(target, player: playerController, weather: hud.weatherMode)
                activePlayerVehicle = target
                hud.isDriving = true
                hud.vehicleName = target.vehicleClass.turkishName
                hud.isPoliceVehicle = target.vehicleClass == .policeCruiser
                hud.headlightsOn = target.headlightsOn
                hud.sirenActive = target.sirenActive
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

            // Smoothly auto-align chase camera behind vehicle while moving if user isn't orbiting
            if abs(input.cameraYawDelta) < 0.001 && car.speedMS > 2.2 {
                let targetCamYaw = car.forwardSpeedMS < -1.5 ? wrapAngle(focusHeading + Float.pi) : focusHeading
                let yawDiff = wrapAngle(targetCamYaw - orbitYaw)
                orbitYaw = wrapAngle(orbitYaw + yawDiff * clampf(2.4 * dt, 0, 1))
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

    // MARK: Collision Events (Sparks, Impact Audio, Camera Shake, Police Ramming Wanted)

    private func handleCollisionBegan(_ event: CollisionEvents.Began) {
        let eA = event.entityA
        let eB = event.entityB

        if let playerCar = activePlayerVehicle, (eA === playerCar.chassis || eB === playerCar.chassis) {
            let other = (eA === playerCar.chassis) ? eB : eA
            let vA = playerCar.chassis.components[PhysicsMotionComponent.self]?.linearVelocity ?? .zero
            let vB = other.components[PhysicsMotionComponent.self]?.linearVelocity ?? .zero
            let relSpeed = simd_length(vA - vB)
            if relSpeed > 4.2 {
                let contactApprox = playerCar.chassis.position(relativeTo: nil) + playerCar.worldForward * 1.4 + SIMD3<Float>(0, 0.5, 0)
                vehiclePhysics.registerImpact(vehicle: playerCar, impactSpeed: relSpeed, contactPoint: contactApprox, isPlayer: true)
                audioEngine.triggerImpact(intensity: clampf(relSpeed / 24.0, 0.15, 1.0))

                // Colliding hard with a Police Cruiser triggers Wanted Level!
                if other.name.contains("car_police") && relSpeed > 6.5 {
                    aiSystem.addWantedStars(2, reason: "Polis aracına çarpıldı!")
                }
            }
        }
    }

    // MARK: Chase / Hood / On-Foot Camera with Wall Occlusion Raycast

    private func updateCamera(scene: Scene, dt: Float) {
        // Consume any pending collision camera shake
        if vehiclePhysics.pendingCameraShake > 0 {
            cameraShakeEnergy = max(cameraShakeEnergy, vehiclePhysics.pendingCameraShake)
            vehiclePhysics.pendingCameraShake = 0
        }
        cameraShakeEnergy = max(0, cameraShakeEnergy - dt * 2.8)

        let shakeOffset: SIMD3<Float>
        if cameraShakeEnergy > 0.01 {
            let t = Float(Date().timeIntervalSinceReferenceDate * 42.0)
            let amp = cameraShakeEnergy * 0.24
            shakeOffset = SIMD3<Float>(sin(t * 1.3) * amp, cos(t * 1.9) * amp * 0.8, sin(t * 2.3) * amp * 0.5)
        } else {
            shakeOffset = .zero
        }

        if let car = activePlayerVehicle {
            let carPos = car.chassis.position(relativeTo: nil)
            let carFwd = car.worldForward
            let carUp = car.worldUp

            if hud.cameraMode == .hood {
                // First-person hood camera
                let hoodEye = carPos + carFwd * (car.vehicleClass.targetLength * 0.18) + carUp * (car.vehicleClass.targetHeight * 0.86)
                let hoodTarget = hoodEye + carFwd * 24.0 - carUp * 1.2
                cameraEntity.look(at: hoodTarget + shakeOffset, from: hoodEye + shakeOffset * 0.4, upVector: SIMD3<Float>(0, 1, 0), relativeTo: nil)
                smoothedCameraPos = hoodEye
                smoothedLookTarget = hoodTarget
                return
            }

            let dist: Float = hud.cameraMode == .close ? 6.4 : 9.4
            let height: Float = hud.cameraMode == .close ? 2.25 : 3.25
            let pivot = carPos + SIMD3<Float>(0, 1.45, 0)
            let desiredOffset = SIMD3<Float>(
                -sin(orbitYaw) * cos(orbitPitch) * dist,
                sin(orbitPitch) * dist + height * 0.45,
                -cos(orbitYaw) * cos(orbitPitch) * dist
            )
            let safeCamPos = resolveCameraOcclusion(from: pivot, to: pivot + desiredOffset, scene: scene)
            let lookAhead = pivot + carFwd * clampf(car.speedMS * 0.14, 1.2, 5.5)

            let posSmooth = clampf(9.5 * dt, 0, 1)
            smoothedCameraPos = simd_mix(smoothedCameraPos, safeCamPos, SIMD3<Float>(repeating: posSmooth))
            smoothedLookTarget = simd_mix(smoothedLookTarget, lookAhead, SIMD3<Float>(repeating: clampf(12.0 * dt, 0, 1)))
            cameraEntity.look(at: smoothedLookTarget + shakeOffset, from: smoothedCameraPos + shakeOffset, relativeTo: nil)
        } else {
            // Grounded Third-Person On-Foot Camera
            let pPos = playerController.body.position(relativeTo: nil)
            let pivot = pPos + SIMD3<Float>(0, 1.58, 0)
            let dist: Float = 4.6
            let desiredOffset = SIMD3<Float>(
                -sin(orbitYaw) * cos(orbitPitch) * dist,
                sin(orbitPitch) * dist + 0.55,
                -cos(orbitYaw) * cos(orbitPitch) * dist
            )
            let safeCamPos = resolveCameraOcclusion(from: pivot, to: pivot + desiredOffset, scene: scene)
            smoothedCameraPos = simd_mix(smoothedCameraPos, safeCamPos, SIMD3<Float>(repeating: clampf(11.0 * dt, 0, 1)))
            smoothedLookTarget = simd_mix(smoothedLookTarget, pivot + SIMD3<Float>(sin(orbitYaw) * 2.0, 0.05, cos(orbitYaw) * 2.0), SIMD3<Float>(repeating: clampf(14.0 * dt, 0, 1)))
            cameraEntity.look(at: smoothedLookTarget + shakeOffset, from: smoothedCameraPos + shakeOffset, relativeTo: nil)
        }
    }

    private func resolveCameraOcclusion(from pivot: SIMD3<Float>, to desired: SIMD3<Float>, scene: Scene) -> SIMD3<Float> {
        let delta = desired - pivot
        let length = simd_length(delta)
        guard length > 0.25 else { return desired }
        let dir = delta / length
        let hits = scene.raycast(
            origin: pivot,
            direction: dir,
            length: length,
            query: .nearest,
            mask: GameCollisionGroup.cameraOccluder,
            relativeTo: nil
        )
        var resolved = desired
        if let hit = hits.first, hit.distance < length {
            let safeDist = max(0.85, hit.distance - 0.35)
            resolved = pivot + dir * safeDist
        }
        let minCamY = city.fallbackDrivableHeight(at: resolved) + 0.55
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
        guard hudSyncTimer >= 0.05 else { return } // 20 Hz UI updates keep RealityKit silky at 60 FPS
        hudSyncTimer = 0

        hud.playerPosition2D = SIMD2<Float>(focusPos.x, focusPos.z)
        hud.playerHeading = activePlayerVehicle != nil ? focusHeading : orbitYaw
        hud.minimapBlips = blips
        hud.districtName = city.district(at: hud.playerPosition2D).turkishName
        hud.activeChunkCount = chunkStreamer.activeChunkCount
        hud.wantedStars = aiSystem.wantedStars
        hud.wantedCooldownProgress = aiSystem.wantedCooldownProgress

        if let car = activePlayerVehicle {
            hud.speedKMH = Int(round(car.speedMS * 3.6))
            hud.rpmNormalized = clampf((car.rpm - 800.0) / 6000.0, 0.06, 1.0)
            hud.currentGearLabel = car.currentGear == -1 ? "R" : (car.currentGear == 0 ? "N" : "\(car.currentGear)")
            hud.vehicleHealth = car.health
            hud.canEnterVehicle = false
        } else {
            hud.speedKMH = 0
            if let near = aiSystem.nearestEnterableVehicle(to: focusPos) {
                hud.canEnterVehicle = true
                let verb = near.hasAIDriver ? "Çal" : "Bin"
                hud.nearbyVehiclePrompt = "\(verb): \(near.vehicleClass.turkishName)"
            } else {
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
                let ready = await controller.prepareAsyncWorld()
                if ready {
                    content.add(controller.worldRoot)
                    let updateSub = content.subscribe(to: SceneEvents.Update.self) { [weak controller] event in
                        controller?.handleUpdateEvent(event)
                    }
                    let collisionSub = content.subscribe(to: CollisionEvents.Began.self) { [weak controller] event in
                        controller?.handleCollisionEvent(event)
                    }
                    controller.storeSubscriptions(update: updateSub, collision: collisionSub)
                }
            } placeholder: {
                ZStack {
                    Color(red: 0.05, green: 0.06, blue: 0.08).ignoresSafeArea()
                    VStack(spacing: 16) {
                        Text("LOST HARBOR CITY")
                            .font(.system(size: 32, weight: .black, design: .rounded))
                            .tracking(4)
                            .foregroundStyle(.white)
                        Text("Şehir dokuları, yol ağı ve fizik motoru hazırlanıyor...")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.orange)
                        ProgressView()
                            .tint(.orange)
                            .scaleEffect(1.25)
                    }
                }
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
