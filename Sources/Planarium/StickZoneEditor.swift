import Combine
import SwiftUI
import PlanariumApplication
import PlanariumControllerCore
import PlanariumDomain
import PlanariumRuntime

/// Pure rules of the stick surface (owner 21.11.2026: "the sector logic is too
/// awkward to set"): a stick, the touchpad or the tilt drawn large, its sectors
/// picked by clicking them. The zones are the existing `whole`/`sector` zones;
/// the surface only edits them.
enum StickZoneEditing {
    /// Sector counts offered; 1 = the whole surface. Up to 16 (owner 22.11.2026:
    /// "16 Töne passen locker auf einen Stick"), the player's limit.
    static let counts = [1, 2, 3, 4, 6, 8, 12, 16]

    static func count(of zone: ControllerZone) -> Int {
        if case let .sector(_, count) = zone { return count }
        if case let .segment(_, count, _, _) = zone { return count }
        return 1
    }

    /// Ring counts offered (owner 22.11.2026: "Winkel UND Abstand wie beim Scanner").
    static let ringCounts = [1, 2, 3, 4]

    /// Where the playable distance starts: a stick plays beyond its entry radius,
    /// the touchpad from the first touch (Codex: rings divide the playable part).
    static func playableStart(of element: ControllerElement, feel: ControllerDocument) -> Double {
        element.kind == .surface ? 0 : feel.enterRadius
    }

    /// The ring borders for `rings` rings over the playable part, in whole
    /// thousandths; nil when a ring would be narrower than 0.1.
    static func ringBounds(_ rings: Int, element: ControllerElement, feel: ControllerDocument) -> [Double]? {
        let start = playableStart(of: element, feel: feel)
        guard rings >= 1, (1 - start) / Double(rings) >= 0.1 - 1e-9 else { return nil }
        return (0...rings).map { (( start + (1 - start) * Double($0) / Double(rings)) * 1_000).rounded() / 1_000 }
    }

    /// The ring a distance lies in (lower border inclusive, 1 inclusive); nil in
    /// the dead centre.
    static func ring(of distance: Double, bounds: [Double]) -> Int? {
        guard let first = bounds.first, distance >= first else { return nil }
        return min(bounds.lastIndex { $0 <= min(distance, 1) } ?? 0, bounds.count - 2)
    }

    /// The rings a layer's field spans in the shown division, to open the surface on.
    /// The fewest rings whose borders hold every field's borders; 1 without fields.
    static func initialRings(of layers: [ControllerLayer], element: ControllerElement, feel: ControllerDocument) -> Int {
        let borders = Set(layers.flatMap { layer -> [Double] in
            if case let .segment(_, _, inner, outer) = layer.zone { return [inner, outer] }
            return []
        })
        guard !borders.isEmpty else { return 1 }
        for rings in ringCounts where rings > 1 {
            guard let bounds = ringBounds(rings, element: element, feel: feel) else { continue }
            if borders.isSubset(of: Set(bounds)) { return rings }
        }
        return 1
    }

    /// Whether a field can be played with this feel (Codex): `unreachable` lies
    /// wholly inside the release radius; `onlyReturning` lies wholly inside the
    /// entry radius, so it plays only on the way back from further out. A band
    /// across the entry radius is reachable from rest (its inner part lies in
    /// the dead centre the surface draws over it).
    enum Reach: Equatable { case full, onlyReturning, unreachable }
    static func reach(of zone: ControllerZone, element: ControllerElement, feel: ControllerDocument) -> Reach {
        guard case let .segment(_, _, _, outer) = zone, element.kind != .surface else { return .full }
        if outer <= feel.exitRadius + 1e-9 { return .unreachable }
        return outer <= feel.enterRadius + 1e-9 ? .onlyReturning : .full
    }

    /// The division the surface opens with: the finest one in use, else four.
    static func initialCount(of layers: [ControllerLayer]) -> Int {
        layers.map { count(of: $0.zone) }.filter { $0 > 1 }.max() ?? 4
    }

    /// A click on sector `index` of `count`: the layer plays there; a click on
    /// the sector it already holds (or on the undivided surface) makes it play
    /// on the whole surface again.
    static func picking(_ zone: ControllerZone, sector index: Int, count: Int) -> ControllerZone {
        guard count > 1, zone != .sector(index: index, count: count) else { return .whole }
        return .sector(index: index, count: count)
    }

    /// With rings: a click places the layer on that field (sector × ring); a
    /// click on the field it already holds makes it play everywhere again.
    static func picking(_ zone: ControllerZone, sector index: Int, count: Int, ring: Int, bounds: [Double]) -> ControllerZone {
        guard bounds.count > 2, bounds.indices.contains(ring + 1) else { return picking(zone, sector: index, count: count) }
        let field = ControllerZone.segment(index: count > 1 ? index : 0, count: count, inner: bounds[ring], outer: bounds[ring + 1])
        return zone == field ? .whole : field
    }

    /// The stick position of a point on a surface of `size` (centre = rest,
    /// up = +y); nil outside the drawn circle.
    static func position(of location: CGPoint, in size: CGSize) -> ControllerPoint? {
        let radius = min(size.width, size.height) / 2
        guard radius > 0 else { return nil }
        let x = Double((location.x - size.width / 2) / radius), y = Double(-(location.y - size.height / 2) / radius)
        guard x * x + y * y <= 1.05 * 1.05 else { return nil }
        return ControllerPoint(x: x, y: y)
    }

    /// The layers drawn in sector `index` of `count`, inside out: those on the
    /// whole surface first (an inner ring), then those on that sector, each in
    /// document order.
    static func layers(in index: Int, of count: Int, _ layers: [ControllerLayer]) -> [ControllerLayer] {
        layers.filter { $0.zone == .whole } + layers.filter { $0.zone == .sector(index: index, count: count) }
    }

    /// Layers placed on another division than the one shown (Codex S3 A): they
    /// keep their sectors and are drawn as an outer rim, never hidden.
    static func otherDivisions(_ layers: [ControllerLayer], shown count: Int) -> [ControllerLayer] {
        layers.filter { if case let .sector(_, other) = $0.zone { return other != count }; return false }
    }

    /// The area a zone covers, in the pad's distances and the screen's sector
    /// geometry: `index`/`count` of the angle (count 1 = the full circle) and
    /// `inner…outer` of the distance. The one drawing rule for every zone kind.
    struct Area: Equatable { let index: Int; let count: Int; let inner: Double; let outer: Double }
    static func area(of zone: ControllerZone, playableStart start: Double) -> Area? {
        switch zone {
        case .whole: return .init(index: 0, count: 1, inner: start, outer: 1)
        case let .sector(index, count): return .init(index: index, count: count, inner: start, outer: 1)
        case let .segment(index, count, inner, outer): return .init(index: index, count: count, inner: inner, outer: outer)
        case .travel, .region: return nil
        }
    }

    /// A drawn area in the making (format 17, owner "Flächen selbst zeichnen"):
    /// it lives in the editor, never in the document, until it is valid and
    /// applied as one change. Corners are in whole thousandths in the stick
    /// square; past the circle they let the area take full travel.
    struct RegionDraft: Equatable {
        var points: [ControllerPoint] = []
        /// A click this close to a corner grabs it instead of adding one.
        static let grabDistance = 0.06

        /// A point of the surface in whole thousandths inside the stick square.
        static func snapped(_ point: ControllerPoint) -> ControllerPoint {
            func t(_ v: Double) -> Double { (min(max(v, -1), 1) * 1_000).rounded() / 1_000 }
            return ControllerPoint(x: t(point.x), y: t(point.y))
        }
        /// A point of a surface of `size` in the stick square (corners included).
        static func squarePosition(of location: CGPoint, in size: CGSize) -> ControllerPoint? {
            let radius = min(size.width, size.height) / 2
            guard radius > 0 else { return nil }
            return ControllerPoint(x: Double((location.x - size.width / 2) / radius), y: Double(-(location.y - size.height / 2) / radius))
        }
        /// The corner near `point`, if any.
        func corner(near point: ControllerPoint) -> Int? {
            points.indices.min { distance(points[$0], point) < distance(points[$1], point) }
                .flatMap { distance(points[$0], point) <= Self.grabDistance ? $0 : nil }
        }
        /// Adds a corner at the end; refused beside an existing one or past the limit.
        mutating func add(_ point: ControllerPoint) {
            guard points.count < ControllerZone.regionPointLimit, corner(near: point) == nil else { return }
            points.append(Self.snapped(point))
        }
        mutating func move(_ index: Int, to point: ControllerPoint) {
            guard points.indices.contains(index) else { return }
            points[index] = Self.snapped(point)
        }
        mutating func removeLast() { if !points.isEmpty { points.removeLast() } }
        /// The zone it makes; nil while it is no valid area.
        var zone: ControllerZone? {
            let zone = ControllerZone.region(points: points)
            return zone.isValid ? zone : nil
        }
        /// Why it cannot be applied yet, in the musician's words.
        var problem: String? {
            if points.count < 3 { return "Click at least three corners" }
            return zone == nil ? "The outline crosses itself or is too small · move or remove a corner" : nil
        }
        private func distance(_ a: ControllerPoint, _ b: ControllerPoint) -> Double { hypot(a.x - b.x, a.y - b.y) }
    }

    /// The edited layer with its new area, or nil when the change no longer
    /// applies: the layer is gone, locked, on another element, or its zone was
    /// changed elsewhere since the drawing started on `base` (it never
    /// resurrects a deleted layer nor overwrites a newer zone).
    static func applying(_ draft: RegionDraft, to id: UUID, element: ControllerElement, base: ControllerZone,
                         in layers: [ControllerLayer]) -> ControllerLayer? {
        guard let zone = draft.zone, var layer = layers.first(where: { $0.id == id }), layer.element == element, !layer.isLocked,
              layer.zone == base else { return nil }
        layer.zone = zone
        return layer
    }
}

/// The enlarged surface of one positional element: its layers' sectors in
/// their colors, the live position, and picking by clicking.
struct StickZoneEditor: View {
    @ObservedObject var instrument: SpatialInstrumentRuntimeModel
    let stage: ControllerStageModel
    let element: ControllerElement
    let display: PerformanceDisplayModel?
    @State private var count: Int?
    @State private var rings: Int?
    @State private var chosen: UUID?
    /// The area being drawn and the layer it is for; nil = picking sectors.
    @State private var draft: StickZoneEditing.RegionDraft?
    @State private var draftLayer: UUID?
    /// The zone the drawn layer had when drawing started (Codex R3 B).
    @State private var draftBase: ControllerZone?

    private var layers: [ControllerLayer] { instrument.document.controller.layers.filter { $0.element == element } }
    private var shownCount: Int { count ?? StickZoneEditing.initialCount(of: layers) }
    private var feel: ControllerDocument { instrument.document.controller }
    private var shownRings: Int { rings ?? StickZoneEditing.initialRings(of: layers, element: element, feel: feel) }
    private var bounds: [Double] { StickZoneEditing.ringBounds(shownRings, element: element, feel: feel) ?? [] }
    private var chosenLayer: ControllerLayer? {
        layers.first { $0.id == (chosen ?? stage.selection.layerID) } ?? layers.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "circle.grid.cross").foregroundColor(StageTheme.amber)
                Text("Zones · \(element.displayName)").font(.headline)
                Spacer()
                Button { stage.selection.closeZones() } label: { Image(systemName: "xmark.circle") }
                    .buttonStyle(.borderless).help("Close the stick surface").accessibilityLabel("Close zones")
                    .accessibilityIdentifier("controller.zones.close")
            }
            HStack(spacing: 6) {
                Text("Sectors").font(.caption).foregroundColor(.secondary)
                ForEach(StickZoneEditing.counts, id: \.self) { value in
                    Button { count = value } label: {
                        Text(value == 1 ? "Whole" : "\(value)").font(.caption.weight(.semibold).monospacedDigit())
                            .padding(.horizontal, 7).padding(.vertical, 4)
                            .background(Capsule().fill(value == shownCount ? StageTheme.amber.opacity(0.35) : Color.white.opacity(0.06)))
                    }
                    .buttonStyle(.plain).help(value == 1 ? "Show the undivided surface" : "Divide the surface into \(value) sectors")
                    .accessibilityIdentifier("controller.zones.count.\(value)")
                }
            }
            HStack(spacing: 6) {
                Text("Rings").font(.caption).foregroundColor(.secondary)
                ForEach(StickZoneEditing.ringCounts.filter { StickZoneEditing.ringBounds($0, element: element, feel: feel) != nil }, id: \.self) { value in
                    Button { rings = value } label: {
                        Text("\(value)").font(.caption.weight(.semibold).monospacedDigit())
                            .padding(.horizontal, 7).padding(.vertical, 4)
                            .background(Capsule().fill(value == shownRings ? StageTheme.amber.opacity(0.35) : Color.white.opacity(0.06)))
                    }
                    .buttonStyle(.plain)
                    .help(value == 1 ? "No rings: a field reaches from the dead centre to the rim" : "Divide the playable distance into \(value) rings")
                    .accessibilityIdentifier("controller.zones.rings.\(value)")
                }
            }
            regionTools
            if layers.isEmpty {
                Text("No layer on \(element.displayName) yet · add one in its card").font(.caption).foregroundColor(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(layers) { layer in
                            Button { chosen = layer.id } label: {
                                HStack(spacing: 4) {
                                    Circle().fill(color(layer.color)).frame(width: 10, height: 10)
                                    Text(layer.name).font(.caption).lineLimit(1)
                                    if layer.isLocked { Image(systemName: "lock.fill").font(.caption2) }
                                }
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(Capsule().stroke(layer.id == chosenLayer?.id ? StageTheme.amber : Color.white.opacity(0.15),
                                                             lineWidth: layer.id == chosenLayer?.id ? 2 : 1))
                            }
                            .buttonStyle(.plain).help(draft == nil ? "Place \(layer.name) by clicking a sector" : "Apply or discard the drawing first")
                            .disabled(draft != nil)
                        }
                    }
                }
            }
            GeometryReader { proxy in
                let side = min(proxy.size.width, proxy.size.height)
                Group {
                    if let current = draft {
                        StickRegionDrawPad(draft: Binding(get: { draft ?? current }, set: { draft = $0 }), layers: layers, count: shownCount,
                                           bounds: bounds, element: element, feel: feel, side: side)
                    } else {
                        StickZonePicker(instrument: instrument, layers: layers, count: shownCount, chosen: chosenLayer,
                                        element: element, side: side, bounds: bounds)
                    }
                }
                    .overlay(display.map { StickLiveDot(display: $0, element: element).frame(width: side, height: side).allowsHitTesting(false) })
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(minHeight: 220)
            if layers.contains(where: { StickZoneEditing.reach(of: $0.zone, element: element, feel: feel) != .full }) {
                Text("Dashed fields lie in the dead zone of the current feel: red never plays, amber only on the way back from further out")
                    .font(.caption2).foregroundColor(.orange)
            }
            Text(draft != nil ? "Click to add corners · drag a corner to move it · the grey centre is the dead zone"
                 : shownRings > 1 ? "Choose a layer, then click a field · click its field again to play everywhere · the grey centre is the dead zone"
                                  : "Choose a layer, then click a sector · click its sector again to play everywhere · or draw an area")
                .font(.caption2).foregroundColor(.secondary)
        }
        .padding(14)
        .frame(minWidth: 320, idealWidth: 420, maxWidth: 640, minHeight: 420, idealHeight: 520)
        .background(StageTheme.workspace)
        .accessibilityIdentifier("controller.zones")
    }

    private func color(_ value: SpatialLayerColor) -> Color { Color(red: value.red, green: value.green, blue: value.blue) }

    /// Draw, apply, discard; edit or remove the chosen layer's area.
    @ViewBuilder private var regionTools: some View {
        HStack(spacing: 8) {
            Text("Area").font(.caption).foregroundColor(.secondary)
            if let current = draft {
                Button { apply() } label: { Image(systemName: "checkmark.circle.fill") }
                    .disabled(current.zone == nil).help("Apply the drawn area to the layer")
                    .accessibilityLabel("Apply area").accessibilityIdentifier("controller.zones.region.apply")
                Button { draft?.removeLast() } label: { Image(systemName: "arrow.uturn.backward") }
                    .disabled(current.points.isEmpty).help("Remove the last corner").accessibilityLabel("Remove last corner")
                Button { draft = nil; draftLayer = nil; draftBase = nil } label: { Image(systemName: "xmark.circle") }
                    .help("Discard the drawing").accessibilityLabel("Discard drawing").accessibilityIdentifier("controller.zones.region.discard")
                // The layer the drawing belongs to stays named; the choice is locked meanwhile.
                let status = "for \(layers.first { $0.id == draftLayer }?.name ?? "—") · " + (current.problem ?? "\(current.points.count) corners")
                Text(status).font(.caption2).foregroundColor(current.problem == nil ? .secondary : .orange)
                    .accessibilityLabel(status).accessibilityIdentifier("controller.zones.region.status")
            } else if let layer = chosenLayer {
                Button { draftLayer = layer.id; draftBase = layer.zone; draft = .init(points: regionPoints(of: layer) ?? []) } label: { Image(systemName: "pencil.tip.crop.circle") }
                    .disabled(layer.isLocked).help(regionPoints(of: layer) == nil ? "Draw an area for \(layer.name)" : "Edit the area of \(layer.name)")
                    .accessibilityLabel("Draw area").accessibilityIdentifier("controller.zones.region.draw")
                if regionPoints(of: layer) != nil {
                    Button { var next = layer; next.zone = .whole; instrument.updateControllerAssignment(next) } label: { Image(systemName: "trash") }
                        .disabled(layer.isLocked).help("Remove the area: \(layer.name) plays on the whole surface")
                        .accessibilityLabel("Remove area").accessibilityIdentifier("controller.zones.region.remove")
                }
            }
        }
        .buttonStyle(.borderless)
    }

    private func regionPoints(of layer: ControllerLayer) -> [ControllerPoint]? {
        if case let .region(points) = layer.zone { return points }
        return nil
    }

    private func apply() {
        guard let current = draft, let id = draftLayer, let base = draftBase else { return }
        if let next = StickZoneEditing.applying(current, to: id, element: element, base: base, in: instrument.document.controller.layers) {
            instrument.updateControllerAssignment(next)
        }
        draft = nil; draftLayer = nil; draftBase = nil
    }
}

/// The surface while an area is drawn: a click adds a corner, a drag from a
/// corner moves it. Only the editor's draft changes; nothing reaches the
/// document or the player until it is applied.
struct StickRegionDrawPad: View {
    @Binding var draft: StickZoneEditing.RegionDraft
    let layers: [ControllerLayer]
    let count: Int
    let bounds: [Double]
    let element: ControllerElement
    let feel: ControllerDocument
    let side: CGFloat
    @State private var grabbed: Int?

    var body: some View {
        let size = CGSize(width: side, height: side)
        StickZoneSurface(layers: layers, count: count, chosen: nil, bounds: bounds, element: element,
                         start: StickZoneEditing.playableStart(of: element, feel: feel), feel: feel,
                         colors: { Color(red: $0.red, green: $0.green, blue: $0.blue) }, draft: draft)
            .frame(width: side, height: side)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    guard let start = StickZoneEditing.RegionDraft.squarePosition(of: value.startLocation, in: size),
                          let point = StickZoneEditing.RegionDraft.squarePosition(of: value.location, in: size) else { return }
                    if grabbed == nil, hypot(value.translation.width, value.translation.height) > 3 { grabbed = draft.corner(near: start) ?? -1 }
                    if let grabbed, grabbed >= 0 { draft.move(grabbed, to: point) }
                }
                .onEnded { value in
                    defer { grabbed = nil }
                    guard grabbed == nil, let point = StickZoneEditing.RegionDraft.squarePosition(of: value.location, in: size) else { return }
                    draft.add(point)
                })
            .accessibilityElement().accessibilityLabel("Draw an area on \(element.displayName)")
            .accessibilityIdentifier("controller.zones.draw")
    }

}

/// The clickable surface: a click places the chosen layer in the sector under
/// the pointer (same rule as the player); a click on its own sector makes it
/// whole again. Every change goes through `updateControllerAssignment` (lock, undo).
struct StickZonePicker: View {
    @ObservedObject var instrument: SpatialInstrumentRuntimeModel
    let layers: [ControllerLayer]
    let count: Int
    let chosen: ControllerLayer?
    let element: ControllerElement
    let side: CGFloat
    /// Ring borders (more than two values = rings shown); empty = sectors only.
    var bounds: [Double] = []

    var body: some View {
        let size = CGSize(width: side, height: side)
        let feel = instrument.document.controller
        StickZoneSurface(layers: layers, count: count, chosen: chosen?.id, bounds: bounds, element: element,
                         start: StickZoneEditing.playableStart(of: element, feel: feel), feel: feel,
                         colors: { Color(red: $0.red, green: $0.green, blue: $0.blue) })
            .frame(width: side, height: side)
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0).onEnded { value in
                guard let layer = chosen, let point = StickZoneEditing.position(of: value.location, in: size) else { return }
                let index = count > 1 ? ControllerZone.sector(at: point, count: count) : 0
                var next = layer
                if bounds.count > 2 {
                    // Rings: the dead centre places nothing.
                    guard let ring = StickZoneEditing.ring(of: point.magnitude, bounds: bounds) else { return }
                    next.zone = StickZoneEditing.picking(layer.zone, sector: index, count: count, ring: ring, bounds: bounds)
                } else {
                    next.zone = StickZoneEditing.picking(layer.zone, sector: index, count: count)
                }
                if next != layer { instrument.updateControllerAssignment(next) }
            })
            .accessibilityElement().accessibilityLabel("Stick surface of \(element.displayName)")
            .accessibilityIdentifier("controller.zones.surface")
    }
}

/// The drawing of the surface, true to the pad's geometry: every layer's area
/// where it really plays (sector and distance), layers on the same area split
/// into thin bands, the dead centre grey, the shown sector and ring borders,
/// and fields the current feel cannot reach marked.
private struct StickZoneSurface: View {
    let layers: [ControllerLayer]
    let count: Int
    let chosen: UUID?
    let bounds: [Double]
    let element: ControllerElement
    let start: Double
    let feel: ControllerDocument
    let colors: (SpatialLayerColor) -> Color
    var draft: StickZoneEditing.RegionDraft? = nil

    var body: some View {
        Canvas { context, size in
            let centre = CGPoint(x: size.width / 2, y: size.height / 2), radius = min(size.width, size.height) / 2 - 2
            func r(_ distance: Double) -> CGFloat { radius * CGFloat(min(max(distance, 0), 1)) }
            func wedge(_ index: Int, _ of: Int, _ inner: CGFloat, _ outer: CGFloat) -> Path {
                var path = Path()
                if of == 1 {
                    path.addEllipse(in: CGRect(x: centre.x - outer, y: centre.y - outer, width: 2 * outer, height: 2 * outer))
                    if inner > 0 { path.addEllipse(in: CGRect(x: centre.x - inner, y: centre.y - inner, width: 2 * inner, height: 2 * inner)) }
                    return path
                }
                // Screen angle: up is −90°, clockwise positive; sector `index` is centred on its bearing.
                let w = 360 / Double(of)
                let a0 = Angle(degrees: -90 + Double(index) * w - w / 2), a1 = Angle(degrees: -90 + Double(index) * w + w / 2)
                path.addArc(center: centre, radius: outer, startAngle: a0, endAngle: a1, clockwise: false)
                path.addArc(center: centre, radius: inner, startAngle: a1, endAngle: a0, clockwise: true)
                path.closeSubpath()
                return path
            }
            context.fill(Path(ellipseIn: CGRect(x: centre.x - radius, y: centre.y - radius, width: 2 * radius, height: 2 * radius)),
                         with: .color(Color.white.opacity(0.05)))
            // Layers on one and the same area share it in thin bands (document order inside out).
            var groups: [(area: StickZoneEditing.Area, layers: [ControllerLayer])] = []
            for layer in layers {
                guard let area = StickZoneEditing.area(of: layer.zone, playableStart: start) else { continue }
                if let at = groups.firstIndex(where: { $0.area == area }) { groups[at].layers.append(layer) } else { groups.append((area, [layer])) }
            }
            // Wide areas first, so a field on top of a whole-surface layer stays visible.
            func extent(_ area: StickZoneEditing.Area) -> Double { (area.outer - area.inner) / Double(area.count) }
            for group in groups.sorted(by: { extent($0.area) > extent($1.area) }) {
                let area = group.area
                for (band, layer) in group.layers.enumerated() {
                    let span = (area.outer - area.inner) / Double(group.layers.count)
                    let path = wedge(area.index, area.count, r(area.inner + span * Double(band)), r(area.inner + span * Double(band + 1)))
                    let reach = StickZoneEditing.reach(of: layer.zone, element: element, feel: feel)
                    let opacity = layer.zone == .whole ? 0.35 : (reach == .full ? 0.75 : 0.25)
                    context.fill(path, with: .color(colors(layer.color).opacity(opacity)), style: FillStyle(eoFill: true))
                    switch reach {
                    case .unreachable: context.stroke(path, with: .color(.red), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    case .onlyReturning: context.stroke(path, with: .color(StageTheme.amber), style: StrokeStyle(lineWidth: 1.5, dash: [2, 3]))
                    case .full: break
                    }
                    if layer.id == chosen { context.stroke(path, with: .color(.white), lineWidth: 2) }
                }
            }
            // Drawn areas on top, in their colours, each outlined.
            func screen(_ p: ControllerPoint) -> CGPoint { CGPoint(x: centre.x + radius * CGFloat(p.x), y: centre.y - radius * CGFloat(p.y)) }
            func outline(_ points: [ControllerPoint], closed: Bool) -> Path {
                var path = Path()
                guard let first = points.first else { return path }
                path.move(to: screen(first))
                for p in points.dropFirst() { path.addLine(to: screen(p)) }
                if closed { path.closeSubpath() }
                return path
            }
            for layer in layers {
                guard case let .region(points) = layer.zone else { continue }
                let path = outline(points, closed: true)
                // Beyond the circle the stick never reaches: drawn faint.
                context.fill(path, with: .color(colors(layer.color).opacity(0.15)))
                context.drawLayer { inner in
                    inner.clip(to: Path(ellipseIn: CGRect(x: centre.x - radius, y: centre.y - radius, width: 2 * radius, height: 2 * radius)))
                    inner.fill(path, with: .color(colors(layer.color).opacity(0.6)))
                }
                context.stroke(path, with: .color(layer.id == chosen ? .white : colors(layer.color)), lineWidth: layer.id == chosen ? 2 : 1.2)
            }
            // The dead centre: no field plays there from rest.
            if start > 0 {
                let dead = r(start)
                context.fill(Path(ellipseIn: CGRect(x: centre.x - dead, y: centre.y - dead, width: 2 * dead, height: 2 * dead)),
                             with: .color(Color.black.opacity(0.55)))
            }
            // Shown division: sector borders and ring borders, numbers in empty fields.
            let width = 360 / Double(count)
            if count > 1 {
                for index in 0..<count {
                    let a = Angle(degrees: -90 + Double(index) * width - width / 2)
                    var border = Path()
                    border.move(to: CGPoint(x: centre.x + r(start) * CGFloat(cos(a.radians)), y: centre.y + r(start) * CGFloat(sin(a.radians))))
                    border.addLine(to: CGPoint(x: centre.x + radius * CGFloat(cos(a.radians)), y: centre.y + radius * CGFloat(sin(a.radians))))
                    context.stroke(border, with: .color(Color.white.opacity(0.35)), lineWidth: 1)
                }
            }
            for border in bounds.dropFirst().dropLast() {
                let b = r(border)
                context.stroke(Path(ellipseIn: CGRect(x: centre.x - b, y: centre.y - b, width: 2 * b, height: 2 * b)),
                               with: .color(Color.white.opacity(0.35)), lineWidth: 1)
            }
            let rings = max(bounds.count - 1, 1), ringBounds = bounds.count > 1 ? bounds : [start, 1]
            for index in 0..<count {
                for ring in 0..<rings {
                    let mid = (ringBounds[ring] + ringBounds[ring + 1]) / 2
                    let occupied = layers.contains { layer in
                        guard let area = StickZoneEditing.area(of: layer.zone, playableStart: start) else { return false }
                        let sectorHit = area.count == 1 || (area.count == count && area.index == index)
                        return sectorHit && area.inner <= mid && mid < area.outer
                    }
                    guard !occupied, count > 1 || rings > 1 else { continue }
                    let angle = Angle(degrees: -90 + Double(index) * width)
                    let label = CGPoint(x: centre.x + r(mid) * CGFloat(cos(angle.radians)) * (count == 1 ? 0 : 1),
                                        y: centre.y + r(mid) * CGFloat(sin(angle.radians)) * (count == 1 ? 0 : 1) - (count == 1 ? r(mid) : 0))
                    context.draw(Text(rings > 1 ? "\(index + 1)·\(ring + 1)" : "\(index + 1)").font(.caption2).foregroundColor(.secondary), at: label)
                }
            }
            context.stroke(Path(ellipseIn: CGRect(x: centre.x - radius, y: centre.y - radius, width: 2 * radius, height: 2 * radius)),
                           with: .color(Color.white.opacity(0.4)), lineWidth: 1.5)
            // The drawing: dashed outline (amber when valid, orange while not), corners as dots.
            if let draft, !draft.points.isEmpty {
                let valid = draft.zone != nil
                let path = outline(draft.points, closed: draft.points.count >= 3)
                if valid { context.fill(path, with: .color(StageTheme.amber.opacity(0.25))) }
                context.stroke(path, with: .color(valid ? StageTheme.amber : .orange), style: StrokeStyle(lineWidth: 2, dash: [5, 3]))
                for p in draft.points {
                    let c = screen(p)
                    context.fill(Path(ellipseIn: CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8)), with: .color(.white))
                }
            }
        }
    }
}

/// The live stick position as a native dot (Codex S3 B): each display frame
/// moves one layer; SwiftUI and the surface drawing are never invalidated by it.
struct StickLiveDot: NSViewRepresentable {
    let display: PerformanceDisplayModel
    let element: ControllerElement

    @MainActor final class Coordinator {
        private var subscription: AnyCancellable?
        private var source: ObjectIdentifier?
        func observe(_ display: PerformanceDisplayModel, _ element: ControllerElement, view: DotView) {
            let identity = ObjectIdentifier(display)
            guard identity != source else { return }
            source = identity
            view.point = display.frame?.controller.state.position(element)
            subscription = display.$frame.map { $0?.controller.state.position(element) }.removeDuplicates().sink { [weak view] next in
                MainActor.assumeIsolated { view?.point = next }
            }
        }
    }
    final class DotView: NSView {
        private let dot = CALayer()
        var point: ControllerPoint? { didSet { if point != oldValue { place() } } }
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            dot.backgroundColor = NSColor(StageTheme.amber).cgColor
            dot.bounds = CGRect(x: 0, y: 0, width: 14, height: 14); dot.cornerRadius = 7
            layer?.addSublayer(dot)
            place()
        }
        required init?(coder: NSCoder) { nil }
        override func layout() { super.layout(); place() }
        /// Where the dot sits: the point the player evaluates, projected onto the
        /// circle when it lies outside (Codex R3 C; a corner (1, 1) is full travel
        /// at 45°). AppKit's y axis points up, like the stick's.
        static func location(of point: ControllerPoint, in bounds: CGRect) -> CGPoint {
            let radius = min(bounds.width, bounds.height) / 2 - 2
            let q = ControllerZone.regionPoint(point)
            return CGPoint(x: bounds.midX + CGFloat(q.x) * radius, y: bounds.midY + CGFloat(q.y) * radius)
        }
        private func place() {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            dot.isHidden = point == nil
            if let point {
                dot.position = Self.location(of: point, in: bounds)
            }
            CATransaction.commit()
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> DotView { DotView() }
    func updateNSView(_ view: DotView, context: Context) { context.coordinator.observe(display, element, view: view) }
}
