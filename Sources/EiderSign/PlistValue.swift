import CoreFoundation
import Foundation

/// A property-list value that is Sendable, so certificate details (such as a
/// profile's entitlements) can cross actors as plain values.
public enum PlistValue: Sendable, Hashable {
    case string(String)
    case bool(Bool)
    case integer(Int)
    case real(Double)
    case date(Date)
    case data(Data)
    case array([PlistValue])
    case dictionary([String: PlistValue])

    /// Converts what PropertyListSerialization returns; nil for anything else.
    init?(propertyList value: Any) {
        switch value {
        case let string as String:
            self = .string(string)
        case let number as NSNumber:
            // NSNumber bridges both <true/> and <integer>; only the CFBoolean
            // singleton is a real boolean.
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                self = .bool(number.boolValue)
            } else if CFNumberIsFloatType(number) {
                self = .real(number.doubleValue)
            } else {
                self = .integer(number.intValue)
            }
        case let date as Date:
            self = .date(date)
        case let data as Data:
            self = .data(data)
        case let array as [Any]:
            self = .array(array.compactMap(PlistValue.init(propertyList:)))
        case let dictionary as [String: Any]:
            self = .dictionary(dictionary.compactMapValues(PlistValue.init(propertyList:)))
        default:
            return nil
        }
    }

    public var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    public var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    public var arrayValue: [PlistValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    /// Back to what PropertyListSerialization writes.
    var propertyList: Any {
        switch self {
        case .string(let value): return value
        case .bool(let value): return value
        case .integer(let value): return value
        case .real(let value): return value
        case .date(let value): return value
        case .data(let value): return value
        case .array(let values): return values.map(\.propertyList)
        case .dictionary(let values): return values.mapValues(\.propertyList)
        }
    }

    /// A plist file's top-level dictionary, such as an entitlements file;
    /// nil for anything else.
    public static func dictionary(fromPlist data: Data) -> [String: PlistValue]? {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
              case .dictionary(let values)? = PlistValue(propertyList: plist) else { return nil }
        return values
    }
}
