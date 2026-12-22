import Foundation
import RealityKit
import CoreGraphics
import UIKit
import simd

// MARK: - Procedural PBR Material Catalog

enum ChunkMaterialBucket: Int, CaseIterable, Sendable {
    case asphalt = 0
    case sidewalk
    case laneWhite
    case laneYellow
    case concreteStructure
    case steelTruss
    case downtownGlass
    case brownstoneBrick
    case industrialWall
    case containerRed
    case containerBlue
    case containerOchre
    case terrainGround
    case foliage
    case harborWater
    case streetlampGlow
    case monumentBronze
}

@MainActor
final class MaterialCatalog {
    private(set) var bucketMaterials: [ChunkMaterialBucket: PhysicallyBasedMaterial] = [:]

    // Cached synthesized textures so weather updates can swap roughness/emissive instantaneously
    private var asphaltAlbedo: TextureResource?
    private var asphaltRoughDry: TextureResource?
    private var asphaltRoughWet: TextureResource?
    private var sidewalkAlbedo: TextureResource?
    private var sidewalkRough: TextureResource?
    private var brickAlbedo: TextureResource?
    private var brickEmissive: TextureResource?
    private var glassAlbedo: TextureResource?
    private var glassEmissive: TextureResource?
    private var glassRough: TextureResource?
    private var industrialAlbedo: TextureResource?
    private var containerAlbedo: TextureResource?
    private var waterAlbedo: TextureResource?
    private var terrainAlbedo: TextureResource?

    private(set) var skyTextures: [WeatherMode: TextureResource] = [:]
    private(set) var fogAlphaTexture: TextureResource?

    var currentWeather: WeatherMode = .dusk

    init() {
        // Populate immediate solid-color PBR materials synchronously so Frame 1 renders before CoreGraphics textures finish.
        rebuildBucketMaterials(for: currentWeather)
    }

    /// Synthesizes all CoreGraphics PBR maps once at startup off the main thread, then builds GPU TextureResources.
    func buildAllTextures() async {
        // Generate raw CGImages on background thread so startup stays responsive
        let images = await Task.detached(priority: .userInitiated) {
            ProceduralImageFactory.generateAll()
        }.value

        func makeTex(_ img: CGImage?, name: String, semantic: TextureResource.Semantic) async -> TextureResource? {
            guard let img else { return nil }
            return try? await TextureResource(
                image: img,
                withName: name,
                options: TextureResource.CreateOptions(semantic: semantic)
            )
        }

        asphaltAlbedo = await makeTex(images.asphaltAlbedo, name: "lh_asphalt_albedo", semantic: .color)
        asphaltRoughDry = await makeTex(images.asphaltRoughDry, name: "lh_asphalt_rough_dry", semantic: .raw)
        asphaltRoughWet = await makeTex(images.asphaltRoughWet, name: "lh_asphalt_rough_wet", semantic: .raw)
        sidewalkAlbedo = await makeTex(images.sidewalkAlbedo, name: "lh_sidewalk_albedo", semantic: .color)
        sidewalkRough = await makeTex(images.sidewalkRough, name: "lh_sidewalk_rough", semantic: .raw)
        brickAlbedo = await makeTex(images.brickAlbedo, name: "lh_brick_albedo", semantic: .color)
        brickEmissive = await makeTex(images.brickEmissive, name: "lh_brick_emissive", semantic: .color)
        glassAlbedo = await makeTex(images.glassAlbedo, name: "lh_glass_albedo", semantic: .color)
        glassEmissive = await makeTex(images.glassEmissive, name: "lh_glass_emissive", semantic: .color)
        glassRough = await makeTex(images.glassRough, name: "lh_glass_rough", semantic: .raw)
        industrialAlbedo = await makeTex(images.industrialAlbedo, name: "lh_industrial_albedo", semantic: .color)
        containerAlbedo = await makeTex(images.containerAlbedo, name: "lh_container_albedo", semantic: .color)
        waterAlbedo = await makeTex(images.waterAlbedo, name: "lh_water_albedo", semantic: .color)
        terrainAlbedo = await makeTex(images.terrainAlbedo, name: "lh_terrain_albedo", semantic: .color)

        if let daySky = await makeTex(images.skyDay, name: "lh_sky_day", semantic: .color) {
            skyTextures[.day] = daySky
        }
        if let duskSky = await makeTex(images.skyDusk, name: "lh_sky_dusk", semantic: .color) {
            skyTextures[.dusk] = duskSky
        }
        if let nightSky = await makeTex(images.skyNight, name: "lh_sky_night", semantic: .color) {
            skyTextures[.rainyNight] = nightSky
        }
        fogAlphaTexture = await makeTex(images.fogAlpha, name: "lh_fog_alpha", semantic: .raw)

        rebuildBucketMaterials(for: currentWeather)
    }

    func rebuildBucketMaterials(for weather: WeatherMode) {
        currentWeather = weather
        let isWet = weather.isRainy
        let nightWindowGlow: Float = {
            switch weather {
            case .day: return 0.08
            case .dusk: return 1.35
            case .rainyNight: return 2.45
            }
        }()

        // 1. Weathered Cracked Asphalt (matte in day, slick reflective wet tarmac in Rainy Night)
        var asphalt = PhysicallyBasedMaterial()
        if let tex = asphaltAlbedo {
            let tint = isWet ? UIColor(white: 0.72, alpha: 1.0) : UIColor.white
            asphalt.baseColor = .init(tint: tint, texture: .init(tex))
        } else {
            asphalt.baseColor = .init(tint: UIColor(white: isWet ? 0.14 : 0.21, alpha: 1.0))
        }
        if let rough = isWet ? asphaltRoughWet : asphaltRoughDry {
            asphalt.roughness = .init(scale: isWet ? 0.36 : 0.88, texture: .init(rough))
        } else {
            asphalt.roughness = .init(floatLiteral: isWet ? 0.16 : 0.84)
        }
        asphalt.metallic = .init(floatLiteral: isWet ? 0.12 : 0.0)
        asphalt.clearcoat = .init(floatLiteral: isWet ? 0.88 : 0.0)
        asphalt.clearcoatRoughness = .init(floatLiteral: 0.10)
        bucketMaterials[.asphalt] = asphalt

        // 2. Concrete Sidewalk Pavers
        var sidewalk = PhysicallyBasedMaterial()
        if let tex = sidewalkAlbedo {
            let tint = isWet ? UIColor(white: 0.78, alpha: 1.0) : UIColor.white
            sidewalk.baseColor = .init(tint: tint, texture: .init(tex))
        } else {
            sidewalk.baseColor = .init(tint: UIColor(white: 0.56, alpha: 1.0))
        }
        if let rough = sidewalkRough {
            sidewalk.roughness = .init(scale: isWet ? 0.45 : 0.90, texture: .init(rough))
        } else {
            sidewalk.roughness = .init(floatLiteral: isWet ? 0.35 : 0.85)
        }
        sidewalk.clearcoat = .init(floatLiteral: isWet ? 0.45 : 0.0)
        bucketMaterials[.sidewalk] = sidewalk

        // 3. White & Amber Lane Markings / Crosswalks
        var laneW = PhysicallyBasedMaterial()
        laneW.baseColor = .init(tint: UIColor(red: 0.86, green: 0.86, blue: 0.83, alpha: 1.0))
        laneW.roughness = .init(floatLiteral: isWet ? 0.24 : 0.65)
        laneW.emissiveColor = .init(color: UIColor(white: 0.85, alpha: 1.0))
        laneW.emissiveIntensity = isWet ? 0.18 : 0.03
        bucketMaterials[.laneWhite] = laneW

        var laneY = PhysicallyBasedMaterial()
        laneY.baseColor = .init(tint: UIColor(red: 0.88, green: 0.66, blue: 0.14, alpha: 1.0))
        laneY.roughness = .init(floatLiteral: isWet ? 0.25 : 0.65)
        laneY.emissiveColor = .init(color: UIColor(red: 0.9, green: 0.65, blue: 0.12, alpha: 1.0))
        laneY.emissiveIntensity = isWet ? 0.22 : 0.04
        bucketMaterials[.laneYellow] = laneY

        // 4. Concrete Structural (Bridge Decks, Piers, Seawalls, Retaining Walls, Curbs)
        var concrete = PhysicallyBasedMaterial()
        if let tex = sidewalkAlbedo {
            concrete.baseColor = .init(tint: UIColor(red: 0.68, green: 0.68, blue: 0.66, alpha: 1.0), texture: .init(tex))
        } else {
            concrete.baseColor = .init(tint: UIColor(white: 0.46, alpha: 1.0))
        }
        concrete.roughness = .init(floatLiteral: isWet ? 0.48 : 0.88)
        bucketMaterials[.concreteStructure] = concrete

        // 5. Steel Truss (Bridges, Cranes, Poles, Guardrails, Fire Escapes)
        var steel = PhysicallyBasedMaterial()
        steel.baseColor = .init(tint: UIColor(red: 0.24, green: 0.27, blue: 0.30, alpha: 1.0))
        steel.metallic = .init(floatLiteral: 0.78)
        steel.roughness = .init(floatLiteral: isWet ? 0.28 : 0.46)
        bucketMaterials[.steelTruss] = steel

        // 6. Downtown Glass Skyscraper Curtain Wall (Warm & Cool Lit Night Windows)
        var glass = PhysicallyBasedMaterial()
        if let tex = glassAlbedo {
            glass.baseColor = .init(tint: .white, texture: .init(tex))
        } else {
            glass.baseColor = .init(tint: UIColor(red: 0.15, green: 0.22, blue: 0.28, alpha: 1.0))
        }
        if let rough = glassRough {
            glass.roughness = .init(scale: 0.32, texture: .init(rough))
        } else {
            glass.roughness = .init(floatLiteral: 0.18)
        }
        glass.metallic = .init(floatLiteral: 0.45)
        if let em = glassEmissive {
            glass.emissiveColor = .init(color: .white, texture: .init(em))
            glass.emissiveIntensity = nightWindowGlow
        }
        bucketMaterials[.downtownGlass] = glass

        // 7. Brownstone / Red Brick Mafia Facades
        var brick = PhysicallyBasedMaterial()
        if let tex = brickAlbedo {
            brick.baseColor = .init(tint: .white, texture: .init(tex))
        } else {
            brick.baseColor = .init(tint: UIColor(red: 0.45, green: 0.22, blue: 0.17, alpha: 1.0))
        }
        brick.roughness = .init(floatLiteral: isWet ? 0.56 : 0.86)
        if let em = brickEmissive {
            brick.emissiveColor = .init(color: .white, texture: .init(em))
            brick.emissiveIntensity = nightWindowGlow * 0.95
        }
        bucketMaterials[.brownstoneBrick] = brick

        // 8. Industrial Corrugated Warehouses
        var industrial = PhysicallyBasedMaterial()
        if let tex = industrialAlbedo {
            industrial.baseColor = .init(tint: .white, texture: .init(tex))
        } else {
            industrial.baseColor = .init(tint: UIColor(red: 0.38, green: 0.39, blue: 0.40, alpha: 1.0))
        }
        industrial.metallic = .init(floatLiteral: 0.35)
        industrial.roughness = .init(floatLiteral: isWet ? 0.40 : 0.72)
        bucketMaterials[.industrialWall] = industrial

        // 9. Shipping Containers (Corrugated Red / Harbor Blue / Weathered Ochre)
        func makeContainerMat(_ tint: UIColor) -> PhysicallyBasedMaterial {
            var m = PhysicallyBasedMaterial()
            if let tex = containerAlbedo {
                m.baseColor = .init(tint: tint, texture: .init(tex))
            } else {
                m.baseColor = .init(tint: tint)
            }
            m.metallic = .init(floatLiteral: 0.42)
            m.roughness = .init(floatLiteral: isWet ? 0.32 : 0.62)
            return m
        }
        bucketMaterials[.containerRed] = makeContainerMat(UIColor(red: 0.68, green: 0.18, blue: 0.14, alpha: 1.0))
        bucketMaterials[.containerBlue] = makeContainerMat(UIColor(red: 0.14, green: 0.30, blue: 0.52, alpha: 1.0))
        bucketMaterials[.containerOchre] = makeContainerMat(UIColor(red: 0.66, green: 0.48, blue: 0.16, alpha: 1.0))

        // 10. Terrain Ground (Coastal Grass / Urban Dirt / Hillside Rock)
        var terrain = PhysicallyBasedMaterial()
        if let tex = terrainAlbedo {
            terrain.baseColor = .init(tint: isWet ? UIColor(white: 0.76, alpha: 1.0) : .white, texture: .init(tex))
        } else {
            terrain.baseColor = .init(tint: UIColor(red: 0.25, green: 0.31, blue: 0.21, alpha: 1.0))
        }
        terrain.roughness = .init(floatLiteral: isWet ? 0.62 : 0.94)
        bucketMaterials[.terrainGround] = terrain

        // 11. Urban Tree Foliage
        var foliage = PhysicallyBasedMaterial()
        foliage.baseColor = .init(tint: UIColor(red: 0.16, green: 0.28, blue: 0.15, alpha: 1.0))
        foliage.roughness = .init(floatLiteral: 0.84)
        bucketMaterials[.foliage] = foliage

        // 12. Harbor Water Surface
        var water = PhysicallyBasedMaterial()
        if let tex = waterAlbedo {
            water.baseColor = .init(tint: .white, texture: .init(tex))
        } else {
            water.baseColor = .init(tint: UIColor(red: 0.04, green: 0.11, blue: 0.15, alpha: 1.0))
        }
        water.metallic = .init(floatLiteral: 0.18)
        water.roughness = .init(floatLiteral: isWet ? 0.08 : 0.14)
        water.clearcoat = .init(floatLiteral: 0.95)
        water.clearcoatRoughness = .init(floatLiteral: 0.06)
        bucketMaterials[.harborWater] = water

        // 13. Streetlamp Emissive Sodium Bulbs
        var lamp = PhysicallyBasedMaterial()
        lamp.baseColor = .init(tint: UIColor(red: 1.0, green: 0.86, blue: 0.58, alpha: 1.0))
        lamp.emissiveColor = .init(color: UIColor(red: 1.0, green: 0.76, blue: 0.36, alpha: 1.0))
        lamp.emissiveIntensity = weather == .day ? 0.15 : (weather == .dusk ? 2.6 : 4.2)
        lamp.roughness = .init(floatLiteral: 0.2)
        bucketMaterials[.streetlampGlow] = lamp

        // 14. Downtown Monument Bronze
        var bronze = PhysicallyBasedMaterial()
        bronze.baseColor = .init(tint: UIColor(red: 0.42, green: 0.34, blue: 0.22, alpha: 1.0))
        bronze.metallic = .init(floatLiteral: 0.82)
        bronze.roughness = .init(floatLiteral: 0.34)
        bucketMaterials[.monumentBronze] = bronze
    }

    func material(for bucket: ChunkMaterialBucket) -> PhysicallyBasedMaterial {
        bucketMaterials[bucket] ?? PhysicallyBasedMaterial()
    }

    // MARK: - Vehicle & Dynamic Entity Material Helpers

    static func makeVehiclePaint(rgb: SIMD3<Float>, metallic: Float = 0.55) -> PhysicallyBasedMaterial {
        var mat = PhysicallyBasedMaterial()
        mat.baseColor = .init(tint: UIColor(
            red: CGFloat(rgb.x),
            green: CGFloat(rgb.y),
            blue: CGFloat(rgb.z),
            alpha: 1.0
        ))
        mat.metallic = .init(floatLiteral: metallic)
        mat.roughness = .init(floatLiteral: 0.26)
        mat.clearcoat = .init(floatLiteral: 0.92)
        mat.clearcoatRoughness = .init(floatLiteral: 0.08)
        return mat
    }

    static func makeDarkGlass() -> PhysicallyBasedMaterial {
        var mat = PhysicallyBasedMaterial()
        mat.baseColor = .init(tint: UIColor(red: 0.05, green: 0.07, blue: 0.10, alpha: 1.0))
        mat.metallic = .init(floatLiteral: 0.25)
        mat.roughness = .init(floatLiteral: 0.08)
        mat.clearcoat = .init(floatLiteral: 1.0)
        return mat
    }

    static func makeRubberTire() -> PhysicallyBasedMaterial {
        var mat = PhysicallyBasedMaterial()
        mat.baseColor = .init(tint: UIColor(white: 0.09, alpha: 1.0))
        mat.roughness = .init(floatLiteral: 0.86)
        mat.metallic = .init(floatLiteral: 0.0)
        return mat
    }

    static func makeAlloyRim() -> PhysicallyBasedMaterial {
        var mat = PhysicallyBasedMaterial()
        mat.baseColor = .init(tint: UIColor(white: 0.72, alpha: 1.0))
        mat.metallic = .init(floatLiteral: 0.88)
        mat.roughness = .init(floatLiteral: 0.22)
        return mat
    }

    static func makeEmissive(color: UIColor, intensity: Float) -> PhysicallyBasedMaterial {
        var mat = PhysicallyBasedMaterial()
        mat.baseColor = .init(tint: color)
        mat.emissiveColor = .init(color: color)
        mat.emissiveIntensity = intensity
        mat.roughness = .init(floatLiteral: 0.15)
        return mat
    }
}

// MARK: - CoreGraphics Procedural PBR Texture Synthesizer

private struct GeneratedImagePack: @unchecked Sendable {
    let asphaltAlbedo: CGImage?
    let asphaltRoughDry: CGImage?
    let asphaltRoughWet: CGImage?
    let sidewalkAlbedo: CGImage?
    let sidewalkRough: CGImage?
    let brickAlbedo: CGImage?
    let brickEmissive: CGImage?
    let glassAlbedo: CGImage?
    let glassEmissive: CGImage?
    let glassRough: CGImage?
    let industrialAlbedo: CGImage?
    let containerAlbedo: CGImage?
    let waterAlbedo: CGImage?
    let terrainAlbedo: CGImage?
    let skyDay: CGImage?
    let skyDusk: CGImage?
    let skyNight: CGImage?
    let fogAlpha: CGImage?
}

private enum ProceduralImageFactory {
    static func generateAll() -> GeneratedImagePack {
        let asphalt = makeAsphaltMaps(size: 256)
        let sidewalk = makeSidewalkMaps(size: 256)
        let brick = makeBrickMaps(size: 256)
        let glass = makeGlassTowerMaps(size: 256)
        let industrial = makeIndustrialMap(size: 256)
        let container = makeContainerMap(size: 256)
        let water = makeWaterMap(size: 256)
        let terrain = makeTerrainMap(size: 256)

        return GeneratedImagePack(
            asphaltAlbedo: asphalt.albedo,
            asphaltRoughDry: asphalt.roughDry,
            asphaltRoughWet: asphalt.roughWet,
            sidewalkAlbedo: sidewalk.albedo,
            sidewalkRough: sidewalk.rough,
            brickAlbedo: brick.albedo,
            brickEmissive: brick.emissive,
            glassAlbedo: glass.albedo,
            glassEmissive: glass.emissive,
            glassRough: glass.rough,
            industrialAlbedo: industrial,
            containerAlbedo: container,
            waterAlbedo: water,
            terrainAlbedo: terrain,
            skyDay: makeSkyGradient(
                zenith: (0.24, 0.45, 0.72),
                mid: (0.56, 0.69, 0.82),
                horizon: (0.78, 0.82, 0.84)
            ),
            skyDusk: makeSkyGradient(
                zenith: (0.12, 0.14, 0.28),
                mid: (0.48, 0.27, 0.25),
                horizon: (0.94, 0.56, 0.26)
            ),
            skyNight: makeSkyGradient(
                zenith: (0.02, 0.03, 0.07),
                mid: (0.05, 0.07, 0.13),
                horizon: (0.14, 0.15, 0.19)
            ),
            fogAlpha: makeVerticalFogAlpha(size: 128)
        )
    }

    private static func makeContext(width: Int, height: Int, grayscale: Bool = false) -> CGContext? {
        let colorSpace = grayscale ? CGColorSpaceCreateDeviceGray() : CGColorSpaceCreateDeviceRGB()
        let bitmapInfo: UInt32 = grayscale
            ? CGImageAlphaInfo.none.rawValue
            : CGImageAlphaInfo.premultipliedLast.rawValue
        return CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        )
    }

    private static func makeAsphaltMaps(size: Int) -> (albedo: CGImage?, roughDry: CGImage?, roughWet: CGImage?) {
        guard let ctx = makeContext(width: size, height: size),
              let rDry = makeContext(width: size, height: size, grayscale: true),
              let rWet = makeContext(width: size, height: size, grayscale: true) else {
            return (nil, nil, nil)
        }

        let rect = CGRect(x: 0, y: 0, width: size, height: size)
        ctx.setFillColor(red: 0.19, green: 0.20, blue: 0.21, alpha: 1.0)
        ctx.fill(rect)
        rDry.setFillColor(gray: 0.82, alpha: 1.0)
        rDry.fill(rect)
        rWet.setFillColor(gray: 0.34, alpha: 1.0)
        rWet.fill(rect)

        var rng = SeededGenerator(seed: 1001)

        // Tire wear tracks
        for laneX in [0.22, 0.38, 0.62, 0.78] {
            let x = CGFloat(laneX) * CGFloat(size)
            ctx.setFillColor(red: 0.14, green: 0.15, blue: 0.16, alpha: 0.32)
            ctx.fill(CGRect(x: x - 10, y: 0, width: 20, height: CGFloat(size)))
            rWet.setFillColor(gray: 0.11, alpha: 0.65)
            rWet.fill(CGRect(x: x - 12, y: 0, width: 24, height: CGFloat(size)))
        }

        // Wet puddles (low roughness patches)
        for _ in 0..<18 {
            let px = CGFloat(rng.nextFloat()) * CGFloat(size)
            let py = CGFloat(rng.nextFloat()) * CGFloat(size)
            let rw = CGFloat(rng.nextFloat(in: 16...52))
            let rh = CGFloat(rng.nextFloat(in: 12...38))
            rWet.setFillColor(gray: 0.06, alpha: 0.75)
            rWet.fillEllipse(in: CGRect(x: px - rw * 0.5, y: py - rh * 0.5, width: rw, height: rh))
            ctx.setFillColor(red: 0.13, green: 0.14, blue: 0.15, alpha: 0.22)
            ctx.fillEllipse(in: CGRect(x: px - rw * 0.5, y: py - rh * 0.5, width: rw, height: rh))
        }

        // Mineral aggregate grit speckles
        for _ in 0..<1400 {
            let x = CGFloat(rng.nextFloat()) * CGFloat(size)
            let y = CGFloat(rng.nextFloat()) * CGFloat(size)
            let d = CGFloat(rng.nextFloat(in: 1.0...2.4))
            let shade = CGFloat(rng.nextFloat(in: 0.10...0.34))
            ctx.setFillColor(red: shade, green: shade, blue: shade + 0.01, alpha: 0.65)
            ctx.fill(CGRect(x: x, y: y, width: d, height: d))
            let rShade = CGFloat(rng.nextFloat(in: 0.65...0.95))
            rDry.setFillColor(gray: rShade, alpha: 0.4)
            rDry.fill(CGRect(x: x, y: y, width: d, height: d))
        }

        // Weathered tar-sealed cracks
        ctx.setStrokeColor(red: 0.07, green: 0.07, blue: 0.08, alpha: 0.85)
        ctx.setLineWidth(1.6)
        rDry.setStrokeColor(gray: 0.45, alpha: 0.8)
        rDry.setLineWidth(2.0)
        for _ in 0..<14 {
            var cx = CGFloat(rng.nextFloat()) * CGFloat(size)
            var cy = CGFloat(rng.nextFloat()) * CGFloat(size)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: cx, y: cy))
            rDry.beginPath()
            rDry.move(to: CGPoint(x: cx, y: cy))
            for _ in 0..<8 {
                cx += CGFloat(rng.nextFloat(in: -28...28))
                cy += CGFloat(rng.nextFloat(in: -28...28))
                ctx.addLine(to: CGPoint(x: cx, y: cy))
                rDry.addLine(to: CGPoint(x: cx, y: cy))
            }
            ctx.strokePath()
            rDry.strokePath()
        }

        return (ctx.makeImage(), rDry.makeImage(), rWet.makeImage())
    }

    private static func makeSidewalkMaps(size: Int) -> (albedo: CGImage?, rough: CGImage?) {
        guard let ctx = makeContext(width: size, height: size),
              let rCtx = makeContext(width: size, height: size, grayscale: true) else {
            return (nil, nil)
        }

        let rect = CGRect(x: 0, y: 0, width: size, height: size)
        ctx.setFillColor(red: 0.52, green: 0.51, blue: 0.48, alpha: 1.0)
        ctx.fill(rect)
        rCtx.setFillColor(gray: 0.84, alpha: 1.0)
        rCtx.fill(rect)

        var rng = SeededGenerator(seed: 2002)
        let tiles = 4
        let step = CGFloat(size) / CGFloat(tiles)

        for tx in 0..<tiles {
            for ty in 0..<tiles {
                let v = CGFloat(rng.nextFloat(in: 0.46...0.56))
                let tileRect = CGRect(x: CGFloat(tx) * step + 2, y: CGFloat(ty) * step + 2, width: step - 4, height: step - 4)
                ctx.setFillColor(red: v, green: v - 0.01, blue: v - 0.03, alpha: 1.0)
                ctx.fill(tileRect)
            }
        }

        // Joint grooves
        ctx.setStrokeColor(red: 0.25, green: 0.25, blue: 0.24, alpha: 0.9)
        ctx.setLineWidth(3.0)
        rCtx.setStrokeColor(gray: 0.98, alpha: 1.0)
        rCtx.setLineWidth(3.0)
        for i in 0...tiles {
            let p = CGFloat(i) * step
            ctx.move(to: CGPoint(x: p, y: 0))
            ctx.addLine(to: CGPoint(x: p, y: CGFloat(size)))
            ctx.move(to: CGPoint(x: 0, y: p))
            ctx.addLine(to: CGPoint(x: CGFloat(size), y: p))
            rCtx.move(to: CGPoint(x: p, y: 0))
            rCtx.addLine(to: CGPoint(x: p, y: CGFloat(size)))
            rCtx.move(to: CGPoint(x: 0, y: p))
            rCtx.addLine(to: CGPoint(x: CGFloat(size), y: p))
        }
        ctx.strokePath()
        rCtx.strokePath()

        // Weathering grit
        for _ in 0..<800 {
            let x = CGFloat(rng.nextFloat()) * CGFloat(size)
            let y = CGFloat(rng.nextFloat()) * CGFloat(size)
            let shade = CGFloat(rng.nextFloat(in: 0.34...0.62))
            ctx.setFillColor(red: shade, green: shade, blue: shade - 0.02, alpha: 0.35)
            ctx.fill(CGRect(x: x, y: y, width: 1.5, height: 1.5))
        }

        return (ctx.makeImage(), rCtx.makeImage())
    }

    private static func makeBrickMaps(size: Int) -> (albedo: CGImage?, emissive: CGImage?) {
        guard let ctx = makeContext(width: size, height: size),
              let eCtx = makeContext(width: size, height: size) else {
            return (nil, nil)
        }

        let rect = CGRect(x: 0, y: 0, width: size, height: size)
        ctx.setFillColor(red: 0.26, green: 0.23, blue: 0.21, alpha: 1.0) // Mortar
        ctx.fill(rect)
        eCtx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1.0)
        eCtx.fill(rect)

        var rng = SeededGenerator(seed: 3003)
        let rows = 24
        let cols = 12
        let bh = CGFloat(size) / CGFloat(rows)
        let bw = CGFloat(size) / CGFloat(cols)

        // Running-bond weathered brownstone / red brick
        for r in 0..<rows {
            let xOffset: CGFloat = (r % 2 == 0) ? 0 : bw * 0.5
            for c in -1...cols {
                let red = CGFloat(rng.nextFloat(in: 0.34...0.52))
                let green = CGFloat(rng.nextFloat(in: 0.16...0.24))
                let blue = CGFloat(rng.nextFloat(in: 0.12...0.18))
                ctx.setFillColor(red: red, green: green, blue: blue, alpha: 1.0)
                ctx.fill(CGRect(x: CGFloat(c) * bw + xOffset + 1.0, y: CGFloat(r) * bh + 1.0, width: bw - 2.0, height: bh - 2.0))
            }
        }

        // Recessed apartment windows with stone lintels + warm lit night panes
        let winCols = 4
        let winRows = 4
        let cellW = CGFloat(size) / CGFloat(winCols)
        let cellH = CGFloat(size) / CGFloat(winRows)
        for wy in 0..<winRows {
            for wx in 0..<winCols {
                let x = CGFloat(wx) * cellW + cellW * 0.22
                let y = CGFloat(wy) * cellH + cellH * 0.18
                let w = cellW * 0.56
                let h = cellH * 0.62

                // Stone sill & lintel
                ctx.setFillColor(red: 0.50, green: 0.47, blue: 0.42, alpha: 1.0)
                ctx.fill(CGRect(x: x - 3, y: y - 4, width: w + 6, height: 4))
                ctx.fill(CGRect(x: x - 3, y: y + h - 1, width: w + 6, height: 5))

                // Dark frame
                ctx.setFillColor(red: 0.12, green: 0.11, blue: 0.11, alpha: 1.0)
                ctx.fill(CGRect(x: x, y: y, width: w, height: h))

                let isLit = rng.nextFloat() < 0.44
                let paneRect = CGRect(x: x + 3, y: y + 3, width: w - 6, height: h - 6)
                if isLit {
                    let warmth = CGFloat(rng.nextFloat(in: 0.72...0.96))
                    ctx.setFillColor(red: warmth, green: warmth * 0.72, blue: warmth * 0.38, alpha: 1.0)
                    ctx.fill(paneRect)
                    eCtx.setFillColor(red: warmth, green: warmth * 0.68, blue: warmth * 0.30, alpha: 1.0)
                    eCtx.fill(paneRect)
                } else {
                    ctx.setFillColor(red: 0.08, green: 0.11, blue: 0.15, alpha: 1.0)
                    ctx.fill(paneRect)
                }

                // Mullion crossbars
                ctx.setFillColor(red: 0.12, green: 0.11, blue: 0.11, alpha: 1.0)
                ctx.fill(CGRect(x: x + w * 0.5 - 1.0, y: y, width: 2, height: h))
                ctx.fill(CGRect(x: x, y: y + h * 0.52 - 1.0, width: w, height: 2))
                eCtx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1.0)
                eCtx.fill(CGRect(x: x + w * 0.5 - 1.0, y: y, width: 2, height: h))
                eCtx.fill(CGRect(x: x, y: y + h * 0.52 - 1.0, width: w, height: 2))
            }
        }

        return (ctx.makeImage(), eCtx.makeImage())
    }

    private static func makeGlassTowerMaps(size: Int) -> (albedo: CGImage?, emissive: CGImage?, rough: CGImage?) {
        guard let ctx = makeContext(width: size, height: size),
              let eCtx = makeContext(width: size, height: size),
              let rCtx = makeContext(width: size, height: size, grayscale: true) else {
            return (nil, nil, nil)
        }

        let rect = CGRect(x: 0, y: 0, width: size, height: size)
        ctx.setFillColor(red: 0.14, green: 0.17, blue: 0.20, alpha: 1.0)
        ctx.fill(rect)
        eCtx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1.0)
        eCtx.fill(rect)
        rCtx.setFillColor(gray: 0.68, alpha: 1.0) // Mullion frame roughness
        rCtx.fill(rect)

        var rng = SeededGenerator(seed: 4004)
        let cols = 8
        let rows = 8
        let cw = CGFloat(size) / CGFloat(cols)
        let ch = CGFloat(size) / CGFloat(rows)

        for r in 0..<rows {
            // Spandrel structural floor band
            ctx.setFillColor(red: 0.11, green: 0.14, blue: 0.18, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: CGFloat(r) * ch, width: CGFloat(size), height: ch * 0.24))

            let floorLitBias = rng.nextFloat() < 0.55 ? Float(0.62) : Float(0.18)
            for c in 0..<cols {
                let pane = CGRect(
                    x: CGFloat(c) * cw + 2,
                    y: CGFloat(r) * ch + ch * 0.26,
                    width: cw - 4,
                    height: ch * 0.70
                )
                let skyTint = CGFloat(rng.nextFloat(in: 0.16...0.30))
                ctx.setFillColor(red: skyTint * 0.72, green: skyTint * 0.94, blue: skyTint * 1.18, alpha: 1.0)
                ctx.fill(pane)
                rCtx.setFillColor(gray: 0.12, alpha: 1.0)
                rCtx.fill(pane)

                if rng.nextFloat() < floorLitBias {
                    let warmOffice = rng.nextFloat() < 0.65
                    let lum = CGFloat(rng.nextFloat(in: 0.55...0.95))
                    if warmOffice {
                        eCtx.setFillColor(red: lum, green: lum * 0.78, blue: lum * 0.44, alpha: 1.0)
                    } else {
                        eCtx.setFillColor(red: lum * 0.72, green: lum * 0.86, blue: lum, alpha: 1.0)
                    }
                    eCtx.fill(pane.insetBy(dx: 1.5, dy: 1.5))
                }
            }
        }

        return (ctx.makeImage(), eCtx.makeImage(), rCtx.makeImage())
    }

    private static func makeIndustrialMap(size: Int) -> CGImage? {
        guard let ctx = makeContext(width: size, height: size) else { return nil }
        ctx.setFillColor(red: 0.34, green: 0.35, blue: 0.36, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))

        var rng = SeededGenerator(seed: 5005)
        // Vertical corrugated panels
        let ribWidth: CGFloat = 6
        var x: CGFloat = 0
        while x < CGFloat(size) {
            ctx.setFillColor(red: 0.27, green: 0.28, blue: 0.29, alpha: 0.8)
            ctx.fill(CGRect(x: x, y: 0, width: ribWidth * 0.45, height: CGFloat(size)))
            ctx.setFillColor(red: 0.42, green: 0.43, blue: 0.44, alpha: 0.45)
            ctx.fill(CGRect(x: x + ribWidth * 0.45, y: 0, width: ribWidth * 0.35, height: CGFloat(size)))
            x += ribWidth
        }

        // Rust streaks & grime
        for _ in 0..<18 {
            let rx = CGFloat(rng.nextFloat()) * CGFloat(size)
            let ry = CGFloat(rng.nextFloat()) * CGFloat(size)
            let rw = CGFloat(rng.nextFloat(in: 4...16))
            let rh = CGFloat(rng.nextFloat(in: 20...90))
            ctx.setFillColor(red: 0.38, green: 0.20, blue: 0.11, alpha: 0.26)
            ctx.fill(CGRect(x: rx, y: ry, width: rw, height: rh))
        }

        // Lower concrete plinth + clerestory factory windows
        ctx.setFillColor(red: 0.44, green: 0.43, blue: 0.41, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: CGFloat(size), height: CGFloat(size) * 0.22))
        ctx.setFillColor(red: 0.14, green: 0.17, blue: 0.19, alpha: 1.0)
        let winStep = CGFloat(size) / 6.0
        for i in 0..<6 {
            ctx.fill(CGRect(x: CGFloat(i) * winStep + winStep * 0.16, y: CGFloat(size) * 0.68, width: winStep * 0.68, height: CGFloat(size) * 0.08))
        }
        return ctx.makeImage()
    }

    private static func makeContainerMap(size: Int) -> CGImage? {
        guard let ctx = makeContext(width: size, height: size) else { return nil }
        ctx.setFillColor(red: 0.85, green: 0.85, blue: 0.85, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))

        // Crisp vertical shipping container corrugation ribs
        let step: CGFloat = 10
        var x: CGFloat = 0
        while x < CGFloat(size) {
            ctx.setFillColor(red: 0.62, green: 0.62, blue: 0.62, alpha: 1.0)
            ctx.fill(CGRect(x: x, y: 0, width: 4, height: CGFloat(size)))
            ctx.setFillColor(red: 0.96, green: 0.96, blue: 0.96, alpha: 1.0)
            ctx.fill(CGRect(x: x + 4, y: 0, width: 3, height: CGFloat(size)))
            x += step
        }
        // Top/bottom steel frame rails
        ctx.setFillColor(red: 0.55, green: 0.55, blue: 0.55, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: CGFloat(size), height: 14))
        ctx.fill(CGRect(x: 0, y: CGFloat(size) - 14, width: CGFloat(size), height: 14))
        return ctx.makeImage()
    }

    private static func makeWaterMap(size: Int) -> CGImage? {
        guard let ctx = makeContext(width: size, height: size) else { return nil }
        ctx.setFillColor(red: 0.04, green: 0.11, blue: 0.15, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))

        var rng = SeededGenerator(seed: 6006)
        for _ in 0..<180 {
            let x = CGFloat(rng.nextFloat()) * CGFloat(size)
            let y = CGFloat(rng.nextFloat()) * CGFloat(size)
            let w = CGFloat(rng.nextFloat(in: 14...48))
            let h = CGFloat(rng.nextFloat(in: 2...5))
            let b = CGFloat(rng.nextFloat(in: 0.14...0.24))
            ctx.setFillColor(red: 0.05, green: b * 0.85, blue: b, alpha: 0.45)
            ctx.fillEllipse(in: CGRect(x: x, y: y, width: w, height: h))
        }
        return ctx.makeImage()
    }

    private static func makeTerrainMap(size: Int) -> CGImage? {
        guard let ctx = makeContext(width: size, height: size) else { return nil }
        ctx.setFillColor(red: 0.24, green: 0.29, blue: 0.21, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))

        var rng = SeededGenerator(seed: 7007)
        for _ in 0..<700 {
            let x = CGFloat(rng.nextFloat()) * CGFloat(size)
            let y = CGFloat(rng.nextFloat()) * CGFloat(size)
            let d = CGFloat(rng.nextFloat(in: 2...7))
            let g = CGFloat(rng.nextFloat(in: 0.20...0.36))
            ctx.setFillColor(red: g * 0.86, green: g, blue: g * 0.72, alpha: 0.5)
            ctx.fill(CGRect(x: x, y: y, width: d, height: d))
        }
        return ctx.makeImage()
    }

    private static func makeSkyGradient(
        zenith: (CGFloat, CGFloat, CGFloat),
        mid: (CGFloat, CGFloat, CGFloat),
        horizon: (CGFloat, CGFloat, CGFloat)
    ) -> CGImage? {
        let w = 32
        let h = 256
        guard let ctx = makeContext(width: w, height: h) else { return nil }
        let colors = [
            CGColor(red: horizon.0, green: horizon.1, blue: horizon.2, alpha: 1.0),
            CGColor(red: mid.0, green: mid.1, blue: mid.2, alpha: 1.0),
            CGColor(red: zenith.0, green: zenith.1, blue: zenith.2, alpha: 1.0)
        ] as CFArray
        let locations: [CGFloat] = [0.0, 0.36, 1.0]
        guard let gradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: colors,
            locations: locations
        ) else { return nil }
        ctx.drawLinearGradient(
            gradient,
            start: CGPoint(x: 0, y: 0),
            end: CGPoint(x: 0, y: CGFloat(h)),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
        return ctx.makeImage()
    }

    private static func makeVerticalFogAlpha(size: Int) -> CGImage? {
        guard let ctx = makeContext(width: 16, height: size, grayscale: true) else { return nil }
        let colors = [
            CGColor(gray: 0.72, alpha: 1.0),
            CGColor(gray: 0.28, alpha: 1.0),
            CGColor(gray: 0.0, alpha: 1.0)
        ] as CFArray
        let locations: [CGFloat] = [0.0, 0.42, 1.0]
        guard let gradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceGray(),
            colors: colors,
            locations: locations
        ) else { return nil }
        ctx.drawLinearGradient(
            gradient,
            start: CGPoint(x: 0, y: 0),
            end: CGPoint(x: 0, y: CGFloat(size)),
            options: []
        )
        return ctx.makeImage()
    }
}

// MARK: - Dynamic Atmosphere, Lighting, Sky Dome, Distance Fog & Rain

@MainActor
final class AtmosphereController {
    let rootEntity = Entity()

    private let sunLightEntity = Entity()
    private let fillLightEntity = Entity()
    private let nightBounceLightEntity = Entity()
    private var skyDomeEntity: ModelEntity?
    private var fogRingEntity: ModelEntity?
    private var rainShellA: ModelEntity?
    private var rainShellB: ModelEntity?

    private var isSetUp: Bool = false
    private var rainPhase: Float = 0
    private var currentWeather: WeatherMode = .dusk

    init() {
        // Keep init() completely free of RealityKit MeshResource / GPU allocations until RealityView mounts.
        rootEntity.name = "AtmosphereRoot"
    }

    /// Allocates lighting, sky dome, distance fog veil, and rain streak meshes once RealityView's Metal device is active.
    func setupIfNeeded() {
        guard !isSetUp else { return }
        isSetUp = true

        // Directional Sun / Moon with player-tracking shadow frustum
        sunLightEntity.name = "SunDirectionalLight"
        sunLightEntity.components.set(DirectionalLightComponent(color: .white, intensity: 16000))
        sunLightEntity.components.set(DirectionalLightComponent.Shadow(maximumDistance: 140, depthBias: 2.0))
        rootEntity.addChild(sunLightEntity)

        // Hemisphere sky fill light (no shadow)
        fillLightEntity.name = "SkyFillLight"
        fillLightEntity.components.set(DirectionalLightComponent(color: .init(red: 0.62, green: 0.72, blue: 0.88, alpha: 1.0), intensity: 4200))
        rootEntity.addChild(fillLightEntity)

        // Moody warm street-bounce point light that travels with player at night
        nightBounceLightEntity.name = "NightAmbientBounce"
        nightBounceLightEntity.components.set(PointLightComponent(
            color: UIColor(red: 0.96, green: 0.78, blue: 0.56, alpha: 1.0),
            intensity: 0,
            attenuationRadius: 42
        ))
        rootEntity.addChild(nightBounceLightEntity)

        // Sky dome hemisphere (inward-facing triangles)
        let skyMesh = AtmosphereController.buildInwardDomeMesh(radius: 1350, rings: 12, segments: 28)
        let sky = ModelEntity(mesh: skyMesh, materials: [UnlitMaterial(color: UIColor(red: 0.58, green: 0.34, blue: 0.25, alpha: 1.0))])
        sky.name = "SkyDome"
        rootEntity.addChild(sky)
        skyDomeEntity = sky

        // Distance atmospheric fog cylinder around active chunk horizon
        let fogMesh = AtmosphereController.buildFogCylinderMesh(radius: 560, height: 220, segments: 32)
        let fog = ModelEntity(mesh: fogMesh, materials: [UnlitMaterial(color: .gray)])
        fog.name = "DistanceFogVeil"
        rootEntity.addChild(fog)
        fogRingEntity = fog

        // Dual scrolling rain streak meshes (zero per-frame allocations)
        let rainMesh = AtmosphereController.buildRainStreaksMesh(count: 180, radius: 34, height: 26)
        var rainMat = UnlitMaterial(color: UIColor(red: 0.72, green: 0.80, blue: 0.90, alpha: 1.0))
        rainMat.blending = .transparent(opacity: .init(floatLiteral: 0.34))
        rainMat.faceCulling = .none

        let rA = ModelEntity(mesh: rainMesh, materials: [rainMat])
        let rB = ModelEntity(mesh: rainMesh, materials: [rainMat])
        rA.isEnabled = false
        rB.isEnabled = false
        rootEntity.addChild(rA)
        rootEntity.addChild(rB)
        rainShellA = rA
        rainShellB = rB
    }

    func apply(weather: WeatherMode, materials: MaterialCatalog) {
        currentWeather = weather
        guard isSetUp else { return }

        switch weather {
        case .day:
            sunLightEntity.components.set(DirectionalLightComponent(
                color: UIColor(red: 1.0, green: 0.97, blue: 0.91, alpha: 1.0),
                intensity: 26000
            ))
            sunLightEntity.components.set(DirectionalLightComponent.Shadow(maximumDistance: 150, depthBias: 1.8))
            sunLightEntity.orientation = simd_quatf(angle: -0.82, axis: [1, 0, 0]) * simd_quatf(angle: 0.55, axis: [0, 1, 0])

            fillLightEntity.components.set(DirectionalLightComponent(
                color: UIColor(red: 0.65, green: 0.78, blue: 0.96, alpha: 1.0),
                intensity: 7500
            ))
            fillLightEntity.orientation = simd_quatf(angle: -1.1, axis: [1, 0, 0]) * simd_quatf(angle: -2.2, axis: [0, 1, 0])

            nightBounceLightEntity.components.set(PointLightComponent(color: .white, intensity: 0, attenuationRadius: 30))

            applyFogMaterial(color: UIColor(red: 0.72, green: 0.77, blue: 0.82, alpha: 1.0), opacityScale: 0.55, alphaTex: materials.fogAlphaTexture)

        case .dusk:
            sunLightEntity.components.set(DirectionalLightComponent(
                color: UIColor(red: 1.0, green: 0.62, blue: 0.34, alpha: 1.0),
                intensity: 19500
            ))
            sunLightEntity.components.set(DirectionalLightComponent.Shadow(maximumDistance: 150, depthBias: 2.0))
            sunLightEntity.orientation = simd_quatf(angle: -0.34, axis: [1, 0, 0]) * simd_quatf(angle: 0.95, axis: [0, 1, 0])

            fillLightEntity.components.set(DirectionalLightComponent(
                color: UIColor(red: 0.42, green: 0.46, blue: 0.68, alpha: 1.0),
                intensity: 5400
            ))
            fillLightEntity.orientation = simd_quatf(angle: -0.95, axis: [1, 0, 0]) * simd_quatf(angle: -2.0, axis: [0, 1, 0])

            nightBounceLightEntity.components.set(PointLightComponent(
                color: UIColor(red: 1.0, green: 0.72, blue: 0.42, alpha: 1.0),
                intensity: 2800,
                attenuationRadius: 46
            ))

            applyFogMaterial(color: UIColor(red: 0.76, green: 0.46, blue: 0.30, alpha: 1.0), opacityScale: 0.62, alphaTex: materials.fogAlphaTexture)

        case .rainyNight:
            sunLightEntity.components.set(DirectionalLightComponent(
                color: UIColor(red: 0.46, green: 0.58, blue: 0.82, alpha: 1.0),
                intensity: 6800
            ))
            sunLightEntity.components.set(DirectionalLightComponent.Shadow(maximumDistance: 115, depthBias: 2.2))
            sunLightEntity.orientation = simd_quatf(angle: -0.68, axis: [1, 0, 0]) * simd_quatf(angle: 0.40, axis: [0, 1, 0])

            fillLightEntity.components.set(DirectionalLightComponent(
                color: UIColor(red: 0.24, green: 0.30, blue: 0.44, alpha: 1.0),
                intensity: 3400
            ))
            fillLightEntity.orientation = simd_quatf(angle: -1.2, axis: [1, 0, 0]) * simd_quatf(angle: -1.8, axis: [0, 1, 0])

            nightBounceLightEntity.components.set(PointLightComponent(
                color: UIColor(red: 0.96, green: 0.76, blue: 0.48, alpha: 1.0),
                intensity: 9500,
                attenuationRadius: 58
            ))

            applyFogMaterial(color: UIColor(red: 0.09, green: 0.11, blue: 0.16, alpha: 1.0), opacityScale: 0.84, alphaTex: materials.fogAlphaTexture)
        }

        // Update sky dome texture
        var skyMat = UnlitMaterial()
        if let skyTex = materials.skyTextures[weather] {
            skyMat.color = .init(tint: .white, texture: .init(skyTex))
        } else {
            let fallback: UIColor = weather == .day
                ? UIColor(red: 0.52, green: 0.68, blue: 0.85, alpha: 1.0)
                : (weather == .dusk ? UIColor(red: 0.58, green: 0.34, blue: 0.25, alpha: 1.0) : UIColor(red: 0.05, green: 0.07, blue: 0.12, alpha: 1.0))
            skyMat.color = .init(tint: fallback)
        }
        skyMat.faceCulling = .none
        skyDomeEntity?.model?.materials = [skyMat]

        rainShellA?.isEnabled = weather.isRainy
        rainShellB?.isEnabled = weather.isRainy
    }

    private func applyFogMaterial(color: UIColor, opacityScale: Float, alphaTex: TextureResource?) {
        var fogMat = UnlitMaterial(color: color)
        if let tex = alphaTex {
            fogMat.blending = .transparent(opacity: .init(scale: opacityScale, texture: .init(tex)))
        } else {
            fogMat.blending = .transparent(opacity: .init(floatLiteral: opacityScale * 0.5))
        }
        fogMat.faceCulling = .none
        fogRingEntity?.model?.materials = [fogMat]
    }

    func update(playerPosition: SIMD3<Float>, dt: Float) {
        guard isSetUp else { return }

        // Keep shadow-casting sun anchored near the player for crisp shadows anywhere in the 10km city
        sunLightEntity.position = SIMD3<Float>(playerPosition.x, playerPosition.y + 80.0, playerPosition.z)
        nightBounceLightEntity.position = SIMD3<Float>(playerPosition.x, playerPosition.y + 8.5, playerPosition.z)

        // Keep sky dome and distance fog centered on player XZ
        skyDomeEntity?.position = SIMD3<Float>(playerPosition.x, -40.0, playerPosition.z)
        fogRingEntity?.position = SIMD3<Float>(playerPosition.x, max(-10.0, playerPosition.y - 24.0), playerPosition.z)

        // Animate dual-layer falling rain streaks
        if currentWeather.isRainy {
            let cycleHeight: Float = 26.0
            rainPhase = (rainPhase + dt * 28.0).truncatingRemainder(dividingBy: cycleHeight)
            let baseX = playerPosition.x
            let baseZ = playerPosition.z
            rainShellA?.position = SIMD3<Float>(baseX, playerPosition.y + cycleHeight * 0.5 - rainPhase, baseZ)
            rainShellB?.position = SIMD3<Float>(baseX, playerPosition.y + cycleHeight * 1.5 - rainPhase, baseZ)
        }
    }

    // MARK: - Procedural Atmosphere Meshes

    private static func buildInwardDomeMesh(radius: Float, rings: Int, segments: Int) -> MeshResource {
        var positions: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
        var uvs: [SIMD2<Float>] = []
        var indices: [UInt32] = []

        for r in 0...rings {
            let v = Float(r) / Float(rings)
            let phi = (v - 0.12) * Float.pi * 0.56 // Slightly below horizon up to zenith
            let cosPhi = cos(phi)
            let sinPhi = sin(phi)
            for s in 0...segments {
                let u = Float(s) / Float(segments)
                let theta = u * Float.pi * 2.0
                let dir = SIMD3<Float>(cos(theta) * cosPhi, sinPhi, sin(theta) * cosPhi)
                positions.append(dir * radius)
                normals.append(-dir)
                uvs.append(SIMD2<Float>(u, clampf(v, 0, 1)))
            }
        }

        let stride = UInt32(segments + 1)
        for r in 0..<rings {
            for s in 0..<segments {
                let a = UInt32(r) * stride + UInt32(s)
                let b = a + 1
                let c = a + stride
                let d = c + 1
                // Inward-facing winding
                indices.append(contentsOf: [a, b, c, b, d, c])
            }
        }

        var desc = MeshDescriptor(name: "SkyDomeMesh")
        desc.positions = MeshBuffers.Positions(positions)
        desc.normals = MeshBuffers.Normals(normals)
        desc.textureCoordinates = MeshBuffers.TextureCoordinates(uvs)
        desc.primitives = .triangles(indices)
        return (try? MeshResource.generate(from: [desc])) ?? MeshResource.generateSphere(radius: 100)
    }

    private static func buildFogCylinderMesh(radius: Float, height: Float, segments: Int) -> MeshResource {
        var positions: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
        var uvs: [SIMD2<Float>] = []
        var indices: [UInt32] = []

        for s in 0...segments {
            let u = Float(s) / Float(segments)
            let theta = u * Float.pi * 2.0
            let nx = cos(theta)
            let nz = sin(theta)
            positions.append(SIMD3<Float>(nx * radius, 0, nz * radius))
            normals.append(SIMD3<Float>(-nx, 0, -nz))
            uvs.append(SIMD2<Float>(u, 0))

            positions.append(SIMD3<Float>(nx * radius, height, nz * radius))
            normals.append(SIMD3<Float>(-nx, 0, -nz))
            uvs.append(SIMD2<Float>(u, 1))
        }

        for s in 0..<segments {
            let b0 = UInt32(s * 2)
            let t0 = b0 + 1
            let b1 = b0 + 2
            let t1 = b0 + 3
            indices.append(contentsOf: [b0, b1, t0, b1, t1, t0])
        }

        var desc = MeshDescriptor(name: "FogCylinderMesh")
        desc.positions = MeshBuffers.Positions(positions)
        desc.normals = MeshBuffers.Normals(normals)
        desc.textureCoordinates = MeshBuffers.TextureCoordinates(uvs)
        desc.primitives = .triangles(indices)
        return (try? MeshResource.generate(from: [desc])) ?? MeshResource.generateBox(size: 1)
    }

    private static func buildRainStreaksMesh(count: Int, radius: Float, height: Float) -> MeshResource {
        var positions: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
        var uvs: [SIMD2<Float>] = []
        var indices: [UInt32] = []

        var rng = SeededGenerator(seed: 9091)
        let streakW: Float = 0.026
        let streakH: Float = 1.45

        for _ in 0..<count {
            let angle = rng.nextFloat(in: 0...(Float.pi * 2))
            let dist = sqrt(rng.nextFloat()) * radius
            let cx = cos(angle) * dist
            let cz = sin(angle) * dist
            let cy = rng.nextFloat(in: 0...height)
            let windSkew: Float = 0.14

            let base = UInt32(positions.count)
            positions.append(SIMD3<Float>(cx - streakW, cy, cz))
            positions.append(SIMD3<Float>(cx + streakW, cy, cz))
            positions.append(SIMD3<Float>(cx + streakW + windSkew, cy + streakH, cz + windSkew * 0.5))
            positions.append(SIMD3<Float>(cx - streakW + windSkew, cy + streakH, cz + windSkew * 0.5))

            for _ in 0..<4 {
                normals.append(SIMD3<Float>(0, 0, 1))
            }
            uvs.append(contentsOf: [SIMD2<Float>(0, 0), SIMD2<Float>(1, 0), SIMD2<Float>(1, 1), SIMD2<Float>(0, 1)])
            indices.append(contentsOf: [base, base + 1, base + 2, base, base + 2, base + 3])
        }

        var desc = MeshDescriptor(name: "RainStreaksMesh")
        desc.positions = MeshBuffers.Positions(positions)
        desc.normals = MeshBuffers.Normals(normals)
        desc.textureCoordinates = MeshBuffers.TextureCoordinates(uvs)
        desc.primitives = .triangles(indices)
        return (try? MeshResource.generate(from: [desc])) ?? MeshResource.generateBox(size: 0.05)
    }
}
