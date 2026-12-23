import Foundation

/// "0.3.0", "v0.4.0-beta.2". A pre-release sorts below its release; parts
/// compare as numbers (0.10 > 0.9).
struct ReleaseVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    let core: [Int]
    let prerelease: [String]

    init?(_ text: String) {
        let parts = (text.hasPrefix("v") ? String(text.dropFirst()) : text).split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let numbers = (parts.first ?? "").split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard numbers.count == 3, numbers.allSatisfy({ $0 != nil }) else { return nil }
        core = numbers.compactMap { $0 }
        prerelease = parts.count > 1 ? parts[1].split(separator: ".", omittingEmptySubsequences: false).map(String.init) : []
        guard !prerelease.contains("") else { return nil }
    }

    var description: String { core.map(String.init).joined(separator: ".") + (prerelease.isEmpty ? "" : "-" + prerelease.joined(separator: ".")) }

    var label: String { "v\(description)" }

    static func < (a: ReleaseVersion, b: ReleaseVersion) -> Bool {
        if a.core != b.core { return a.core.lexicographicallyPrecedes(b.core) }
        if a.prerelease.isEmpty || b.prerelease.isEmpty { return !a.prerelease.isEmpty && b.prerelease.isEmpty }
        for (x, y) in zip(a.prerelease, b.prerelease) where x != y {
            if let x = Int(x), let y = Int(y) { return x < y }
            return x < y
        }
        return a.prerelease.count < b.prerelease.count
    }
}

/// A release newer than this app, and what its archive must hash to.
struct ReleaseInfo: Equatable, Sendable {
    let version: ReleaseVersion
    let page: URL
    let archive: URL
    let hash: String
}

/// Where releases are read from. The checks and a development build bring
/// their own.
struct ReleaseSource: Sendable {
    /// `…/releases`
    let base: URL
    /// Where `…/releases/latest` leads.
    let latestPage: @Sendable () async throws -> URL
    let read: @Sendable (URL) async throws -> Data

    /// GitHub's pages, not its API: an API request without a login counts
    /// against 60 an hour for the whole network address (CommandCenter 2.3.0
    /// answered "HTTP 403"). GitHub leaves pre-releases out of `latest`.
    static func web(_ base: URL) -> ReleaseSource {
        let settings = URLSessionConfiguration.ephemeral
        settings.requestCachePolicy = .reloadIgnoringLocalCacheData
        settings.timeoutIntervalForRequest = 30
        settings.timeoutIntervalForResource = 15 * 60
        let session = URLSession(configuration: settings)
        return ReleaseSource(base: base) {
            var request = URLRequest(url: base.appendingPathComponent("latest"))
            request.httpMethod = "HEAD"
            let (_, response) = try await session.data(for: request)
            try accept(response)
            return response.url ?? base
        } read: { url in
            let (data, response) = try await session.data(from: url)
            try accept(response)
            return data
        }
    }

    /// `<folder>/latest` holds the version, `<folder>/download/v…/` the files.
    static func folder(_ base: URL) -> ReleaseSource {
        ReleaseSource(base: base) {
            let version = try String(contentsOf: base.appendingPathComponent("latest"), encoding: .utf8)
            return base.appendingPathComponent("tag/v\(version)")
        } read: { try Data(contentsOf: $0) }
    }

    private static func accept(_ response: URLResponse) throws {
        guard let status = (response as? HTTPURLResponse)?.statusCode, status != 200 else { return }
        throw UpdateError.feed("HTTP \(status)")
    }
}

/// The newest release and the names of its files (`scripts/make-assets.sh`).
enum UpdateFeed {
    static func archiveName(_ version: ReleaseVersion) -> String { "AI-Barracks-WatchTower-\(version).app.tar.gz" }
    static func sumsName(_ version: ReleaseVersion) -> String { "SHA256SUMS-\(version).txt" }

    /// `…/releases/tag/v0.3.0` → 0.3.0. Anything else (no release yet, a
    /// sign-in page of the network) is not a release. The path may change
    /// with the repository's name; the site does not.
    static func version(at page: URL, of base: URL) -> ReleaseVersion? {
        page.host == base.host && page.deletingLastPathComponent().lastPathComponent == "tag" ? ReleaseVersion(page.lastPathComponent) : nil
    }

    /// The hash a SHA256SUMS file gives for `name` ("<hex>  <name>").
    static func hash(in sums: String, for name: String) -> String? {
        for line in sums.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: " ").map(String.init)
            if fields.count == 2, fields[1] == name, fields[0].count == 64, fields[0].allSatisfy(\.isHexDigit) { return fields[0].lowercased() }
        }
        return nil
    }

    /// nil when `current` is the newest. Its hash is read before it is
    /// offered: a release without the files for this is not on offer.
    static func newer(than current: ReleaseVersion, from source: ReleaseSource) async throws -> ReleaseInfo? {
        let page = try await source.latestPage()
        guard let version = version(at: page, of: source.base) else { throw UpdateError.feed("릴리스를 찾지 못함") }
        guard version > current else { return nil }
        let files = source.base.appendingPathComponent("download/\(page.lastPathComponent)")
        let sums = String(decoding: try await source.read(files.appendingPathComponent(sumsName(version))), as: UTF8.self)
        guard let hash = hash(in: sums, for: archiveName(version)) else { throw UpdateError.feed("v\(version)에 업데이트용 파일이 없음") }
        return ReleaseInfo(version: version, page: page, archive: files.appendingPathComponent(archiveName(version)), hash: hash)
    }
}

enum UpdateError: Error, Equatable {
    case feed(String), download(String), hashMismatch, archive(String), wrongApp(String), needsSystem(String), damaged(String)
    case notWritable(String), keptCopy, swap(String)

    var message: String {
        switch self {
        case let .feed(why): "최신 버전을 확인하지 못했습니다. (\(why))"
        case let .download(why): "내려받지 못했습니다. (\(why))"
        case .hashMismatch: "내려받은 파일이 SHA256SUMS와 다릅니다. 설치하지 않았습니다."
        case let .archive(why): "압축을 풀지 못했습니다. (\(why))"
        case let .wrongApp(why): "받은 앱이 이 앱이 아닙니다. 설치하지 않았습니다. (\(why))"
        case let .needsSystem(version): "새 버전에는 macOS \(version) 이상이 필요합니다. 설치하지 않았습니다."
        case let .damaged(why): "받은 앱의 \(why). 설치하지 않았습니다."
        case let .notWritable(folder): "\(folder)에 있는 앱을 바꿀 권한이 없습니다. 앱을 응용 프로그램 폴더로 옮기거나 릴리스 페이지에서 직접 받아 주세요."
        case .keptCopy: "업데이트할 때 남겨 둔 이전 버전입니다. 응용 프로그램 폴더의 앱을 열어 업데이트해 주세요."
        case let .swap(why): "앱을 바꾸지 못했습니다. 원래 앱은 그대로 있습니다. (\(why))"
        }
    }
}
