import Foundation
import RealityKit
import UniformTypeIdentifiers
import simd

// MARK: - Normalized Loaded USDZ Asset

enum AssetKind: Sendable {
    case vehicle(VehicleClass)
    case character
    case building(targetHeight: Float)
}

enum AssetSourceOrigin: String, Sendable {
    case imported = "Kullanıcı (.usdz)"
    case bundled = "Paket (GameAssets)"
    case githubCached = "GitHub Önbellek"
    case procedural = "Prosedürel"
}

@MainActor
final class NormalizedAsset {
    let slotKey: String
    let rootEntity: Entity
    let source: AssetSourceOrigin
    let detectedWheelCount: Int

    init(slotKey: String, rootEntity: Entity, source: AssetSourceOrigin, detectedWheelCount: Int = 0) {
        self.slotKey = slotKey
        self.rootEntity = rootEntity
        self.source = source
        self.detectedWheelCount = detectedWheelCount
    }
}

// MARK: - Resilient Bundled Asset Discovery (Bundle.module + Bundle.main)

struct DiscoveredBundleAssets: Sendable {
    var singleSlots: [String: URL] = [:]
    var civilianNPCPool: [URL] = []
    var extraVehicles: [URL] = []
    var buildingPools: [String: [URL]] = [:]
}

enum BundledAssetLibrary {
    /// Searches BOTH Bundle.module and Bundle.main (with and without "GameAssets" subdirectory) so Swift Playgrounds and TestFlight builds always locate bundled .usdz models.
    static func discoverAllBundledUSDZ() -> DiscoveredBundleAssets {
        var result = DiscoveredBundleAssets()
        var seenFilenames = Set<String>()
        var allURLs: [URL] = []

        var candidateBundles: [Bundle] = [Bundle.main]
        #if SWIFT_PACKAGE
        candidateBundles.insert(Bundle.module, at: 0)
        #endif

        for bundle in candidateBundles {
            let subdirs: [String?] = ["GameAssets", nil]
            for subdir in subdirs {
                if let urls = bundle.urls(forResourcesWithExtension: "usdz", subdirectory: subdir) {
                    for url in urls {
                        let key = url.lastPathComponent.lowercased()
                        if !seenFilenames.contains(key) {
                            seenFilenames.insert(key)
                            allURLs.append(url)
                        }
                    }
                }
            }
            // Direct directory scan fallback inside bundle resourceURL/GameAssets
            if let resURL = bundle.resourceURL?.appendingPathComponent("GameAssets", isDirectory: true),
               let items = try? FileManager.default.contentsOfDirectory(at: resURL, includingPropertiesForKeys: nil) {
                for url in items where url.pathExtension.lowercased() == "usdz" {
                    let key = url.lastPathComponent.lowercased()
                    if !seenFilenames.contains(key) {
                        seenFilenames.insert(key)
                        allURLs.append(url)
                    }
                }
            }
        }

        // Convention-based auto-discovery classification
        let knownCarKeys = Set(VehicleClass.allCases.map(\.assetSlotKey))
        for url in allURLs.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let stem = url.deletingPathExtension().lastPathComponent.lowercased()

            if stem == "player" {
                result.singleSlots["player"] = url
            } else if stem == "npc_police" {
                result.singleSlots["npc_police"] = url
            } else if stem.hasPrefix("npc_") {
                result.civilianNPCPool.append(url)
            } else if knownCarKeys.contains(stem) {
                result.singleSlots[stem] = url
            } else if stem.hasPrefix("car_") {
                result.extraVehicles.append(url)
            } else if stem.hasPrefix("building_downtown") {
                result.buildingPools["building_downtown", default: []].append(url)
            } else if stem.hasPrefix("building_brick") {
                result.buildingPools["building_brick", default: []].append(url)
            } else if stem.hasPrefix("building_warehouse") {
                result.buildingPools["building_warehouse", default: []].append(url)
            }
        }

        return result
    }
}

// MARK: - Asset Importer, Normalizer & Live Hot-Swap Manager

@MainActor
final class AssetImporterManager {
    static let allStandardSlotKeys: [String] = [
        "player",
        "npc_police",
        "npc_pool",
        "car_sedan",
        "car_muscle",
        "car_taxi",
        "car_police",
        "car_suv",
        "car_sports",
        "building_downtown",
        "building_brick",
        "building_warehouse"
    ]

    static func turkishLabel(for slotKey: String) -> String {
        switch slotKey {
        case "player": return "Oyuncu Karakteri"
        case "npc_police": return "Polis Memuru NPC"
        case "npc_pool": return "Sivil Yaya Havuzu"
        case "car_sedan": return "Klasik Mafya Sedanı"
        case "car_muscle": return "Klasik Kaslı Coupe"
        case "car_taxi": return "Sarı Şehir Taksisi"
        case "car_police": return "Polis Devriye Aracı"
        case "car_suv": return "Ağır Zırhlı SUV"
        case "car_sports": return "Spor Coupe"
        case "building_downtown": return "Downtown Gökdelen"
        case "building_brick": return "Eski Tuğla Bina"
        case "building_warehouse": return "Sanayi Hangarı"
        default: return slotKey
        }
    }

    private(set) var loadedSingleSlots: [String: NormalizedAsset] = [:]
    private(set) var loadedCivilianNPCPool: [NormalizedAsset] = []
    private(set) var loadedBuildingPools: [String: [NormalizedAsset]] = [:]

    var onAssetUpdated: ((String, NormalizedAsset) -> Void)?

    var importedModelsDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = docs.appendingPathComponent("ImportedModels", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    var cachedModelsDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = docs.appendingPathComponent("CachedModels", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: Startup Discovery (Imported > Bundled > Cached)

    func loadInitialAssets() async {
        // 1. Load bundled default .usdz models from GameAssets/ (Bundle.module + Bundle.main)
        let bundled = BundledAssetLibrary.discoverAllBundledUSDZ()
        for (slot, url) in bundled.singleSlots {
            await loadAndRegister(url: url, slotKey: slot, source: .bundled)
        }
        for (idx, url) in bundled.civilianNPCPool.enumerated() {
            if let asset = await loadNormalizedUSDZ(from: url, slotKey: "npc_pool_\(idx)", kind: .character, source: .bundled) {
                loadedCivilianNPCPool.append(asset)
                onAssetUpdated?("npc_pool", asset)
            }
        }
        for (catKey, urls) in bundled.buildingPools {
            let targetH = Self.defaultBuildingHeight(for: catKey)
            for (idx, url) in urls.enumerated() {
                if let asset = await loadNormalizedUSDZ(from: url, slotKey: "\(catKey)_\(idx)", kind: .building(targetHeight: targetH), source: .bundled) {
                    loadedBuildingPools[catKey, default: []].append(asset)
                    onAssetUpdated?(catKey, asset)
                }
            }
        }

        // 2. Load any previously GitHub-cached .usdz files in Documents/CachedModels/ for missing slots
        await scanDirectory(cachedModelsDirectory, source: .githubCached, overrideExisting: false)

        // 3. Load user .fileImporter overrides from Documents/ImportedModels/ (highest priority)
        await scanDirectory(importedModelsDirectory, source: .imported, overrideExisting: true)
    }

    private func scanDirectory(_ dir: URL, source: AssetSourceOrigin, overrideExisting: Bool) async {
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return
        }
        for url in files where url.pathExtension.lowercased() == "usdz" {
            let stem = url.deletingPathExtension().lastPathComponent.lowercased()
            if stem.hasPrefix("npc_pool") || (stem.hasPrefix("npc_") && stem != "npc_police") {
                if overrideExisting || loadedCivilianNPCPool.isEmpty {
                    if let asset = await loadNormalizedUSDZ(from: url, slotKey: stem, kind: .character, source: source) {
                        if overrideExisting {
                            loadedCivilianNPCPool.insert(asset, at: 0)
                        } else {
                            loadedCivilianNPCPool.append(asset)
                        }
                        onAssetUpdated?("npc_pool", asset)
                    }
                }
            } else if stem.hasPrefix("building_") {
                let catKey = Self.canonicalBuildingCategory(from: stem)
                if overrideExisting || (loadedBuildingPools[catKey]?.isEmpty ?? true) {
                    let h = Self.defaultBuildingHeight(for: catKey)
                    if let asset = await loadNormalizedUSDZ(from: url, slotKey: stem, kind: .building(targetHeight: h), source: source) {
                        loadedBuildingPools[catKey, default: []].append(asset)
                        onAssetUpdated?(catKey, asset)
                    }
                }
            } else if overrideExisting || loadedSingleSlots[stem] == nil {
                await loadAndRegister(url: url, slotKey: stem, source: source)
            }
        }
    }

    func hasAsset(for slotKey: String) -> Bool {
        if slotKey == "npc_pool" {
            return !loadedCivilianNPCPool.isEmpty
        }
        if slotKey.hasPrefix("building_") {
            return !(loadedBuildingPools[slotKey]?.isEmpty ?? true)
        }
        return loadedSingleSlots[slotKey] != nil
    }

    func vehicleAsset(for vehicleClass: VehicleClass) -> NormalizedAsset? {
        loadedSingleSlots[vehicleClass.assetSlotKey]
    }

    func pedestrianAsset(isPolice: Bool, seed: Int) -> NormalizedAsset? {
        if isPolice {
            return loadedSingleSlots["npc_police"]
        }
        guard !loadedCivilianNPCPool.isEmpty else { return nil }
        return loadedCivilianNPCPool[abs(seed) % loadedCivilianNPCPool.count]
    }

    func buildingTemplate(categoryKey: String, index: Int) -> Entity? {
        guard let pool = loadedBuildingPools[categoryKey], !pool.isEmpty else { return nil }
        return pool[abs(index) % pool.count].rootEntity
    }

    func statusSummaryMap() -> [String: String] {
        var map: [String: String] = [:]
        for key in Self.allStandardSlotKeys {
            if key == "npc_pool" {
                if let first = loadedCivilianNPCPool.first {
                    map[key] = "\(first.source.rawValue) (\(loadedCivilianNPCPool.count))"
                } else {
                    map[key] = AssetSourceOrigin.procedural.rawValue
                }
            } else if key.hasPrefix("building_") {
                if let list = loadedBuildingPools[key], let first = list.first {
                    map[key] = "\(first.source.rawValue) (\(list.count))"
                } else {
                    map[key] = AssetSourceOrigin.procedural.rawValue
                }
            } else if let asset = loadedSingleSlots[key] {
                map[key] = asset.source.rawValue
            } else {
                map[key] = AssetSourceOrigin.procedural.rawValue
            }
        }
        return map
    }

    // MARK: User .fileImporter Override Handler

    func importUserUSDZ(from pickedURL: URL, slotKey: String) async throws {
        let accessed = pickedURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { pickedURL.stopAccessingSecurityScopedResource() }
        }

        let destURL = importedModelsDirectory.appendingPathComponent("\(slotKey).usdz")
        if FileManager.default.fileExists(atPath: destURL.path) {
            try? FileManager.default.removeItem(at: destURL)
        }
        try FileManager.default.copyItem(at: pickedURL, to: destURL)

        await registerDownloadedOrImportedFile(url: destURL, slotKey: slotKey, source: .imported)
    }

    func clearImportedOverrides() {
        if let items = try? FileManager.default.contentsOfDirectory(at: importedModelsDirectory, includingPropertiesForKeys: nil) {
            for item in items {
                try? FileManager.default.removeItem(at: item)
            }
        }
        loadedSingleSlots = loadedSingleSlots.filter { $0.value.source != .imported }
        loadedCivilianNPCPool.removeAll { $0.source == .imported }
        for key in loadedBuildingPools.keys {
            loadedBuildingPools[key]?.removeAll { $0.source == .imported }
        }
    }

    func registerDownloadedOrImportedFile(url: URL, slotKey: String, source: AssetSourceOrigin) async {
        if slotKey == "npc_pool" {
            if let asset = await loadNormalizedUSDZ(from: url, slotKey: slotKey, kind: .character, source: source) {
                loadedCivilianNPCPool.insert(asset, at: 0)
                onAssetUpdated?(slotKey, asset)
            }
        } else if slotKey.hasPrefix("building_") {
            let catKey = Self.canonicalBuildingCategory(from: slotKey)
            let h = Self.defaultBuildingHeight(for: catKey)
            if let asset = await loadNormalizedUSDZ(from: url, slotKey: catKey, kind: .building(targetHeight: h), source: source) {
                loadedBuildingPools[catKey, default: []].insert(asset, at: 0)
                onAssetUpdated?(catKey, asset)
            }
        } else {
            await loadAndRegister(url: url, slotKey: slotKey, source: source)
        }
    }

    private func loadAndRegister(url: URL, slotKey: String, source: AssetSourceOrigin) async {
        let kind = Self.assetKind(for: slotKey)
        if let asset = await loadNormalizedUSDZ(from: url, slotKey: slotKey, kind: kind, source: source) {
            loadedSingleSlots[slotKey] = asset
            onAssetUpdated?(slotKey, asset)
        }
    }

    // MARK: Smart USDZ Normalization (Real-World Meters, +Z Forward, Y=0 Ground, Wheel Auto-Detect)

    func loadNormalizedUSDZ(
        from url: URL,
        slotKey: String,
        kind: AssetKind,
        source: AssetSourceOrigin
    ) async -> NormalizedAsset? {
        guard let rawEntity = try? await Entity(contentsOf: url) else {
            return nil
        }

        let normalizedRoot = Entity()
        normalizedRoot.name = "Normalized_\(slotKey)"
        let alignNode = Entity()
        alignNode.name = "AlignPivot"
        alignNode.addChild(rawEntity)
        normalizedRoot.addChild(alignNode)

        // Inspect original bounding box
        let rawBounds = rawEntity.visualBounds(relativeTo: alignNode)
        let ext = rawBounds.extents
        guard ext.x.isFinite && ext.y.isFinite && ext.z.isFinite && max(ext.x, max(ext.y, ext.z)) > 0.0001 else {
            return NormalizedAsset(slotKey: slotKey, rootEntity: normalizedRoot, source: source)
        }

        switch kind {
        case .vehicle(let vClass):
            // Ensure longest horizontal dimension aligns along +Z forward
            if ext.x > ext.z * 1.12 {
                rawEntity.orientation = simd_quatf(angle: Float.pi * 0.5, axis: [0, 1, 0]) * rawEntity.orientation
            }
            let orientedBounds = rawEntity.visualBounds(relativeTo: alignNode)
            let lengthNow = max(0.01, orientedBounds.extents.z)
            let scaleFactor = vClass.targetLength / lengthNow
            alignNode.scale = SIMD3<Float>(repeating: scaleFactor)

            let scaledBounds = alignNode.visualBounds(relativeTo: normalizedRoot)
            let centerXZ = SIMD3<Float>(scaledBounds.center.x, scaledBounds.min.y, scaledBounds.center.z)
            alignNode.position -= centerXZ

            let wheelsFound = Self.detectWheelsInEntity(normalizedRoot).count
            return NormalizedAsset(slotKey: slotKey, rootEntity: normalizedRoot, source: source, detectedWheelCount: wheelsFound)

        case .character:
            // Normalize human height to ~1.78m with soles resting on Y = 0
            let heightNow = max(0.01, ext.y)
            let scaleFactor: Float = 1.78 / heightNow
            alignNode.scale = SIMD3<Float>(repeating: scaleFactor)

            let scaledBounds = alignNode.visualBounds(relativeTo: normalizedRoot)
            alignNode.position -= SIMD3<Float>(scaledBounds.center.x, scaledBounds.min.y, scaledBounds.center.z)
            return NormalizedAsset(slotKey: slotKey, rootEntity: normalizedRoot, source: source)

        case .building(let targetHeight):
            let heightNow = max(0.01, ext.y)
            let scaleFactor = targetHeight / heightNow
            alignNode.scale = SIMD3<Float>(repeating: scaleFactor)

            let scaledBounds = alignNode.visualBounds(relativeTo: normalizedRoot)
            alignNode.position -= SIMD3<Float>(scaledBounds.center.x, scaledBounds.min.y, scaledBounds.center.z)
            return NormalizedAsset(slotKey: slotKey, rootEntity: normalizedRoot, source: source)
        }
    }

    // MARK: Wheel Auto-Detection (Name Patterns + Bottom-Corner Bounds Fallback)

    static func detectWheelsInEntity(_ root: Entity) -> [WheelCorner: Entity] {
        var candidates: [Entity] = []
        let keywords = ["wheel", "tire", "tyre", "rim", "wheel_fl", "wheel_fr", "wheel_rl", "wheel_rr"]
        let cornerTokens = ["fl", "fr", "rl", "rr"]

        func collect(entity: Entity) {
            let lower = entity.name.lowercased()
            if lower.contains("steering") {
                return
            }
            let hasKeyword = keywords.contains(where: { lower.contains($0) })
            let hasCornerToken = cornerTokens.contains(where: { lower == $0 || lower.hasSuffix("_\($0)") || lower.hasPrefix("\($0)_") })
            if hasKeyword || hasCornerToken {
                // Keep top-level wheel group assembly (tire + rim + hub) sized realistically for a single wheel
                let b = entity.visualBounds(relativeTo: root)
                let maxDim = max(b.extents.x, max(b.extents.y, b.extents.z))
                if maxDim > 0.25 && maxDim < 1.35 {
                    candidates.append(entity)
                    return
                }
            }
            for child in entity.children {
                collect(entity: child)
            }
        }
        collect(entity: root)

        // Geometric bottom-corner bounds fallback if wheel node names are generic
        if candidates.count < 4 {
            let totalBounds = root.visualBounds(relativeTo: root)
            let maxWheelY = totalBounds.min.y + totalBounds.extents.y * 0.58
            func scanByBounds(entity: Entity) {
                if entity !== root && entity.components[ModelComponent.self] != nil {
                    let b = entity.visualBounds(relativeTo: root)
                    let maxDim = max(b.extents.x, max(b.extents.y, b.extents.z))
                    if maxDim > 0.30 && maxDim < 1.15 &&
                       b.center.y < maxWheelY &&
                       abs(b.center.x) > totalBounds.extents.x * 0.25 &&
                       abs(b.center.z) > totalBounds.extents.z * 0.18 {
                        candidates.append(entity)
                    }
                }
                for child in entity.children {
                    scanByBounds(entity: child)
                }
            }
            scanByBounds(entity: root)
        }

        // Map detected wheel entities to FL / FR / RL / RR in +Z forward, +X left coordinates
        let rootCenter = root.visualBounds(relativeTo: root).center
        var result: [WheelCorner: Entity] = [:]
        var bestCornerDist: [WheelCorner: Float] = [:]

        for cand in candidates {
            let c = cand.visualBounds(relativeTo: root).center
            let relX = c.x - rootCenter.x
            let relZ = c.z - rootCenter.z
            let isLeft = relX >= 0
            let isFront = relZ >= 0

            let corner: WheelCorner
            switch (isFront, isLeft) {
            case (true, true): corner = .frontLeft
            case (true, false): corner = .frontRight
            case (false, true): corner = .rearLeft
            case (false, false): corner = .rearRight
            }

            let radialScore = abs(relX) + abs(relZ)
            if let existing = bestCornerDist[corner] {
                if radialScore > existing {
                    bestCornerDist[corner] = radialScore
                    result[corner] = cand
                }
            } else {
                bestCornerDist[corner] = radialScore
                result[corner] = cand
            }
        }

        return result
    }

    // MARK: Helpers

    private static func assetKind(for slotKey: String) -> AssetKind {
        if let vClass = VehicleClass(rawValue: slotKey) {
            return .vehicle(vClass)
        }
        if slotKey.hasPrefix("building_") {
            return .building(targetHeight: defaultBuildingHeight(for: slotKey))
        }
        return .character
    }

    private static func canonicalBuildingCategory(from stem: String) -> String {
        if stem.hasPrefix("building_downtown") { return "building_downtown" }
        if stem.hasPrefix("building_brick") { return "building_brick" }
        return "building_warehouse"
    }

    private static func defaultBuildingHeight(for catKey: String) -> Float {
        switch catKey {
        case "building_downtown": return 56.0
        case "building_brick": return 20.0
        default: return 14.0
        }
    }
}
