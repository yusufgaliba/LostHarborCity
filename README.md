# Lost Harbor City (`LostHarborCity.swiftpm`)

GTA IV ve Mafia atmosferinden ilham alan, **iPadOS 18+ / iPadOS 26+** ve **TestFlight** uyumlu, %100 saf Apple framework'leriyle (`SwiftUI`, `RealityKit`, `AVFoundation`, `CoreGraphics`, `UniformTypeIdentifiers`, `GameController`, `simd`) geliştirilmiş açık dünya sürüş ve araç çalma (carjacking) oyunu.

## iPad'de Açma ve Çalıştırma (Swift Playgrounds / Xcode)

1. Bu repoyu **Code → Download ZIP** ile iPad'inize veya Mac'inize indirin (veya `git clone https://github.com/yusufgaliba/LostHarborCity.git` ile klonlayın).
2. Arşivi çıkarttıktan sonra **`LostHarborCity.swiftpm`** paketini doğrudan **Swift Playgrounds** (iPadOS) veya **Xcode 16+ / 26+** (macOS) ile açın.
3. Çalıştırın veya App Store Connect / TestFlight'a yükleyin.

## Öne Çıkan Özellikler

- **10.000m × 10.000m Grid Olmayan Açık Dünya ("Lost Harbor"):** Diyagonal nehir/liman kanalı (`waterY = -2.5m`), **Liman Asma Köprüsü**, **Kuzey Kemer Köprüsü**, `+7.5m` **Yükseltilmiş Çevre Viyadüğü** ve 4 rampa, Downtown Anıt Meydanı kavşağı, Eski Tuğla Mahallesi sokakları, `+32m` Kuzeybatı Tepe Seyir Yolu virajları ve 6 Türkçe bölge.
- **400m × 400m Chunk Akışı & Fiziksel 14cm Kaldırımlar:** `MeshDescriptor` prosedürel yol/bina üretimi, materyal bazlı birleştirme ve `Task.detached` üzerinde asenkron `ShapeResource.generateStaticMesh` çarpıştırıcıları.
- **Gerçekçi 4 Tekerlek Raycast Süspansiyon & Pacejka Lastik Fiziği:** Gövde yatması (body roll), gazda arkaya çökme (squat), frende öne eğilme (nose-dive), arka itiş drift, el freni, 6 farklı araç sınıfı ve `AVAudioEngine` prosedürel motor/lastik/siren/korna sesi.
- **Yaya Kontrolü, AI Trafik, Carjacking (`[BİN / ÇAL]`) & 3 Yıldızlı Polis Takibi:** Ağırlıklı yaya fiziği, 16 AI trafik/polis aracı, 28 kaldırım yayası, sürücü çekip çıkarma ve `Aranma Seviyesi` takibi.
- **Prosedürel PBR Dokular & Dinamik Hava Durumu:** `Gündüz`, `Gün Batımı` ve ıslak yansımalı + yağmurlu `Yağmurlu Gece` modları.
- **Dahili `.usdz` Modeller + Asset Studio + GitHub Senkronizasyonu:** `GameAssets/` içinde hazır `car_sports.usdz`, `car_suv.usdz` ve `player.usdz` modelleri; oyun içi `.fileImporter` ve `RemoteAssets/manifest.json` üzerinden arka plan model senkronizasyonu.
- **Türkçe iPadOS HUD & Gamepad Desteği:** Canlı `Canvas` minimap, sanal analog joystick, tuş/direksiyon modu, kademeli pedallar, `Sürüş Ayarları` çekmecesi ve Xbox/PlayStation `GameController` desteği.
