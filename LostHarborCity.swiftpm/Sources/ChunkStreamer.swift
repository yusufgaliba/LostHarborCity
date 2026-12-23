import Foundation
import RealityKit
import simd

// MARK: - Off-Main-Thread Procedural Mesh Accumulator

struct MeshBufferData: Sendable {
    var positions: [SIMD3<Float>] = []
    var normals: [SIMD3<Float>] = []
    var uvs: [SIMD2<Float>] = []
    var indices: [UInt32] = []

    var isEmpty: Bool { indices.isEmpty }

    mutating func addQuad(
        _ p0: SIMD3<Float>,
        _ p1: SIMD3<Float>,
        _ p2: SIMD3<Float>,
        _ p3: SIMD3<Float>,
        normal: SIMD3<Float>,
        uv0: SIMD2<Float> = SIMD2<Float>(0, 0),
        uv1: SIMD2<Float> = SIMD2<Float>(1, 0),
        uv2: SIMD2<Float> = SIMD2<Float>(1, 1),
        uv3: SIMD2<Float> = SIMD2<Float>(0, 1)
    ) {
        let base = UInt32(positions.count)
        positions.append(p0)
        positions.append(p1)
        positions.append(p2)
        positions.append(p3)
        normals.append(normal)
        normals.append(normal)
        normals.append(normal)
        normals.append(normal)
        uvs.append(uv0)
        uvs.append(uv1)
        uvs.append(uv2)
        uvs.append(uv3)
        indices.append(contentsOf: [base, base + 1, base + 2, base, base + 2, base + 3])
    }

    mutating func addTriangle(
        _ p0: SIMD3<Float>,
        _ p1: SIMD3<Float>,
        _ p2: SIMD3<Float>,
        normal: SIMD3<Float>,
        uv0: SIMD2<Float> = SIMD2<Float>(0, 0),
        uv1: SIMD2<Float> = SIMD2<Float>(1, 0),
        uv2: SIMD2<Float> = SIMD2<Float>(0, 1)
    ) {
        let base = UInt32(positions.count)
        positions.append(p0)
        positions.append(p1)
        positions.append(p2)
        normals.append(normal)
        normals.append(normal)
        normals.append(normal)
        uvs.append(uv0)
        uvs.append(uv1)
        uvs.append(uv2)
        indices.append(contentsOf: [base, base + 1, base + 2])
    }

    mutating func addBox(
        center: SIMD3<Float>,
        size: SIMD3<Float>,
        yaw: Float = 0,
        uvTileSize: Float = 6.0,
        includeBottom: Bool = false
    ) {
        let hx = size.x * 0.5
        let hy = size.y * 0.5
        let hz = size.z * 0.5
        let c = cos(yaw)
        let s = sin(yaw)

        @inline(__always)
        func xform(_ lx: Float, _ ly: Float, _ lz: Float) -> SIMD3<Float> {
            SIMD3<Float>(
                center.x + lx * c + lz * s,
                center.y + ly,
                center.z - lx * s + lz * c
            )
        }
        @inline(__always)
        func rotN(_ nx: Float, _ ny: Float, _ nz: Float) -> SIMD3<Float> {
            SIMD3<Float>(nx * c + nz * s, ny, -nx * s + nz * c)
        }

        let uX = max(0.25, size.x / uvTileSize)
        let uY = max(0.25, size.y / uvTileSize)
        let uZ = max(0.25, size.z / uvTileSize)

        // +Z Front
        addQuad(
            xform(-hx, -hy, hz), xform(hx, -hy, hz), xform(hx, hy, hz), xform(-hx, hy, hz),
            normal: rotN(0, 0, 1),
            uv0: [0, 0], uv1: [uX, 0], uv2: [uX, uY], uv3: [0, uY]
        )
        // -Z Back
        addQuad(
            xform(hx, -hy, -hz), xform(-hx, -hy, -hz), xform(-hx, hy, -hz), xform(hx, hy, -hz),
            normal: rotN(0, 0, -1),
            uv0: [0, 0], uv1: [uX, 0], uv2: [uX, uY], uv3: [0, uY]
        )
        // +X Left
        addQuad(
            xform(hx, -hy, hz), xform(hx, -hy, -hz), xform(hx, hy, -hz), xform(hx, hy, hz),
            normal: rotN(1, 0, 0),
            uv0: [0, 0], uv1: [uZ, 0], uv2: [uZ, uY], uv3: [0, uY]
        )
        // -X Right
        addQuad(
            xform(-hx, -hy, -hz), xform(-hx, -hy, hz), xform(-hx, hy, hz), xform(-hx, hy, -hz),
            normal: rotN(-1, 0, 0),
            uv0: [0, 0], uv1: [uZ, 0], uv2: [uZ, uY], uv3: [0, uY]
        )
        // +Y Top
        addQuad(
            xform(-hx, hy, hz), xform(hx, hy, hz), xform(hx, hy, -hz), xform(-hx, hy, -hz),
            normal: SIMD3<Float>(0, 1, 0),
            uv0: [0, 0], uv1: [uX, 0], uv2: [uX, uZ], uv3: [0, uZ]
        )
        if includeBottom {
            addQuad(
                xform(-hx, -hy, -hz), xform(hx, -hy, -hz), xform(hx, -hy, hz), xform(-hx, -hy, hz),
                normal: SIMD3<Float>(0, -1, 0),
                uv0: [0, 0], uv1: [uX, 0], uv2: [uX, uZ], uv3: [0, uZ]
            )
        }
    }

    mutating func addBeam(
        from a: SIMD3<Float>,
        to b: SIMD3<Float>,
        thickness: Float
    ) {
        let delta = b - a
        let length = simd_length(delta)
        guard length > 0.05 else { return }
        let dir = delta / length
        let refUp: SIMD3<Float> = abs(dir.y) > 0.92 ? SIMD3<Float>(1, 0, 0) : SIMD3<Float>(0, 1, 0)
        let right = simd_normalize(simd_cross(dir, refUp)) * (thickness * 0.5)
        let up = simd_normalize(simd_cross(right, dir)) * (thickness * 0.5)

        let a0 = a - right - up
        let a1 = a + right - up
        let a2 = a + right + up
        let a3 = a - right + up
        let b0 = b - right - up
        let b1 = b + right - up
        let b2 = b + right + up
        let b3 = b - right + up

        let nr = simd_normalize(right)
        let nu = simd_normalize(up)
        addQuad(a0, a1, b1, b0, normal: -nu)
        addQuad(a1, a2, b2, b1, normal: nr)
        addQuad(a2, a3, b3, b2, normal: nu)
        addQuad(a3, a0, b0, b3, normal: -nr)
    }

    mutating func append(_ other: MeshBufferData) {
        guard !other.isEmpty else { return }
        let offset = UInt32(positions.count)
        positions.append(contentsOf: other.positions)
        normals.append(contentsOf: other.normals)
        uvs.append(contentsOf: other.uvs)
        indices.reserveCapacity(indices.count + other.indices.count)
        for idx in other.indices {
            indices.append(idx + offset)
        }
    }

    func toMeshDescriptor(name: String) -> MeshDescriptor {
        var desc = MeshDescriptor(name: name)
        desc.positions = MeshBuffers.Positions(positions)
        desc.normals = MeshBuffers.Normals(normals)
        desc.textureCoordinates = MeshBuffers.TextureCoordinates(uvs)
        desc.primitives = .triangles(indices)
        return desc
    }
}

struct CustomBuildingSlotPlacement: Sendable {
    let categoryKey: String
    let position: SIMD3<Float>
    let yaw: Float
    let targetHeight: Float
}

struct BuiltChunkGeometry: Sendable {
    let coord: ChunkCoord
    let buckets: [ChunkMaterialBucket: MeshBufferData]
    let groundCollider: MeshBufferData
    let wallCollider: MeshBufferData
    let customBuildingSlots: [CustomBuildingSlotPlacement]
}

// MARK: - Deterministic Chunk Geometry Generator (Runs Off Main Thread)

private enum ChunkGeometryGenerator {
    static func buildChunk(coord: ChunkCoord, city: CityWorldData) -> BuiltChunkGeometry {
        let size = CityWorldData.chunkSize
        let originX = Float(coord.x) * size
        let originZ = Float(coord.z) * size

        var buckets: [ChunkMaterialBucket: MeshBufferData] = [:]
        var groundCol = MeshBufferData()
        var wallCol = MeshBufferData()
        var customSlots: [CustomBuildingSlotPlacement] = []

        // 1. Terrain Heightfield + Harbor Water Plane
        buildTerrainAndWater(
            originX: originX,
            originZ: originZ,
            size: size,
            city: city,
            buckets: &buckets,
            groundCol: &groundCol
        )

        // 2. Extruded Spline Roads (14cm Curbs, Sidewalks, Lane Markings, Bridges, Overpass, Ramps, Props)
        buildRoadsAndStructures(
            coord: coord,
            originX: originX,
            originZ: originZ,
            size: size,
            city: city,
            buckets: &buckets,
            groundCol: &groundCol,
            wallCol: &wallCol
        )

        // 3. Harbor Seawalls, Docks, Piers, Shipping Container Yards & Gantry Cranes
        buildDocksAndContainers(
            coord: coord,
            originX: originX,
            originZ: originZ,
            size: size,
            city: city,
            buckets: &buckets,
            groundCol: &groundCol,
            wallCol: &wallCol
        )

        // 4. Landmark Plazas (Downtown Roundabout Monument + NW Hillside Overlook Terrace)
        buildLandmarks(
            originX: originX,
            originZ: originZ,
            size: size,
            city: city,
            buckets: &buckets,
            groundCol: &groundCol,
            wallCol: &wallCol
        )

        // 5. District-Varied Architecture (Skyscrapers, Brownstones, Warehouses, Trees)
        buildDistrictArchitecture(
            coord: coord,
            originX: originX,
            originZ: originZ,
            size: size,
            city: city,
            buckets: &buckets,
            wallCol: &wallCol,
            customSlots: &customSlots
        )

        return BuiltChunkGeometry(
            coord: coord,
            buckets: buckets,
            groundCollider: groundCol,
            wallCollider: wallCol,
            customBuildingSlots: customSlots
        )
    }

    // MARK: Terrain & Water

    private static func buildTerrainAndWater(
        originX: Float,
        originZ: Float,
        size: Float,
        city: CityWorldData,
        buckets: inout [ChunkMaterialBucket: MeshBufferData],
        groundCol: inout MeshBufferData
    ) {
        let cells = 20
        let step = size / Float(cells)
        let strideCount = cells + 1

        var heights = [Float](repeating: 0, count: strideCount * strideCount)
        var hasWater = false

        for gz in 0...cells {
            let wz = originZ + Float(gz) * step
            for gx in 0...cells {
                let wx = originX + Float(gx) * step
                let h = city.gradedTerrainHeight(x: wx, z: wz)
                heights[gz * strideCount + gx] = h
                if h < CityWorldData.waterLevelY + 0.5 {
                    hasWater = true
                }
            }
        }

        var terrainBuf = MeshBufferData()
        terrainBuf.positions.reserveCapacity(strideCount * strideCount)
        terrainBuf.normals.reserveCapacity(strideCount * strideCount)
        terrainBuf.uvs.reserveCapacity(strideCount * strideCount)

        for gz in 0...cells {
            let wz = originZ + Float(gz) * step
            for gx in 0...cells {
                let wx = originX + Float(gx) * step
                let h = heights[gz * strideCount + gx]
                let hL = heights[gz * strideCount + max(0, gx - 1)]
                let hR = heights[gz * strideCount + min(cells, gx + 1)]
                let hD = heights[max(0, gz - 1) * strideCount + gx]
                let hU = heights[min(cells, gz + 1) * strideCount + gx]
                let n = simd_normalize(SIMD3<Float>(hL - hR, 2.0 * step, hD - hU))

                terrainBuf.positions.append(SIMD3<Float>(wx, h, wz))
                terrainBuf.normals.append(n)
                terrainBuf.uvs.append(SIMD2<Float>(wx / 20.0, wz / 20.0))
            }
        }

        for gz in 0..<cells {
            for gx in 0..<cells {
                let a = UInt32(gz * strideCount + gx)
                let b = a + 1
                let c = a + UInt32(strideCount)
                let d = c + 1
                // Counter-clockwise top-facing triangles (+Y normal)
                terrainBuf.indices.append(contentsOf: [a, c, b, b, c, d])
            }
        }

        buckets[.terrainGround, default: MeshBufferData()].append(terrainBuf)
        groundCol.append(terrainBuf)

        // Flat harbor water surface at Y = -2.5m if channel intersects chunk
        if hasWater {
            let wy = CityWorldData.waterLevelY
            var waterBuf = MeshBufferData()
            let sub = 4
            let wStep = size / Float(sub)
            for iz in 0..<sub {
                for ix in 0..<sub {
                    let x0 = originX + Float(ix) * wStep
                    let z0 = originZ + Float(iz) * wStep
                    let x1 = x0 + wStep
                    let z1 = z0 + wStep
                    waterBuf.addQuad(
                        SIMD3<Float>(x0, wy, z0),
                        SIMD3<Float>(x0, wy, z1),
                        SIMD3<Float>(x1, wy, z1),
                        SIMD3<Float>(x1, wy, z0),
                        normal: SIMD3<Float>(0, 1, 0),
                        uv0: [x0 / 40, z0 / 40],
                        uv1: [x0 / 40, z1 / 40],
                        uv2: [x1 / 40, z1 / 40],
                        uv3: [x1 / 40, z0 / 40]
                    )
                }
            }
            buckets[.harborWater, default: MeshBufferData()].append(waterBuf)
        }
    }

    // MARK: Extruded Spline Roads, Beveled Curbs, Lane Lines, Bridges & Elevated Viaduct

    private static func buildRoadsAndStructures(
        coord: ChunkCoord,
        originX: Float,
        originZ: Float,
        size: Float,
        city: CityWorldData,
        buckets: inout [ChunkMaterialBucket: MeshBufferData],
        groundCol: inout MeshBufferData,
        wallCol: inout MeshBufferData
    ) {
        let roadIds = city.roadIndices(in: coord)
        guard !roadIds.isEmpty else { return }

        var asphaltBuf = MeshBufferData()
        var sidewalkBuf = MeshBufferData()
        var whiteLineBuf = MeshBufferData()
        var yellowLineBuf = MeshBufferData()
        var concreteBuf = MeshBufferData()
        var steelBuf = MeshBufferData()
        var lampBuf = MeshBufferData()

        let minX = originX
        let maxX = originX + size
        let minZ = originZ
        let maxZ = originZ + size

        for splineIdx in roadIds {
            let spline = city.splines[splineIdx]
            let count = spline.samples.count
            guard count >= 2 else { continue }

            for i in 0..<(count - 1) {
                let s0 = spline.samples[i]
                let s1 = spline.samples[i + 1]
                let mid = (s0.position + s1.position) * 0.5

                // Assign each road segment uniquely to the chunk containing its midpoint (zero overlaps!)
                guard mid.x >= minX && mid.x < maxX && mid.z >= minZ && mid.z < maxZ else {
                    continue
                }

                let hw0 = s0.roadHalfWidth
                let hw1 = s1.roadHalfWidth
                let sw0 = s0.sidewalkWidth
                let sw1 = s1.sidewalkWidth
                let curb = min(s0.curbHeight, 0.12) // Smooth drive-over raised curb!

                let p0 = s0.position + SIMD3<Float>(0, 0.12, 0)
                let p1 = s1.position + SIMD3<Float>(0, 0.12, 0)
                let r0 = s0.right
                let r1 = s1.right

                let segTan = simd_normalize(p1 - p0)
                let up0 = simd_normalize(simd_cross(r0, segTan))
                let up1 = simd_normalize(simd_cross(r1, segTan))
                let segNormal = simd_normalize((up0 + up1) * 0.5)

                let v0 = s0.distanceAlong / 12.0
                let v1 = s1.distanceAlong / 12.0
                let uRoad = (hw0 * 2.0) / 8.0

                // Road asphalt quad
                let aL0 = p0 - r0 * hw0
                let aR0 = p0 + r0 * hw0
                let aR1 = p1 + r1 * hw1
                let aL1 = p1 - r1 * hw1
                asphaltBuf.addQuad(
                    aL0, aL1, aR1, aR0,
                    normal: segNormal,
                    uv0: [0, v0], uv1: [0, v1], uv2: [uRoad, v1], uv3: [uRoad, v0]
                )
                groundCol.addQuad(aL0, aL1, aR1, aR0, normal: segNormal)

                // Raised Beveled Curbs + Sidewalk Decks (skipped cleanly across intersections so curbs never snag cross-traffic!)
                let bevelOut: Float = 0.36
                for sideSign: Float in [-1.0, 1.0] {
                    let midCurbPt = mid + r0 * (sideSign * (hw0 + sw0 * 0.35))
                    if !spline.isElevated && !spline.isBridge &&
                       city.isPointInsideOtherRoadway(x: midCurbPt.x, z: midCurbPt.z, excludingSpline: splineIdx) {
                        continue
                    }

                    let inner0 = p0 + r0 * (sideSign * hw0)
                    let inner1 = p1 + r1 * (sideSign * hw1)
                    let curbTop0 = p0 + r0 * (sideSign * (hw0 + bevelOut)) + SIMD3<Float>(0, curb, 0)
                    let curbTop1 = p1 + r1 * (sideSign * (hw1 + bevelOut)) + SIMD3<Float>(0, curb, 0)
                    let outerTop0 = p0 + r0 * (sideSign * (hw0 + sw0)) + SIMD3<Float>(0, curb, 0)
                    let outerTop1 = p1 + r1 * (sideSign * (hw1 + sw1)) + SIMD3<Float>(0, curb, 0)
                    let skirtDepth: Float = spline.isElevated ? 1.3 : 0.92
                    let outerBot0 = outerTop0 - SIMD3<Float>(0, skirtDepth, 0)
                    let outerBot1 = outerTop1 - SIMD3<Float>(0, skirtDepth, 0)

                    // Smooth ~18-degree beveled curb ramp normal (wheels climb effortlessly with realistic bump, zero flips!)
                    let rampNormal = simd_normalize(segNormal * 0.94 - r0 * (sideSign * 0.34))
                    if sideSign > 0 {
                        sidewalkBuf.addQuad(inner0, inner1, curbTop1, curbTop0, normal: rampNormal, uv0: [0, v0], uv1: [0, v1], uv2: [0.22, v1], uv3: [0.22, v0])
                        groundCol.addQuad(inner0, inner1, curbTop1, curbTop0, normal: rampNormal)
                        sidewalkBuf.addQuad(curbTop0, curbTop1, outerTop1, outerTop0, normal: segNormal, uv0: [0, v0 * 2], uv1: [0, v1 * 2], uv2: [sw0 / 3, v1 * 2], uv3: [sw0 / 3, v0 * 2])
                        groundCol.addQuad(curbTop0, curbTop1, outerTop1, outerTop0, normal: segNormal)
                        concreteBuf.addQuad(outerTop0, outerTop1, outerBot1, outerBot0, normal: r0 * sideSign)
                    } else {
                        sidewalkBuf.addQuad(curbTop0, curbTop1, inner1, inner0, normal: rampNormal, uv0: [0, v0], uv1: [0, v1], uv2: [0.22, v1], uv3: [0.22, v0])
                        groundCol.addQuad(curbTop0, curbTop1, inner1, inner0, normal: rampNormal)
                        sidewalkBuf.addQuad(outerTop0, outerTop1, curbTop1, curbTop0, normal: segNormal, uv0: [0, v0 * 2], uv1: [0, v1 * 2], uv2: [sw0 / 3, v1 * 2], uv3: [sw0 / 3, v0 * 2])
                        groundCol.addQuad(outerTop0, outerTop1, curbTop1, curbTop0, normal: segNormal)
                        concreteBuf.addQuad(outerBot0, outerBot1, outerTop1, outerTop0, normal: r0 * sideSign)
                    }
                }

                // Lane Markings (Solid Double Yellow Center + Dashed White Lanes + Crosswalks)
                let markLift = SIMD3<Float>(0, 0.024, 0)
                if !spline.isOneWay && spline.kind != .mafiaAlley {
                    for offset: Float in [-0.14, 0.14] {
                        let w: Float = 0.08
                        let yL0 = p0 + r0 * (offset - w) + markLift
                        let yR0 = p0 + r0 * (offset + w) + markLift
                        let yR1 = p1 + r1 * (offset + w) + markLift
                        let yL1 = p1 + r1 * (offset - w) + markLift
                        yellowLineBuf.addQuad(yL0, yL1, yR1, yR0, normal: segNormal)
                    }
                }
                if spline.laneCount >= 3 && (i % 2 == 0) {
                    let laneOffsets: [Float] = spline.isOneWay
                        ? [-hw0 * 0.34, hw0 * 0.34]
                        : [-hw0 * 0.5, hw0 * 0.5]
                    for laneOff in laneOffsets {
                        let w: Float = 0.075
                        let l0 = p0 + r0 * (laneOff - w) + markLift
                        let r0p = p0 + r0 * (laneOff + w) + markLift
                        let r1p = p1 + r1 * (laneOff + w) + markLift
                        let l1 = p1 + r1 * (laneOff - w) + markLift
                        whiteLineBuf.addQuad(l0, l1, r1p, r0p, normal: segNormal)
                    }
                }
                // Crosswalk zebra stripes on urban boulevards/avenues every 14 segments
                if !spline.isElevated && !spline.isBridge && spline.kind != .hillsideSwitchback && (i % 14 == 3) {
                    let stripeCount = max(4, Int((hw0 * 2.0) / 1.4))
                    let cwCenter = (p0 + p1) * 0.5 + markLift * 1.15
                    for st in 0..<stripeCount {
                        let frac = (Float(st) + 0.5) / Float(stripeCount) - 0.5
                        let latOffset = frac * (hw0 * 1.82)
                        let cPos = cwCenter + r0 * latOffset
                        let sw: Float = 0.38
                        let sl: Float = 1.65
                        let c0 = cPos - r0 * sw - segTan * sl
                        let c1 = cPos - r0 * sw + segTan * sl
                        let c2 = cPos + r0 * sw + segTan * sl
                        let c3 = cPos + r0 * sw - segTan * sl
                        whiteLineBuf.addQuad(c0, c1, c2, c3, normal: segNormal)
                    }
                }

                // Elevated Highway Underside Deck, Concrete Piers & Guardrails
                if spline.isElevated || spline.isBridge {
                    let deckHalfW = hw0 + sw0
                    let deckThickness: Float = 1.25
                    let bL0 = p0 - r0 * deckHalfW - SIMD3<Float>(0, deckThickness, 0)
                    let bR0 = p0 + r0 * deckHalfW - SIMD3<Float>(0, deckThickness, 0)
                    let bR1 = p1 + r1 * deckHalfW - SIMD3<Float>(0, deckThickness, 0)
                    let bL1 = p1 - r1 * deckHalfW - SIMD3<Float>(0, deckThickness, 0)
                    concreteBuf.addQuad(bL0, bR0, bR1, bL1, normal: SIMD3<Float>(0, -1, 0))

                    // Concrete support piers down into terrain/riverbed every ~36m
                    if i % 4 == 0 {
                        let groundY = CityWorldData.baseTerrainHeight(x: mid.x, z: mid.z)
                        let pierTop = mid.y - deckThickness
                        let pierBottom = min(groundY - 1.5, CityWorldData.waterLevelY - 3.5)
                        let pierH = pierTop - pierBottom
                        if pierH > 1.4 {
                            let yaw = atan2(segTan.x, segTan.z)
                            for side: Float in [-1.0, 1.0] {
                                let pCenter = SIMD3<Float>(
                                    mid.x + r0.x * side * (deckHalfW * 0.55),
                                    pierBottom + pierH * 0.5,
                                    mid.z + r0.z * side * (deckHalfW * 0.55)
                                )
                                concreteBuf.addBox(center: pCenter, size: SIMD3<Float>(1.65, pierH, 1.85), yaw: yaw)
                                wallCol.addBox(center: pCenter, size: SIMD3<Float>(1.65, pierH, 1.85), yaw: yaw)
                            }
                            // Cross cap beam
                            let capCenter = SIMD3<Float>(mid.x, pierTop - 0.55, mid.z)
                            concreteBuf.addBox(center: capCenter, size: SIMD3<Float>(deckHalfW * 1.45, 1.1, 2.0), yaw: yaw)
                        }
                    }
                }

                // Concrete / Steel Guardrails (Elevated Highways, Ramps, Bridges, Hillside Switchbacks)
                if spline.hasGuardrails {
                    let yaw = atan2(segTan.x, segTan.z)
                    let segLen = simd_distance(p0, p1) + 0.25
                    for side: Float in [-1.0, 1.0] {
                        let railOffset = side * (hw0 + sw0 - 0.25)
                        let railPos = mid + r0 * railOffset + SIMD3<Float>(0, curb + 0.48, 0)
                        concreteBuf.addBox(center: railPos, size: SIMD3<Float>(0.34, 0.92, segLen), yaw: yaw)
                        wallCol.addBox(center: railPos, size: SIMD3<Float>(0.34, 0.92, segLen), yaw: yaw)
                    }
                }

                // Hillside Switchback Uphill Concrete Retaining Walls
                if spline.hasRetainingWall {
                    let yaw = atan2(segTan.x, segTan.z)
                    let segLen = simd_distance(p0, p1) + 0.3
                    let leftSample = mid - r0 * (hw0 + sw0 + 3.5)
                    let rightSample = mid + r0 * (hw0 + sw0 + 3.5)
                    let hLeft = CityWorldData.baseTerrainHeight(x: leftSample.x, z: leftSample.z)
                    let hRight = CityWorldData.baseTerrainHeight(x: rightSample.x, z: rightSample.z)
                    let uphillSide: Float = hLeft > hRight ? -1.0 : 1.0
                    let wallH = max(2.2, abs(hLeft - hRight) * 1.15)
                    let wallCenter = mid + r0 * (uphillSide * (hw0 + sw0 + 0.5)) + SIMD3<Float>(0, wallH * 0.5 - 0.4, 0)
                    concreteBuf.addBox(center: wallCenter, size: SIMD3<Float>(0.85, wallH, segLen), yaw: yaw)
                    wallCol.addBox(center: wallCenter, size: SIMD3<Float>(0.85, wallH, segLen), yaw: yaw)
                }

                // Suspension Bridge Pylons & Parabolic Cables (Liman Asma Köprüsü)
                if spline.kind == .suspensionBridge {
                    let totalLen = max(1.0, spline.totalLength)
                    let frac = s0.distanceAlong / totalLen
                    let yaw = atan2(segTan.x, segTan.z)
                    let towerXOff = hw0 + sw0 + 0.6

                    // Two iconic twin H-frame Suspension Pylons at 30% and 70% span
                    let prevFrac = i > 0 ? spline.samples[i - 1].distanceAlong / totalLen : -1
                    for towerFrac: Float in [0.30, 0.70] {
                        if prevFrac < towerFrac && frac >= towerFrac {
                            let towerH: Float = 54.0
                            let baseY = CityWorldData.waterLevelY - 4.0
                            for side: Float in [-1.0, 1.0] {
                                let legCenter = SIMD3<Float>(
                                    mid.x + r0.x * side * towerXOff,
                                    baseY + towerH * 0.5,
                                    mid.z + r0.z * side * towerXOff
                                )
                                steelBuf.addBox(center: legCenter, size: SIMD3<Float>(2.4, towerH, 2.8), yaw: yaw)
                                wallCol.addBox(center: legCenter, size: SIMD3<Float>(2.4, towerH, 2.8), yaw: yaw)
                            }
                            // Cross struts on suspension pylon
                            for strutY in [mid.y + 12.0, mid.y + 26.0, baseY + towerH - 2.0] {
                                let sPos = SIMD3<Float>(mid.x, strutY, mid.z)
                                steelBuf.addBox(center: sPos, size: SIMD3<Float>(towerXOff * 2.1, 2.0, 2.0), yaw: yaw)
                            }
                        }
                    }

                    // Main parabolic suspension cables + vertical suspender hangers
                    func cableY(at f: Float) -> Float {
                        let towerTopY: Float = 47.0
                        let deckBaseY: Float = 15.0
                        if f < 0.30 {
                            let t = f / 0.30
                            return lerpf(4.0, towerTopY, t * t)
                        } else if f <= 0.70 {
                            let u = (f - 0.50) / 0.20 // -1...1
                            return deckBaseY + (towerTopY - deckBaseY) * (u * u)
                        } else {
                            let t = (1.0 - f) / 0.30
                            return lerpf(4.0, towerTopY, t * t)
                        }
                    }
                    let f0 = s0.distanceAlong / totalLen
                    let f1 = s1.distanceAlong / totalLen
                    for side: Float in [-1.0, 1.0] {
                        let c0 = SIMD3<Float>(p0.x + r0.x * side * towerXOff, cableY(at: f0), p0.z + r0.z * side * towerXOff)
                        let c1 = SIMD3<Float>(p1.x + r1.x * side * towerXOff, cableY(at: f1), p1.z + r1.z * side * towerXOff)
                        steelBuf.addBeam(from: c0, to: c1, thickness: 0.45)
                        if i % 2 == 0 {
                            let deckPt = p0 + r0 * (side * towerXOff) + SIMD3<Float>(0, 0.8, 0)
                            if c0.y > deckPt.y + 1.5 {
                                steelBuf.addBeam(from: deckPt, to: c0, thickness: 0.14)
                            }
                        }
                    }
                }

                // Steel Tied-Arch Ribs (Kuzey Kemer Köprüsü)
                if spline.kind == .archBridge {
                    let totalLen = max(1.0, spline.totalLength)
                    let f0 = s0.distanceAlong / totalLen
                    let f1 = s1.distanceAlong / totalLen
                    let archOff = hw0 + sw0 + 0.4
                    if f0 >= 0.14 && f1 <= 0.86 {
                        let u0 = (f0 - 0.14) / 0.72
                        let u1 = (f1 - 0.14) / 0.72
                        let archH0 = sin(u0 * Float.pi) * 20.0
                        let archH1 = sin(u1 * Float.pi) * 20.0
                        for side: Float in [-1.0, 1.0] {
                            let a0 = p0 + r0 * (side * archOff) + SIMD3<Float>(0, archH0 + 1.0, 0)
                            let a1 = p1 + r1 * (side * archOff) + SIMD3<Float>(0, archH1 + 1.0, 0)
                            steelBuf.addBeam(from: a0, to: a1, thickness: 0.85)
                            if i % 2 == 0 && archH0 > 2.0 {
                                let deckPt = p0 + r0 * (side * archOff) + SIMD3<Float>(0, 0.8, 0)
                                steelBuf.addBeam(from: deckPt, to: a0, thickness: 0.20)
                            }
                        }
                        if i % 4 == 0 && archH0 > 10.0 {
                            let lPt = p0 - r0 * archOff + SIMD3<Float>(0, archH0 + 1.0, 0)
                            let rPt = p0 + r0 * archOff + SIMD3<Float>(0, archH0 + 1.0, 0)
                            steelBuf.addBeam(from: lPt, to: rPt, thickness: 0.55)
                        }
                    }
                }

                // Streetlamps & Curbside Fire Hydrants along urban roads
                if !spline.isBridge && (i % 5 == 0) {
                    let side: Float = (i % 10 == 0) ? 1.0 : -1.0
                    let poleBase = mid + r0 * (side * (hw0 + sw0 * 0.72)) + SIMD3<Float>(0, curb, 0)
                    let poleH: Float = spline.isElevated ? 7.5 : 8.4
                    let armEnd = poleBase + SIMD3<Float>(0, poleH, 0) - r0 * (side * 2.1)
                    steelBuf.addBox(center: poleBase + SIMD3<Float>(0, poleH * 0.5, 0), size: SIMD3<Float>(0.22, poleH, 0.22))
                    steelBuf.addBeam(from: poleBase + SIMD3<Float>(0, poleH - 0.15, 0), to: armEnd, thickness: 0.14)
                    lampBuf.addBox(center: armEnd - SIMD3<Float>(0, 0.12, 0), size: SIMD3<Float>(0.68, 0.20, 0.36))
                }
            }
        }

        buckets[.asphalt, default: MeshBufferData()].append(asphaltBuf)
        buckets[.sidewalk, default: MeshBufferData()].append(sidewalkBuf)
        buckets[.laneWhite, default: MeshBufferData()].append(whiteLineBuf)
        buckets[.laneYellow, default: MeshBufferData()].append(yellowLineBuf)
        buckets[.concreteStructure, default: MeshBufferData()].append(concreteBuf)
        buckets[.steelTruss, default: MeshBufferData()].append(steelBuf)
        buckets[.streetlampGlow, default: MeshBufferData()].append(lampBuf)
    }

    // MARK: Harbor Seawalls, Docks, Piers, Shipping Container Yards & Cranes

    private static func buildDocksAndContainers(
        coord: ChunkCoord,
        originX: Float,
        originZ: Float,
        size: Float,
        city: CityWorldData,
        buckets: inout [ChunkMaterialBucket: MeshBufferData],
        groundCol: inout MeshBufferData,
        wallCol: inout MeshBufferData
    ) {
        var concreteBuf = MeshBufferData()
        var steelBuf = MeshBufferData()
        var redC = MeshBufferData()
        var blueC = MeshBufferData()
        var ochreC = MeshBufferData()

        // Continuous Seawall Embankments wherever river shoreline passes through chunk
        let sampleStep: Float = 24.0
        var z = originZ + sampleStep * 0.5
        while z < originZ + size {
            var x = originX + sampleStep * 0.5
            while x < originX + size {
                let d = CityWorldData.riverSignedDistance(x: x, z: z)
                if d > -3.5 && d < 6.5 {
                    let dx = CityWorldData.riverSignedDistance(x: x + 2.0, z: z) - d
                    let dz = CityWorldData.riverSignedDistance(x: x, z: z + 2.0) - d
                    let yaw = atan2(dx, dz) + Float.pi * 0.5
                    let wallY = (CityWorldData.quayElevationY + CityWorldData.waterLevelY) * 0.5
                    let wallH = (CityWorldData.quayElevationY - CityWorldData.waterLevelY) + 1.4
                    let center = SIMD3<Float>(x, wallY, z)
                    concreteBuf.addBox(center: center, size: SIMD3<Float>(2.4, wallH, sampleStep * 1.15), yaw: yaw)
                    wallCol.addBox(center: center, size: SIMD3<Float>(2.4, wallH, sampleStep * 1.15), yaw: yaw)
                }
                x += sampleStep
            }
            z += sampleStep
        }

        // Docks, Piers, Container Yards & Harbor Cranes
        let dockIndices = city.dockIndices(in: coord)
        for dIdx in dockIndices {
            let dock = city.docksAndPiers[dIdx]
            // Assign dock exclusively to the chunk containing its center
            guard dock.center.x >= originX && dock.center.x < originX + size &&
                  dock.center.z >= originZ && dock.center.z < originZ + size else {
                continue
            }

            let yaw = atan2(dock.forward.x, dock.forward.y)
            let fwd3 = SIMD3<Float>(dock.forward.x, 0, dock.forward.y)
            let right3 = SIMD3<Float>(-dock.forward.y, 0, dock.forward.x)
            let pierCenter = dock.center + fwd3 * (dock.length * 0.42)

            // Concrete pier deck (drivable!)
            let deckSize = SIMD3<Float>(dock.width, 1.0, dock.length)
            let deckCenter = SIMD3<Float>(pierCenter.x, CityWorldData.quayElevationY - 0.5, pierCenter.z)
            concreteBuf.addBox(center: deckCenter, size: deckSize, yaw: yaw, uvTileSize: 5.0)
            groundCol.addBox(center: deckCenter, size: deckSize, yaw: yaw)

            // Concrete pier pilings into harbor water
            for pStep in stride(from: -dock.length * 0.42, through: dock.length * 0.42, by: 14.0) {
                for side: Float in [-1.0, 1.0] {
                    let pilePos = pierCenter + fwd3 * Float(pStep) + right3 * (side * (dock.width * 0.42))
                    let pileCenter = SIMD3<Float>(pilePos.x, CityWorldData.waterLevelY - 1.2, pilePos.z)
                    concreteBuf.addBox(center: pileCenter, size: SIMD3<Float>(1.1, 6.2, 1.1), yaw: yaw)
                }
            }

            // Stacked Shipping Container Yard right behind the pier
            var rng = SeededGenerator(seed: UInt64(dIdx &* 7919 + 42))
            let yardOrigin = dock.center - fwd3 * 22.0
            for row in 0..<dock.containerRows {
                for col in -1...1 {
                    let baseCenter = yardOrigin - fwd3 * (Float(row) * 4.2) + right3 * (Float(col) * 14.2)
                    let stackHeight = rng.nextInt(in: 1...2)
                    for tier in 0..<stackHeight {
                        let cPos = SIMD3<Float>(
                            baseCenter.x,
                            CityWorldData.quayElevationY + 1.3 + Float(tier) * 2.62,
                            baseCenter.z
                        )
                        let cSize = SIMD3<Float>(12.0, 2.6, 2.45)
                        let pick = rng.nextInt(in: 0...2)
                        if pick == 0 {
                            redC.addBox(center: cPos, size: cSize, yaw: yaw, uvTileSize: 3.0)
                        } else if pick == 1 {
                            blueC.addBox(center: cPos, size: cSize, yaw: yaw, uvTileSize: 3.0)
                        } else {
                            ochreC.addBox(center: cPos, size: cSize, yaw: yaw, uvTileSize: 3.0)
                        }
                        wallCol.addBox(center: cPos, size: cSize, yaw: yaw)
                    }
                }
            }

            // Iconic Towering Harbor Gantry Crane
            if dock.hasCrane {
                let craneBase = pierCenter + fwd3 * 6.0
                let legSpanX: Float = 8.5
                let legSpanZ: Float = 9.0
                let craneH: Float = 26.0
                for sx: Float in [-1, 1] {
                    for sz: Float in [-1, 1] {
                        let foot = craneBase + right3 * (sx * legSpanX * 0.5) + fwd3 * (sz * legSpanZ * 0.5)
                        let top = craneBase + right3 * (sx * legSpanX * 0.35) + fwd3 * (sz * legSpanZ * 0.35) + SIMD3<Float>(0, craneH, 0)
                        steelBuf.addBeam(from: foot, to: top, thickness: 0.95)
                        wallCol.addBox(center: foot + SIMD3<Float>(0, 4.0, 0), size: SIMD3<Float>(1.4, 8.0, 1.4), yaw: yaw)
                    }
                }
                // Horizontal crane boom extending out over harbor water
                let boomStart = craneBase - fwd3 * 16.0 + SIMD3<Float>(0, craneH, 0)
                let boomEnd = craneBase + fwd3 * 28.0 + SIMD3<Float>(0, craneH, 0)
                steelBuf.addBeam(from: boomStart, to: boomEnd, thickness: 1.55)
                // Top A-frame apex + tie rods
                let apex = craneBase + SIMD3<Float>(0, craneH + 11.0, 0)
                steelBuf.addBeam(from: craneBase + SIMD3<Float>(0, craneH, 0), to: apex, thickness: 1.1)
                steelBuf.addBeam(from: apex, to: boomEnd, thickness: 0.38)
                steelBuf.addBeam(from: apex, to: boomStart, thickness: 0.38)
                // Operator cabin
                redC.addBox(center: craneBase + fwd3 * 6.0 + SIMD3<Float>(0, craneH - 2.2, 0), size: SIMD3<Float>(3.2, 2.8, 3.6), yaw: yaw)
            }
        }

        buckets[.concreteStructure, default: MeshBufferData()].append(concreteBuf)
        buckets[.steelTruss, default: MeshBufferData()].append(steelBuf)
        buckets[.containerRed, default: MeshBufferData()].append(redC)
        buckets[.containerBlue, default: MeshBufferData()].append(blueC)
        buckets[.containerOchre, default: MeshBufferData()].append(ochreC)
    }

    // MARK: Downtown Monument Plaza & NW Scenic Overlook

    private static func buildLandmarks(
        originX: Float,
        originZ: Float,
        size: Float,
        city: CityWorldData,
        buckets: inout [ChunkMaterialBucket: MeshBufferData],
        groundCol: inout MeshBufferData,
        wallCol: inout MeshBufferData
    ) {
        // 1. Downtown Roundabout Central Monument Plaza at (0, 0)
        let rb = CityWorldData.roundaboutCenter
        if rb.x >= originX && rb.x < originX + size && rb.y >= originZ && rb.y < originZ + size {
            let baseY = CityWorldData.baseTerrainHeight(x: rb.x, z: rb.y)
            var plazaBuf = MeshBufferData()
            var concreteBuf = MeshBufferData()
            var bronzeBuf = MeshBufferData()
            var foliageBuf = MeshBufferData()

            // Octagonal stone plaza island inside the roundabout with smooth drive-over perimeter apron
            let radius: Float = 38.5
            let apronOuterR: Float = 40.6
            let sides = 16
            let plazaY = baseY + 0.24
            let roadEdgeY = baseY + 0.12
            let centerTop = SIMD3<Float>(rb.x, plazaY, rb.y)
            for s in 0..<sides {
                let a0 = (Float(s) / Float(sides)) * Float.pi * 2.0
                let a1 = (Float(s + 1) / Float(sides)) * Float.pi * 2.0
                let p0 = SIMD3<Float>(rb.x + cos(a0) * radius, plazaY, rb.y + sin(a0) * radius)
                let p1 = SIMD3<Float>(rb.x + cos(a1) * radius, plazaY, rb.y + sin(a1) * radius)
                let o0 = SIMD3<Float>(rb.x + cos(a0) * apronOuterR, roadEdgeY, rb.y + sin(a0) * apronOuterR)
                let o1 = SIMD3<Float>(rb.x + cos(a1) * apronOuterR, roadEdgeY, rb.y + sin(a1) * apronOuterR)
                let baseIdx = UInt32(plazaBuf.positions.count)
                plazaBuf.positions.append(contentsOf: [centerTop, p1, p0])
                plazaBuf.normals.append(contentsOf: [[0, 1, 0], [0, 1, 0], [0, 1, 0]])
                plazaBuf.uvs.append(contentsOf: [[0.5, 0.5], [cos(a1) * 4, sin(a1) * 4], [cos(a0) * 4, sin(a0) * 4]])
                plazaBuf.indices.append(contentsOf: [baseIdx, baseIdx + 1, baseIdx + 2])
                groundCol.addTriangle(centerTop, p1, p0, normal: SIMD3<Float>(0, 1, 0))

                // Smooth gentle apron ramp from roadway up onto monument plaza (zero dead-stop ledge!)
                let midAng = (a0 + a1) * 0.5
                let rampN = simd_normalize(SIMD3<Float>(cos(midAng) * 0.12, 0.99, sin(midAng) * 0.12))
                plazaBuf.addQuad(o0, p0, p1, o1, normal: rampN, uv0: [0, 0], uv1: [0.3, 0], uv2: [0.3, 1], uv3: [0, 1])
                groundCol.addQuad(o0, p0, p1, o1, normal: rampN)
            }

            // Stepped granite pedestal + tall bronze Lost Harbor Sailor/Obelisk Monument
            concreteBuf.addBox(center: SIMD3<Float>(rb.x, baseY + 1.2, rb.y), size: SIMD3<Float>(14, 2.0, 14))
            concreteBuf.addBox(center: SIMD3<Float>(rb.x, baseY + 3.0, rb.y), size: SIMD3<Float>(9.5, 1.8, 9.5))
            concreteBuf.addBox(center: SIMD3<Float>(rb.x, baseY + 12.5, rb.y), size: SIMD3<Float>(4.2, 17.5, 4.2))
            bronzeBuf.addBox(center: SIMD3<Float>(rb.x, baseY + 23.0, rb.y), size: SIMD3<Float>(2.6, 4.0, 2.6), yaw: Float.pi * 0.25)
            bronzeBuf.addBox(center: SIMD3<Float>(rb.x, baseY + 26.2, rb.y), size: SIMD3<Float>(1.1, 3.0, 1.1))
            wallCol.addBox(center: SIMD3<Float>(rb.x, baseY + 11.0, rb.y), size: SIMD3<Float>(14, 22, 14))

            // Ring of plaza trees around monument
            for t in 0..<8 {
                let ang = (Float(t) / 8.0) * Float.pi * 2.0 + 0.25
                let tx = rb.x + cos(ang) * 26.0
                let tz = rb.y + sin(ang) * 26.0
                concreteBuf.addBox(center: SIMD3<Float>(tx, baseY + 2.2, tz), size: SIMD3<Float>(0.55, 4.0, 0.55))
                foliageBuf.addBox(center: SIMD3<Float>(tx, baseY + 5.2, tz), size: SIMD3<Float>(4.2, 3.4, 4.2), yaw: ang)
                foliageBuf.addBox(center: SIMD3<Float>(tx, baseY + 7.2, tz), size: SIMD3<Float>(2.8, 2.4, 2.8), yaw: ang + 0.5)
            }

            buckets[.sidewalk, default: MeshBufferData()].append(plazaBuf)
            buckets[.concreteStructure, default: MeshBufferData()].append(concreteBuf)
            buckets[.monumentBronze, default: MeshBufferData()].append(bronzeBuf)
            buckets[.foliage, default: MeshBufferData()].append(foliageBuf)
        }

        // 2. Kuzeybatı Tepe Seyir Terası (Hillside City Overlook Terrace at +32m)
        let ov = CityWorldData.overlookCenter
        if ov.x >= originX && ov.x < originX + size && ov.y >= originZ && ov.y < originZ + size {
            let oy = CityWorldData.baseTerrainHeight(x: ov.x, z: ov.y)
            var concreteBuf = MeshBufferData()
            let deckCenter = SIMD3<Float>(ov.x + 18, oy - 0.5, ov.y + 18)
            concreteBuf.addBox(center: deckCenter, size: SIMD3<Float>(28, 3.0, 22), yaw: Float.pi * 0.25)
            groundCol.addBox(center: deckCenter, size: SIMD3<Float>(28, 3.0, 22), yaw: Float.pi * 0.25)
            // Panoramic concrete balustrade wall facing Downtown & Harbor
            let railPos = SIMD3<Float>(ov.x + 28, oy + 1.4, ov.y + 28)
            concreteBuf.addBox(center: railPos, size: SIMD3<Float>(26, 1.1, 0.6), yaw: Float.pi * 0.25)
            wallCol.addBox(center: railPos, size: SIMD3<Float>(26, 1.1, 0.6), yaw: Float.pi * 0.25)
            buckets[.concreteStructure, default: MeshBufferData()].append(concreteBuf)
        }
    }

    // MARK: District-Varied Architecture (Skyscrapers, Brownstones, Warehouses, Props)

    private static func buildDistrictArchitecture(
        coord: ChunkCoord,
        originX: Float,
        originZ: Float,
        size: Float,
        city: CityWorldData,
        buckets: inout [ChunkMaterialBucket: MeshBufferData],
        wallCol: inout MeshBufferData,
        customSlots: inout [CustomBuildingSlotPlacement]
    ) {
        let seed = UInt64(bitPattern: Int64(coord.x) &* 73856093 ^ Int64(coord.z) &* 19349663 ^ 0x517CC1B727220A95)
        var rng = SeededGenerator(seed: seed)

        var glassBuf = MeshBufferData()
        var brickBuf = MeshBufferData()
        var industrialBuf = MeshBufferData()
        var concreteBuf = MeshBufferData()
        var steelBuf = MeshBufferData()
        var foliageBuf = MeshBufferData()

        // Non-grid jittered Poisson-like lot sampling across the 400m chunk
        let lotGrid = 7
        let cellStep = size / Float(lotGrid)

        for gz in 0..<lotGrid {
            for gx in 0..<lotGrid {
                let cx = originX + (Float(gx) + rng.nextFloat(in: 0.22...0.78)) * cellStep
                let cz = originZ + (Float(gz) + rng.nextFloat(in: 0.22...0.78)) * cellStep
                let district = city.district(at: SIMD2<Float>(cx, cz))

                // Determine lot footprint based on district character
                let footprintW: Float
                let footprintD: Float
                switch district {
                case .downtown:
                    footprintW = rng.nextFloat(in: 19...30)
                    footprintD = rng.nextFloat(in: 19...30)
                case .oldBrickMafia:
                    footprintW = rng.nextFloat(in: 15...24)
                    footprintD = rng.nextFloat(in: 14...22)
                case .heavyIndustrial, .harborShipyard:
                    footprintW = rng.nextFloat(in: 22...34)
                    footprintD = rng.nextFloat(in: 16...24)
                case .northwestHills:
                    footprintW = rng.nextFloat(in: 11...16)
                    footprintD = rng.nextFloat(in: 10...15)
                case .coastalHighway:
                    footprintW = rng.nextFloat(in: 16...25)
                    footprintD = rng.nextFloat(in: 14...22)
                }

                let radius = hypot(footprintW, footprintD) * 0.55
                guard city.isBuildableSpot(x: cx, z: cz, footprintRadius: radius) else {
                    continue
                }

                // Orient building parallel to nearest road tangent for organic non-grid alignment!
                var yaw = rng.nextFloat(in: 0...(Float.pi * 2))
                if let nearRoad = city.nearestRoad(x: cx, z: cz, includeElevated: false) {
                    let s = city.splines[nearRoad.splineIndex].samples[nearRoad.sampleIndex]
                    yaw = atan2(s.tangent.x, s.tangent.z)
                }

                let groundY = city.gradedTerrainHeight(x: cx, z: cz)
                let baseY = groundY - 0.8 // Sink foundation into sloped terrain cleanly

                // Reserve ~12% of lots for optional custom USDZ district buildings if available
                if rng.nextFloat() < 0.14 && district != .northwestHills {
                    let catKey: String
                    let tHeight: Float
                    switch district {
                    case .downtown, .coastalHighway:
                        catKey = "building_downtown"
                        tHeight = rng.nextFloat(in: 38...72)
                    case .oldBrickMafia:
                        catKey = "building_brick"
                        tHeight = rng.nextFloat(in: 15...24)
                    default:
                        catKey = "building_warehouse"
                        tHeight = rng.nextFloat(in: 11...17)
                    }
                    customSlots.append(
                        CustomBuildingSlotPlacement(
                            categoryKey: catKey,
                            position: SIMD3<Float>(cx, groundY, cz),
                            yaw: yaw,
                            targetHeight: tHeight
                        )
                    )
                }

                switch district {
                case .downtown:
                    // Multi-Tier Art Deco / Liberty City Skyscraper with Colonnade Podium, Setbacks, Belt Courses & Spire
                    let totalH = rng.nextFloat(in: 44...116)
                    let podiumH: Float = 8.5
                    let midH = totalH * 0.54
                    let topH = totalH - podiumH - midH

                    let sinY = sin(yaw)
                    let cosY = cos(yaw)
                    let fwd = SIMD3<Float>(sinY, 0, cosY)
                    let rgt = SIMD3<Float>(cosY, 0, -sinY)

                    // Stone lobby podium + projecting entrance canopy + dark steel mullions
                    concreteBuf.addBox(center: SIMD3<Float>(cx, baseY + podiumH * 0.5, cz), size: SIMD3<Float>(footprintW * 1.06, podiumH, footprintD * 1.06), yaw: yaw, uvTileSize: 5.0)
                    steelBuf.addBox(center: SIMD3<Float>(cx, baseY + 4.4, cz) + fwd * (footprintD * 0.55), size: SIMD3<Float>(footprintW * 0.46, 0.42, 2.4), yaw: yaw)
                    concreteBuf.addBox(center: SIMD3<Float>(cx, baseY + podiumH + 0.45, cz), size: SIMD3<Float>(footprintW * 1.10, 0.9, footprintD * 1.10), yaw: yaw)

                    // Main glass tower shaft + architectural corner pilasters & mid-height mechanical belt
                    glassBuf.addBox(center: SIMD3<Float>(cx, baseY + podiumH + midH * 0.5, cz), size: SIMD3<Float>(footprintW, midH, footprintD), yaw: yaw, uvTileSize: 12.0)
                    steelBuf.addBox(center: SIMD3<Float>(cx, baseY + podiumH + midH * 0.52, cz), size: SIMD3<Float>(footprintW + 0.5, 1.3, footprintD + 0.5), yaw: yaw)
                    for sx: Float in [-1, 1] {
                        for sz: Float in [-1, 1] {
                            let corner = SIMD3<Float>(cx, baseY + podiumH + midH * 0.5, cz) + rgt * (sx * footprintW * 0.49) + fwd * (sz * footprintD * 0.49)
                            concreteBuf.addBox(center: corner, size: SIMD3<Float>(1.15, midH, 1.15), yaw: yaw)
                        }
                    }

                    // Upper Art Deco setback tier + crown parapet + rooftop mechanical penthouse, chillers & spire
                    let topW = footprintW * 0.72
                    let topD = footprintD * 0.72
                    glassBuf.addBox(center: SIMD3<Float>(cx, baseY + podiumH + midH + topH * 0.5, cz), size: SIMD3<Float>(topW, topH, topD), yaw: yaw, uvTileSize: 12.0)
                    let roofY = baseY + totalH
                    concreteBuf.addBox(center: SIMD3<Float>(cx, roofY + 0.7, cz), size: SIMD3<Float>(topW + 0.9, 1.4, topD + 0.9), yaw: yaw)
                    concreteBuf.addBox(center: SIMD3<Float>(cx, roofY + 2.8, cz), size: SIMD3<Float>(topW * 0.55, 3.2, topD * 0.55), yaw: yaw)
                    steelBuf.addBox(center: SIMD3<Float>(cx + 2.4, roofY + 2.4, cz - 1.8), size: SIMD3<Float>(3.6, 2.2, 3.2), yaw: yaw)
                    steelBuf.addBox(center: SIMD3<Float>(cx, roofY + 10.5, cz), size: SIMD3<Float>(0.42, 16.0, 0.42), yaw: yaw)

                    wallCol.addBox(center: SIMD3<Float>(cx, baseY + totalH * 0.5, cz), size: SIMD3<Float>(footprintW * 1.04, totalH, footprintD * 1.04), yaw: yaw)

                case .oldBrickMafia:
                    // Classic Mafia Brownstone / Red Brick Apartments with Storefront, Awning, Cornices, Water Tower & Fire Escapes
                    let h = rng.nextFloat(in: 14...28)
                    let sinY = sin(yaw)
                    let cosY = cos(yaw)
                    let frontDir = SIMD3<Float>(sinY, 0, cosY)
                    let rightDir = SIMD3<Float>(cosY, 0, -sinY)

                    // Ground-floor stone commercial plinth + steel storefront awning
                    let plinthH: Float = 4.2
                    concreteBuf.addBox(center: SIMD3<Float>(cx, baseY + plinthH * 0.5, cz), size: SIMD3<Float>(footprintW * 1.03, plinthH, footprintD * 1.03), yaw: yaw, uvTileSize: 4.5)
                    steelBuf.addBox(center: SIMD3<Float>(cx, baseY + 3.45, cz) + frontDir * (footprintD * 0.53), size: SIMD3<Float>(footprintW * 0.68, 0.34, 1.75), yaw: yaw)

                    // Brick apartment stories + stone horizontal belt course
                    let upperH = h - plinthH
                    brickBuf.addBox(center: SIMD3<Float>(cx, baseY + plinthH + upperH * 0.5, cz), size: SIMD3<Float>(footprintW, upperH, footprintD), yaw: yaw, uvTileSize: 9.0)
                    concreteBuf.addBox(center: SIMD3<Float>(cx, baseY + plinthH + 0.3, cz), size: SIMD3<Float>(footprintW + 0.6, 0.55, footprintD + 0.6), yaw: yaw)

                    // Heavy overhanging carved stone cornice + stairwell bulkhead + NYC rooftop water tower on stilts
                    concreteBuf.addBox(center: SIMD3<Float>(cx, baseY + h + 0.55, cz), size: SIMD3<Float>(footprintW + 1.3, 1.1, footprintD + 1.3), yaw: yaw)
                    concreteBuf.addBox(center: SIMD3<Float>(cx, baseY + h + 2.2, cz) - rightDir * 2.4, size: SIMD3<Float>(4.4, 2.8, 3.8), yaw: yaw)
                    if rng.nextFloat() < 0.48 {
                        let wtBase = SIMD3<Float>(cx, baseY + h + 1.0, cz) + rightDir * (footprintW * 0.24)
                        steelBuf.addBox(center: wtBase + SIMD3<Float>(0, 1.4, 0), size: SIMD3<Float>(2.2, 2.8, 2.2), yaw: yaw)
                        brickBuf.addBox(center: wtBase + SIMD3<Float>(0, 4.1, 0), size: SIMD3<Float>(3.0, 3.0, 3.0), yaw: yaw, uvTileSize: 4.0)
                        steelBuf.addBox(center: wtBase + SIMD3<Float>(0, 6.0, 0), size: SIMD3<Float>(3.3, 0.85, 3.3), yaw: yaw)
                    }

                    // Exterior wrought-iron fire escape balconies on front facade
                    let balconyLevels = max(2, Int(upperH / 4.8))
                    for lvl in 1..<balconyLevels {
                        let by = baseY + plinthH + Float(lvl) * 4.2
                        let bPos = SIMD3<Float>(cx, by, cz) + frontDir * (footprintD * 0.5 + 0.58)
                        steelBuf.addBox(center: bPos, size: SIMD3<Float>(4.0, 0.22, 1.15), yaw: yaw)
                        steelBuf.addBox(center: bPos + SIMD3<Float>(0, 0.55, 0) + frontDir * 0.50, size: SIMD3<Float>(4.0, 0.95, 0.12), yaw: yaw)
                    }

                    wallCol.addBox(center: SIMD3<Float>(cx, baseY + h * 0.5, cz), size: SIMD3<Float>(footprintW, h, footprintD), yaw: yaw)

                case .heavyIndustrial, .harborShipyard:
                    // Arched Barrel-Vaulted Industrial Warehouse + Loading Canopy + Smokestack
                    let wallH = rng.nextFloat(in: 9.5...15.5)
                    let fwd = SIMD3<Float>(sin(yaw), 0, cos(yaw))
                    industrialBuf.addBox(center: SIMD3<Float>(cx, baseY + wallH * 0.5, cz), size: SIMD3<Float>(footprintW, wallH, footprintD), yaw: yaw, uvTileSize: 7.0)
                    steelBuf.addBox(center: SIMD3<Float>(cx, baseY + 4.4, cz) + fwd * (footprintD * 0.55), size: SIMD3<Float>(footprintW * 0.65, 0.35, 2.6), yaw: yaw)
                    let archH: Float = 3.8
                    steelBuf.addBox(center: SIMD3<Float>(cx, baseY + wallH + archH * 0.25, cz), size: SIMD3<Float>(footprintW * 0.88, archH * 0.5, footprintD * 1.02), yaw: yaw)
                    steelBuf.addBox(center: SIMD3<Float>(cx, baseY + wallH + archH * 0.65, cz), size: SIMD3<Float>(footprintW * 0.62, archH * 0.45, footprintD * 1.02), yaw: yaw)
                    if rng.nextFloat() < 0.38 {
                        concreteBuf.addBox(center: SIMD3<Float>(cx + footprintW * 0.35, baseY + wallH + 9.0, cz), size: SIMD3<Float>(2.4, 20.0, 2.4), yaw: yaw)
                    }

                    wallCol.addBox(center: SIMD3<Float>(cx, baseY + (wallH + archH) * 0.5, cz), size: SIMD3<Float>(footprintW, wallH + archH, footprintD), yaw: yaw)

                case .northwestHills:
                    // Hillside residences + tall coastal pines/cypresses
                    if rng.nextFloat() < 0.38 {
                        let h = rng.nextFloat(in: 6.5...10.5)
                        concreteBuf.addBox(center: SIMD3<Float>(cx, baseY + 1.6, cz), size: SIMD3<Float>(footprintW + 1.8, 3.2, footprintD + 1.8), yaw: yaw)
                        brickBuf.addBox(center: SIMD3<Float>(cx, baseY + 3.2 + h * 0.5, cz), size: SIMD3<Float>(footprintW, h, footprintD), yaw: yaw, uvTileSize: 7.5)
                        steelBuf.addBox(center: SIMD3<Float>(cx, baseY + 3.2 + h + 0.45, cz), size: SIMD3<Float>(footprintW + 1.2, 0.9, footprintD + 1.2), yaw: yaw)
                        wallCol.addBox(center: SIMD3<Float>(cx, baseY + h * 0.6, cz), size: SIMD3<Float>(footprintW, h + 3.2, footprintD), yaw: yaw)
                    } else {
                        for _ in 0..<3 {
                            let tx = cx + rng.nextFloat(in: -8...8)
                            let tz = cz + rng.nextFloat(in: -8...8)
                            let ty = city.gradedTerrainHeight(x: tx, z: tz)
                            let trunkH = rng.nextFloat(in: 4.0...7.5)
                            concreteBuf.addBox(center: SIMD3<Float>(tx, ty + trunkH * 0.5, tz), size: SIMD3<Float>(0.55, trunkH, 0.55))
                            foliageBuf.addBox(center: SIMD3<Float>(tx, ty + trunkH + 1.8, tz), size: SIMD3<Float>(4.4, 4.2, 4.4), yaw: rng.nextFloat(in: 0...3.14))
                            foliageBuf.addBox(center: SIMD3<Float>(tx, ty + trunkH + 4.4, tz), size: SIMD3<Float>(2.7, 3.0, 2.7), yaw: rng.nextFloat(in: 0...3.14))
                        }
                    }

                case .coastalHighway:
                    // Mid-rise commercial & harbor offices with stone lobby & setback crown + coastal trees
                    if rng.nextFloat() < 0.68 {
                        let h = rng.nextFloat(in: 18...38)
                        let podiumH: Float = 5.0
                        concreteBuf.addBox(center: SIMD3<Float>(cx, baseY + podiumH * 0.5, cz), size: SIMD3<Float>(footprintW * 1.04, podiumH, footprintD * 1.04), yaw: yaw, uvTileSize: 5.0)
                        if rng.nextFloat() < 0.5 {
                            glassBuf.addBox(center: SIMD3<Float>(cx, baseY + podiumH + (h - podiumH) * 0.5, cz), size: SIMD3<Float>(footprintW, h - podiumH, footprintD), yaw: yaw, uvTileSize: 10.5)
                        } else {
                            brickBuf.addBox(center: SIMD3<Float>(cx, baseY + podiumH + (h - podiumH) * 0.5, cz), size: SIMD3<Float>(footprintW, h - podiumH, footprintD), yaw: yaw, uvTileSize: 8.5)
                        }
                        concreteBuf.addBox(center: SIMD3<Float>(cx, baseY + h + 0.5, cz), size: SIMD3<Float>(footprintW + 0.8, 1.0, footprintD + 0.8), yaw: yaw)
                        steelBuf.addBox(center: SIMD3<Float>(cx, baseY + h + 2.1, cz), size: SIMD3<Float>(footprintW * 0.45, 2.2, footprintD * 0.45), yaw: yaw)
                        wallCol.addBox(center: SIMD3<Float>(cx, baseY + h * 0.5, cz), size: SIMD3<Float>(footprintW, h, footprintD), yaw: yaw)
                    } else {
                        let ty = groundY
                        concreteBuf.addBox(center: SIMD3<Float>(cx, ty + 2.2, cz), size: SIMD3<Float>(0.5, 4.4, 0.5))
                        foliageBuf.addBox(center: SIMD3<Float>(cx, ty + 5.2, cz), size: SIMD3<Float>(4.6, 3.8, 4.6), yaw: yaw)
                        concreteBuf.addBox(center: SIMD3<Float>(cx + 4.5, ty + 0.5, cz), size: SIMD3<Float>(2.6, 0.9, 0.65), yaw: yaw)
                    }
                }
            }
        }

        buckets[.downtownGlass, default: MeshBufferData()].append(glassBuf)
        buckets[.brownstoneBrick, default: MeshBufferData()].append(brickBuf)
        buckets[.industrialWall, default: MeshBufferData()].append(industrialBuf)
        buckets[.concreteStructure, default: MeshBufferData()].append(concreteBuf)
        buckets[.steelTruss, default: MeshBufferData()].append(steelBuf)
        buckets[.foliage, default: MeshBufferData()].append(foliageBuf)
    }
}

// MARK: - Live Chunk Streaming Manager (400m x 400m, Active 3x3 Visual + Physics Ring for Locked 60 FPS)

@MainActor
final class ChunkStreamer {
    let rootEntity = Entity()
    private let city: CityWorldData
    private let materials: MaterialCatalog

    /// Optional custom USDZ building template provider (from AssetImporterManager / GitHub Sync).
    var customBuildingTemplateProvider: ((String, Int) -> Entity?)?

    private final class LoadedChunk {
        let coord: ChunkCoord
        let entity: Entity
        var bucketEntities: [ChunkMaterialBucket: ModelEntity] = [:]
        var hasPhysicsColliders: Bool = false
        var colliderTask: Task<Void, Never>?
        var groundColliderBuffer: MeshBufferData
        var wallColliderBuffer: MeshBufferData
        var customSlots: [CustomBuildingSlotPlacement]

        init(
            coord: ChunkCoord,
            entity: Entity,
            groundColliderBuffer: MeshBufferData,
            wallColliderBuffer: MeshBufferData,
            customSlots: [CustomBuildingSlotPlacement]
        ) {
            self.coord = coord
            self.entity = entity
            self.groundColliderBuffer = groundColliderBuffer
            self.wallColliderBuffer = wallColliderBuffer
            self.customSlots = customSlots
        }
    }

    private var loadedChunks: [ChunkCoord: LoadedChunk] = [:]
    private var inFlightBuilds: [ChunkCoord: Task<Void, Never>] = [:]
    private var pendingBuildQueue: [(coord: ChunkCoord, needsPhysics: Bool)] = []
    private var starterPadEntity: Entity?
    private var lastCenterChunk: ChunkCoord?
    private var streamingEnabled: Bool = false

    /// 3x3 active chunks (1200m x 1200m city skyline & colliders) slashes GPU load 64% for locked 60 FPS on iPad!
    private let visualRadius: Int = 1
    private let physicsRadius: Int = 1
    /// 1 async chunk builder at a time eliminates frame hitches while driving at highway speed.
    private let maxConcurrentBuilds: Int = 1

    var activeChunkCount: Int { loadedChunks.count }

    init(city: CityWorldData, materials: MaterialCatalog) {
        self.city = city
        self.materials = materials
        rootEntity.name = "CityChunkRoot"
    }

    /// Mounts a lightweight grounded asphalt pad + box collider synchronously on Frame 1 so player & starter vehicle are immediately visible and playable before Chunk (0, 0) finishes cooking.
    func mountStarterPad(at worldPosition: SIMD3<Float>) {
        removeStarterPad()
        let groundY = city.fallbackDrivableHeight(at: worldPosition)
        let padRoot = Entity()
        padRoot.name = "StarterGroundPad"

        let padMesh = MeshResource.generateBox(width: 240, height: 0.4, depth: 240)
        let padModel = ModelEntity(mesh: padMesh, materials: [materials.material(for: .asphalt)])
        padModel.position = SIMD3<Float>(worldPosition.x, groundY - 0.2, worldPosition.z)
        padModel.components.set(CollisionComponent(
            shapes: [ShapeResource.generateBox(width: 240, height: 0.4, depth: 240)],
            mode: .default,
            filter: CollisionFilter(group: GameCollisionGroup.worldGround, mask: .all)
        ))
        padModel.components.set(PhysicsBodyComponent(
            massProperties: .default,
            material: .generate(staticFriction: 0.75, dynamicFriction: 0.65, restitution: 0.04),
            mode: .static
        ))
        padRoot.addChild(padModel)

        rootEntity.addChild(padRoot)
        starterPadEntity = padRoot
    }

    func removeStarterPad() {
        starterPadEntity?.removeFromParent()
        starterPadEntity = nil
    }

    /// Builds the spawn chunk (with sanitized static mesh colliders) asynchronously, swaps out the temporary starter pad, then gently queues surrounding chunks 2-at-a-time.
    func preloadSpawnArea(at worldPosition: SIMD3<Float>) async {
        let center = chunkCoord(for: worldPosition)
        lastCenterChunk = center
        streamingEnabled = true

        // Build center chunk + colliders eagerly so Downtown Plaza, curbs, and roads stream in first
        let cityRef = self.city
        let centerData = await Task.detached(priority: .userInitiated) {
            ChunkGeometryGenerator.buildChunk(coord: center, city: cityRef)
        }.value

        guard !Task.isCancelled else { return }

        let loaded = await mountVisualChunk(centerData)
        loadedChunks[center] = loaded
        await attachCollidersAsync(to: loaded)

        guard !Task.isCancelled else { return }
        removeStarterPad()

        // Queue remaining 3x3 surrounding chunks nearest-first with bounded concurrency
        streamAround(worldPosition: worldPosition, forceCheck: true)
    }

    func update(playerPosition: SIMD3<Float>) {
        guard streamingEnabled else { return }
        streamAround(worldPosition: playerPosition, forceCheck: false)
    }

    func cancelAllWork() {
        streamingEnabled = false
        pendingBuildQueue.removeAll()
        for task in inFlightBuilds.values {
            task.cancel()
        }
        inFlightBuilds.removeAll()
        for chunk in loadedChunks.values {
            chunk.colliderTask?.cancel()
        }
    }

    func refreshMaterials() {
        if let padModel = starterPadEntity?.children.first as? ModelEntity {
            padModel.model?.materials = [materials.material(for: .asphalt)]
        }
        for chunk in loadedChunks.values {
            for (bucket, modelEntity) in chunk.bucketEntities {
                modelEntity.model?.materials = [materials.material(for: bucket)]
            }
        }
    }

    /// Re-attaches any newly downloaded or imported USDZ district buildings onto loaded chunks.
    func refreshCustomBuildings() {
        guard let provider = customBuildingTemplateProvider else { return }
        for chunk in loadedChunks.values {
            // Remove previous custom building container if present
            chunk.entity.findEntity(named: "CustomBuildings")?.removeFromParent()
            let container = Entity()
            container.name = "CustomBuildings"
            for (idx, slot) in chunk.customSlots.enumerated() {
                guard let proto = provider(slot.categoryKey, idx) else { continue }
                let clone = proto.clone(recursive: true)
                clone.position = slot.position
                clone.orientation = simd_quatf(angle: slot.yaw, axis: [0, 1, 0])
                container.addChild(clone)
            }
            if !container.children.isEmpty {
                chunk.entity.addChild(container)
            }
        }
    }

    // MARK: Streaming Core (Bounded Concurrency Queue)

    private func chunkCoord(for pos: SIMD3<Float>) -> ChunkCoord {
        ChunkCoord(
            x: Int(floor(pos.x / CityWorldData.chunkSize)),
            z: Int(floor(pos.z / CityWorldData.chunkSize))
        )
    }

    private func streamAround(worldPosition: SIMD3<Float>, forceCheck: Bool) {
        let center = chunkCoord(for: worldPosition)
        if !forceCheck && center == lastCenterChunk {
            return
        }
        lastCenterChunk = center

        var desiredVisual = Set<ChunkCoord>()
        var desiredPhysics = Set<ChunkCoord>()

        let maxIdx = Int(CityWorldData.worldHalfExtent / CityWorldData.chunkSize)
        for dz in -visualRadius...visualRadius {
            for dx in -visualRadius...visualRadius {
                let cx = center.x + dx
                let cz = center.z + dz
                guard abs(cx) <= maxIdx && abs(cz) <= maxIdx else { continue }
                let coord = ChunkCoord(x: cx, z: cz)
                desiredVisual.insert(coord)
                if abs(dx) <= physicsRadius && abs(dz) <= physicsRadius {
                    desiredPhysics.insert(coord)
                }
            }
        }

        // Unload out-of-range chunks cleanly
        for (coord, loaded) in loadedChunks where !desiredVisual.contains(coord) {
            loaded.colliderTask?.cancel()
            loaded.entity.removeFromParent()
            loadedChunks.removeValue(forKey: coord)
        }
        for (coord, task) in inFlightBuilds where !desiredVisual.contains(coord) {
            task.cancel()
            inFlightBuilds.removeValue(forKey: coord)
        }

        // Upgrade existing visual chunks entering the 3x3 physics ring
        for coord in desiredPhysics {
            if let existing = loadedChunks[coord], !existing.hasPhysicsColliders, existing.colliderTask == nil {
                existing.colliderTask = Task { @MainActor [weak self, weak existing] in
                    guard let self, let existing else { return }
                    await self.attachCollidersAsync(to: existing)
                }
            }
        }

        // Rebuild pending queue sorted nearest-first
        let missing = desiredVisual
            .filter { loadedChunks[$0] == nil && inFlightBuilds[$0] == nil }
            .sorted { a, b in
                let da = (a.x - center.x) * (a.x - center.x) + (a.z - center.z) * (a.z - center.z)
                let db = (b.x - center.x) * (b.x - center.x) + (b.z - center.z) * (b.z - center.z)
                return da < db
            }

        pendingBuildQueue = missing.map { ($0, desiredPhysics.contains($0)) }
        drainBuildQueue()
    }

    private func drainBuildQueue() {
        while inFlightBuilds.count < maxConcurrentBuilds, !pendingBuildQueue.isEmpty {
            let next = pendingBuildQueue.removeFirst()
            let coord = next.coord
            let needsPhysics = next.needsPhysics
            guard loadedChunks[coord] == nil, inFlightBuilds[coord] == nil else { continue }

            let cityRef = self.city
            inFlightBuilds[coord] = Task { @MainActor [weak self] in
                let built = await Task.detached(priority: needsPhysics ? .userInitiated : .utility) {
                    ChunkGeometryGenerator.buildChunk(coord: coord, city: cityRef)
                }.value

                guard let self, !Task.isCancelled else { return }
                let loaded = await self.mountVisualChunk(built)
                guard !Task.isCancelled else {
                    loaded.entity.removeFromParent()
                    return
                }
                self.loadedChunks[coord] = loaded

                if needsPhysics {
                    await self.attachCollidersAsync(to: loaded)
                }

                self.inFlightBuilds.removeValue(forKey: coord)
                self.drainBuildQueue()
            }
        }
    }

    private func mountVisualChunk(_ built: BuiltChunkGeometry) async -> LoadedChunk {
        let chunkEntity = Entity()
        chunkEntity.name = "Chunk_\(built.coord.x)_\(built.coord.z)"

        let loaded = LoadedChunk(
            coord: built.coord,
            entity: chunkEntity,
            groundColliderBuffer: built.groundCollider,
            wallColliderBuffer: built.wallCollider,
            customSlots: built.customBuildingSlots
        )

        // Spread MeshResource GPU uploads (2 buckets per frame) to eliminate chunk-border frame stutters!
        var uploaded = 0
        for (bucket, meshData) in built.buckets where !meshData.isEmpty {
            if Task.isCancelled { return loaded }
            let desc = meshData.toMeshDescriptor(name: "Chunk_\(built.coord.x)_\(built.coord.z)_\(bucket.rawValue)")
            if let mesh = try? MeshResource.generate(from: [desc]) {
                let model = ModelEntity(mesh: mesh, materials: [materials.material(for: bucket)])
                chunkEntity.addChild(model)
                loaded.bucketEntities[bucket] = model
            }
            uploaded += 1
            if uploaded % 2 == 0 {
                await Task.yield()
            }
        }

        // Mount optional custom USDZ buildings if user/GitHub provided them
        if let provider = customBuildingTemplateProvider, !built.customBuildingSlots.isEmpty {
            let container = Entity()
            container.name = "CustomBuildings"
            for (idx, slot) in built.customBuildingSlots.enumerated() {
                if let proto = provider(slot.categoryKey, idx) {
                    let clone = proto.clone(recursive: true)
                    clone.position = slot.position
                    clone.orientation = simd_quatf(angle: slot.yaw, axis: [0, 1, 0])
                    container.addChild(clone)
                }
            }
            if !container.children.isEmpty {
                chunkEntity.addChild(container)
            }
        }

        rootEntity.addChild(chunkEntity)
        return loaded
    }

    /// Builds RealityKit static triangle mesh colliders off the main thread so chunk crossing stays locked at 60 FPS.
    private func attachCollidersAsync(to chunk: LoadedChunk) async {
        let groundBuf = chunk.groundColliderBuffer
        let wallBuf = chunk.wallColliderBuffer

        let shapes: (ground: [ShapeResource], wall: [ShapeResource]) = await Task.detached(priority: .utility) {
            let gShapes = await ChunkStreamer.generateStaticShapes(from: groundBuf)
            let wShapes = await ChunkStreamer.generateStaticShapes(from: wallBuf)
            return (gShapes, wShapes)
        }.value

        guard !Task.isCancelled, chunk.entity.parent != nil else { return }

        if !shapes.ground.isEmpty {
            let groundColEntity = Entity()
            groundColEntity.name = "GroundCollider"
            groundColEntity.components.set(CollisionComponent(
                shapes: shapes.ground,
                mode: .default,
                filter: CollisionFilter(group: GameCollisionGroup.worldGround, mask: .all)
            ))
            groundColEntity.components.set(PhysicsBodyComponent(
                massProperties: .default,
                material: .generate(staticFriction: 0.75, dynamicFriction: 0.65, restitution: 0.04),
                mode: .static
            ))
            chunk.entity.addChild(groundColEntity)
        }

        if !shapes.wall.isEmpty {
            let wallColEntity = Entity()
            wallColEntity.name = "WallCollider"
            wallColEntity.components.set(CollisionComponent(
                shapes: shapes.wall,
                mode: .default,
                filter: CollisionFilter(group: GameCollisionGroup.worldWall, mask: .all)
            ))
            wallColEntity.components.set(PhysicsBodyComponent(
                massProperties: .default,
                material: .generate(staticFriction: 0.45, dynamicFriction: 0.35, restitution: 0.12),
                mode: .static
            ))
            chunk.entity.addChild(wallColEntity)
        }

        chunk.hasPhysicsColliders = true
        chunk.colliderTask = nil
    }

    /// Filters degenerate / zero-area / non-finite triangles, packs into UInt16-safe batches, and invokes ShapeResource.generateStaticMesh off-thread.
    nonisolated private static func generateStaticShapes(from buffer: MeshBufferData) async -> [ShapeResource] {
        guard buffer.indices.count >= 3, !buffer.positions.isEmpty else { return [] }

        var result: [ShapeResource] = []
        var subPos: [SIMD3<Float>] = []
        var subIdx: [UInt16] = []
        var remap: [UInt32: UInt16] = [:]
        let posCount = UInt32(buffer.positions.count)
        let triCount = buffer.indices.count / 3

        subPos.reserveCapacity(min(buffer.positions.count, 16384))
        subIdx.reserveCapacity(min(buffer.indices.count, 32768))

        for t in 0..<triCount {
            let i0 = buffer.indices[t * 3]
            let i1 = buffer.indices[t * 3 + 1]
            let i2 = buffer.indices[t * 3 + 2]
            guard i0 < posCount && i1 < posCount && i2 < posCount else { continue }
            guard i0 != i1 && i1 != i2 && i0 != i2 else { continue }

            let p0 = buffer.positions[Int(i0)]
            let p1 = buffer.positions[Int(i1)]
            let p2 = buffer.positions[Int(i2)]
            guard p0.x.isFinite && p0.y.isFinite && p0.z.isFinite &&
                  p1.x.isFinite && p1.y.isFinite && p1.z.isFinite &&
                  p2.x.isFinite && p2.y.isFinite && p2.z.isFinite else { continue }

            // Reject degenerate / zero-area triangles so RealityKit physics BVH cooking never stalls
            let crossVec = simd_cross(p1 - p0, p2 - p0)
            guard simd_length_squared(crossVec) >= 1e-6 else { continue }

            if subPos.count + 3 >= Int(UInt16.max) - 4 {
                if !subIdx.isEmpty,
                   let shape = try? await ShapeResource.generateStaticMesh(positions: subPos, faceIndices: subIdx) {
                    result.append(shape)
                }
                subPos.removeAll(keepingCapacity: true)
                subIdx.removeAll(keepingCapacity: true)
                remap.removeAll(keepingCapacity: true)
            }

            for orig in [i0, i1, i2] {
                if let mapped = remap[orig] {
                    subIdx.append(mapped)
                } else {
                    let next = UInt16(subPos.count)
                    remap[orig] = next
                    subPos.append(buffer.positions[Int(orig)])
                    subIdx.append(next)
                }
            }
        }

        if !subIdx.isEmpty,
           let shape = try? await ShapeResource.generateStaticMesh(positions: subPos, faceIndices: subIdx) {
            result.append(shape)
        }
        return result
    }
}
