import SwiftUI

// The main window's map: flat land, the countries you allow filled in, and one mark. It ships with the app
// (Resources/Countries.json, from Scripts/make-map.py), so it asks nobody for tiles and still draws while
// the internet is stopped.

/// A place on the globe, in degrees.
struct Spot: Equatable {
    var lat, lon: Double

    /// The same place as a point on a unit sphere.
    var vector: SIMD3<Double> {
        let phi = lat * .pi / 180, lambda = lon * .pi / 180
        return SIMD3(cos(phi) * cos(lambda), cos(phi) * sin(lambda), sin(phi))
    }
}

struct Atlas {
    /// Lines between two ends where countries meet, or closed ones round an island, as points on a unit sphere.
    let lines: [[SIMD3<Double>]]
    /// Rings of line numbers by country; `~n` runs line n backwards. Land without a code is under "-".
    let countries: [String: [[Int]]]

    static let shared = Bundle.main.url(forResource: "Countries", withExtension: "json").flatMap { try? Atlas(contentsOf: $0) }
        ?? Atlas(lines: [], countries: [:])

    private struct File: Decodable {
        var arcs: [[Int]]
        var countries: [String: [[Int]]]
    }

    init(lines: [[SIMD3<Double>]], countries: [String: [[Int]]]) {
        self.lines = lines
        self.countries = countries
    }

    init(contentsOf url: URL) throws {
        let file = try JSONDecoder().decode(File.self, from: Data(contentsOf: url))
        self.init(lines: file.arcs.map { steps in
            var x = 0, y = 0
            return stride(from: 0, to: steps.count - 1, by: 2).map { i in
                x += steps[i]
                y += steps[i + 1]
                return Spot(lat: Double(y) / 100, lon: Double(x) / 100).vector
            }
        }, countries: file.countries)
    }

    func points(_ ring: [Int]) -> [SIMD3<Double>] { ring.flatMap { $0 >= 0 ? lines[$0] : lines[~$0].reversed() } }

    /// The part of `country` that `spot` is on, or nearest to: Honshu for Tokyo, not all of Japan's islands.
    /// Without a spot, the part with the longest outline.
    func landmass(_ country: String, at spot: Spot?) -> [SIMD3<Double>]? {
        let parts = (countries[country] ?? []).map(points)
        guard let spot else { return parts.max { $0.count < $1.count } }
        let flat = Projection(center: spot.vector, scale: 1000)
        return parts.first { ring in Path { $0.addLines(ring.map(flat.point)) }.contains(.zero) }
            ?? parts.max { a, b in a.map { ($0 * spot.vector).sum() }.max() ?? -1 < b.map { ($0 * spot.vector).sum() }.max() ?? -1 }
    }

    /// Somewhere to point at when all that's known is the country.
    func middle(of country: String) -> Spot? {
        guard let ring = landmass(country, at: nil) else { return nil }
        let sum = ring.reduce(SIMD3<Double>()) { $0 + $1 }
        let middle = Spot(lat: atan2(sum.z, hypot(sum.x, sum.y)) * 180 / .pi, lon: atan2(sum.y, sum.x) * 180 / .pi)
        // Around a bay it's in the water, Hudson Bay for Canada: then the middle of the widest land on that latitude.
        func east(_ v: SIMD3<Double>) -> Double { remainder(atan2(v.y, v.x) * 180 / .pi - middle.lon, 360) }
        let level = sin(middle.lat * .pi / 180)
        let shores = zip(ring, ring.dropFirst()).filter { ($0.z < level) != ($1.z < level) }
            .map { a, b in east(a) + (east(b) - east(a)) * (level - a.z) / (b.z - a.z) }.sorted()
        let land = stride(from: 0, to: shores.count - 1, by: 2).map { (shores[$0], shores[$0 + 1]) }
        guard !land.contains(where: { $0.0 < 0 && 0 < $0.1 }), let widest = land.max(by: { $0.1 - $0.0 < $1.1 - $1.0 }) else { return middle }
        return Spot(lat: middle.lat, lon: middle.lon + (widest.0 + widest.1) / 2)
    }
}

/// Lambert's equal-area projection, centred anywhere: every country keeps its true size next to the others.
struct Projection: Equatable {
    var center: SIMD3<Double>
    /// Points per radian.
    var scale: Double
    /// Where the centre lands.
    var origin = CGPoint.zero

    /// Past this the far side of the globe smears around the rim, so everything beyond sits on the rim.
    static let rim = -0.42

    func point(_ v: SIMD3<Double>) -> CGPoint {
        let level = hypot(center.x, center.y)
        let east = level > 1e-9 ? SIMD3(-center.y / level, center.x / level, 0) : SIMD3(0, 1, 0)
        let north = SIMD3(-center.z * east.y, center.z * east.x, center.x * east.y - center.y * east.x)
        let x = (v * east).sum(), y = (v * north).sum(), ahead = (v * center).sum()
        let near = max(ahead, Self.rim)
        let stretch = near == ahead ? 1 : (1 - near * near).squareRoot() / max(hypot(x, y), 1e-9)
        let k = (2 / (1 + near)).squareRoot() * scale * stretch
        return CGPoint(x: origin.x + k * x, y: origin.y - k * y)
    }

    /// One country as big as fits `room`, with `spot` in sight.
    static func close(on country: String?, spot: Spot?, in room: CGRect, _ atlas: Atlas) -> Projection {
        let ring = country.flatMap { atlas.landmass($0, at: spot) } ?? []
        let sum = ring.reduce(SIMD3<Double>()) { $0 + $1 }
        let length = (sum * sum).sum().squareRoot()
        // Nothing to frame: a wide view of Europe and Africa.
        guard length > 0 || spot != nil else {
            return Projection(center: Spot(lat: 30, lon: 10).vector, scale: 230, origin: CGPoint(x: room.midX, y: room.midY))
        }
        var view = Projection(center: length > 0 ? sum / length : spot!.vector, scale: 1)
        let box = Path { $0.addLines(ring.map(view.point)) }.boundingRect
        view.scale = min(2600, max(220, min(room.width * 0.68 / max(box.width, 1e-6), room.height * 0.8 / max(box.height, 1e-6))))
        if ring.isEmpty { view.scale = 1560 }
        let middle = ring.isEmpty ? .zero : CGPoint(x: box.midX * view.scale, y: box.midY * view.scale)
        view.origin = CGPoint(x: room.midX - middle.x, y: room.midY - middle.y)
        if let spot {
            let at = view.point(spot.vector), safe = room.insetBy(dx: 40, dy: 14)
            view.origin.x += min(max(at.x, safe.minX), safe.maxX) - at.x
            view.origin.y += min(max(at.y, safe.minY), safe.maxY) - at.y
        }
        return view
    }

    /// Two places in one view, centred between them.
    static func wide(_ a: Spot, _ b: Spot, in room: CGRect) -> Projection { wide([a, b], in: room) }

    /// The same for any number, but at least one.
    static func wide(_ spots: [Spot], in room: CGRect, closest: Double = 1560) -> Projection {
        let sum = spots.reduce(SIMD3<Double>()) { $0 + $1.vector }, length = (sum * sum).sum().squareRoot()
        var view = Projection(center: length > 1e-6 ? sum / length : spots[0].vector, scale: 1)
        let points = spots.map { view.point($0.vector) }, xs = points.map(\.x), ys = points.map(\.y)
        let box = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        view.scale = min(closest, room.width / max(box.width, 1e-6), room.height / max(box.height, 1e-6))
        view.origin = CGPoint(x: room.midX - box.midX * view.scale, y: room.midY - box.midY * view.scale)
        return view
    }

    /// How far north is from straight up at `spot`, as an angle.
    private func tilt(_ spot: Spot) -> Double {
        let at = point(spot.vector), north = point(Spot(lat: spot.lat + 0.1, lon: spot.lon).vector)
        return abs(atan2(north.x - at.x, at.y - north.y))
    }

    /// All of them, or nil if countries get too small to know that way.
    static func all(_ spots: [Spot], in room: CGRect, closest: Double = 1560) -> Projection? {
        let view = wide(spots, in: room, closest: closest)
        // From Tokyo to New York is across the Arctic, and nobody knows their way around with a country on its side.
        return view.scale >= 150 && spots.allSatisfy { view.tilt($0) < .pi / 3 } ? view : nil
    }

    /// `spot` with as many of the others as fit, the first ones first. Nil if none do.
    static func around(_ spot: Spot, _ others: [Spot], in room: CGRect) -> Projection? {
        var shown = [spot]
        // Twice: each one moves the middle, and then another may fit after all.
        for other in others + others where !shown.contains(other) && all(shown + [other], in: room) != nil { shown.append(other) }
        return shown.count == 1 ? nil : wide(shown, in: room)
    }
}

/// The atlas drawn for one view: only as much detail as shows, with corners rounded off.
struct Chart {
    var lines: [[CGPoint]] = []
    private var beyond: [Bool] = []

    init(_ atlas: Atlas, _ view: Projection, size: CGSize) {
        // Far enough out that nothing pulled in to this edge shows.
        let edge = CGRect(origin: .zero, size: size).insetBy(dx: -40, dy: -40)
        for line in atlas.lines {
            beyond.append(line.allSatisfy { ($0 * view.center).sum() < Projection.rim })
            lines.append(Self.simplify(line.map { v in
                let p = view.point(v)
                return CGPoint(x: min(max(p.x, edge.minX), edge.maxX), y: min(max(p.y, edge.minY), edge.maxY))
            }))
        }
    }

    /// Country by country, even for all land: a joined-up continent can surround the point opposite the center,
    /// and then the fill comes out inverted. Islands under `smallest` square points are left out.
    func path(_ rings: [[Int]], smallest: CGFloat = 6) -> Path {
        var path = Path()
        for ring in rings where !ring.allSatisfy({ beyond[$0 >= 0 ? $0 : ~$0] }) {
            let parts = ring.map { $0 >= 0 ? lines[$0] : lines[~$0].reversed() }
            let outline = parts.flatMap { $0 }
            guard outline.count > 3, Self.area(outline) >= smallest else { continue }
            func middle(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
            if parts.count == 1 {
                // An island: round all the way.
                let p = parts[0].dropLast()
                path.move(to: middle(p[p.count - 1], p[0]))
                for i in p.indices { path.addQuadCurve(to: middle(p[i], p[(i + 1) % p.count]), control: p[i]) }
            } else {
                // The ends of a line stay put, so neighbours still meet.
                path.move(to: parts[0][0])
                for p in parts {
                    if p.count == 2 { path.addLine(to: p[1]) }
                    for i in 1..<max(1, p.count - 1) {
                        path.addQuadCurve(to: i == p.count - 2 ? p[i + 1] : middle(p[i], p[i + 1]), control: p[i])
                    }
                }
            }
            path.closeSubpath()
        }
        return path
    }

    private static func area(_ p: [CGPoint]) -> CGFloat {
        abs(zip(p, p.dropFirst() + p.prefix(1)).reduce(0) { $0 + $1.0.x * $1.1.y - $1.1.x * $1.0.y }) / 2
    }

    /// Douglas-Peucker at just under a point. A closed line is first halved at its farthest point.
    private static func simplify(_ p: [CGPoint]) -> [CGPoint] {
        guard p.count > 2 else { return p }
        var keep = Set([0, p.count - 1]), todo: [(Int, Int)] = [(0, p.count - 1)]
        if p[0] == p[p.count - 1] {
            let far = p.indices.max { hypot(p[$0].x - p[0].x, p[$0].y - p[0].y) < hypot(p[$1].x - p[0].x, p[$1].y - p[0].y) }!
            keep.insert(far)
            todo = [(0, far), (far, p.count - 1)]
        }
        while let (a, b) = todo.popLast() {
            guard b - a > 1 else { continue }
            let dx = p[b].x - p[a].x, dy = p[b].y - p[a].y, length = hypot(dx, dy)
            var far = a, most: CGFloat = 0.9
            for i in a + 1..<b {
                let x = p[i].x - p[a].x, y = p[i].y - p[a].y
                let off = length > 1e-6 ? abs(x * dy - y * dx) / length : hypot(x, y)
                if off > most { (far, most) = (i, off) }
            }
            guard far != a else { continue }
            keep.insert(far)
            todo += [(a, far), (far, b)]
        }
        return keep.sorted().map { p[$0] }
    }
}

// MARK: - What the map shows

/// Calm marks are an outline, alarms are solid, as on the menu-bar stamp.
enum MapMark { case here, fine, warning, stopped }

struct MapLabel: Equatable {
    var title: String
    var detail: String?
    /// A clock time, set large.
    var isTime = false
}

struct MapPlace: Equatable {
    var country: String?
    var spot: Spot?
    var label: MapLabel?
}

/// A place to see beside the marked one: a small mark and no label.
struct MapDot: Equatable {
    var mark: MapMark
    var spot: Spot
}

/// Everything on the map. `place` carries the mark; `other` is what it's compared with.
struct MapScene: Equatable {
    var mark: MapMark?
    var place: MapPlace?
    var other: MapPlace?
    /// The other recent places, while they're listed. The first ones matter most.
    var dots: [MapDot] = []
    /// Filled in: where you're fine to appear.
    var mine: Set<String> = []
}

/// Where a label sits next to its spot.
enum Side: Int, CaseIterable { case left, right, below, above }

/// Places up to two labels, each beside its own spot: on the map, off the marks and off each other, and off the
/// filled-in country if there's room. `first` is the side to use when it makes no difference.
func placeLabels(_ labels: [(size: CGSize, spot: CGPoint, gap: CGFloat, first: Side)], in room: CGRect,
                 marks: [CGRect] = [], filled: (CGPoint) -> Bool = { _ in false }) -> [(frame: CGRect, side: Side, onFilled: Bool)] {
    typealias Option = (frame: CGRect, side: Side, onFilled: Bool, cost: CGFloat)
    func shared(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let both = a.intersection(b)
        return both.isNull ? 0 : both.width * both.height / max(1, a.width * a.height)
    }
    let options: [[Option]] = labels.map { label in
        Side.allCases.map { side in
            let (w, h, s, g) = (label.size.width, label.size.height, label.spot, label.gap)
            let origin = switch side {
            case .left: CGPoint(x: s.x - g - w, y: s.y - h / 2)
            case .right: CGPoint(x: s.x + g, y: s.y - h / 2)
            case .below: CGPoint(x: s.x - w / 2, y: s.y + g - 4)
            case .above: CGPoint(x: s.x - w / 2, y: s.y - g + 4 - h)
            }
            let box = CGRect(origin: origin, size: label.size)
            var hits = 0
            for x in 0...5 { for y in 0...2 where filled(CGPoint(x: box.minX + w * CGFloat(x) / 5, y: box.minY + h * CGFloat(y) / 2)) { hits += 1 } }
            let turns = (side.rawValue - label.first.rawValue + 4) % 4
            return (box, side, hits > 0, (1 - shared(box, room)) * 1000 + marks.reduce(0) { $0 + shared(box, $1) } * 500 + CGFloat(hits) + CGFloat(turns) * 0.1)
        }
    }
    guard options.count == 2 else { return options.map { $0.min { $0.cost < $1.cost }! }.map { ($0.frame, $0.side, $0.onFilled) } }
    let pairs = options[0].flatMap { a in options[1].map { (a, $0, a.cost + $0.cost + shared(a.frame.insetBy(dx: -4, dy: -2), $0.frame) * 1000) } }
    let best = pairs.min { $0.2 < $1.2 }!
    return [best.0, best.1].map { ($0.frame, $0.side, $0.onFilled) }
}

struct PlainMap: View, Equatable {
    let scene: MapScene

    nonisolated static func == (a: Self, b: Self) -> Bool { a.scene == b.scene }

    var body: some View {
        GeometryReader { geo in
            let atlas = Atlas.shared, size = geo.size
            // Clear of the fades and the window's buttons.
            let room = CGRect(x: 0, y: 64, width: size.width, height: max(1, size.height - 104))
            let place = scene.place, other = scene.other
            let at = place?.spot ?? place?.country.flatMap(atlas.middle)
            let away = other?.spot ?? other?.country.flatMap(atlas.middle)
            let view = if let at, let away { Projection.wide(at, away, in: room.insetBy(dx: 77, dy: 26)) }
                else if let at, let around = Projection.around(at, scene.dots.map(\.spot), in: room.insetBy(dx: 40, dy: 8)) { around }
                else { Projection.close(on: place?.country ?? scene.mine.sorted().first, spot: at, in: room, atlas) }
            let chart = Chart(atlas, view, size: size)
            let mine = chart.path(scene.mine.flatMap { atlas.countries[$0] ?? [] }, smallest: 1)
            let wrong = place?.country.flatMap { code in scene.mine.contains(code) ? nil : atlas.countries[code] }
            let tint: Color? = scene.mark == .stopped ? .stoppedTint : scene.mark == .warning ? .warningTint : nil
            // None on the far side of the globe, or half faded behind the window's buttons.
            let small: [(mark: MapMark, box: CGRect)] = scene.dots.reversed().compactMap { dot in
                let at = view.point(dot.spot.vector)
                guard (dot.spot.vector * view.center).sum() > Projection.rim, room.contains(at) else { return nil }
                return (dot.mark, CGRect(x: at.x - 7, y: at.y - 7, width: 14, height: 14))
            }

            Canvas { context, _ in
                let holes = FillStyle(eoFill: true)
                context.fill(chart.path(atlas.countries.values.flatMap { $0 }), with: .color(.land), style: holes)
                if let wrong, let tint { context.fill(chart.path(wrong), with: .color(tint), style: holes) }
                context.fill(mine, with: .color(.home), style: holes)
                // A hairline of window color sets the filled countries off from the land around them.
                context.stroke(mine, with: .color(.window), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
                // Too small to see from here: a dot stands in for it.
                if let away, let own = other?.country.flatMap({ atlas.countries[$0] }).map({ chart.path($0, smallest: 1).boundingRect }), max(own.width, own.height) < 8 {
                    let at = view.point(away.vector), dot = Path(ellipseIn: CGRect(x: at.x - 4.5, y: at.y - 4.5, width: 9, height: 9))
                    context.fill(dot, with: .color(.home))
                    context.stroke(dot, with: .color(.window), lineWidth: 1.5)
                }
                for dot in small { context.draw(dot.mark, small: dot.box) }
            }
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 76)
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 52)
                }
            }
            let spots = [at, away].map { $0.map { view.point($0.vector) } }
            let labels: [(label: MapLabel, spot: CGPoint, gap: CGFloat, first: Side)] = [
                place?.label.flatMap { label in spots[0].map { (label, $0, 24, away == nil ? .left : .below) } },
                other?.label.flatMap { label in spots[1].map { (label, $0, 16, .left) } },
            ].compactMap { $0 }
            let mark = scene.mark.flatMap { kind in spots[0].map { (kind: kind, box: CGRect(x: $0.x - 15, y: $0.y - 15, width: 30, height: 30)) } }
            let placed = placeLabels(labels.map { ($0.label.size, $0.spot, $0.gap, $0.first) }, in: CGRect(origin: .zero, size: size).insetBy(dx: 10, dy: 40),
                                     marks: (mark.map { [$0.box] } ?? []) + small.map(\.box), filled: { mine.contains($0, eoFill: true) })
            ForEach(labels.indices, id: \.self) { i in
                LabelView(label: labels[i].label, side: placed[i].side, alarm: i == 0 && scene.mark == .warning,
                          onCountry: placed[i].onFilled || small.contains { $0.box.intersects(placed[i].frame.insetBy(dx: 0, dy: 3)) })
                    .position(x: placed[i].frame.midX, y: placed[i].frame.midY)
            }
            // The scale keeps the sign in the middle of its ring: without one, only the ring is moved to whole pixels.
            if let mark { MarkView(kind: mark.kind).scaleEffect(1).position(x: mark.box.midX, y: mark.box.midY) }
        }
        .accessibilityHidden(true) // the headline says it in words
    }
}

extension MapLabel {
    /// Measured with the fonts `LabelView` uses, so the frame is known before the label is placed.
    var size: CGSize {
        func measure(_ text: String, _ font: NSFont) -> CGSize { (text as NSString).size(withAttributes: [.font: font]) }
        let top = measure(title, isTime ? .monospacedDigitSystemFont(ofSize: 24, weight: .semibold) : .systemFont(ofSize: 13, weight: .semibold))
        let bottom = detail.map { measure($0, .systemFont(ofSize: 13)) } ?? .zero
        return CGSize(width: ceil(max(top.width, bottom.width)) + 6, height: ceil(top.height + bottom.height))
    }
}

struct LabelView: View {
    let label: MapLabel
    let side: Side
    let alarm: Bool
    let onCountry: Bool

    var body: some View {
        VStack(alignment: side == .left ? .trailing : side == .right ? .leading : .center, spacing: 0) {
            Text(label.title)
                .font(label.isTime ? .system(size: 24, weight: .semibold).monospacedDigit() : .system(size: 13, weight: .semibold))
                .foregroundStyle(alarm && label.isTime ? Color.warn : .primary)
            // Lighter than quiet text is elsewhere: a country in alarm can be behind it.
            if let detail = label.detail { Text(detail).font(.system(size: 13)).foregroundStyle(Color(light: 0x5C5C61, dark: 0xC7C7CC)) }
        }
        .fixedSize()
        .padding(.horizontal, 3)
        // Dark text can't be read on the filled-in country or on a dot.
        .background(onCountry ? Color.window.opacity(0.88) : .clear, in: RoundedRectangle(cornerRadius: 5))
    }
}

private extension GraphicsContext {
    /// A mark too small for its sign: still a ring if it's all right, and solid with its sign if it isn't.
    func draw(_ mark: MapMark, small box: CGRect) {
        func disc(_ inset: CGFloat) -> Path { Path(ellipseIn: box.insetBy(dx: inset, dy: inset)) }
        fill(disc(0), with: .color(.window))
        switch mark {
        case .here: fill(disc(2.5), with: .color(.home))
        case .fine: stroke(disc(2.8), with: .color(.fine), lineWidth: 2)
        case .warning, .stopped:
            fill(disc(0.8), with: .color(.warn))
            let sign = Path { p in
                p.addLines([CGPoint(x: box.midX, y: box.midY - 3.2), CGPoint(x: box.midX, y: box.midY + 0.4)])
                p.addLines([CGPoint(x: box.midX, y: box.midY + 3), CGPoint(x: box.midX, y: box.midY + 3.1)])
            }
            stroke(sign, with: .color(.window), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
        }
    }
}

struct MarkView: View {
    let kind: MapMark

    var body: some View {
        ZStack {
            Circle().fill(Color.window)
            switch kind {
            case .here: Circle().fill(Color.home).padding(7)
            case .fine: Circle().strokeBorder(Color.fine, lineWidth: 2.2).padding(1.3)
            case .warning: Circle().fill(Color.warn).padding(2.4)
            case .stopped: Circle().fill(Color.stopped).padding(2.4)
            }
            Path { p in
                func line(_ points: (CGFloat, CGFloat)...) { p.addLines(points.map { CGPoint(x: $0.0, y: $0.1) }) }
                switch kind {
                case .here: break
                case .fine: line((9.8, 15.5), (13.4, 19.1), (20.4, 11.4))
                case .warning: line((15, 9), (15, 15.6)); line((15, 20.3), (15, 20.4))
                case .stopped: line((11, 11), (19, 19)); line((19, 11), (11, 19))
                }
            }
            .stroke(kind == .fine ? Color.fine : .window, style: StrokeStyle(lineWidth: 2.7, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 30, height: 30)
        .shadow(color: .black.opacity(0.22), radius: 1.5, y: 1)
    }
}

// MARK: - Colors

extension Color {
    static let window = Color(nsColor: .textBackgroundColor)
    static let land = Color(light: 0xE2E5EB, dark: 0x35363C)
    /// Text beside the main thing. The system's secondary gray is too light for it on the map.
    static let quiet = Color(light: 0x5C5C61, dark: 0xABABB2)
    static let home = Color(light: 0x5856D6, dark: 0x5E5CE6)
    static let fine = Color(light: 0x248A3D, dark: 0x30D158)
    static let warn = Color(light: 0xC04C00, dark: 0xFF9F0A)
    static let stopped = Color(light: 0xD70015, dark: 0xFF453A)
    static let stoppedTint = Color(light: 0xF9D3D6, dark: 0x6B2F31)
    static let warningTint = Color(light: 0xFBE1CB, dark: 0x5C4322)

    init(light: Int, dark: Int) {
        func rgb(_ v: Int) -> NSColor {
            NSColor(srgbRed: CGFloat(v >> 16 & 0xFF) / 255, green: CGFloat(v >> 8 & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
        }
        self.init(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? rgb(dark) : rgb(light) })
    }
}
