import Foundation
import PlanariumMusicCore

/// Layer-list operations of the pad (E1): pure, so every control uses the
/// same rules. A locked layer is refused centrally by `lockViolations`.
public extension ControllerDocument {
    /// Moves a layer one place up (−1) or down (+1); the upper layer has priority.
    func moving(_ id: UUID, by offset: Int) -> ControllerDocument {
        guard let index = layers.firstIndex(where: { $0.id == id }) else { return self }
        let target = index + offset
        guard layers.indices.contains(target) else { return self }
        var next = self
        next.layers.swapAt(index, target)
        return next
    }

    /// A copy right below the original, with fresh identities, unlocked and
    /// not soloed; it plays like the original.
    func duplicating(_ id: UUID, as newID: UUID = UUID(), routingID: UUID = UUID()) -> ControllerDocument {
        guard let index = layers.firstIndex(where: { $0.id == id }) else { return self }
        var copy = layers[index]
        copy.id = newID
        copy.routing.id = routingID
        copy.name += " copy"
        copy.isLocked = false
        copy.isSoloed = false
        var next = self
        next.layers.insert(copy, at: index + 1)
        return next
    }

    func removing(_ id: UUID) -> ControllerDocument {
        var next = self
        next.layers.removeAll { $0.id == id }
        return next
    }

    func updating(_ id: UUID, _ change: (inout ControllerLayer) -> Void) -> ControllerDocument {
        var next = self
        if let index = next.layers.firstIndex(where: { $0.id == id }) { change(&next.layers[index]) }
        return next
    }
}

/// Card operations for triggers (E2b): pure, shared by every card control.
public extension ControllerDocument {
    /// Splits a trigger layer into `count` equal travel steps: the layer keeps
    /// the lowest step, copies (fresh ids, "· 2", "· 3" …, unlocked) take the
    /// others right below it. Parts of one layer keep its solo: a soloed
    /// layer's steps all play. Only a trigger layer, 2…4.
    func splittingTravel(_ id: UUID, into count: Int, ids: [(layer: UUID, routing: UUID)]? = nil) -> ControllerDocument {
        guard (2...4).contains(count), let index = layers.firstIndex(where: { $0.id == id }),
              layers[index].element.kind == .trigger else { return self }
        let fresh = ids ?? (1..<count).map { _ in (UUID(), UUID()) }
        guard fresh.count == count - 1 else { return self }
        var next = self
        let original = layers[index]
        func bounds(_ step: Int) -> (Double, Double) { (Double(step) / Double(count), Double(step + 1) / Double(count)) }
        next.layers[index].zone = .travel(lower: 0, upper: bounds(0).1)
        for step in 1..<count {
            var copy = original
            copy.id = fresh[step - 1].layer
            copy.routing.id = fresh[step - 1].routing
            copy.name = original.name + " · \(step + 1)"
            copy.isLocked = false
            let (lower, upper) = bounds(step)
            copy.zone = .travel(lower: lower, upper: upper)
            next.layers.insert(copy, at: index + step)
        }
        return next
    }

    /// Moves the shared border of two adjacent travel zones on one trigger
    /// (`lower`'s upper bound = `upper`'s lower bound). The border stays at
    /// least 0.02 inside both zones.
    func movingTravelBorder(lower: UUID, upper: UUID, to value: Double) -> ControllerDocument {
        guard let a = layers.firstIndex(where: { $0.id == lower }), let b = layers.firstIndex(where: { $0.id == upper }),
              layers[a].element == layers[b].element,
              case let .travel(aLower, aUpper) = layers[a].zone, case let .travel(bLower, bUpper) = layers[b].zone,
              abs(aUpper - bLower) < 1e-9, value.isFinite,
              travelBorders(of: layers[a].element).contains(where: { $0.lower == lower && $0.upper == upper }) else { return self }
        let border = min(max(value, aLower + 0.02), bUpper - 0.02)
        guard border > aLower, border < bUpper else { return self }
        var next = self
        next.layers[a].zone = .travel(lower: aLower, upper: border)
        next.layers[b].zone = .travel(lower: border, upper: bUpper)
        return next
    }

    /// The step borders of one trigger: only between layers that follow each
    /// other in the layer list (a split puts its steps right below one
    /// another) with touching zones, so two independent step runs never couple.
    func travelBorders(of element: ControllerElement) -> [(lower: UUID, upper: UUID, at: Double)] {
        let run = layers.filter { $0.element == element }
        var result: [(lower: UUID, upper: UUID, at: Double)] = []
        for (a, b) in zip(run, run.dropFirst()) {
            guard case let .travel(_, aUpper) = a.zone, case let .travel(bLower, _) = b.zone, abs(aUpper - bLower) < 1e-9 else { continue }
            result.append((a.id, b.id, aUpper))
        }
        return result
    }
    /// The step run a layer belongs to (itself alone if it is no step).
    func travelRun(containing id: UUID, on element: ControllerElement) -> Set<UUID> {
        var run: Set<UUID> = [id]
        var changed = true
        let borders = travelBorders(of: element)
        while changed {
            changed = false
            for border in borders where run.contains(border.lower) != run.contains(border.upper) {
                run.insert(border.lower); run.insert(border.upper); changed = true
            }
        }
        return run
    }
}

/// One complete layer-list operation (K-EDIT): the next controller document
/// and the origin of every layer it adds. The origin is the single truth for
/// both the stored scenes (a new layer joins its origin's scenes) and the
/// running scene on Q (it plays exactly when its origin plays). Deleted layers
/// follow from before/after. Pure: the application applies it as one undoable
/// edit and hands `origins` explicitly to the install and the history.
public struct ControllerLayerEdit: Equatable {
    public var controller: ControllerDocument
    /// New layer id → the existing layer it was made from.
    public var origins: [UUID: UUID]

    public init(controller: ControllerDocument, origins: [UUID: UUID] = [:]) {
        self.controller = controller; self.origins = origins
    }

    /// Whole replacement (assistant, feel, a card field): no origins.
    public static func replacing(with controller: ControllerDocument) -> ControllerLayerEdit { .init(controller: controller) }
    /// Steps of one layer: same settings including solo; each step takes the original's membership.
    public static func split(_ id: UUID, into count: Int, in document: ControllerDocument,
                             ids: [(layer: UUID, routing: UUID)]) -> ControllerLayerEdit {
        .init(controller: document.splittingTravel(id, into: count, ids: ids),
              origins: Dictionary(uniqueKeysWithValues: ids.map { ($0.layer, id) }))
    }
    /// An own copy (unlocked, not soloed) that takes the original's membership.
    public static func duplicate(_ id: UUID, in document: ControllerDocument, as newID: UUID = UUID(),
                                 routingID: UUID = UUID()) -> ControllerLayerEdit {
        .init(controller: document.duplicating(id, as: newID, routingID: routingID), origins: [newID: id])
    }
    /// Priority only; membership never changes.
    public static func move(_ id: UUID, by offset: Int, in document: ControllerDocument) -> ControllerLayerEdit {
        .init(controller: document.moving(id, by: offset))
    }
    /// Its notes end on install; it leaves every stored scene.
    public static func remove(_ id: UUID, in document: ControllerDocument) -> ControllerLayerEdit {
        .init(controller: document.removing(id))
    }

    /// The stored scenes after this edit: a new layer joins every scene that
    /// holds its origin; a deleted layer leaves every scene.
    public func scenes(_ scenes: [SpatialScene]) -> [SpatialScene] {
        let known = Set(controller.layers.map(\.id))
        return scenes.map { scene in
            guard var members = scene.activeControllerLayerIDs else { return scene }
            for (layer, origin) in origins where members.contains(origin) { members.insert(layer) }
            members.formIntersection(known)
            var next = scene
            if members != scene.activeControllerLayerIDs { next.activeControllerLayerIDs = members }
            return next
        }
    }
}
