/// SwiftUI builds the value of a view again and again and throws most of them away. What takes time to make belongs in
/// here: it is made once, when the screen really needs it.
///
///     @State private var made = Once<Heavy>()
///     private var heavy: Heavy { made { Heavy() } }
final class Once<Value> {
    private var value: Value?

    func callAsFunction(_ make: () -> Value) -> Value {
        if let value { return value }
        let new = make()
        value = new
        return new
    }
}
