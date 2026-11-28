import Foundation

/// Custom entitlements over a profile's. iOS kills an app at launch whose
/// signature claims an entitlement its embedded profile does not grant, so a
/// custom file can only choose among what the profile allows: a key the
/// profile lacks, a capability it does not turn on, or a value outside its
/// patterns is dropped and reported rather than signed.
public enum Entitlements {
    public struct Merge: Equatable, Sendable {
        public let entitlements: [String: PlistValue]
        /// Keys left out or narrowed because the profile cannot grant them, sorted.
        public let refusedKeys: [String]
    }

    /// The profile sets these per signature; zsign rewrites
    /// application-identifier for each bundle anyway.
    static let profileOwnedKeys: Set<String> = ["application-identifier", "com.apple.developer.team-identifier"]

    public static func merge(custom: [String: PlistValue], over profile: [String: PlistValue]) -> Merge {
        var merged = profile
        var refused: [String] = []
        for (key, value) in custom {
            guard let granted = profile[key], !profileOwnedKeys.contains(key) else {
                if profile[key] != value { refused.append(key) }
                continue
            }
            switch allowed(value, within: granted) {
            case .some(let kept):
                merged[key] = kept
                if kept != value { refused.append(key) }
            case .none:
                refused.append(key)
            }
        }
        return Merge(entitlements: merged, refusedKeys: refused.sorted())
    }

    /// The part of `value` the profile's `granted` allows; nil for none of it.
    private static func allowed(_ value: PlistValue, within granted: PlistValue) -> PlistValue? {
        switch (value, granted) {
        case (.bool(let wanted), .bool(let grant)):
            // Asking for less is always allowed; more only when granted.
            return !wanted || grant ? value : nil
        case (.string(let wanted), _):
            return patterns(granted).contains { matches(wanted, $0) } ? value : nil
        case (.array(let items), _):
            let patterns = patterns(granted)
            let kept = items.filter { item in
                guard let string = item.stringValue else { return granted.arrayValue?.contains(item) == true }
                return patterns.contains { matches(string, $0) }
            }
            return kept.isEmpty && !items.isEmpty ? nil : .array(kept)
        default:
            return value == granted ? value : nil
        }
    }

    private static func patterns(_ granted: PlistValue) -> [String] {
        switch granted {
        case .string(let value): return [value]
        case .array(let values): return values.compactMap(\.stringValue)
        default: return []
        }
    }

    /// Profiles grant "TEAM.*" style patterns: a trailing * matches any rest.
    private static func matches(_ value: String, _ pattern: String) -> Bool {
        if pattern.hasSuffix("*") { return value.hasPrefix(pattern.dropLast()) }
        return value == pattern
    }

    /// The app groups a signature or profile lists.
    static func appGroups(_ entitlements: [String: PlistValue]) -> [String] {
        entitlements["com.apple.security.application-groups"]?.arrayValue?.compactMap(\.stringValue) ?? []
    }

    /// The groups in `declared` the profile's entitlements do not grant.
    static func ungrantedAppGroups(_ declared: [String], profile: [String: PlistValue]) -> [String] {
        let granted = appGroups(profile)
        return declared.filter { group in !granted.contains { matches(group, $0) } }
    }
}
