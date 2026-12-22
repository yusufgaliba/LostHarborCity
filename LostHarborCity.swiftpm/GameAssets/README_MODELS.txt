LOST HARBOR CITY — BUNDLED USDZ MODEL CONVENTIONS (GameAssets/)
=================================================================

Place any `.usdz` 3D models directly inside `GameAssets/` using the naming
conventions below. They are automatically discovered on launch from both
`Bundle.module` and `Bundle.main` (compatible with Swift Playgrounds and TestFlight).

All loaded models are automatically normalized to real-world meters, aligned to
+Z forward with ground contact at Y = 0, and car wheel sub-meshes
(`wheel`, `tire`, `tyre`, `rim`, `fl`, `fr`, `rl`, `rr`) are auto-bound to the
live 4-wheel raycast suspension & steering physics engine.

CHARACTERS:
  - player.usdz                  -> Player Character (~1.78m)
  - npc_police.usdz              -> Police Officer NPC (~1.78m)
  - npc_*.usdz                   -> Civilian Pedestrian Pool (any count, e.g. npc_01.usdz)

VEHICLES:
  - car_sedan.usdz               -> Classic Heavy Mafia Sedan (~4.85m)
  - car_muscle.usdz              -> Muscle Coupe (~4.68m)
  - car_taxi.usdz                -> Yellow City Taxi (~4.72m)
  - car_police.usdz              -> Police Cruiser (~4.82m)
  - car_suv.usdz                 -> Heavy SUV (~5.02m)
  - car_sports.usdz              -> Sports Coupe (~4.52m)
  - car_*.usdz                   -> Extra vehicle variants

DISTRICT ARCHITECTURE POOL:
  - building_downtown*.usdz      -> Downtown Finans Merkezi towers
  - building_brick*.usdz         -> Eski Tuğla Mahallesi brownstones
  - building_warehouse*.usdz     -> Ağır Sanayi & Liman warehouses

RUNTIME OVERRIDES & GITHUB SYNC:
  - Import any `.usdz` directly on iPad via the in-game "Asset Studio" drawer
    (persisted under Documents/ImportedModels/).
  - Configure `RemoteAssets/manifest.json` URL in "Asset Studio" to download
    missing `.usdz` models in the background (cached in Documents/CachedModels/).
