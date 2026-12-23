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
            case .day: return 0.0
            case .dusk: return 0.78
            case .rainyNight: return 1.18
            }
        }()

        // 1. Weathered Cracked Asphalt (matte dark charcoal in day, slick reflective wet tarmac in Rainy Night)
        var asphalt = PhysicallyBasedMaterial()
        if let tex = asphaltAlbedo {
            let tint = isWet ? UIColor(white: 0.62, alpha: 1.0) : UIColor(white: 0.88, alpha: 1.0)
            asphalt.baseColor = .init(tint: tint, texture: .init(tex))
        } else {
            asphalt.baseColor = .init(tint: UIColor(white: isWet ? 0.10 : 0.16, alpha: 1.0))
        }
        if let rough = isWet ? asphaltRoughWet : asphaltRoughDry {
            asphalt.roughness = .init(scale: isWet ? 0.28 : 0.88, texture: .init(rough))
        } else {
            asphalt.roughness = .init(floatLiteral: isWet ? 0.14 : 0.86)
        }
        asphalt.metallic = .init(floatLiteral: isWet ? 0.10 : 0.0)
        asphalt.clearcoat = .init(floatLiteral: isWet ? 0.85 : 0.0)
        asphalt.clearcoatRoughness = .init(floatLiteral: 0.12)
        bucketMaterials[.asphalt] = asphalt

        // 2. Concrete Sidewalk Pavers
        var sidewalk = PhysicallyBasedMaterial()
        if let tex = sidewalkAlbedo {
            let tint = isWet ? UIColor(white: 0.72, alpha: 1.0) : UIColor.white
            sidewalk.baseColor = .init(tint: tint, texture: .init(tex))
        } else {
            sidewalk.baseColor = .init(tint: UIColor(white: 0.54, alpha: 1.0))
        }
        if let rough = sidewalkRough {
            sidewalk.roughness = .init(scale: isWet ? 0.42 : 0.90, texture: .init(rough))
        } else {
            sidewalk.roughness = .init(floatLiteral: isWet ? 0.34 : 0.86)
        }
        sidewalk.clearcoat = .init(floatLiteral: isWet ? 0.38 : 0.0)
        bucketMaterials[.sidewalk] = sidewalk

        // 3. White & Amber Lane Markings / Crosswalks
        var laneW = PhysicallyBasedMaterial()
        laneW.baseColor = .init(tint: UIColor(red: 0.90, green: 0.90, blue: 0.86, alpha: 1.0))
        laneW.roughness = .init(floatLiteral: isWet ? 0.26 : 0.68)
        if weather != .day {
            laneW.emissiveColor = .init(color: UIColor(white: 0.75, alpha: 1.0))
            laneW.emissiveIntensity = isWet ? 0.16 : 0.08
        }
        bucketMaterials[.laneWhite] = laneW

        var laneY = PhysicallyBasedMaterial()
        laneY.baseColor = .init(tint: UIColor(red: 0.92, green: 0.68, blue: 0.14, alpha: 1.0))
        laneY.roughness = .init(floatLiteral: isWet ? 0.26 : 0.68)
        if weather != .day {
            laneY.emissiveColor = .init(color: UIColor(red: 0.88, green: 0.64, blue: 0.12, alpha: 1.0))
            laneY.emissiveIntensity = isWet ? 0.22 : 0.10
        }
        bucketMaterials[.laneYellow] = laneY

        // 4. Concrete Structural (Bridge Decks, Piers, Seawalls, Retaining Walls, Curbs, Stoops)
        var concrete = PhysicallyBasedMaterial()
        if let tex = sidewalkAlbedo {
            concrete.baseColor = .init(tint: UIColor(red: 0.56, green: 0.56, blue: 0.54, alpha: 1.0), texture: .init(tex))
        } else {
            concrete.baseColor = .init(tint: UIColor(white: 0.40, alpha: 1.0))
        }
        concrete.roughness = .init(floatLiteral: isWet ? 0.48 : 0.88)
        bucketMaterials[.concreteStructure] = concrete

        // 5. Steel Truss (Bridges, Cranes, Poles, Guardrails, Fire Escapes, Storefront Awnings)
        var steel = PhysicallyBasedMaterial()
        steel.baseColor = .init(tint: UIColor(red: 0.19, green: 0.22, blue: 0.25, alpha: 1.0))
        steel.metallic = .init(floatLiteral: 0.76)
        steel.roughness = .init(floatLiteral: isWet ? 0.28 : 0.46)
        bucketMaterials[.steelTruss] = steel

        // 6. Downtown Glass Skyscraper Curtain Wall (Texture-ONLY emissive mask so mullions stay dark at night!)
        var glass = PhysicallyBasedMaterial()
        if let tex = glassAlbedo {
            glass.baseColor = .init(tint: .white, texture: .init(tex))
        } else {
            glass.baseColor = .init(tint: UIColor(red: 0.13, green: 0.18, blue: 0.24, alpha: 1.0))
        }
        if let rough = glassRough {
            glass.roughness = .init(scale: 0.30, texture: .init(rough))
        } else {
            glass.roughness = .init(floatLiteral: 0.20)
        }
        glass.metallic = .init(floatLiteral: 0.42)
        if let em = glassEmissive, nightWindowGlow > 0.01 {
            glass.emissiveColor = .init(texture: .init(em))
            glass.emissiveIntensity = nightWindowGlow
        }
        bucketMaterials[.downtownGlass] = glass

        // 7. Brownstone / Red Brick Mafia Facades (Texture-ONLY emissive mask so brick walls never turn white!)
        var brick = PhysicallyBasedMaterial()
        if let tex = brickAlbedo {
            brick.baseColor = .init(tint: .white, texture: .init(tex))
        } else {
            brick.baseColor = .init(tint: UIColor(red: 0.40, green: 0.20, blue: 0.15, alpha: 1.0))
        }
        brick.roughness = .init(floatLiteral: isWet ? 0.56 : 0.88)
        if let em = brickEmissive, nightWindowGlow > 0.01 {
            brick.emissiveColor = .init(texture: .init(em))
            brick.emissiveIntensity = nightWindowGlow * 0.90
        }
        bucketMaterials[.brownstoneBrick] = brick

        // 8. Industrial Corrugated Warehouses
        var industrial = PhysicallyBasedMaterial()
        if let tex = industrialAlbedo {
            industrial.baseColor = .init(tint: .white, texture: .init(tex))
        } else {
            industrial.baseColor = .init(tint: UIColor(red: 0.34, green: 0.35, blue: 0.36, alpha: 1.0))
        }
        industrial.metallic = .init(floatLiteral: 0.35)
        industrial.roughness = .init(floatLiteral: isWet ? 0.40 : 0.74)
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

        // 10. Terrain Ground (Gritty Urban Concrete Lots / Coastal Soil / Hillside Scrub)
        var terrain = PhysicallyBasedMaterial()
        if let tex = terrainAlbedo {
            terrain.baseColor = .init(tint: isWet ? UIColor(white: 0.68, alpha: 1.0) : .white, texture: .init(tex))
        } else {
            terrain.baseColor = .init(tint: UIColor(red: 0.25, green: 0.26, blue: 0.24, alpha: 1.0))
        }
        terrain.roughness = .init(floatLiteral: isWet ? 0.65 : 0.95)
        bucketMaterials[.terrainGround] = terrain

        // 11. Urban Tree Foliage
        var foliage = PhysicallyBasedMaterial()
        foliage.baseColor = .init(tint: UIColor(red: 0.14, green: 0.24, blue: 0.13, alpha: 1.0))
        foliage.roughness = .init(floatLiteral: 0.86)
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
        let asphalt = makeAsphaltMaps(size: 512)
        let sidewalk = makeSidewalkMaps(size: 256)
        let brick = makeBrickMaps(size: 512)
        let glass = makeGlassTowerMaps(size: 512)
        let industrial = makeIndustrialMap(size: 256)
        let container = makeContainerMap(size: 256)
        let water = makeWaterMap(size: 256)
        let terrain = makeTerrainMap(size: 512)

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
                zenith: (0.18, 0.38, 0.68),
                mid: (0.48, 0.64, 0.80),
                horizon: (0.76, 0.81, 0.85)
            ),
            skyDusk: makeSkyGradient(
                zenith: (0.09, 0.11, 0.24),
                mid: (0.42, 0.22, 0.22),
                horizon: (0.92, 0.50, 0.22)
            ),
            skyNight: makeSkyGradient(
                zenith: (0.015, 0.025, 0.055),
                mid: (0.04, 0.06, 0.11),
                horizon: (0.11, 0.13, 0.18)
            ),
            fogAlpha: makeVerticalFogAlpha(size: 128)
        )
    }

    private static func makeContext(width: Int, height: Int, grayscale: Bool = false) -> CGContext? {
        let colorSpace: CGColorSpace = grayscale
            ? CGColorSpaceCreateDeviceGray()
            : (CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB())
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
        ctx.setFillColor(red: 0.14, green: 0.145, blue: 0.155, alpha: 1.0)
        ctx.fill(rect)
        rDry.setFillColor(gray: 0.84, alpha: 1.0)
        rDry.fill(rect)
        rWet.setFillColor(gray: 0.30, alpha: 1.0)
        rWet.fill(rect)

        var rng = SeededGenerator(seed: 1001)

        // Tire wear tracks along lanes
        for laneX in [0.22, 0.38, 0.62, 0.78] {
            let x = CGFloat(laneX) * CGFloat(size)
            ctx.setFillColor(red: 0.10, green: 0.105, blue: 0.115, alpha: 0.38)
            ctx.fill(CGRect(x: x - 18, y: 0, width: 36, height: CGFloat(size)))
            rWet.setFillColor(gray: 0.10, alpha: 0.68)
            rWet.fill(CGRect(x: x - 20, y: 0, width: 40, height: CGFloat(size)))
        }

        // Wet puddles (low roughness patches)
        for _ in 0..<24 {
            let px = CGFloat(rng.nextFloat()) * CGFloat(size)
            let py = CGFloat(rng.nextFloat()) * CGFloat(size)
            let rw = CGFloat(rng.nextFloat(in: 24...82))
            let rh = CGFloat(rng.nextFloat(in: 18...60))
            rWet.setFillColor(gray: 0.05, alpha: 0.78)
            rWet.fillEllipse(in: CGRect(x: px - rw * 0.5, y: py - rh * 0.5, width: rw, height: rh))
            ctx.setFillColor(red: 0.09, green: 0.10, blue: 0.11, alpha: 0.25)
            ctx.fillEllipse(in: CGRect(x: px - rw * 0.5, y: py - rh * 0.5, width: rw, height: rh))
        }

        // Mineral aggregate grit speckles
        for _ in 0..<3200 {
            let x = CGFloat(rng.nextFloat()) * CGFloat(size)
            let y = CGFloat(rng.nextFloat()) * CGFloat(size)
            let d = CGFloat(rng.nextFloat(in: 1.0...2.6))
            let shade = CGFloat(rng.nextFloat(in: 0.08...0.26))
            ctx.setFillColor(red: shade, green: shade, blue: shade + 0.01, alpha: 0.65)
            ctx.fill(CGRect(x: x, y: y, width: d, height: d))
            let rShade = CGFloat(rng.nextFloat(in: 0.68...0.96))
            rDry.setFillColor(gray: rShade, alpha: 0.4)
            rDry.fill(CGRect(x: x, y: y, width: d, height: d))
        }

        // Weathered tar-sealed cracks
        ctx.setStrokeColor(red: 0.05, green: 0.05, blue: 0.06, alpha: 0.88)
        ctx.setLineWidth(2.0)
        rDry.setStrokeColor(gray: 0.42, alpha: 0.8)
        rDry.setLineWidth(2.4)
        for _ in 0..<18 {
            var cx = CGFloat(rng.nextFloat()) * CGFloat(size)
            var cy = CGFloat(rng.nextFloat()) * CGFloat(size)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: cx, y: cy))
            rDry.beginPath()
            rDry.move(to: CGPoint(x: cx, y: cy))
            for _ in 0..<9 {
                cx += CGFloat(rng.nextFloat(in: -44...44))
                cy += CGFloat(rng.nextFloat(in: -44...44))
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
        ctx.setFillColor(red: 0.48, green: 0.47, blue: 0.44, alpha: 1.0)
        ctx.fill(rect)
        rCtx.setFillColor(gray: 0.84, alpha: 1.0)
        rCtx.fill(rect)

        var rng = SeededGenerator(seed: 2002)
        let tiles = 4
        let step = CGFloat(size) / CGFloat(tiles)

        for tx in 0..<tiles {
            for ty in 0..<tiles {
                let v = CGFloat(rng.nextFloat(in: 0.42...0.53))
                let tileRect = CGRect(x: CGFloat(tx) * step + 2, y: CGFloat(ty) * step + 2, width: step - 4, height: step - 4)
                ctx.setFillColor(red: v, green: v - 0.01, blue: v - 0.03, alpha: 1.0)
                ctx.fill(tileRect)
            }
        }

        // Joint grooves
        ctx.setStrokeColor(red: 0.22, green: 0.22, blue: 0.21, alpha: 0.92)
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
            let shade = CGFloat(rng.nextFloat(in: 0.30...0.58))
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
        ctx.setFillColor(red: 0.20, green: 0.18, blue: 0.16, alpha: 1.0) // Dark weathered mortar
        ctx.fill(rect)
        eCtx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1.0)
        eCtx.fill(rect)

        var rng = SeededGenerator(seed: 3003)
        let rows = 36
        let cols = 18
        let bh = CGFloat(size) / CGFloat(rows)
        let bw = CGFloat(size) / CGFloat(cols)

        // Running-bond weathered NYC brownstone / dark red Mafia brick
        for r in 0..<rows {
            let xOffset: CGFloat = (r % 2 == 0) ? 0 : bw * 0.5
            for c in -1...cols {
                let red = CGFloat(rng.nextFloat(in: 0.28...0.44))
                let green = CGFloat(rng.nextFloat(in: 0.13...0.20))
                let blue = CGFloat(rng.nextFloat(in: 0.10...0.15))
                ctx.setFillColor(red: red, green: green, blue: blue, alpha: 1.0)
                ctx.fill(CGRect(x: CGFloat(c) * bw + xOffset + 1.0, y: CGFloat(r) * bh + 1.0, width: bw - 2.0, height: bh - 2.0))
            }
        }

        // Architectural horizontal stone floor string-courses & subtle grime bands
        let winCols = 4
        let winRows = 4
        let cellW = CGFloat(size) / CGFloat(winCols)
        let cellH = CGFloat(size) / CGFloat(winRows)
        for wy in 0..<winRows {
            let bandY = CGFloat(wy) * cellH
            ctx.setFillColor(red: 0.36, green: 0.33, blue: 0.29, alpha: 0.92)
            ctx.fill(CGRect(x: 0, y: bandY, width: CGFloat(size), height: 7))
            ctx.setFillColor(red: 0.08, green: 0.07, blue: 0.06, alpha: 0.36)
            ctx.fill(CGRect(x: 0, y: bandY + 7, width: CGFloat(size), height: 6))

            for wx in 0..<winCols {
                let x = CGFloat(wx) * cellW + cellW * 0.22
                let y = bandY + cellH * 0.19
                let w = cellW * 0.56
                let h = cellH * 0.62

                // Carved stone lintel & projecting sill
                ctx.setFillColor(red: 0.46, green: 0.43, blue: 0.38, alpha: 1.0)
                ctx.fill(CGRect(x: x - 6, y: y - 7, width: w + 12, height: 7))
                ctx.fill(CGRect(x: x - 5, y: y + h - 1, width: w + 10, height: 9))

                // Deep recessed dark wood window frame
                ctx.setFillColor(red: 0.09, green: 0.09, blue: 0.10, alpha: 1.0)
                ctx.fill(CGRect(x: x, y: y, width: w, height: h))

                // Subtle 32% warm amber lit apartment windows (rest dark reflective glass)
                let isLit = rng.nextFloat() < 0.32
                let paneRect = CGRect(x: x + 5, y: y + 5, width: w - 10, height: h - 10)
                if isLit {
                    let warmth = CGFloat(rng.nextFloat(in: 0.65...0.92))
                    ctx.setFillColor(red: warmth * 0.55, green: warmth * 0.42, blue: warmth * 0.24, alpha: 1.0)
                    ctx.fill(paneRect)
                    // Partial drawn blind at top of window for realism
                    ctx.setFillColor(red: 0.16, green: 0.14, blue: 0.12, alpha: 0.65)
                    ctx.fill(CGRect(x: paneRect.minX, y: paneRect.minY, width: paneRect.width, height: paneRect.height * 0.30))

                    eCtx.setFillColor(red: warmth * 0.92, green: warmth * 0.60, blue: warmth * 0.24, alpha: 1.0)
                    eCtx.fill(CGRect(x: paneRect.minX, y: paneRect.minY + paneRect.height * 0.26, width: paneRect.width, height: paneRect.height * 0.74))
                } else {
                    ctx.setFillColor(red: 0.07, green: 0.10, blue: 0.13, alpha: 1.0)
                    ctx.fill(paneRect)
                    // Subtle sky reflection diagonal streak
                    ctx.setFillColor(red: 0.16, green: 0.20, blue: 0.24, alpha: 0.40)
                    ctx.fill(CGRect(x: paneRect.minX + 4, y: paneRect.minY + 4, width: paneRect.width * 0.45, height: paneRect.height * 0.42))
                }

                // Double-hung sash mullion bars
                ctx.setFillColor(red: 0.08, green: 0.08, blue: 0.09, alpha: 1.0)
                ctx.fill(CGRect(x: x + w * 0.5 - 2.0, y: y, width: 4, height: h))
                ctx.fill(CGRect(x: x, y: y + h * 0.50 - 2.0, width: w, height: 4))
                eCtx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1.0)
                eCtx.fill(CGRect(x: x + w * 0.5 - 2.5, y: y, width: 5, height: h))
                eCtx.fill(CGRect(x: x, y: y + h * 0.50 - 2.5, width: w, height: 5))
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
        ctx.setFillColor(red: 0.10, green: 0.13, blue: 0.16, alpha: 1.0)
        ctx.fill(rect)
        eCtx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1.0)
        eCtx.fill(rect)
        rCtx.setFillColor(gray: 0.72, alpha: 1.0)
        rCtx.fill(rect)

        var rng = SeededGenerator(seed: 4004)
        let cols = 8
        let rows = 8
        let cw = CGFloat(size) / CGFloat(cols)
        let ch = CGFloat(size) / CGFloat(rows)

        for r in 0..<rows {
            // Heavy architectural spandrel beam + steel ledge
            ctx.setFillColor(red: 0.14, green: 0.17, blue: 0.21, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: CGFloat(r) * ch, width: CGFloat(size), height: ch * 0.26))
            ctx.setFillColor(red: 0.06, green: 0.08, blue: 0.10, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: CGFloat(r) * ch + ch * 0.26, width: CGFloat(size), height: 3))

            let floorLitBias = rng.nextFloat() < 0.45 ? Float(0.42) : Float(0.12)
            for c in 0..<cols {
                let pane = CGRect(
                    x: CGFloat(c) * cw + 4,
                    y: CGFloat(r) * ch + ch * 0.29,
                    width: cw - 8,
                    height: ch * 0.66
                )
                let skyTint = CGFloat(rng.nextFloat(in: 0.14...0.28))
                ctx.setFillColor(red: skyTint * 0.68, green: skyTint * 0.88, blue: skyTint * 1.12, alpha: 1.0)
                ctx.fill(pane)
                rCtx.setFillColor(gray: 0.10, alpha: 1.0)
                rCtx.fill(pane)

                if rng.nextFloat() < floorLitBias {
                    let warmOffice = rng.nextFloat() < 0.62
                    let lum = CGFloat(rng.nextFloat(in: 0.50...0.88))
                    let litInset = pane.insetBy(dx: 3.0, dy: 4.0)
                    if warmOffice {
                        eCtx.setFillColor(red: lum * 0.95, green: lum * 0.70, blue: lum * 0.34, alpha: 1.0)
                    } else {
                        eCtx.setFillColor(red: lum * 0.60, green: lum * 0.78, blue: lum * 0.96, alpha: 1.0)
                    }
                    eCtx.fill(litInset)
                }
            }
        }

        return (ctx.makeImage(), eCtx.makeImage(), rCtx.makeImage())
    }

    private static func makeIndustrialMap(size: Int) -> CGImage? {
        guard let ctx = makeContext(width: size, height: size) else { return nil }
        ctx.setFillColor(red: 0.30, green: 0.31, blue: 0.32, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))

        var rng = SeededGenerator(seed: 5005)
        let ribWidth: CGFloat = 6
        var x: CGFloat = 0
        while x < CGFloat(size) {
            ctx.setFillColor(red: 0.22, green: 0.23, blue: 0.24, alpha: 0.85)
            ctx.fill(CGRect(x: x, y: 0, width: ribWidth * 0.45, height: CGFloat(size)))
            ctx.setFillColor(red: 0.38, green: 0.39, blue: 0.40, alpha: 0.45)
            ctx.fill(CGRect(x: x + ribWidth * 0.45, y: 0, width: ribWidth * 0.35, height: CGFloat(size)))
            x += ribWidth
        }

        for _ in 0..<18 {
            let rx = CGFloat(rng.nextFloat()) * CGFloat(size)
            let ry = CGFloat(rng.nextFloat()) * CGFloat(size)
            let rw = CGFloat(rng.nextFloat(in: 4...16))
            let rh = CGFloat(rng.nextFloat(in: 20...90))
            ctx.setFillColor(red: 0.36, green: 0.18, blue: 0.10, alpha: 0.28)
            ctx.fill(CGRect(x: rx, y: ry, width: rw, height: rh))
        }

        ctx.setFillColor(red: 0.40, green: 0.39, blue: 0.37, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: CGFloat(size), height: CGFloat(size) * 0.22))
        ctx.setFillColor(red: 0.12, green: 0.15, blue: 0.18, alpha: 1.0)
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

        let step: CGFloat = 10
        var x: CGFloat = 0
        while x < CGFloat(size) {
            ctx.setFillColor(red: 0.62, green: 0.62, blue: 0.62, alpha: 1.0)
            ctx.fill(CGRect(x: x, y: 0, width: 4, height: CGFloat(size)))
            ctx.setFillColor(red: 0.96, green: 0.96, blue: 0.96, alpha: 1.0)
            ctx.fill(CGRect(x: x + 4, y: 0, width: 3, height: CGFloat(size)))
            x += step
        }
        ctx.setFillColor(red: 0.55, green: 0.55, blue: 0.55, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: CGFloat(size), height: 14))
        ctx.fill(CGRect(x: 0, y: CGFloat(size) - 14, width: CGFloat(size), height: 14))
        return ctx.makeImage()
    }

    private static func makeWaterMap(size: Int) -> CGImage? {
        guard let ctx = makeContext(width: size, height: size) else { return nil }
        ctx.setFillColor(red: 0.03, green: 0.10, blue: 0.15, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))

        var rng = SeededGenerator(seed: 6006)
        for _ in 0..<180 {
            let x = CGFloat(rng.nextFloat()) * CGFloat(size)
            let y = CGFloat(rng.nextFloat()) * CGFloat(size)
            let w = CGFloat(rng.nextFloat(in: 14...48))
            let h = CGFloat(rng.nextFloat(in: 2...5))
            let b = CGFloat(rng.nextFloat(in: 0.14...0.24))
            ctx.setFillColor(red: 0.04, green: b * 0.85, blue: b, alpha: 0.45)
            ctx.fillEllipse(in: CGRect(x: x, y: y, width: w, height: h))
        }
        return ctx.makeImage()
    }

    private static func makeTerrainMap(size: Int) -> CGImage? {
        guard let ctx = makeContext(width: size, height: size) else { return nil }
        // Seamless weathered Liberty City urban ground (no visible square checkerboard tiling)
        ctx.setFillColor(red: 0.22, green: 0.23, blue: 0.22, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))

        var rng = SeededGenerator(seed: 7007)
        // Soft organic tonal patches (wrapping smoothly without sharp geometric grid seams)
        for _ in 0..<260 {
            let x = CGFloat(rng.nextFloat()) * CGFloat(size)
            let y = CGFloat(rng.nextFloat()) * CGFloat(size)
            let r = CGFloat(rng.nextFloat(in: 18...64))
            let v = CGFloat(rng.nextFloat(in: 0.17...0.27))
            ctx.setFillColor(red: v * 0.96, green: v, blue: v * 0.92, alpha: 0.16)
            for ox in [-CGFloat(size), 0, CGFloat(size)] {
                for oy in [-CGFloat(size), 0, CGFloat(size)] {
                    let rect = CGRect(x: x + ox - r, y: y + oy - r, width: r * 2, height: r * 2)
                    if rect.intersects(CGRect(x: 0, y: 0, width: size, height: size)) {
                        ctx.fillEllipse(in: rect)
                    }
                }
            }
        }
        // Fine aggregate urban grit & subtle weathered texture
        for _ in 0..<2200 {
            let x = CGFloat(rng.nextFloat()) * CGFloat(size)
            let y = CGFloat(rng.nextFloat()) * CGFloat(size)
            let d = CGFloat(rng.nextFloat(in: 1.2...4.2))
            let v = CGFloat(rng.nextFloat(in: 0.14...0.30))
            ctx.setFillColor(red: v * 0.95, green: v, blue: v * 0.91, alpha: 0.35)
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

        // Directional Sun / Moon with player-tracking shadow frustum (95m keeps shadows crisp & GPU locked at 60 FPS)
        sunLightEntity.name = "SunDirectionalLight"
        sunLightEntity.components.set(DirectionalLightComponent(color: .white, intensity: 16000))
        sunLightEntity.components.set(DirectionalLightComponent.Shadow(maximumDistance: 95, depthBias: 1.8))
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
        let skyMesh = AtmosphereController.buildInwardDomeMesh(radius: 1350, rings: 12, segments: 24)
        let sky = ModelEntity(mesh: skyMesh, materials: [UnlitMaterial(color: UIColor(red: 0.58, green: 0.34, blue: 0.25, alpha: 1.0))])
        sky.name = "SkyDome"
        rootEntity.addChild(sky)
        skyDomeEntity = sky

        // Subtle atmospheric horizon fog cylinder pushed beyond active 3x3 chunk skyline
        let fogMesh = AtmosphereController.buildFogCylinderMesh(radius: 640, height: 190, segments: 28)
        let fog = ModelEntity(mesh: fogMesh, materials: [UnlitMaterial(color: .gray)])
        fog.name = "DistanceFogVeil"
        rootEntity.addChild(fog)
        fogRingEntity = fog

        // Dual scrolling rain streak meshes (zero per-frame allocations)
        let rainMesh = AtmosphereController.buildRainStreaksMesh(count: 140, radius: 32, height: 24)
        var rainMat = UnlitMaterial(color: UIColor(red: 0.72, green: 0.80, blue: 0.90, alpha: 1.0))
        rainMat.blending = .transparent(opacity: .init(floatLiteral: 0.30))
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
                intensity: 24000
            ))
            sunLightEntity.components.set(DirectionalLightComponent.Shadow(maximumDistance: 62, depthBias: 1.4))
            sunLightEntity.orientation = simd_quatf(angle: -0.82, axis: [1, 0, 0]) * simd_quatf(angle: 0.55, axis: [0, 1, 0])

            fillLightEntity.components.set(DirectionalLightComponent(
                color: UIColor(red: 0.65, green: 0.78, blue: 0.96, alpha: 1.0),
                intensity: 6800
            ))
            fillLightEntity.orientation = simd_quatf(angle: -1.1, axis: [1, 0, 0]) * simd_quatf(angle: -2.2, axis: [0, 1, 0])

            nightBounceLightEntity.components.set(PointLightComponent(color: .white, intensity: 0, attenuationRadius: 30))

            applyFogMaterial(color: UIColor(red: 0.70, green: 0.76, blue: 0.82, alpha: 1.0), opacityScale: 0.36, alphaTex: materials.fogAlphaTexture)

        case .dusk:
            sunLightEntity.components.set(DirectionalLightComponent(
                color: UIColor(red: 1.0, green: 0.62, blue: 0.34, alpha: 1.0),
                intensity: 18500
            ))
            sunLightEntity.components.set(DirectionalLightComponent.Shadow(maximumDistance: 62, depthBias: 1.5))
            sunLightEntity.orientation = simd_quatf(angle: -0.34, axis: [1, 0, 0]) * simd_quatf(angle: 0.95, axis: [0, 1, 0])

            fillLightEntity.components.set(DirectionalLightComponent(
                color: UIColor(red: 0.42, green: 0.46, blue: 0.68, alpha: 1.0),
                intensity: 5000
            ))
            fillLightEntity.orientation = simd_quatf(angle: -0.95, axis: [1, 0, 0]) * simd_quatf(angle: -2.0, axis: [0, 1, 0])

            nightBounceLightEntity.components.set(PointLightComponent(
                color: UIColor(red: 1.0, green: 0.72, blue: 0.42, alpha: 1.0),
                intensity: 2600,
                attenuationRadius: 46
            ))

            applyFogMaterial(color: UIColor(red: 0.72, green: 0.42, blue: 0.26, alpha: 1.0), opacityScale: 0.42, alphaTex: materials.fogAlphaTexture)

        case .rainyNight:
            sunLightEntity.components.set(DirectionalLightComponent(
                color: UIColor(red: 0.46, green: 0.58, blue: 0.84, alpha: 1.0),
                intensity: 5600
            ))
            sunLightEntity.components.set(DirectionalLightComponent.Shadow(maximumDistance: 56, depthBias: 1.8))
            sunLightEntity.orientation = simd_quatf(angle: -0.68, axis: [1, 0, 0]) * simd_quatf(angle: 0.40, axis: [0, 1, 0])

            fillLightEntity.components.set(DirectionalLightComponent(
                color: UIColor(red: 0.22, green: 0.28, blue: 0.44, alpha: 1.0),
                intensity: 2800
            ))
            fillLightEntity.orientation = simd_quatf(angle: -1.2, axis: [1, 0, 0]) * simd_quatf(angle: -1.8, axis: [0, 1, 0])

            nightBounceLightEntity.components.set(PointLightComponent(
                color: UIColor(red: 0.96, green: 0.74, blue: 0.44, alpha: 1.0),
                intensity: 7200,
                attenuationRadius: 54
            ))

            applyFogMaterial(color: UIColor(red: 0.06, green: 0.08, blue: 0.13, alpha: 1.0), opacityScale: 0.56, alphaTex: materials.fogAlphaTexture)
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
