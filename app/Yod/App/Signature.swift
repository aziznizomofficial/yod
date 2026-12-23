import Foundation

/// A copy signed with a free Apple ID stops opening after seven days. The app can read that date, and speaks up in time.
nonisolated enum Signature {
    /// Nil for copies that last for months.
    static let expires: Date? = {
        #if DEBUG
        if let seconds = UserDefaults.standard.string(forKey: "expires").flatMap(Double.init) { return .now + seconds } // from a walk
        #endif
        return Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision").flatMap { try? Data(contentsOf: $0) }.flatMap(expiry)
    }()

    static func expiry(in profile: Data) -> Date? {
        // The profile is a property list inside a signed envelope.
        guard let start = profile.firstRange(of: Data("<?xml".utf8)), let end = profile.firstRange(of: Data("</plist>".utf8)),
              let list = try? PropertyListSerialization.propertyList(from: Data(profile[start.lowerBound..<end.upperBound]), format: nil) as? [String: Any],
              let made = list["CreationDate"] as? Date, let expires = list["ExpirationDate"] as? Date,
              expires.timeIntervalSince(made) < 30 * 86_400 else { return nil }
        return expires
    }
}
