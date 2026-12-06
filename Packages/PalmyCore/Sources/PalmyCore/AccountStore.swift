import Foundation

/// Per-account local stores. Everything belonging to a signed-in user
/// lives under `<base>/accounts/<userId>/` — Palmy.sqlite, files/,
/// pending-audio/. A store is never shown or synced for another user.
///
/// `accounts/_unclaimed/` holds pre-gate / anonymous data with no
/// recorded owner; it is claimed by the FIRST account that signs in on
/// this device, otherwise it stays inert and can be imported from
/// Settings.
public enum AccountStore {
    public static let unclaimedId = "_unclaimed"

    /// The store dir the app is currently bound to — read by components
    /// that can't take it as a parameter (pending-audio writer).
    public static var current: URL =
        FileManager.default.urls(for: .documentDirectory,
                                 in: .userDomainMask).first!

    public static func storeDir(base: URL, accountId: String) -> URL {
        base.appendingPathComponent("accounts/\(accountId)", isDirectory: true)
    }

    public static func ownerMarker(_ dir: URL) -> URL {
        dir.appendingPathComponent("owner")
    }

    /// Recorded owner of a store dir (nil = never claimed / unclaimed).
    public static func owner(of dir: URL) -> String? {
        guard let s = try? String(contentsOf: ownerMarker(dir), encoding: .utf8)
        else { return nil }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    public static func stampOwner(_ dir: URL, _ id: String) {
        try? id.write(to: ownerMarker(dir), atomically: true, encoding: .utf8)
    }

    public static func hasStore(at dir: URL) -> Bool {
        FileManager.default.fileExists(
            atPath: dir.appendingPathComponent("Palmy.sqlite").path)
    }

    /// Account dirs present under `<base>/accounts/` (excluding _unclaimed).
    public static func accountIds(base: URL) -> [String] {
        let accounts = base.appendingPathComponent("accounts", isDirectory: true)
        return (try? FileManager.default.contentsOfDirectory(atPath: accounts.path))?
            .filter { $0 != unclaimedId && !$0.hasPrefix(".") } ?? []
    }

    /// Does the unclaimed store hold any user data?
    public static func unclaimedHasData(base: URL) -> Bool {
        let dir = storeDir(base: base, accountId: unclaimedId)
        if hasStore(at: dir) { return true }
        return (try? FileManager.default.contentsOfDirectory(
            atPath: dir.appendingPathComponent("files").path))?
            .isEmpty == false
    }

    /// One-time migration: the pre-per-account store lived at the root
    /// (`Palmy.sqlite`, `files/`, `pending-audio/`). It moves into
    /// `accounts/<ownerId>/` when an owner is recorded, else
    /// `accounts/_unclaimed/` — never shown or synced for just anyone.
    /// Returns the account id the legacy store landed in, or nil if there
    /// was nothing to migrate.
    @discardableResult
    public static func migrateLegacy(base: URL, ownerId: String?) -> String? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: base.appendingPathComponent("Palmy.sqlite").path)
        else { return nil }
        let id = ownerId ?? unclaimedId
        let dest = storeDir(base: base, accountId: id)
        try? fm.createDirectory(at: dest, withIntermediateDirectories: true)
        for name in ["Palmy.sqlite", "Palmy.sqlite-wal", "Palmy.sqlite-shm",
                     "files", "pending-audio", "framegap.log"] {
            let src = base.appendingPathComponent(name)
            guard fm.fileExists(atPath: src.path) else { continue }
            try? fm.moveItem(at: src,
                             to: dest.appendingPathComponent(name))
        }
        if let ownerId, !ownerId.isEmpty { stampOwner(dest, ownerId) }
        return id
    }

    /// First sign-in claim: moves the unclaimed store's contents into the
    /// new account's folder (used when it holds the device owner's
    /// pre-gate data).
    public static func claimUnclaimed(base: URL, userId: String) throws {
        let fm = FileManager.default
        let src = storeDir(base: base, accountId: unclaimedId)
        let dest = storeDir(base: base, accountId: userId)
        if fm.fileExists(atPath: dest.path) {
            try fm.removeItem(at: dest)
        }
        try fm.moveItem(at: src, to: dest)
        stampOwner(dest, userId)
    }
}
