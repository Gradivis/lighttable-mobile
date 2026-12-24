import ComposableArchitecture
import Foundation
import LightTableKit

/// The phone's edit session behind LightTableKit's crop tool (CropDragDriver, CropShape): each `perform` is one engine
/// command on the editor's recipe, and its answer goes back to the store as the recipe's new crop. The recipe is the
/// state, so a cancelled gesture is the recipe from before it and the next render puts the engine back there.
@MainActor
final class MobileEditSession: EditSessioning {
    private let store: StoreOf<EditorFeature>
    private let engine: EngineClient
    private var opened = 0
    private var open: CommandGesture?
    /// The newest perform sent; an older answer arriving after it is dropped.
    private var sent = 0
    private var bases = StraightenBase()

    init(store: StoreOf<EditorFeature>, engine: EngineClient) {
        self.store = store
        self.engine = engine
    }

    var document: String? { (store.recipe.crop ?? EditRecipe.Crop()).document }
    var cropRefusal: String? { nil }
    var cropRefusalKnown: Bool { true }
    var renderArguments: [String] { [] }
    var interacting: Bool { open != nil }

    @discardableResult
    func perform(_ command: String, params: String, in gesture: CommandGesture?) async throws -> Bool {
        if let gesture, gesture != open { return false }
        sent += 1
        let ticket = sent
        let now = store.recipe.crop ?? EditRecipe.Crop()
        // A straighten turns from the crop the last non-straighten command left (Kit's StraightenBase), so an angle
        // always gives one rectangle and 0 gives the crop back, however many angles a drag passed through.
        var recipe = store.recipe
        if command == "crop.straighten", let base = bases.base(of: now.document) {
            recipe.crop = now
            recipe.crop?.rect = [base.x0, base.y0, base.x1, base.y1]
            recipe.crop?.angle = base.angle
        }
        let next = try await engine.perform(store.item.originalURL, recipe, command, params)
        let crop = next.crop ?? EditRecipe.Crop()
        bases.record(crop.document, sent: now.document, command: command)
        guard ticket == sent, gesture == nil || gesture == open,
              crop != (store.recipe.crop ?? EditRecipe.Crop()) || next.spots != store.recipe.spots else { return false }
        // A quarter turn turns the spots with the photo (the engine wrapper's `rotate`): same step.
        store.send(.cropChanged(crop, inGesture: gesture != nil, spots: next.spots))
        return true
    }

    func beginCommandGesture() -> CommandGesture {
        opened += 1
        let gesture = CommandGesture(id: opened)
        open = gesture
        store.send(.cropGestureBegan)
        return gesture
    }

    func endCommandGesture(_ gesture: CommandGesture) {
        guard open == gesture else { return }
        open = nil
        store.send(.cropGestureEnded)
    }

    @discardableResult
    func cancelCommandGesture(_ gesture: CommandGesture) -> Bool {
        guard open == gesture else { return false }
        open = nil
        store.send(.cropGestureCancelled)
        return true
    }
}
