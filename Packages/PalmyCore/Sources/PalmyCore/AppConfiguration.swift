import Foundation

public struct AppVersion: Comparable, Sendable {
    private let components: [Int]

    public init?(_ value: String) {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        let numbers = parts.compactMap { part -> Int? in
            guard (1...5).contains(part.count), part.utf8.allSatisfy({ (48...57).contains($0) }),
                  part == "0" || part.first != "0" else { return nil }
            return Int(part)
        }
        guard numbers.count == parts.count else { return nil }
        components = numbers + Array(repeating: 0, count: 3 - numbers.count)
    }

    public var canonical: String { components.map(String.init).joined(separator: ".") }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.components.lexicographicallyPrecedes(rhs.components)
    }
}

public struct AppConfiguration: Decodable, Sendable {
    public struct LocalizedCopy: Decodable, Sendable {
        public let en: String
        public let vi: String

        public func text(locale: Locale) -> String {
            locale.language.languageCode?.identifier == "vi" ? vi : en
        }
    }

    public struct Announcement: Decodable, Sendable, Identifiable {
        public enum Severity: String, Decodable, Sendable { case info, important, maintenance }
        public let id: String
        public let severity: Severity
        public let title: LocalizedCopy
        public let body: LocalizedCopy
        public let ctaLabel: LocalizedCopy?
        private let ctaUrl: URL?
        private let expiresAt: String?

        public var link: URL? { AppConfiguration.secureURL(ctaUrl) }

        public func isActive(at date: Date) -> Bool {
            guard let expiresAt else { return true }
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions.insert(.withFractionalSeconds)
            let expiry = formatter.date(from: expiresAt) ?? ISO8601DateFormatter().date(from: expiresAt)
            return expiry.map { $0 > date } ?? false
        }
    }

    public let minSupportedVersion: String?
    public let latestVersion: String?
    private let appStoreUrl: URL?
    public let announcement: Announcement?

    public var storeLink: URL? {
        guard let url = Self.secureURL(appStoreUrl), url.host == "apps.apple.com", url.port == nil,
              url.pathComponents.last?.range(of: "^id[0-9]+$", options: .regularExpression) != nil else { return nil }
        return url
    }

    public func requiredUpdate(current: AppVersion?, freshlyFetched: Bool, online: Bool) -> URL? {
        guard freshlyFetched, online, let current,
              let minimum = minSupportedVersion.flatMap(AppVersion.init), current < minimum else { return nil }
        return storeLink
    }

    public func availableUpdate(current: AppVersion?) -> (version: AppVersion, url: URL)? {
        guard let current, let latest = latestVersion.flatMap(AppVersion.init), current < latest,
              let storeLink else { return nil }
        return (latest, storeLink)
    }

    private static func secureURL(_ url: URL?) -> URL? {
        guard let url, url.scheme == "https", url.host?.isEmpty == false,
              url.user == nil, url.password == nil else { return nil }
        return url
    }
}
