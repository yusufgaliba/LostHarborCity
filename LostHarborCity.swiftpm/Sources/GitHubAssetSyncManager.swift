import Foundation

// MARK: - Remote GitHub Asset Manifest Schema

struct RemoteAssetManifest: Decodable, Sendable {
    let version: Int?
    let baseURL: String?
    let slots: [String: ManifestEntry]

    enum ManifestEntry: Decodable, Sendable {
        case single(String)
        case list([String])

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let singleStr = try? container.decode(String.self) {
                self = .single(singleStr)
            } else if let array = try? container.decode([String].self) {
                self = .list(array)
            } else {
                self = .single("")
            }
        }

        var urls: [String] {
            switch self {
            case .single(let s): return s.isEmpty ? [] : [s]
            case .list(let arr): return arr.filter { !$0.isEmpty }
            }
        }
    }
}

// MARK: - Non-Blocking Background GitHub Asset Sync Manager

@MainActor
final class GitHubAssetSyncManager {
    static let manifestURLDefaultsKey = "com.lostharbor.githubManifestURL"
    static let defaultManifestURL = "https://raw.githubusercontent.com/yusufgaliba/LostHarborCity/main/RemoteAssets/manifest.json"

    private let assetManager: AssetImporterManager
    private let session: URLSession

    var manifestURLString: String {
        get {
            UserDefaults.standard.string(forKey: Self.manifestURLDefaultsKey) ?? Self.defaultManifestURL
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            UserDefaults.standard.set(trimmed.isEmpty ? Self.defaultManifestURL : trimmed, forKey: Self.manifestURLDefaultsKey)
        }
    }

    init(assetManager: AssetImporterManager) {
        self.assetManager = assetManager
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 45
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: config)
    }

    /// Queries the configured GitHub manifest in the background for any slot missing from bundled GameAssets/ and ImportedModels/.
    /// Fails silently on offline / 404 so startup is NEVER blocked.
    func syncMissingAssetsInBackground(
        forceAll: Bool = false,
        onStatus: ((String) -> Void)? = nil
    ) async -> Int {
        guard let manifestURL = URL(string: manifestURLString),
              manifestURL.scheme == "https" || manifestURL.scheme == "http" else {
            onStatus?("Geçersiz manifest bağlantısı")
            return 0
        }

        onStatus?("GitHub manifest sorgulanıyor...")

        let data: Data
        do {
            let (downloaded, response) = try await session.data(from: manifestURL)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                onStatus?("Çevrimdışı veya uzak manifest bulunamadı (yerel modeller aktif)")
                return 0
            }
            data = downloaded
        } catch {
            onStatus?("Çevrimdışı mod (yerel modeller aktif)")
            return 0
        }

        guard let manifest = try? JSONDecoder().decode(RemoteAssetManifest.self, from: data) else {
            onStatus?("Manifest JSON okunamadı")
            return 0
        }

        let base = manifest.baseURL.flatMap { URL(string: $0) }
        var downloadedCount = 0

        for (slotKey, entry) in manifest.slots {
            if !forceAll && assetManager.hasAsset(for: slotKey) {
                continue
            }

            let rawURLs = entry.urls
            for (idx, raw) in rawURLs.enumerated() {
                guard let resolvedURL = resolveURL(raw, base: base) else { continue }
                let cacheFilename = rawURLs.count > 1 ? "\(slotKey)_\(idx).usdz" : "\(slotKey).usdz"
                let cacheTarget = assetManager.cachedModelsDirectory.appendingPathComponent(cacheFilename)

                do {
                    let (tempURL, resp) = try await session.download(from: resolvedURL)
                    guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                        continue
                    }
                    if FileManager.default.fileExists(atPath: cacheTarget.path) {
                        try? FileManager.default.removeItem(at: cacheTarget)
                    }
                    try FileManager.default.moveItem(at: tempURL, to: cacheTarget)
                    await assetManager.registerDownloadedOrImportedFile(
                        url: cacheTarget,
                        slotKey: slotKey,
                        source: .githubCached
                    )
                    downloadedCount += 1
                    onStatus?("İndirildi: \(AssetImporterManager.turkishLabel(for: slotKey))")
                } catch {
                    // Fail silently per slot so remaining models still sync cleanly
                    continue
                }
            }
        }

        if downloadedCount > 0 {
            onStatus?("\(downloadedCount) uzak .usdz modeli sahneye yüklendi")
        } else {
            onStatus?("Tüm mevcut modeller güncel")
        }
        return downloadedCount
    }

    private func resolveURL(_ raw: String, base: URL?) -> URL? {
        if raw.hasPrefix("http://") || raw.hasPrefix("https://") {
            return URL(string: raw)
        }
        if let base {
            return base.appendingPathComponent(raw)
        }
        return nil
    }
}
