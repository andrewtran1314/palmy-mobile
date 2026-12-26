import Foundation

/// Per-account local stores. Everything belonging to a signed-in user
/// lives under `<base>/accounts/<userId>/` — Palmy.sqlite, files/,
/// pending-audio/. A store is never shown or synced for another user.
///
/// `accounts/_unclaimed/` holds pre-gate / anonymous data with no
/// recorded owner; it is claimed by the FIRST account that signs in on
/// this device, otherwise it stays inert.
public enum AccountStore {
    public static let unclaimedId = "_unclaimed"

    public enum StoreError: Error {
        /// claimUnclaimed refused — a real store already sits at the
        /// destination; overwriting it could leak data across accounts.
        case destinationExists
    }

    /// The store dir the app is currently bound to — read by components
    /// that can't take it as a parameter (pending-audio writer).
    public nonisolated(unsafe) static var current: URL =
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

    /// Account dirs present under `<base>/accounts/`. `_`-prefixed names
    /// (_unclaimed, _claimed-*, _imported-*) are bookkeeping, not accounts.
    public static func accountIds(base: URL) -> [String] {
        let accounts = base.appendingPathComponent("accounts", isDirectory: true)
        return (try? FileManager.default.contentsOfDirectory(atPath: accounts.path))?
            .filter { !$0.hasPrefix("_") && !$0.hasPrefix(".") } ?? []
    }

    /// Does the unclaimed store hold user data that was never claimed?
    /// An owner marker means it was already claimed or imported — inert.
    public static func unclaimedHasData(base: URL) -> Bool {
        let dir = storeDir(base: base, accountId: unclaimedId)
        if owner(of: dir) != nil { return false }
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

    /// Runs at init before any store opens: a `_unclaimed` dir stamped
    /// with an owner was already claimed — rename it aside as a backup
    /// (`_claimed-<owner>-<ts>`) so a fresh unclaimed store starts clean.
    /// Never deleted.
    public static func retireClaimedUnclaimed(base: URL) {
        let fm = FileManager.default
        let dir = storeDir(base: base, accountId: unclaimedId)
        guard let owner = owner(of: dir),
              fm.fileExists(atPath: dir.path) else { return }
        let ts = Int(Date().timeIntervalSince1970)
        let backup = base.appendingPathComponent(
            "accounts/_claimed-\(owner)-\(ts)", isDirectory: true)
        try? fm.moveItem(at: dir, to: backup)
    }

    /// First sign-in claim: COPIES the unclaimed store's contents into
    /// the new account's folder (the unclaimed db may still be open — the
    /// caller checkpoints first) and stamps BOTH dirs with the owner so
    /// `_unclaimed` becomes inert and is retired on the next launch.
    /// Throws `StoreError.destinationExists` when a store already sits at
    /// `accounts/<userId>/` — never removed, never clobbered.
    public static func claimUnclaimed(base: URL, userId: String) throws {
        let fm = FileManager.default
        let src = storeDir(base: base, accountId: unclaimedId)
        let dest = storeDir(base: base, accountId: userId)
        if hasStore(at: dest) { throw StoreError.destinationExists }
        try? fm.createDirectory(at: dest, withIntermediateDirectories: true)
        if fm.fileExists(atPath: src.path),
           let names = try? fm.contentsOfDirectory(atPath: src.path) {
            for name in names where name != "owner" {
                let from = src.appendingPathComponent(name)
                let to = dest.appendingPathComponent(name)
                guard !fm.fileExists(atPath: to.path) else { continue }
                try? fm.copyItem(at: from, to: to)
            }
        }
        stampOwner(dest, userId)
        stampOwner(src, userId)
    }
}
