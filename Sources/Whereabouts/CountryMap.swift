import SwiftUI
import simd

// The map in setup and Settings, on which you choose countries by clicking them. Land, colors, mark and labels are the
// main window's (PlainMap.swift). What's new is the view, wide enough to reach the countries around you, and the clicks.

struct CountryMap: View {
    /// Where you appear now. nil while that isn't known: the map stays, without your mark. Its label is always "You".
    let here: MapPlace?
    /// Yours. Where you may not be, a check mark would be a false all-clear.
    let mark: MapMark
    /// Country codes you've chosen, to stay in or to stay out of.
    let chosen: Set<String>
    var avoided = false
    /// A country you're trying your rules on, and how that would go.
    var tried: (country: String, mark: MapMark)?
    /// In setup the window's buttons are up here and it's where the window is dragged, so the map takes no clicks.
    var top: CGFloat = 52
    let toggle: (String) -> Void

    @State private var memory = Memory()
    @State private var pointer: CGPoint?

    var body: some View {
        GeometryReader { geo in
            let map = memory.shapes(around: here, with: tried.map { chosen.union([$0.country]) } ?? chosen, size: geo.size, top: top)
            let own = tried?.country == here?.country ? tried?.mark : nil
            let country = { map.country(at: $0, chosen) }, under = pointer.flatMap(country)
            CountryPicture(map: map, chosen: chosen, avoided: avoided, under: under).equatable()
                // Without the window around it there's nothing to fade into.
                .mask {
                    VStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: top > 0 ? 44 : 0)
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: top > 0 ? 30 : 0)
                    }
                }
            if let you = map.you {
                LabelView(label: CountryShapes.yourLabel, side: .left, alarm: false, onCountry: true).position(x: map.label.midX, y: map.label.midY)
                // On the whole world the big one would hide the countries next to yours.
                MarkView(kind: own ?? mark).scaleEffect(map.isWorld ? 0.5 : 1).position(you)
            }
            if let tried, own == nil || map.you == nil, let spot = map.middle(of: tried.country) ?? memory.spots[tried.country] {
                let name = MapLabel(title: Countries.name(tried.country) ?? tried.country), box = map.frame(for: name.size, at: spot)
                LabelView(label: name, side: .above, alarm: false, onCountry: true).position(x: box.midX, y: box.midY)
                MarkView(kind: tried.mark).scaleEffect(map.isWorld ? 0.5 : 1).position(spot)
            }
            if let pointer, let under, under != tried?.country || own != nil {
                let name = MapLabel(title: Countries.name(under) ?? under), box = map.frame(for: name.size, at: pointer)
                LabelView(label: name, side: .above, alarm: false, onCountry: true).position(x: box.midX, y: box.midY)
            }
            CountryPointer(top: top, country: country, moved: { pointer = $0 }, toggle: { memory.click($0, at: pointer); toggle($0) }).padding(.top, top)
        }
        // The list below the map has the same countries, with a button to add more, and works with the keyboard.
        .accessibilityHidden(true)
    }

    /// Keeps the shapes, so they're worked out once and not whenever the pointer moves. A click never moves the map
    /// either. Only a country from the list does, if it's out of sight.
    @MainActor private final class Memory {
        private var last: CountryShapes?
        /// Where you clicked a country, for one that's mostly out of sight.
        private(set) var spots: [String: CGPoint] = [:]

        func shapes(around here: MapPlace?, with chosen: Set<String>, size: CGSize, top: CGFloat) -> CountryShapes {
            if var last, here == nil || last.here == here, last.size == size, chosen.subtracting(last.chosen).allSatisfy(last.shows) {
                if here == nil { last.you = nil }
                return last
            }
            let shapes = CountryShapes(around: here, with: chosen, size: size, top: top, .shared)
            last = shapes
            spots = [:]
            return shapes
        }

        func click(_ code: String, at spot: CGPoint?) {
            last?.chosen.insert(code)
            guard let spot, let size = last?.size else { return }
            spots[code] = CGPoint(x: min(max(spot.x, 15), size.width - 15), y: min(max(spot.y, 15), size.height - 15))
        }
    }
}

/// Every country's shape in one view, and which of them a click means.
struct CountryShapes {
    struct Shape {
        let code: String
        let path: Path
        /// All its corners in sight, also for a country too small to draw.
        let corners: [CGPoint]
        /// Its largest piece in sight.
        let box: CGRect
        var size: CGFloat { max(box.width, box.height) }
    }

    static let yourLabel = MapLabel(title: "You")

    let here: MapPlace?
    /// What was chosen when this was drawn, or clicked on it since.
    fileprivate(set) var chosen: Set<String>
    let size: CGSize
    let view: Projection
    let isWorld: Bool
    let land: Path
    let borders: Path
    let shapes: [Shape]
    /// Your mark, and where its label goes.
    fileprivate(set) var you: CGPoint?
    let label: CGRect
    /// Where labels fit.
    private let room: CGRect
    private let earth: Atlas

    init(around here: MapPlace?, with chosen: Set<String> = [], size: CGSize, top: CGFloat = 52, _ atlas: Atlas) {
        let sight = CGRect(x: 12, y: top + 4, width: size.width - 24, height: min(230, size.height) - top - 8)
        let room = CGRect(x: 6, y: top, width: size.width - 12, height: size.height - top - 6)
        earth = atlas
        let first = here?.country ?? chosen.min(), spot = here?.spot ?? first.flatMap(atlas.middle)
        let others = chosen.filter { $0 != first }.sorted().compactMap(atlas.middle)
        // The countries around you, if the chosen ones are among them. Otherwise as far out as it takes, up to the whole world.
        let around = spot.flatMap { spot in
            Self.view(around: spot, in: first, size: size, sight, atlas).flatMap { near in
                others.allSatisfy { room.insetBy(dx: 36, dy: 36).contains(near.point($0.vector)) } ? near
                    : Projection.all([spot] + others, in: sight.insetBy(dx: 48, dy: 36), closest: near.scale)
            }
        }
        let atlas = around == nil ? atlas.flat : atlas
        // As large as it fits, and lower than the middle: land reaches further north than south.
        let whole = min(size.width / 5.4, (size.height - top) / 2.37)
        let view = around ?? Projection(center: SIMD3(1, 0, 0), scale: whole, origin: CGPoint(x: size.width / 2, y: (size.height + top) / 2 + 0.116 * whole))
        let chart = Chart(atlas, view, size: size), frame = CGRect(origin: .zero, size: size)
        land = chart.path(atlas.countries.values.flatMap { $0 }, smallest: 2)
        // Only lines that two countries share are borders. A coast drawn over would eat up small islands.
        var uses = [Int](repeating: 0, count: atlas.lines.count)
        for rings in atlas.countries.values { for line in Set(rings.joined().map { max($0, ~$0) }) { uses[line] += 1 } }
        borders = chart.path(atlas.countries.values.flatMap { $0 }.filter { $0.contains { uses[max($0, ~$0)] > 1 } })
        let shapes = atlas.countries.compactMap { code, rings -> Shape? in
            guard code != "-" else { return nil }
            var corners: [CGPoint] = [], largest = CGRect.zero
            for ring in rings {
                let points = ring.flatMap { chart.lines[max($0, ~$0)] }, box = Path { $0.addLines(points) }.boundingRect
                guard box.insetBy(dx: -0.5, dy: -0.5).intersects(frame) else { continue }
                corners += points
                if max(box.width, box.height) >= max(largest.width, largest.height) { largest = box }
            }
            return corners.isEmpty ? nil : Shape(code: code, path: chart.path(rings, smallest: 1), corners: corners, box: largest)
        }
        let you = here == nil ? nil : spot.map { view.point(around == nil ? Atlas.flat($0.vector) : $0.vector) }, own = shapes.first { $0.code == here?.country }
        label = you.map { placeLabels([(Self.yourLabel.size, $0, around == nil ? 16 : 24, .left)], in: room, filled: { own?.path.contains($0, eoFill: true) == true })[0].frame } ?? .zero
        self.here = here
        self.chosen = chosen
        self.size = size
        self.view = view
        isWorld = around == nil
        self.shapes = shapes
        self.you = you
        self.room = room
    }

    /// Whether at least half of it is on the map, and not only an island off its coast.
    func shows(_ code: String) -> Bool {
        guard let box = shapes.first(where: { $0.code == code })?.box, let middle = earth.middle(of: code) else { return false }
        let part = box.intersection(room)
        return isWorld || part.width * part.height >= box.width * box.height / 2 && room.contains(view.point(middle.vector))
    }

    /// The country a click means, nil on the sea. There a small one counts from 10 points around it. On another country's
    /// land it does only if you can see it, and as if it were 10 points wide, but not in the middle of a middling one:
    /// Luxembourg leaves Belgium alone.
    func country(at point: CGPoint, _ chosen: Set<String> = []) -> String? {
        // Your mark stands for your country, also where it hangs over the coast.
        if let you, let own = here?.country, hypot(point.x - you.x, point.y - you.y) < (isWorld ? 7 : 14) { return own }
        let on = shapes.filter { $0.path.contains(point, eoFill: true) }
        let near = shapes.compactMap { shape -> (code: String, cost: CGFloat)? in
            guard shape.size < 24, on.isEmpty || !shape.path.isEmpty || chosen.contains(shape.code),
                  let gap = shape.corners.lazy.map({ hypot($0.x - point.x, $0.y - point.y) }).min(), gap <= (on.isEmpty ? 10 : 5 - shape.size / 2) else { return nil }
            return (shape.code, gap + shape.size / 3)
        }
        return (on.map { ($0.code, $0.size / 3) } + near).min { $0.cost < $1.cost }?.code
    }

    /// Where a mark on a country goes. nil if its middle isn't on the map.
    func middle(of code: String) -> CGPoint? {
        guard let middle = earth.middle(of: code)?.vector else { return nil }
        let point = view.point(isWorld ? Atlas.flat(middle) : middle)
        return CGRect(origin: .zero, size: size).insetBy(dx: 15, dy: 15).contains(point) ? point : nil
    }

    /// Where a country's name goes: beside the pointer, inside the map, and off your mark and its label if there's room.
    func frame(for name: CGSize, at pointer: CGPoint) -> CGRect {
        let marks = you.map { [CGRect(x: $0.x - 15, y: $0.y - 15, width: 30, height: 30), label] } ?? []
        let box = placeLabels([(name, pointer, 20, .above)], in: room, marks: marks)[0].frame
        return CGRect(x: min(max(box.minX, room.minX), room.maxX - name.width), y: min(max(box.minY, room.minY), room.maxY - name.height),
                      width: name.width, height: name.height)
    }

    /// The area around you: far enough out to reach six other countries, close enough to tell them apart, and with all
    /// of your own if it fits. Nothing you click changes it, so the map never jumps. nil if the map file is missing.
    private static func view(around spot: Spot, in country: String?, size: CGSize, _ sight: CGRect, _ atlas: Atlas) -> Projection? {
        typealias Land = (point: SIMD3<Double>, middle: SIMD3<Double>, far: Double)
        // Another country is easy to see and click in `sight`. Yours should fit in `room`.
        let you = spot.vector, room = CGRect(x: 48, y: sight.minY + 14, width: size.width - 96, height: sight.height - 30)
        // Each other country's nearest land, if it's 100 km across: the point closest to you, its middle and the way there.
        let others = atlas.countries.filter { $0.key != country && $0.key != "-" }.compactMap { _, rings -> Land? in
            rings.compactMap { ring -> Land? in
                let points = atlas.points(ring), land = area(points), size = simd_length(land)
                guard size.squareRoot() * 6371 >= 100, let point = points.max(by: { simd_dot($0, you) < simd_dot($1, you) }) else { return nil }
                return (point, land / size, acos(min(1, simd_dot(point, you))))
            }.min { $0.far < $1.far }
        }.sorted { $0.far < $1.far }
        guard others.count > 5 else { return nil }

        // Your country is the land you're on and its main part, without what's an ocean away.
        let parts = country.flatMap { atlas.countries[$0] }?.map(atlas.points) ?? []
        let main = parts.max { simd_length(area($0)) < simd_length(area($1)) } ?? []
        let own = ((country.flatMap { atlas.landmass($0, at: spot) } ?? []) + main).filter { simd_dot($0, you) > cos(0.7) }
        let flat = Projection(center: own.isEmpty ? you : simd_normalize(own.reduce(SIMD3<Double>()) { $0 + $1 }), scale: 1)
        let box = own.isEmpty ? .zero : Path { $0.addLines((own + [you]).map(flat.point)) }.boundingRect
        let scale = min(1200, max(250, min(135 / others[5].far, room.width / max(box.width, 1e-6), room.height / max(box.height, 1e-6))))

        // Slid to where most of the others are in sight, the near ones first: three points of each, from its nearest
        // to well inside it.
        var view = Projection(center: flat.center, scale: scale)
        let ruler = min(others[5].far, 135 / scale)
        let points = others.flatMap { land -> [(at: CGPoint, worth: Double)] in
            let way = land.middle - land.point, deep = min(2, 90 / scale / simd_length(way))
            return [0, 0.5, 1].map { (view.point(simd_normalize(land.point + way * deep * $0)), 1 / 3 / (1 + pow(land.far / ruler, 2))) }
        }
        let slack = CGSize(width: max(0, room.width - box.width * scale) / 2, height: max(0, room.height - box.height * scale) / 2)
        var best = (origin: CGPoint.zero, worth: -1.0)
        for x in stride(from: -1.0, through: 1, by: 0.25) {
            for y in stride(from: -1.0, through: 1, by: 0.25) {
                let origin = CGPoint(x: room.midX - box.midX * scale + slack.width * x, y: room.midY - box.midY * scale + slack.height * y)
                let worth = points.reduce(-0.2 * hypot(x, y)) { $0 + (sight.contains(CGPoint(x: $1.at.x + origin.x, y: $1.at.y + origin.y)) ? $1.worth : 0) }
                if worth > best.worth { best = (origin, worth) }
            }
        }
        view.origin = best.origin
        // Your mark and its label stay clear of the edges and the window's buttons, whatever else has to go.
        let at = view.point(you), safe = CGRect(x: 60, y: room.minY, width: size.width - 120, height: room.height - 4)
        view.origin.x += min(max(at.x, safe.minX), safe.maxX) - at.x
        view.origin.y += min(max(at.y, safe.minY), safe.maxY) - at.y
        return view
    }

    /// A ring's area, as an arrow to its middle.
    private static func area(_ ring: [SIMD3<Double>]) -> SIMD3<Double> {
        let sum = zip(ring, ring.dropFirst()).reduce(SIMD3<Double>()) { $0 + simd_cross($1.0, $1.1) } / 2
        return simd_dot(sum, ring[0]) < 0 ? -sum : sum
    }
}

extension Atlas {
    /// The whole world laid out flat, every country still in its true size next to the others (close to Equal Earth) and
    /// cut between Russia and Alaska. A projection that looks at it straight on leaves it as it is.
    var flat: Atlas {
        Atlas(lines: lines.map { line in
            var before = 0.0
            return line.map { Self.flat($0, after: &before) }
        }, countries: countries.filter { $0.key != "AQ" })
    }

    static func flat(_ v: SIMD3<Double>) -> SIMD3<Double> {
        var before = 0.0
        return flat(v, after: &before)
    }

    /// Each point next to the one before, so an island on the cut stays in one piece.
    private static func flat(_ v: SIMD3<Double>, after before: inout Double) -> SIMD3<Double> {
        let east = atan2(v.y, v.x) - 11 * .pi / 180, t = asin(0.866 * v.z)
        before = east - ((east - before) / (2 * .pi)).rounded() * 2 * .pi
        return SIMD3(1, before * cos(t) * 1.1547 / (1.34 - 0.243 * t * t), 1.34 * t - 0.081 * t * t * t)
    }
}

/// Drawn again only when a country changes, not whenever the pointer moves.
struct CountryPicture: View, Equatable {
    let map: CountryShapes
    let chosen: Set<String>
    let avoided: Bool
    let under: String?

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.map.view == b.map.view && a.map.size == b.map.size && a.chosen == b.chosen && a.avoided == b.avoided && a.under == b.under
    }

    var body: some View {
        Canvas { context, _ in
            let holes = FillStyle(eoFill: true), stronger = GraphicsContext.Shading.color(.primary.opacity(0.1))
            context.fill(map.land, with: .color(.land), style: holes)
            for shape in map.shapes where chosen.contains(shape.code) {
                if avoided { context.hatch(shape.path) } else { context.fill(shape.path, with: .color(.home), style: holes) }
            }
            for shape in map.shapes where shape.code == under { context.fill(shape.path, with: stronger, style: holes) }
            context.stroke(map.borders, with: .color(.window), style: StrokeStyle(lineWidth: 1, lineJoin: .round))
            // Too small to see from here: a dot stands in for it.
            for shape in map.shapes where shape.size < 8 && (chosen.contains(shape.code) || shape.code == under) {
                let dot = Path(ellipseIn: CGRect(x: shape.box.midX - 4.5, y: shape.box.midY - 4.5, width: 9, height: 9))
                context.fill(dot, with: .color(chosen.contains(shape.code) && !avoided ? .home : .land))
                if avoided, chosen.contains(shape.code) { context.stroke(dot, with: .color(.home), lineWidth: 3.5) }
                if shape.code == under { context.fill(dot, with: stronger) }
                context.stroke(dot, with: .color(.window), lineWidth: 1.5)
            }
        }
    }
}

private extension GraphicsContext {
    /// Crossed out rather than filled in: a country to stay out of.
    func hatch(_ country: Path) {
        // Too small to draw: an empty path has no edges, and the lines would never end.
        guard !country.isEmpty else { return }
        fill(country, with: .color(.home.opacity(0.16)), style: FillStyle(eoFill: true))
        let box = country.boundingRect
        // In step with the lines of the country next to it.
        let lines = Path { p in
            for x in stride(from: ((box.minX - box.height + box.maxY) / 6).rounded(.down) * 6 - box.maxY, to: box.maxX, by: 6) {
                p.addLines([CGPoint(x: x, y: box.maxY), CGPoint(x: x + box.height, y: box.minY)])
            }
        }
        drawLayer {
            $0.clip(to: country, style: FillStyle(eoFill: true))
            $0.stroke(lines, with: .color(.home), lineWidth: 2)
        }
    }
}

/// The pointer on the map. The window moves by its background, and to AppKit everything SwiftUI draws is background, so
/// a click with a small drag would move the window. A view of its own keeps the two apart.
struct CountryPointer: NSViewRepresentable {
    let top: CGFloat
    let country: (CGPoint) -> String?
    let moved: (CGPoint?) -> Void
    let toggle: (String) -> Void

    func makeNSView(context: Context) -> Area { Area(self) }
    func updateNSView(_ area: Area, context: Context) { area.pointer = self }

    final class Area: NSView {
        var pointer: CountryPointer
        private var pressed: String?
        private var over = false { didSet { if over != oldValue { window?.invalidateCursorRects(for: self) } } }

        init(_ pointer: CountryPointer) {
            self.pointer = pointer
            super.init(frame: .zero)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        }

        required init?(coder: NSCoder) { nil }

        override var isFlipped: Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override func resetCursorRects() { if over { addCursorRect(bounds, cursor: .pointingHand) } }

        override func mouseMoved(with event: NSEvent) {
            over = country(event) != nil
            pointer.moved(place(event))
        }

        override func mouseExited(with event: NSEvent) {
            over = false
            pointer.moved(nil)
        }

        /// A double-click counts once. The second click would take back the first.
        override func mouseDown(with event: NSEvent) { pressed = event.clickCount > 1 ? nil : country(event) }

        /// As on a button: it counts if you let go over the country you pressed.
        override func mouseUp(with event: NSEvent) {
            if let pressed, country(event) == pressed { pointer.toggle(pressed) }
            pressed = nil
        }

        private func country(_ event: NSEvent) -> String? { pointer.country(place(event)) }

        /// On the map, which starts above this view.
        private func place(_ event: NSEvent) -> CGPoint {
            let p = convert(event.locationInWindow, from: nil)
            return CGPoint(x: p.x, y: p.y + pointer.top)
        }
    }
}
