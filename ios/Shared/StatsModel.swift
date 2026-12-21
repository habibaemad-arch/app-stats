import Foundation
import CryptoKit
import CommonCrypto
import Security

/// Where the scheduled job publishes the encrypted figures (public repo habibaemad-arch/app-stats, GitHub Pages).
enum StatsConfig {
    static let url = URL(string: "https://habibaemad-arch.github.io/app-stats/stats.json")!
    static let keychainService = "com.emad.appstats"
    static let keychainAccount = "passphrase"
    /// "<TEAMID>.com.emad.appstats.shared": shared by the app and its widget.
    static var accessGroup: String? {
        guard let prefix = Bundle.main.object(forInfoDictionaryKey: "AppIdentifierPrefix") as? String,
              prefix.count > 2, !prefix.contains("$") else { return nil }
        return prefix + "com.emad.appstats.shared"
    }
}

// MARK: - Data

struct StatRow: Codable, Hashable {
    let d: String          // yyyy-MM-dd
    let src: String        // apple | play | admob
    let app: String
    let id: String
    var downloads: Int?
    var active: Int?
    var earnings: Double?
    var impressions: Int?
}

struct AppTotal: Codable, Identifiable {
    let id: String
    let app: String
    let earnings: Double
    let impressions: Int
    let since: String
}

struct StatsFile: Codable {
    let generated: String
    let currency: String
    let errors: [String: String]
    let notes: [String]
    let rows: [StatRow]
    var totals: [String: [AppTotal]]? = nil

    var generatedDate: Date? { ISO8601DateFormatter().date(from: generated) }
}

struct Envelope: Codable {
    let v: Int
    let iter: Int
    let salt: String
    let box: String
}

enum StatsError: LocalizedError {
    case badPassphrase, badFile, network(String)
    var errorDescription: String? {
        switch self {
        case .badPassphrase: return "The passphrase does not open the stats file."
        case .badFile: return "The stats file could not be read."
        case .network(let m): return m
        }
    }
}

enum StatsCrypto {
    static func key(passphrase: String, salt: Data, iterations: Int) -> SymmetricKey {
        var out = [UInt8](repeating: 0, count: 32)
        let pw = Array(passphrase.utf8)
        _ = salt.withUnsafeBytes { s in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                 pw.map { Int8(bitPattern: $0) }, pw.count,
                                 s.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                 CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iterations),
                                 &out, out.count)
        }
        return SymmetricKey(data: out)
    }

    static func open(_ data: Data, passphrase: String) throws -> StatsFile {
        guard let env = try? JSONDecoder().decode(Envelope.self, from: data),
              let salt = Data(base64Encoded: env.salt),
              let box = Data(base64Encoded: env.box) else { throw StatsError.badFile }
        let key = key(passphrase: passphrase, salt: salt, iterations: env.iter)
        guard let sealed = try? AES.GCM.SealedBox(combined: box),
              let plain = try? AES.GCM.open(sealed, using: key) else { throw StatsError.badPassphrase }
        guard let file = try? JSONDecoder().decode(StatsFile.self, from: plain) else { throw StatsError.badFile }
        return file
    }
}

// MARK: - Keychain (passphrase only; shared with the widget)

enum Keychain {
    private static func base() -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: StatsConfig.keychainService,
                                kSecAttrAccount as String: StatsConfig.keychainAccount]
        if let g = StatsConfig.accessGroup { q[kSecAttrAccessGroup as String] = g }
        return q
    }
    static func read() -> String? {
        var q = base()
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func save(_ value: String) {
        SecItemDelete(base() as CFDictionary)
        var q = base()
        q[kSecValueData as String] = Data(value.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(q as CFDictionary, nil)
    }
    static func delete() { SecItemDelete(base() as CFDictionary) }
}

// MARK: - Loading

enum StatsLoader {
    static func fetch(passphrase: String) async throws -> StatsFile {
        var req = URLRequest(url: StatsConfig.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        let data: Data
        do {
            let (d, resp) = try await URLSession.shared.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
                throw StatsError.network("The stats file is not published yet.")
            }
            data = d
        } catch let e as StatsError { throw e } catch {
            throw StatsError.network(error.localizedDescription)
        }
        return try StatsCrypto.open(data, passphrase: passphrase)
    }
}

// MARK: - Summaries

struct Summary {
    let file: StatsFile

    static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static func day(_ offset: Int) -> String {
        dayFormatter.string(from: Date().addingTimeInterval(TimeInterval(-offset * 86400)))
    }

    /// Rows whose date is within the last `days` days (0 = today only).
    func rows(_ src: String? = nil, days: Int) -> [StatRow] {
        let from = Summary.day(days)
        return file.rows.filter { (src == nil || $0.src == src!) && $0.d >= from }
    }

    func earnings(days: Int) -> Double { rows("admob", days: days).reduce(0) { $0 + ($1.earnings ?? 0) } }
    func earnings(on day: String) -> Double {
        file.rows.filter { $0.src == "admob" && $0.d == day }.reduce(0) { $0 + ($1.earnings ?? 0) }
    }
    func downloads(_ src: String, days: Int) -> Int { rows(src, days: days).reduce(0) { $0 + ($1.downloads ?? 0) } }

    /// Latest day that has an "active" figure for a store, summed over apps.
    func latestActive(_ src: String) -> (day: String, value: Int)? {
        let r = file.rows.filter { $0.src == src && $0.active != nil }
        guard let last = r.map(\.d).max() else { return nil }
        return (last, r.filter { $0.d == last }.reduce(0) { $0 + ($1.active ?? 0) })
    }

    func latestDay(_ src: String, metric: KeyPath<StatRow, Int?>) -> String? {
        file.rows.filter { $0.src == src && $0[keyPath: metric] != nil }.map(\.d).max()
    }

    struct AppLine: Identifiable {
        let id: String
        let name: String
        let value: Double
        let secondary: Int?
    }

    func perApp(_ src: String, days: Int) -> [AppLine] {
        var acc: [String: (String, Double, Int?)] = [:]
        let latest = latestActiveByApp(src)
        for r in rows(src, days: days) {
            var e = acc[r.id] ?? (r.app, 0, latest[r.id])
            e.1 += src == "admob" ? (r.earnings ?? 0) : Double(r.downloads ?? 0)
            acc[r.id] = e
        }
        return acc.map { AppLine(id: $0.key, name: $0.value.0, value: $0.value.1, secondary: $0.value.2) }
            .sorted { $0.value > $1.value }
    }

    private func latestActiveByApp(_ src: String) -> [String: Int] {
        var out: [String: (String, Int)] = [:]
        for r in file.rows where r.src == src {
            guard let a = r.active else { continue }
            if let cur = out[r.id], cur.0 >= r.d { continue }
            out[r.id] = (r.d, a)
        }
        return out.mapValues(\.1)
    }

    struct DayPoint: Identifiable {
        var id: String { "\(day.timeIntervalSince1970)-\(series)" }
        let day: Date
        let series: String
        let value: Double
    }

    func daily(days: Int, _ value: (StatRow) -> Double?, series: (StatRow) -> String) -> [DayPoint] {
        var acc: [String: Double] = [:]
        for r in file.rows where r.d >= Summary.day(days) {
            guard let v = value(r) else { continue }
            acc[r.d + "|" + series(r), default: 0] += v
        }
        return acc.compactMap { k, v in
            let p = k.split(separator: "|", maxSplits: 1).map(String.init)
            guard let d = Summary.dayFormatter.date(from: p[0]) else { return nil }
            return DayPoint(day: d, series: p[1], value: v)
        }.sorted { $0.day < $1.day }
    }
}

enum Fmt {
    static func money(_ v: Double, _ currency: String = "USD") -> String {
        v.formatted(.currency(code: currency).precision(.fractionLength(v >= 100 ? 0 : 2)))
    }
    static func int(_ v: Int) -> String { v.formatted(.number) }
    static func short(_ day: String) -> String {
        guard let d = Summary.dayFormatter.date(from: day) else { return day }
        return d.formatted(.dateTime.day().month(.abbreviated))
    }
}
