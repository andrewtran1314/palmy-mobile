import Foundation

/// Service bucket for the renewals dashboard — inferred from the name, no
/// schema needed. Extend `keywords` to cover more services; anything unknown
/// lands in `.other`.
public enum SubscriptionCategory: String, CaseIterable, Sendable {
    case streaming, music, cloud, software, gaming, news
    case fitness, education, finance, transport, utilities, other

    public var symbol: String {
        switch self {
        case .streaming: return "tv"
        case .music: return "music.note"
        case .cloud: return "icloud"
        case .software: return "command"
        case .gaming: return "gamecontroller"
        case .news: return "newspaper"
        case .fitness: return "figure.run"
        case .education: return "graduationcap"
        case .finance: return "banknote"
        case .transport: return "car"
        case .utilities: return "bolt"
        case .other: return "tag"
        }
    }

    /// Localized display name — resolved at the call site so the label
    /// follows the UI language.
    public var label: String {
        switch self {
        case .streaming: return String(localized: "Streaming")
        case .music: return String(localized: "Music")
        case .cloud: return String(localized: "Cloud storage")
        case .software: return String(localized: "Software & AI")
        case .gaming: return String(localized: "Gaming")
        case .news: return String(localized: "News")
        case .fitness: return String(localized: "Fitness")
        case .education: return String(localized: "Education")
        case .finance: return String(localized: "Finance")
        case .transport: return String(localized: "Transport")
        case .utilities: return String(localized: "Utilities")
        case .other: return String(localized: "Other")
        }
    }

    /// Keyword → category, checked in order; lowercase substring match.
    /// Bilingual (en + vi) — add services here, not elsewhere.
    private static let keywords: [(SubscriptionCategory, [String])] = [
        (.streaming, ["netflix", "youtube", "disney", "hbo", "vieon", "fpt play",
                      "tv360", "apple tv", "prime video", "crunchyroll", "k+",
                      "galaxy play", "mytv"]),
        (.music, ["spotify", "apple music", "zing mp3", "zingmp3", "nhaccuatui",
                  "soundcloud", "tidal", "deezer"]),
        (.cloud, ["icloud", "google one", "google drive", "dropbox", "onedrive",
                  "mega", "backblaze", "drive storage"]),
        (.software, ["chatgpt", "openai", "claude", "gemini", "copilot", "adobe",
                     "notion", "figma", "microsoft", "office 365", "github",
                     "jetbrains", "canva", "1password", "bitwarden", "nordvpn",
                     "vpn", "apple developer", "xcode cloud"]),
        (.gaming, ["playstation", "ps plus", "xbox", "nintendo", "steam",
                   "apple arcade", "geforce now"]),
        (.news, ["medium", "substack", "newspaper", "news ", "báo", "vnexpress",
                 "pressreader"]),
        (.fitness, ["gym", "fitness", "yoga", "strava", "peloton", "apple fitness"]),
        (.education, ["coursera", "udemy", "duolingo", "masterclass", "skillshare",
                      "elsa speak", "khóa học"]),
        (.finance, ["bảo hiểm", "insurance", "bank fee", "phí ngân hàng",
                    "vietnamworks", "linkedin premium"]),
        (.transport, ["grab", "be ", "gojek", "xanh sm", "parking", "vé tháng"]),
        (.utilities, ["điện", "nước", "internet", "wifi", "viettel", "mobifone",
                      "vinaphone", "fpt telecom", "tiền mạng", "data sim",
                      "điện thoại", "mobile plan", "phone bill", "electricity",
                      "water bill"]),
    ]

    public static func infer(_ name: String) -> SubscriptionCategory {
        let n = " " + name.lowercased() + " "
        for (cat, keys) in keywords {
            if keys.contains(where: { n.contains($0) }) { return cat }
        }
        return .other
    }
}
