import Foundation
#if os(macOS)
import IOKit
#endif

/// The GUID the Store protocol identifies the machine by. ipatool sends the
/// primary interface's hardware MAC address as 12 uppercase hex digits with the
/// colons removed (pkg/util/machine, mac_address_darwin.go reads it from IOKit,
/// en0 first, so a randomised Wi-Fi address does not change it). Apple ties the
/// sign-in to it, so the value must stay the same for the life of the account.
public enum AppStoreDeviceGUID {
    /// en0's hardware address in ipatool's format, or nil when IOKit has none
    /// (or off macOS).
    public static func hardwareAddress() -> String? {
        #if os(macOS)
        guard let bytes = ioKitMACAddress(bsdName: "en0"), isUsable(bytes) else { return nil }
        return format(bytes)
        #else
        return nil
        #endif
    }

    /// Six random bytes in the same format.
    public static func random() -> String {
        var generator = SystemRandomNumberGenerator()
        return format((0..<6).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }

    /// The hardware address when there is one, else a random GUID saved in
    /// `defaults` under `key` on first use, so it stays the same across launches.
    public static func stable(defaults: UserDefaults = .standard, key: String = "EiderAppStoreGUID") -> String {
        if let hardware = hardwareAddress() { return hardware }
        if let saved = defaults.string(forKey: key), isValid(saved) { return saved }
        let created = random()
        defaults.set(created, forKey: key)
        return created
    }

    /// 12 hex digits, upper or lower case, colons or dashes allowed between bytes.
    public static func normalized(_ guid: String) -> String? {
        let digits = guid.uppercased().filter { $0 != ":" && $0 != "-" }
        return isValid(digits) ? digits : nil
    }

    static func isValid(_ guid: String) -> Bool {
        // ASCII only: isHexDigit also accepts fullwidth forms, and the GUID goes into URLs.
        guid.count == 12 && guid.allSatisfy { $0.isASCII && $0.isHexDigit && ($0.isNumber || $0.isUppercase) }
    }

    static func format(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined()
    }

    static func isUsable(_ bytes: [UInt8]) -> Bool {
        bytes.count == 6 && bytes.contains { $0 != 0 } && !bytes.allSatisfy { $0 == 0xFF }
    }

    #if os(macOS)
    private static func ioKitMACAddress(bsdName: String) -> [UInt8]? {
        guard let matching = IOBSDNameMatching(kIOMainPortDefault, 0, bsdName) else { return nil }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        // The address sits on the interface's parent controller, hence the recursive parent search.
        let options = IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
        guard let property = IORegistryEntrySearchCFProperty(service, kIOServicePlane, "IOMACAddress" as CFString,
                                                             kCFAllocatorDefault, options),
              let data = property as? Data else { return nil }
        return [UInt8](data)
    }
    #endif
}
