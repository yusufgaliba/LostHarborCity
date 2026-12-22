import SwiftUI
import GameController
import UniformTypeIdentifiers
import simd

// MARK: - Hardware GameController (Xbox / PlayStation / MFi) Bridge

@MainActor
final class GameControllerManager {
    private var controller: GCController?
    private var connectObserver: NSObjectProtocol?
    private var disconnectObserver: NSObjectProtocol?

    var isConnected: Bool { controller != nil }

    private var prevInteractButton = false
    private var prevJumpButton = false
    private var prevCameraButton = false
    private var prevLightsButton = false
    private var prevHornButton = false

    func startObserving(onConnectionChanged: @escaping @MainActor (Bool) -> Void) {
        controller = GCController.controllers().first
        onConnectionChanged(controller != nil)

        connectObserver = NotificationCenter.default.addObserver(
            forName: .GCControllerDidConnect,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.controller = GCController.controllers().first
                onConnectionChanged(self.controller != nil)
            }
        }

        disconnectObserver = NotificationCenter.default.addObserver(
            forName: .GCControllerDidDisconnect,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.controller = GCController.controllers().first
                onConnectionChanged(self.controller != nil)
            }
        }
    }

    func stopObserving() {
        if let connectObserver { NotificationCenter.default.removeObserver(connectObserver) }
        if let disconnectObserver { NotificationCenter.default.removeObserver(disconnectObserver) }
        connectObserver = nil
        disconnectObserver = nil
    }

    func poll(into input: ControlInputState, dt: Float) {
        guard let gp = controller?.extendedGamepad else {
            input.gamepadMoveStick = .zero
            input.gamepadCameraStick = .zero
            input.gamepadThrottle = 0
            input.gamepadBrake = 0
            input.gamepadSteer = 0
            input.gamepadHandbrake = false
            input.gamepadSprint = false
            return
        }

        let lx = abs(gp.leftThumbstick.xAxis.value) > 0.12 ? gp.leftThumbstick.xAxis.value : 0
        let ly = abs(gp.leftThumbstick.yAxis.value) > 0.12 ? gp.leftThumbstick.yAxis.value : 0
        let rx = abs(gp.rightThumbstick.xAxis.value) > 0.14 ? gp.rightThumbstick.xAxis.value : 0
        let ry = abs(gp.rightThumbstick.yAxis.value) > 0.14 ? gp.rightThumbstick.yAxis.value : 0

        input.gamepadMoveStick = SIMD2<Float>(lx, ly)
        input.gamepadSteer = lx
        input.gamepadCameraStick = SIMD2<Float>(rx, ry)
        input.cameraYawDelta -= rx * dt * 2.4
        input.cameraPitchDelta += ry * dt * 1.6

        input.gamepadThrottle = gp.rightTrigger.value
        input.gamepadBrake = gp.leftTrigger.value
        input.gamepadHandbrake = gp.buttonA.isPressed
        input.gamepadSprint = gp.leftThumbstickButton?.isPressed ?? false

        // Rising-edge one-shots
        let interactNow = gp.buttonY.isPressed
        if interactNow && !prevInteractButton { input.interactPressed = true }
        prevInteractButton = interactNow

        let jumpNow = gp.buttonA.isPressed
        if jumpNow && !prevJumpButton { input.jumpPressed = true }
        prevJumpButton = jumpNow

        let camNow = gp.rightShoulder.isPressed
        if camNow && !prevCameraButton { input.cycleCameraPressed = true }
        prevCameraButton = camNow

        let lightsNow = gp.leftShoulder.isPressed
        if lightsNow && !prevLightsButton { input.toggleHeadlightsPressed = true }
        prevLightsButton = lightsNow

        let hornNow = gp.buttonB.isPressed
        if hornNow && !prevHornButton { input.hornOrSirenPressed = true }
        prevHornButton = hornNow
    }
}

// MARK: - Main Turkish HUD & Ergonomic Multi-Touch Overlay

struct HUDAndControlsView: View {
    @ObservedObject var hud: GameHUDState
    let input: ControlInputState
    let city: CityWorldData

    let onWeatherSelected: (WeatherMode) -> Void
    let onImportUSDZ: (URL, String) -> Void
    let onSyncGitHub: (String) -> Void
    let onClearImports: () -> Void
    let onRepairAndUnflip: () -> Void

    @State private var fileImporterSlotKey: String? = nil
    @State private var showFileImporter: Bool = false

    var body: some View {
        ZStack {
            // 1. Background Right-Screen Camera Orbit Touch Area
            CameraOrbitDragPad(input: input)
                .ignoresSafeArea()

            // 2. Active Gameplay HUD Layer
            VStack(spacing: 0) {
                topBar
                Spacer()
                bottomControlsBar
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            // 3. Non-Blocking Progressive Streaming Pill (visible briefly over live 3D scene)
            if let banner = hud.loadingBanner {
                VStack {
                    Spacer().frame(height: 18)
                    HStack(spacing: 8) {
                        ProgressView()
                            .tint(.orange)
                            .scaleEffect(0.75)
                        Text(banner)
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.92))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(
                        Capsule()
                            .fill(Color.black.opacity(0.70))
                            .overlay(Capsule().stroke(Color.orange.opacity(0.55), lineWidth: 1))
                    )
                    Spacer()
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }

            // 4. Center Cinematic Toast Notification
            if let toast = hud.statusToast {
                VStack {
                    Spacer().frame(height: 68)
                    Text(toast)
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                        .background(
                            Capsule()
                                .fill(Color.black.opacity(0.78))
                                .overlay(Capsule().stroke(Color.orange.opacity(0.65), lineWidth: 1.2))
                        )
                        .shadow(color: .black.opacity(0.55), radius: 10, y: 4)
                    Spacer()
                }
                .allowsHitTesting(false)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            // 5. Slide-Over "Sürüş Ayarları" Drawer
            if hud.showTuningDrawer {
                HStack {
                    Spacer()
                    DrivingTuningDrawerView(
                        hud: hud,
                        onRepairAndUnflip: onRepairAndUnflip,
                        onClose: { hud.showTuningDrawer = false }
                    )
                }
                .padding(.trailing, 14)
                .padding(.vertical, 14)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }

            // 6. Slide-Over "Asset Studio" Drawer
            if hud.showAssetStudioDrawer {
                HStack {
                    Spacer()
                    AssetStudioDrawerView(
                        hud: hud,
                        onPickFileForSlot: { slotKey in
                            fileImporterSlotKey = slotKey
                            showFileImporter = true
                        },
                        onSyncGitHub: onSyncGitHub,
                        onClearImports: onClearImports,
                        onClose: { hud.showAssetStudioDrawer = false }
                    )
                }
                .padding(.trailing, 14)
                .padding(.vertical, 14)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: hud.showTuningDrawer)
        .animation(.easeInOut(duration: 0.2), value: hud.showAssetStudioDrawer)
        .animation(.easeInOut(duration: 0.22), value: hud.statusToast)
        .animation(.easeInOut(duration: 0.22), value: hud.loadingBanner)
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.usdz],
            allowsMultipleSelection: false
        ) { result in
            guard let slot = fileImporterSlotKey else { return }
            if case .success(let urls) = result, let picked = urls.first {
                onImportUSDZ(picked, slot)
            }
        }
    }

    // MARK: Top HUD Row (Minimap + Wanted Stars + Weather / Drawers / FPS)

    private var topBar: some View {
        HStack(alignment: .top, spacing: 12) {
            // Left: Custom Canvas Radar Minimap + District Name + Vehicle Health
            VStack(alignment: .leading, spacing: 6) {
                CityMinimapView(
                    city: city,
                    playerPos: hud.playerPosition2D,
                    playerHeading: hud.playerHeading,
                    blips: hud.minimapBlips,
                    policeFlashPhase: hud.policeFlashPhase,
                    wantedStars: hud.wantedStars
                )
                .frame(width: 162, height: 162)

                VStack(alignment: .leading, spacing: 4) {
                    Text(hud.districtName)
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .foregroundStyle(Color(red: 0.96, green: 0.85, blue: 0.62))
                        .lineLimit(1)

                    if hud.isDriving {
                        HStack(spacing: 6) {
                            Image(systemName: "wrench.and.screwdriver.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(hud.vehicleHealth < 0.45 ? .red : .white.opacity(0.7))
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.white.opacity(0.15))
                                    Capsule()
                                        .fill(hud.vehicleHealth < 0.4 ? Color.red : Color.green.opacity(0.85))
                                        .frame(width: geo.size.width * CGFloat(clampf(hud.vehicleHealth, 0, 1)))
                                }
                            }
                            .frame(height: 5)
                        }
                        .frame(width: 152)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.black.opacity(0.66))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.14), lineWidth: 1))
                )
            }

            Spacer()

            // Center: 3-Star Wanted Indicator ("Aranma Seviyesi")
            if hud.wantedStars > 0 {
                VStack(spacing: 4) {
                    Text("ARANMA SEVİYESİ")
                        .font(.system(size: 9, weight: .heavy, design: .rounded))
                        .tracking(1.4)
                        .foregroundStyle(.white.opacity(0.82))
                    HStack(spacing: 6) {
                        ForEach(1...3, id: \.self) { star in
                            Image(systemName: star <= hud.wantedStars ? "star.fill" : "star")
                                .font(.system(size: 20, weight: .bold))
                                .foregroundStyle(
                                    star <= hud.wantedStars
                                        ? (hud.policeFlashPhase ? Color.red : Color.cyan)
                                        : Color.white.opacity(0.25)
                                )
                                .shadow(color: star <= hud.wantedStars ? (hud.policeFlashPhase ? .red : .blue) : .clear, radius: 6)
                        }
                    }
                    if hud.wantedCooldownProgress > 0.02 {
                        ProgressView(value: Double(hud.wantedCooldownProgress))
                            .progressViewStyle(.linear)
                            .tint(.cyan)
                            .frame(width: 100)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.black.opacity(0.72))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .stroke((hud.policeFlashPhase ? Color.red : Color.blue).opacity(0.65), lineWidth: 1.4)
                        )
                )
            }

            Spacer()

            // Right: Weather Selector + FPS + Tuning & Asset Studio Drawers
            VStack(alignment: .trailing, spacing: 8) {
                HStack(spacing: 8) {
                    // Weather mode segmented pill
                    HStack(spacing: 2) {
                        ForEach(WeatherMode.allCases) { mode in
                            Button {
                                onWeatherSelected(mode)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: mode.symbolName)
                                        .font(.system(size: 11, weight: .semibold))
                                    Text(mode.turkishTitle)
                                        .font(.system(size: 11, weight: .semibold))
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 6)
                                .background(
                                    Capsule()
                                        .fill(hud.weatherMode == mode ? Color.orange.opacity(0.85) : Color.clear)
                                )
                                .foregroundStyle(hud.weatherMode == mode ? .black : .white.opacity(0.86))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(3)
                    .background(
                        Capsule()
                            .fill(Color.black.opacity(0.68))
                            .overlay(Capsule().stroke(Color.white.opacity(0.16), lineWidth: 1))
                    )

                    // FPS & Gamepad Telemetry Pill
                    HStack(spacing: 6) {
                        Text("\(hud.fps) FPS")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundStyle(hud.fps >= 50 ? Color.green : Color.yellow)
                        if hud.gamepadConnected {
                            Image(systemName: "gamecontroller.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.orange)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(
                        Capsule()
                            .fill(Color.black.opacity(0.68))
                            .overlay(Capsule().stroke(Color.white.opacity(0.16), lineWidth: 1))
                    )
                }

                // Drawer Toggle Chips
                HStack(spacing: 8) {
                    Button {
                        hud.showAssetStudioDrawer = false
                        hud.showTuningDrawer.toggle()
                    } label: {
                        Label("Sürüş Ayarları", systemImage: "slider.horizontal.3")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(
                                Capsule()
                                    .fill(hud.showTuningDrawer ? Color.orange.opacity(0.85) : Color.black.opacity(0.68))
                                    .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 1))
                            )
                    }
                    .buttonStyle(.plain)

                    Button {
                        hud.showTuningDrawer = false
                        hud.showAssetStudioDrawer.toggle()
                    } label: {
                        Label("Asset Studio", systemImage: "cube.transparent")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(
                                Capsule()
                                    .fill(hud.showAssetStudioDrawer ? Color.orange.opacity(0.85) : Color.black.opacity(0.68))
                                    .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 1))
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: Bottom Controls (Context-Aware On-Foot vs Driving)

    private var bottomControlsBar: some View {
        HStack(alignment: .bottom) {
            if hud.isDriving {
                drivingLeftControls
                Spacer()
                drivingCenterDashboard
                Spacer()
                drivingRightControls
            } else {
                onFootLeftJoystick
                Spacer()
                onFootRightButtons
            }
        }
    }

    // MARK: On-Foot Controls

    private var onFootLeftJoystick: some View {
        FloatingVirtualJoystick { stickVec in
            input.moveStick = stickVec
        }
        .frame(width: 176, height: 176)
    }

    private var onFootRightButtons: some View {
        VStack(alignment: .trailing, spacing: 12) {
            // Contextual [BİN / ÇAL] Carjacking Action Button
            if hud.canEnterVehicle {
                Button {
                    input.interactPressed = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "car.side.fill")
                            .font(.system(size: 17, weight: .bold))
                        VStack(alignment: .leading, spacing: 1) {
                            Text("BİN / ÇAL")
                                .font(.system(size: 13, weight: .black, design: .rounded))
                            Text(hud.nearbyVehiclePrompt)
                                .font(.system(size: 10, weight: .semibold))
                                .opacity(0.9)
                        }
                    }
                    .foregroundStyle(.black)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                    .background(
                        Capsule()
                            .fill(Color.orange)
                            .shadow(color: .orange.opacity(0.45), radius: 10, y: 3)
                    )
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 14) {
                HoldActionCircleButton(
                    title: "Koş",
                    systemImage: "figure.run",
                    accent: .orange,
                    size: 64
                ) { pressed in
                    input.sprintRequested = pressed
                }

                Button {
                    input.jumpPressed = true
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: "arrow.up.to.line")
                            .font(.system(size: 20, weight: .bold))
                        Text("Zıpla")
                            .font(.system(size: 11, weight: .bold))
                    }
                    .foregroundStyle(.white)
                    .frame(width: 74, height: 74)
                    .background(
                        Circle()
                            .fill(Color.black.opacity(0.68))
                            .overlay(Circle().stroke(Color.white.opacity(0.28), lineWidth: 1.5))
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: Driving Controls

    private var drivingLeftControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Switch between Left/Right Steering Buttons and Interactive Steering Wheel
            Button {
                hud.steeringStyle = hud.steeringStyle == .buttons ? .wheel : .buttons
                input.steerLeft = 0
                input.steerRight = 0
                input.wheelSteerAxis = 0
            } label: {
                Label(
                    hud.steeringStyle == .buttons ? "Direksiyon Modu" : "Tuş Modu",
                    systemImage: hud.steeringStyle == .buttons ? "steeringwheel" : "arrow.left.and.right"
                )
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    Capsule()
                        .fill(Color.black.opacity(0.62))
                        .overlay(Capsule().stroke(Color.white.opacity(0.16), lineWidth: 1))
                )
            }
            .buttonStyle(.plain)

            if hud.steeringStyle == .buttons {
                HStack(spacing: 14) {
                    HoldSteeringPaddle(direction: .left) { val in
                        input.steerLeft = val
                    }
                    HoldSteeringPaddle(direction: .right) { val in
                        input.steerRight = val
                    }
                }
            } else {
                VirtualSteeringWheelView { steerAxis in
                    input.wheelSteerAxis = steerAxis
                }
                .frame(width: 158, height: 158)
            }
        }
    }

    private var drivingCenterDashboard: some View {
        VStack(spacing: 5) {
            Text(hud.vehicleName)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.78))

            HStack(alignment: .lastTextBaseline, spacing: 8) {
                Text("\(hud.speedKMH)")
                    .font(.system(size: 36, weight: .black, design: .monospaced))
                    .foregroundStyle(.white)
                Text("KM/S")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.orange)

                Text(hud.currentGearLabel)
                    .font(.system(size: 16, weight: .black, design: .monospaced))
                    .foregroundStyle(.black)
                    .frame(width: 28, height: 28)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.orange))
            }

            // RPM Bar
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.14))
                    Capsule()
                        .fill(hud.rpmNormalized > 0.84 ? Color.red : Color.orange)
                        .frame(width: geo.size.width * CGFloat(clampf(hud.rpmNormalized, 0.05, 1.0)))
                }
            }
            .frame(width: 164, height: 6)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.black.opacity(0.66))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.14), lineWidth: 1))
        )
        .allowsHitTesting(false)
    }

    private var drivingRightControls: some View {
        VStack(alignment: .trailing, spacing: 10) {
            // Tactical Utility Row: İn / Kamera / Farlar / Korna-Siren
            HStack(spacing: 8) {
                SmallTacticalButton(
                    title: "İn",
                    systemImage: "figure.walk",
                    isActive: false
                ) {
                    input.interactPressed = true
                }

                SmallTacticalButton(
                    title: "Kamera: \(hud.cameraMode.turkishTitle)",
                    systemImage: "video.fill",
                    isActive: false
                ) {
                    input.cycleCameraPressed = true
                }

                SmallTacticalButton(
                    title: "Farlar",
                    systemImage: "headlight.high.beam.fill",
                    isActive: hud.headlightsOn
                ) {
                    input.toggleHeadlightsPressed = true
                }

                SmallTacticalButton(
                    title: hud.isPoliceVehicle ? "Siren" : "Korna",
                    systemImage: hud.isPoliceVehicle ? "light.beacon.max.fill" : "speaker.wave.2.fill",
                    isActive: hud.isPoliceVehicle && hud.sirenActive
                ) {
                    input.hornOrSirenPressed = true
                }
            }

            // Pedals Row: El Freni + Progressive Fren/Geri + Progressive Gaz
            HStack(alignment: .bottom, spacing: 12) {
                HoldActionCircleButton(
                    title: "El Freni",
                    systemImage: "hand.raised.fill",
                    accent: .red,
                    size: 64
                ) { pressed in
                    input.handbrake = pressed
                }

                ProgressivePedalView(
                    title: "Fren / Geri",
                    accent: .red,
                    width: 68,
                    height: 112
                ) { value in
                    input.brakeReverse = value
                }

                ProgressivePedalView(
                    title: "Gaz",
                    accent: .orange,
                    width: 74,
                    height: 136
                ) { value in
                    input.throttle = value
                }
            }
        }
    }
}

// MARK: - Custom Canvas Minimap (Real Spline Roads, Winding River, Bridges, Flashing Police Blips)

struct CityMinimapView: View {
    let city: CityWorldData
    let playerPos: SIMD2<Float>
    let playerHeading: Float
    let blips: [MinimapBlip]
    let policeFlashPhase: Bool
    let wantedStars: Int

    private let viewRangeMeters: Float = 360.0

    var body: some View {
        ZStack {
            Canvas { context, size in
                let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
                let scale = Float(min(size.width, size.height) * 0.5) / viewRangeMeters
                let cosH = cos(playerHeading)
                let sinH = sin(playerHeading)

                // World XZ -> Heading-Up Radar Screen Coordinates (player heading points UP = -Y on screen)
                func project(_ world: SIMD2<Float>) -> CGPoint {
                    let dx = world.x - playerPos.x
                    let dz = world.y - playerPos.y
                    // Rotate into player's local frame (forward = (sinH, cosH), right = (-cosH, sinH))
                    let localRight = -dx * cosH + dz * sinH
                    let localFwd = dx * sinH + dz * cosH
                    return CGPoint(
                        x: center.x + CGFloat(localRight * scale),
                        y: center.y - CGFloat(localFwd * scale)
                    )
                }

                // Dark urban radar base
                let bgRect = CGRect(origin: .zero, size: size)
                context.fill(Path(bgRect), with: .color(Color(red: 0.08, green: 0.09, blue: 0.11)))

                // 1. Winding River / Harbor Channel
                let riverPts = city.minimapRiverCenterline
                if riverPts.count >= 2 {
                    var riverPath = Path()
                    riverPath.move(to: project(riverPts[0]))
                    for pt in riverPts.dropFirst() {
                        riverPath.addLine(to: project(pt))
                    }
                    let avgWidth = CGFloat(280.0 * scale)
                    context.stroke(
                        riverPath,
                        with: .color(Color(red: 0.08, green: 0.24, blue: 0.36)),
                        style: StrokeStyle(lineWidth: avgWidth, lineCap: .round, lineJoin: .round)
                    )
                }

                // 2. Curved Non-Grid Road Splines, Bridges & Elevated Overpass
                for (idx, line) in city.minimapSplines.enumerated() where line.count >= 2 {
                    let spline = city.splines[idx]
                    var path = Path()
                    path.move(to: project(line[0]))
                    for pt in line.dropFirst() {
                        path.addLine(to: project(pt))
                    }
                    let roadColor: Color
                    let lineW: CGFloat
                    if spline.isBridge {
                        roadColor = Color(red: 0.90, green: 0.78, blue: 0.50)
                        lineW = 4.2
                    } else if spline.isElevated {
                        roadColor = Color(red: 0.72, green: 0.75, blue: 0.80)
                        lineW = 3.8
                    } else if spline.kind == .grandBoulevard || spline.kind == .roundabout {
                        roadColor = Color(white: 0.62)
                        lineW = 4.0
                    } else {
                        roadColor = Color(white: 0.42)
                        lineW = 2.6
                    }
                    context.stroke(
                        path,
                        with: .color(roadColor),
                        style: StrokeStyle(lineWidth: lineW, lineCap: .round, lineJoin: .round)
                    )
                }

                // 3. Nearby Vehicles & Flashing Red/Blue Police Blips
                for blip in blips {
                    let pt = project(blip.position)
                    let r: CGFloat = (blip.kind == .policeChase) ? 4.5 : 3.0
                    let color: Color
                    switch blip.kind {
                    case .civilianCar: color = Color.white.opacity(0.65)
                    case .parkedCar: color = Color.orange.opacity(0.75)
                    case .policePatrol: color = Color.cyan.opacity(0.85)
                    case .policeChase: color = policeFlashPhase ? Color.red : Color.blue
                    case .pedestrian: color = Color.gray
                    }
                    let rect = CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)
                    context.fill(Path(ellipseIn: rect), with: .color(color))
                }

                // 4. Player Heading Chevron Arrow at Center
                var arrow = Path()
                arrow.move(to: CGPoint(x: center.x, y: center.y - 8))
                arrow.addLine(to: CGPoint(x: center.x + 6, y: center.y + 6))
                arrow.addLine(to: CGPoint(x: center.x, y: center.y + 3))
                arrow.addLine(to: CGPoint(x: center.x - 6, y: center.y + 6))
                arrow.closeSubpath()
                context.fill(arrow, with: .color(.orange))
                context.stroke(arrow, with: .color(.white), lineWidth: 1.0)
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(
                        wantedStars > 0
                            ? (policeFlashPhase ? Color.red.opacity(0.9) : Color.blue.opacity(0.9))
                            : Color.white.opacity(0.28),
                        lineWidth: wantedStars > 0 ? 2.4 : 1.5
                    )
            )
            .shadow(color: .black.opacity(0.6), radius: 10, y: 4)
        }
    }
}

// MARK: - Ergonomic Multi-Touch Control Components

private struct CameraOrbitDragPad: View {
    let input: ControlInputState
    @State private var lastTranslation: CGSize = .zero

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { value in
                        let dx = Float(value.translation.width - lastTranslation.width)
                        let dy = Float(value.translation.height - lastTranslation.height)
                        lastTranslation = value.translation
                        input.cameraYawDelta -= dx * 0.0065
                        input.cameraPitchDelta += dy * 0.0045
                    }
                    .onEnded { _ in
                        lastTranslation = .zero
                    }
            )
    }
}

private struct FloatingVirtualJoystick: View {
    let onChange: (SIMD2<Float>) -> Void
    private let maxRadius: CGFloat = 56

    @State private var isDragging = false
    @State private var anchorPoint: CGPoint = CGPoint(x: 88, y: 88)
    @State private var knobOffset: CGSize = .zero

    var body: some View {
        GeometryReader { geo in
            let restCenter = CGPoint(x: geo.size.width * 0.5, y: geo.size.height * 0.5)
            let center = isDragging ? anchorPoint : restCenter

            ZStack {
                Circle()
                    .fill(Color.black.opacity(isDragging ? 0.48 : 0.34))
                    .overlay(Circle().stroke(Color.white.opacity(isDragging ? 0.38 : 0.20), lineWidth: 1.5))
                    .frame(width: maxRadius * 2, height: maxRadius * 2)
                    .position(center)

                Circle()
                    .fill(isDragging ? Color.orange.opacity(0.9) : Color.white.opacity(0.55))
                    .frame(width: 44, height: 44)
                    .position(
                        x: center.x + knobOffset.width,
                        y: center.y + knobOffset.height
                    )
                    .shadow(color: .black.opacity(0.45), radius: 5)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if !isDragging {
                            isDragging = true
                            anchorPoint = value.startLocation
                        }
                        let dx = value.location.x - anchorPoint.x
                        let dy = value.location.y - anchorPoint.y
                        let dist = hypot(dx, dy)
                        let clampedDist = min(dist, maxRadius)
                        let nx = dist > 0.01 ? dx / dist : 0
                        let ny = dist > 0.01 ? dy / dist : 0
                        knobOffset = CGSize(width: nx * clampedDist, height: ny * clampedDist)

                        let normMag = Float(clampedDist / maxRadius)
                        // Screen Y down -> forward is -ny
                        onChange(SIMD2<Float>(Float(nx) * normMag, Float(-ny) * normMag))
                    }
                    .onEnded { _ in
                        isDragging = false
                        knobOffset = .zero
                        onChange(.zero)
                    }
            )
        }
    }
}

private struct HoldSteeringPaddle: View {
    enum Direction { case left, right }
    let direction: Direction
    let onChange: (Float) -> Void

    @State private var isPressed = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(isPressed ? Color.orange.opacity(0.85) : Color.black.opacity(0.64))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Color.white.opacity(isPressed ? 0.65 : 0.22), lineWidth: 1.5)
                )
            Image(systemName: direction == .left ? "chevron.left" : "chevron.right")
                .font(.system(size: 28, weight: .black))
                .foregroundStyle(isPressed ? .black : .white)
        }
        .frame(width: 78, height: 74)
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    if !isPressed {
                        isPressed = true
                        onChange(1.0)
                    }
                }
                .onEnded { _ in
                    isPressed = false
                    onChange(0.0)
                }
        )
    }
}

private struct VirtualSteeringWheelView: View {
    let onSteer: (Float) -> Void
    @State private var wheelAngleDeg: Double = 0
    @State private var isGrabbed = false

    var body: some View {
        GeometryReader { geo in
            let center = CGPoint(x: geo.size.width * 0.5, y: geo.size.height * 0.5)
            ZStack {
                Circle()
                    .stroke(isGrabbed ? Color.orange : Color.white.opacity(0.68), lineWidth: 14)
                    .background(Circle().fill(Color.black.opacity(0.45)))
                // Top center racing marker
                Rectangle()
                    .fill(Color.orange)
                    .frame(width: 8, height: 18)
                    .offset(y: -64)
                // Horizontal steering spoke
                Rectangle()
                    .fill(Color.white.opacity(0.55))
                    .frame(width: 118, height: 10)
                Circle()
                    .fill(Color.black.opacity(0.88))
                    .overlay(Circle().stroke(Color.orange, lineWidth: 2))
                    .frame(width: 36, height: 36)
            }
            .rotationEffect(.degrees(wheelAngleDeg))
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        isGrabbed = true
                        let dx = value.location.x - center.x
                        let dy = value.location.y - center.y
                        let angleRad = atan2(dx, -dy) // 0 at 12 o'clock, + right, - left
                        let clampedDeg = max(-110.0, min(110.0, Double(angleRad * 180.0 / .pi)))
                        wheelAngleDeg = clampedDeg
                        onSteer(Float(clampedDeg / 110.0))
                    }
                    .onEnded { _ in
                        isGrabbed = false
                        withAnimation(.spring(response: 0.22, dampingFraction: 0.72)) {
                            wheelAngleDeg = 0
                        }
                        onSteer(0)
                    }
            )
        }
    }
}

private struct ProgressivePedalView: View {
    let title: String
    let accent: Color
    let width: CGFloat
    let height: CGFloat
    let onChange: (Float) -> Void

    @State private var pressure: Float = 0

    var body: some View {
        ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.black.opacity(0.64))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(pressure > 0.05 ? accent : Color.white.opacity(0.24), lineWidth: 1.6)
                )

            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(accent.opacity(0.75))
                .frame(height: max(0, (height - 8) * CGFloat(pressure)))
                .padding(4)

            VStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 12, weight: .black, design: .rounded))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                if pressure > 0.05 {
                    Text("\(Int(pressure * 100))%")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.9))
                }
            }
            .padding(.bottom, 12)
        }
        .frame(width: width, height: height)
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    // Touching lower = 0.65, dragging upward scales smoothly to 1.0 (progressive pedal feel!)
                    let normFromBottom = Float(1.0 - (value.location.y / max(1, height)))
                    let progressive = clampf(0.55 + normFromBottom * 0.55, 0.25, 1.0)
                    pressure = progressive
                    onChange(progressive)
                }
                .onEnded { _ in
                    pressure = 0
                    onChange(0)
                }
        )
    }
}

private struct HoldActionCircleButton: View {
    let title: String
    let systemImage: String
    let accent: Color
    let size: CGFloat
    let onChange: (Bool) -> Void

    @State private var isHeld = false

    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: systemImage)
                .font(.system(size: 18, weight: .bold))
            Text(title)
                .font(.system(size: 10, weight: .bold))
        }
        .foregroundStyle(isHeld ? .black : .white)
        .frame(width: size, height: size)
        .background(
            Circle()
                .fill(isHeld ? accent : Color.black.opacity(0.68))
                .overlay(Circle().stroke(isHeld ? accent : Color.white.opacity(0.24), lineWidth: 1.5))
        )
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    if !isHeld {
                        isHeld = true
                        onChange(true)
                    }
                }
                .onEnded { _ in
                    isHeld = false
                    onChange(false)
                }
        )
    }
}

private struct SmallTacticalButton: View {
    let title: String
    let systemImage: String
    let isActive: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .bold))
                Text(title)
                    .font(.system(size: 11, weight: .bold))
            }
            .foregroundStyle(isActive ? .black : .white)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                Capsule()
                    .fill(isActive ? Color.orange : Color.black.opacity(0.68))
                    .overlay(Capsule().stroke(Color.white.opacity(0.20), lineWidth: 1))
            )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Live "Sürüş Ayarları" Drawer

private struct DrivingTuningDrawerView: View {
    @ObservedObject var hud: GameHUDState
    let onRepairAndUnflip: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Sürüş Ayarları", systemImage: "slider.horizontal.3")
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(.white.opacity(0.7))
                }
                .buttonStyle(.plain)
            }

            Divider().overlay(Color.white.opacity(0.15))

            tuningSlider(
                title: "Süspansiyon Sertliği",
                value: $hud.tuning.suspensionStiffnessScale,
                range: 0.60...1.60
            )
            tuningSlider(
                title: "Gövde Yatması",
                value: $hud.tuning.bodyRollIntensity,
                range: 0.50...1.80
            )
            tuningSlider(
                title: "Arka Kayma / Drift",
                value: $hud.tuning.rearDriftFactor,
                range: 0.60...1.80
            )
            tuningSlider(
                title: "Motor Gücü",
                value: $hud.tuning.enginePowerScale,
                range: 0.70...1.50
            )

            Spacer()

            HStack(spacing: 10) {
                Button {
                    hud.tuning = DrivingTuning()
                } label: {
                    Text("Varsayılan")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.14)))
                }
                .buttonStyle(.plain)

                Button(action: onRepairAndUnflip) {
                    Text("Aracı Onar / Düzelt")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .frame(width: 310)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color(red: 0.08, green: 0.09, blue: 0.11).opacity(0.92))
                .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.white.opacity(0.18), lineWidth: 1.2))
        )
        .shadow(color: .black.opacity(0.6), radius: 18)
    }

    private func tuningSlider(title: String, value: Binding<Float>, range: ClosedRange<Float>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                Spacer()
                Text(String(format: "%.2fx", value.wrappedValue))
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundStyle(.orange)
            }
            Slider(value: value, in: range)
                .tint(.orange)
        }
    }
}

// MARK: - Live "Asset Studio" Drawer (.fileImporter + GitHub Manifest Sync)

private struct AssetStudioDrawerView: View {
    @ObservedObject var hud: GameHUDState
    let onPickFileForSlot: (String) -> Void
    let onSyncGitHub: (String) -> Void
    let onClearImports: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Asset Studio (.usdz)", systemImage: "cube.transparent")
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(.white.opacity(0.7))
                }
                .buttonStyle(.plain)
            }

            // GitHub Manifest URL & Trigger
            VStack(alignment: .leading, spacing: 6) {
                Text("GitHub Manifest URL")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white.opacity(0.78))
                TextField("https://raw.githubusercontent.com/.../manifest.json", text: $hud.githubManifestURL)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.white)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.10)))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)

                HStack(spacing: 8) {
                    Button {
                        onSyncGitHub(hud.githubManifestURL)
                    } label: {
                        HStack(spacing: 6) {
                            if hud.isSyncingAssets {
                                ProgressView().tint(.black).scaleEffect(0.75)
                            } else {
                                Image(systemName: "arrow.triangle.2.circlepath")
                            }
                            Text("GitHub'dan Senkronize Et")
                                .font(.system(size: 11, weight: .bold))
                        }
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 9).fill(Color.orange))
                    }
                    .buttonStyle(.plain)
                    .disabled(hud.isSyncingAssets)

                    Button(action: onClearImports) {
                        Image(systemName: "trash")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 8)
                            .background(RoundedRectangle(cornerRadius: 9).fill(Color.red.opacity(0.65)))
                    }
                    .buttonStyle(.plain)
                }

                Text(hud.syncStatusMessage)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.orange.opacity(0.92))
                    .lineLimit(2)
            }

            Divider().overlay(Color.white.opacity(0.15))

            // Per-Slot .fileImporter List
            ScrollView {
                VStack(spacing: 7) {
                    ForEach(AssetImporterManager.allStandardSlotKeys, id: \.self) { slotKey in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(AssetImporterManager.turkishLabel(for: slotKey))
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(.white)
                                Text("\(slotKey).usdz • \(hud.loadedAssetSummary[slotKey] ?? "Prosedürel")")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(.white.opacity(0.62))
                            }
                            Spacer()
                            Button {
                                onPickFileForSlot(slotKey)
                            } label: {
                                Text("Seç")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(.black)
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 6)
                                    .background(Capsule().fill(Color.orange))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.07)))
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 340)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color(red: 0.08, green: 0.09, blue: 0.11).opacity(0.94))
                .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.white.opacity(0.18), lineWidth: 1.2))
        )
        .shadow(color: .black.opacity(0.6), radius: 18)
    }
}
