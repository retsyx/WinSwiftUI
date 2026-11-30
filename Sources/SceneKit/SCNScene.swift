// SCNScene: the root of a scene graph and the scene-wide settings.

/// A scene: a tree of nodes under `rootNode`, a background, and the
/// environment that lights physically based materials.
open class SCNScene: NSObject {
    public override init() {
        super.init()
    }

    /// The node every other node of the scene descends from.
    open private(set) var rootNode = SCNNode()

    /// What is drawn behind the scene: a colour or an image.
    open private(set) var background = SCNMaterialProperty()

    /// An image of the surroundings that lights physically based materials.
    open private(set) var lightingEnvironment = SCNMaterialProperty()

    /// Whether actions, animations and physics in the scene are paused.
    open var isPaused: Bool = false
}
