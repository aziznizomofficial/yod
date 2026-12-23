import SwiftUI
import YodCore

/// The night sky of everything learned. Today's cards are violet stars, like the one on the app's icon.
struct SkyView: View {
    var sky: Sky
    /// Today's stars burst out of here and fly to their places. Without it they light up where they are.
    var origin: UnitPoint?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date.now
    @State private var isStill = false

    var body: some View {
        // More than a few hundred flying stars would only be a blur. The others are among the still ones.
        let today = sky.stars.filter(\.isFresh), fresh = Array(today.prefix(300)), still = sky.stars.filter { !$0.isFresh } + today.dropFirst(300)
        ZStack {
            Canvas { context, size in drawNight(still, in: context, size) }
            TimelineView(.animation(paused: isStill)) { time in
                Canvas { context, size in
                    draw(fresh, after: isStill ? .infinity : time.date.timeIntervalSince(start), in: context, size)
                }
            }
        }
        .task(id: fresh.count) {
            isStill = reduceMotion || fresh.isEmpty
            start = .now
            guard !isStill else { return }
            try? await Task.sleep(for: .seconds(Self.spread + Self.flight + 0.1))
            if !Task.isCancelled { isStill = true }
        }
        .accessibilityElement()
        .accessibilityLabel("Night sky with \(sky.stars.count.formatted()) stars, one for every card you have learned")
    }

    /// The more stars, the smaller each one is.
    private func scale(_ size: CGSize) -> Double {
        min(1.2, max(0.5, pow(size.width * size.height / Double(max(1, sky.stars.count)), 0.3) / 7))
    }

    /// Like the real sky: a few bright stars, and many faint ones.
    private func drawNight(_ stars: [Sky.Star], in context: GraphicsContext, _ size: CGSize) {
        let scale = scale(size)
        var paths = [Path](repeating: Path(), count: 9)
        for star in stars {
            let shine = pow(star.size, 5)
            let radius = scale * (star.isDeep ? 1 + 1.6 * shine : 0.75 + 1.1 * shine)
            let kind = (star.isDim ? 0 : star.isDeep ? 2 : 1) * 3 + (star.size < 0.55 ? 0 : star.size < 0.8 ? 1 : 2)
            paths[kind].addEllipse(in: CGRect(x: star.x * size.width - radius, y: star.y * size.height - radius, width: 2 * radius, height: 2 * radius))
        }
        for (kind, path) in paths.enumerated() {
            let color = kind % 3 == 1 ? Color(hex: 0xCDBDFF) : .white
            context.fill(path, with: .color(color.opacity([0.3, 0.7, 1][kind / 3] * [0.6, 0.8, 1][kind % 3])))
        }
    }

    private static let flight = 0.9, spread = 1.0

    private func draw(_ stars: [Sky.Star], after seconds: Double, in context: GraphicsContext, _ size: CGSize) {
        guard !stars.isEmpty else { return }
        let symbols = [Color(hex: 0x9B6DFF), Palette.lilac].map { color in
            context.resolve(Text(Image(systemName: "star.fill")).font(.system(size: 13)).foregroundStyle(color))
        }
        let scale = max(0.6, scale(size))
        for (n, star) in stars.enumerated() {
            let t = min(1, max(0, (seconds - Self.spread * Double(n) / Double(stars.count)) / Self.flight))
            guard t > 0 else { continue }
            var place = CGPoint(x: star.x * size.width, y: star.y * size.height), grown = 1.0
            if let origin {
                let way = 1 - pow(1 - t, 3), from = CGPoint(x: origin.x * size.width, y: origin.y * size.height)
                place = CGPoint(x: from.x + (place.x - from.x) * way, y: from.y + (place.y - from.y) * way)
                grown = min(1, t * 4)
            } else {
                grown = 1 + 2.7 * pow(t - 1, 3) + 1.7 * pow(t - 1, 2) // a little too big at first
            }
            var own = context
            own.translateBy(x: place.x, y: place.y)
            own.rotate(by: .degrees(star.size * 50 - 25 + (origin == nil ? 0 : (1 - t) * 200)))
            own.scaleBy(x: grown * scale * (0.7 + 0.5 * star.size), y: grown * scale * (0.7 + 0.5 * star.size))
            own.draw(symbols[star.size < 0.5 ? 0 : 1], at: .zero)
        }
    }
}
