import Foundation

extension String {
    /// Percent-decoding that keeps a stray "%" instead of giving up on the whole name.
    public var decodingPercentLeniently: String {
        var bytes: [UInt8] = []
        let source = Array(utf8)
        var i = 0
        while i < source.count {
            if source[i] == UInt8(ascii: "%"), i + 2 < source.count,
               let high = Character(UnicodeScalar(source[i + 1])).hexDigitValue,
               let low = Character(UnicodeScalar(source[i + 2])).hexDigitValue {
                bytes.append(UInt8(high * 16 + low))
                i += 3
            } else {
                bytes.append(source[i])
                i += 1
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}
