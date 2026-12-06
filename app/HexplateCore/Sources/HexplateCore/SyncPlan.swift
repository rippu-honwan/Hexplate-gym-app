import Foundation

/// Decides how a sync reconciles the server's copy with the local document, based on the revision
/// this device last synced (`base`) and what the server currently holds.
public enum SyncPlan: String, Sendable {
    case upToDate, push, adopt, merge

    /// The revision and write id of the server copy this device last held, and the local `_ts` then.
    public struct Base: Codable, Equatable, Sendable {
        public var rev: Int
        public var wid: String?
        public var ts: Double
        public init(rev: Int, wid: String?, ts: Double) { self.rev = rev; self.wid = wid; self.ts = ts }
    }

    /// `server` nil: the server has no document yet. A first sync always merges so nothing on either
    /// side is silently overwritten.
    public static func decide(base: Base?, localTs: Double, rev: Int, server: [String: JSONValue]?) -> SyncPlan {
        guard let server else { return .push }
        guard let base else { return .merge }
        let wid = server["_wid"]?.stringValue
        let moved = rev != base.rev || (base.wid != nil && wid != nil && wid != base.wid)
        let changed = localTs > base.ts
        if !moved { return changed ? .push : .upToDate }
        let wids = server["_wids"]?.arrayValue?.compactMap(\.stringValue) ?? []
        let descends = base.wid == nil || wid == nil || wid == base.wid || wids.contains(base.wid!)
        return descends && !changed ? .adopt : .merge
    }
}
