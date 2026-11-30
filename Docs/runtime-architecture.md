# Runtime architecture: from a SwiftUI view to pixels

This says how the shim runs an app's interface: which layer owns what, and the interfaces between them. It is the design for PLAN.md phase 3 ("first window"). DESIGN.md section 6 gives the reasons for the overall shape; this document is the next level down.

## Layers

```text
App code:  SwiftUI views, AppKit views, scenes, commands
   │
SwiftUI runtime (WSUSwiftUI)        nodes, state, layout, gestures, focus
   │   hosts its content in an NSHostingView, as on macOS
AppKit runtime (WSUAppKit)          NSApplication, NSWindow, NSView tree, events, drawing
   │
WSUPlatform                         Swift face of the bridge: typed handles, closures for callbacks
   │
Bridge (WSUBridge.dll)              WinUI 3 elements, Direct3D, system services
```

Two rules hold the layers together:

1. **SwiftUI sits on AppKit, as on macOS.** A SwiftUI window is a shim `NSWindow` whose content view is an `NSHostingView`. LAD reaches the `NSWindow` behind its SwiftUI views and changes it, walks `superview` chains from views it embeds, and overrides `hitTest` on them. That only works if the AppKit objects are the real structure and not a façade.
2. **Only AppKit and SwiftUI primitives touch the platform.** Everything above them is platform-independent Swift and is tested without a window.

## The element tree

The bridge shows a tree of elements positioned by frame (see `Bridge/include/WSUBridge.h`). The mapping:

- An `NSWindow` owns a bridge window. Its root element holds the content view's element.
- Every `NSView` owns one container element. Subviews' elements are its children, in the same order. The view's `frame` is the element's frame, converted from AppKit's bottom-left origin unless the superview is flipped.
- An `NSView` that overrides `draw(_:)` also owns a canvas element filling it. `needsDisplay` replays `draw(_:)` into the canvas's command list.
- An `NSHostingView` owns the element that SwiftUI's nodes attach their elements to.
- A SwiftUI node owns an element only when it has something to show or intercept: text, a shape, an image, a control, a canvas, a clip, an opacity, a transform, or input handlers. Layout-only nodes own none.
- An `NSViewRepresentable` node inserts its `NSView` as a subview of the `NSHostingView` and positions it from SwiftUI's layout. The view's element therefore lands inside the hosting view's element, at the right place in the stacking order.

## SwiftUI runtime

### Nodes

The runtime keeps one `_ViewNode` per view value on screen, composite or primitive. Nodes form a tree that mirrors the view structure. A node holds:

- the current view value and its type;
- its parent and children;
- the environment it was updated with;
- for a composite view: the storage for its state wrappers, and its observation subscriptions;
- its layout behaviour;
- its element, if it owns one;
- values that travel upward: preferences and layout traits.

Node behaviour is a class hierarchy under `_ViewNode`. The main kinds:

| Kind | Used for | Children |
| --- | --- | --- |
| Composite | Any view with a `body` | One: the body |
| Tuple, group, conditional, optional, `ForEach` | Structure with no layout of its own | Several; they are spliced into the parent's list |
| Layout container | Stacks, grids, `Layout` types | The flattened items of its content |
| Layout wrapper | `padding`, `frame`, `fixedSize`, `overlay`, `background`, `offset` | One, or one plus a secondary |
| Effect wrapper | `opacity`, `clipShape`, `shadow`, hit-testing and gesture modifiers | One; owns an element |
| Environment and trait wrapper | `environment`, `font`, `foregroundStyle`, `disabled`, `layoutPriority`, `id` | One; no layout of its own |
| Leaf | `Text`, shapes, `Image`, `Color`, `Spacer`, controls, `Canvas`, representables | None |

A node is either **unary** (one layout item) or **multi** (its children are spliced into whatever container holds it). A container asks its content for the flattened list of unary items. This is what makes `VStack { A; if x { B }; ForEach(...) }` lay out as a flat list.

### Update

A window's host owns the root node and a set of dirty nodes. A change schedules one pass on the main queue, in three steps.

**1. Update.** Each dirty node is brought up to date, parents before children.

- A composite node installs its state storage into the fresh view value, evaluates `body`, and reconciles its child with the result.
- State wrappers hold a reference box (already so in the declarations). A view value is rebuilt on every update with fresh boxes; the node points each box at the storage it already owns. Wrappers are found by reflecting over the view value's stored properties, in declaration order.
- `body` runs inside `withObservationTracking`, so reading an `@Observable` model subscribes the node. `ObservableObject` wrappers subscribe to `objectWillChange`. A state box's `didChange` marks its node dirty.
- Reconciling compares types. Same type at the same position: the child is updated with the new value. Different type: the child is replaced, and the old one disappears (running `onDisappear`, cancelling tasks).
- `ForEach` reconciles by identifier, keeping nodes for identifiers that persist. `id(_:)` replaces the node when its value changes.
- A node whose view value is rebuilt by its parent is updated again. The first version does not try to prove a child unchanged; that optimisation comes after correctness.

**2. Layout.** From the root, with the window's content size.

- Layout is SwiftUI's protocol: a parent proposes a size, the child answers with the size it takes, and the parent places it.
- Every unary node answers `sizeThatFits(_:)` and accepts `place(in:)`. Results are cached per proposal within a pass.
- Containers run a `Layout` value over proxies of their items. The built-in stacks and grids are themselves `Layout` types, so an app's own `Layout` uses the same path.
- Leaves measure themselves: text and stock controls through the platform, images by their size, shapes and colours by taking what is offered.
- Placement carries the origin relative to the nearest ancestor that owns an element, because that is the coordinate space the element is positioned in.

**3. Commit.** Nodes whose frame or appearance changed push it to their elements. Preferences are gathered upward. Callbacks that depend on layout (`GeometryReader`, `onGeometryChange`, `onPreferenceChange`) run now, and if they change state, another pass follows. A pass that keeps re-triggering itself is cut off after a fixed number of rounds with a diagnostic.

### What is platform-independent

Everything in steps 1 and 2 except leaf measurement. The runtime reaches the platform through one protocol, so tests supply a fake that measures text at a fixed width per character and records element operations. The core is tested by building a view, running a pass, and asserting on frames and on the recorded operations.

### Gestures, focus and input

- A node with tap, press, drag, hover or drop handling owns an element with input callbacks. Recognition (tap against drag, exclusivity, simultaneity) is done in Swift from raw pointer events.
- An event a node does not handle continues to its ancestors, in the bridge and then in AppKit's responder chain.
- `@FocusState` and `focused(_:)` map to element focus. Keyboard shortcuts on buttons and menu commands are matched in the window's key preview.

### Scenes

`App.main()` collects the app's scenes and commands, starts the AppKit application, and creates windows as shim `NSWindow` objects with `NSHostingView` content. Commands become the window's menu bar. `openWindow`, `@SceneStorage`, `onOpenURL` and focused values are implemented in this layer on top of AppKit windows.

## AppKit runtime

- `NSApplication.run()` starts the bridge's loop and does not return. The bridge's callbacks become delegate calls.
- Bridge input callbacks on a view's element are turned into `NSEvent` objects and delivered as AppKit does: `hitTest` from the window's content view finds the target for pointer events; key events go to the first responder; unhandled events travel the responder chain.
- A view's element takes pointer input over its whole frame only if the view could respond; `hitTest` returning nil lets the event through to whatever is behind, which LAD's overlay views rely on.
- Target and action, standard actions and notifications go through the Objective-C compatibility runtime (DESIGN.md section 6.7).
- Drawing classes (`NSBezierPath`, `NSColor.setFill`, `NSImage.draw`, `NSGraphicsContext`) record into the current canvas.

## Order of work

1. Bridge, first slice (work package 3.3, running).
2. `WSUPlatform`: Swift wrappers over the bridge header.
3. SwiftUI runtime core, headless: nodes, update, layout, with a fake platform. This needs nothing from the others and can start now.
4. AppKit runtime core: application, windows, the view tree's elements, events.
5. SwiftUI on AppKit: `NSHostingView`, the leaf nodes, scenes.
6. Breadth: controls, menus, dialogs, drag and drop, the long tail of modifiers.

Steps 3 and 4 define the interfaces the rest is written against, so they stay with the lead. Step 2 and most of step 6 are specified well enough to delegate.

## Extending the SwiftUI runtime

The core is in `Sources/SwiftUI/Runtime` and is tested headlessly in `Tests/SwiftUITests/RuntimeLayoutTests.swift`. Every view and modifier declared in the module that has no node yet traps by name when it is shown. Giving one a node follows a few fixed patterns.

**Giving a type its node.** A primitive view or modifier gets a `_makeNode()` in an extension, which returns a new node of the right class:

```swift
extension Spacer {
    @MainActor func _makeNode() -> _ViewNode { _SpacerNode() }
}
```

The node receives the view value in `update(_:)`, on creation and again on every later update. It reads what it needs from the value there, never in `init`.

**Which class to extend.**

| The view or modifier | Base class | Override |
| --- | --- | --- |
| Has no children and measures itself | `_ViewNode` | `update`, `measure` |
| Is a modifier that changes layout | `_ModifierNode<M>` | `affectsLayout` (true), and `size(of:for:)`, `place(_:at:size:)` as needed |
| Is a modifier that changes the environment | `_ModifierNode<M>` | `contentEnvironment` |
| Is a modifier that records something and leaves layout alone | `_ModifierNode<M>` | nothing for layout; keep `affectsLayout` false |
| Arranges children with a `Layout` | `_LayoutContainerNode<L>` | none; write the `Layout` |
| Only gives structure (one child or several, no layout) | `_ForwardingNode`, `_ContentNode`, or a `_ViewNode` whose `appendItems` splices its children | `update` |
| Has a body the runtime evaluates | follow `_CompositeNode` | `update`, `refresh` |

**Rules.**

- A wrapper lays out *one item of its content*, passed in as `base`. Never assume the content is a single view: `Group { A; B }.padding()` gives the padding node two items.
- `measure` and `size(of:for:)` must be pure functions of the proposal and the node's current state. Results are cached per proposal for the layout pass.
- Children are created and updated only through `reconcile(_:with:environment:)`, which handles replacement, mounting and unmounting.
- A node that owns children overrides `children` to list them all, in drawing order (back to front).
- Side effects belong in `didMount`, `willUnmount`, `treeDidUpdate` and `treeDidLayout`, not in `update` or `measure`. A node that needs the last two registers with `host.observeUpdates(_:)` or `host.observeLayout(_:)` in `didMount`.
- State changes go through `invalidate()`, which is safe from any thread and takes effect in the host's next pass. Nothing mutates the tree in the middle of a pass.
- A value that travels up the tree is a preference: override `reducePreference(_:into:)` to write or transform one, and read with `preference(_:)`.
- Anything that needs the platform goes through `_Platform`. If a view needs a new platform service, add it to the protocol with a doc comment and give the test fake a simple arithmetic implementation.

**Tests.** Each node gets tests in the style of the existing ones: build a view, run a pass with the fake platform, assert exact frames or the order of callbacks. The fake measures text at 10 points per character and 20 per line, so expected frames are computed by hand in a comment.

## From nodes to elements: the commit step (design, not yet built)

The update and layout steps leave every node with a frame in the host's coordinates. The commit step makes the platform's element tree agree with it. It belongs to the lead and is built once the headless platform and the AppKit runtime have landed.

**Which nodes own an element.**

| Node | Element |
| --- | --- |
| Text | A text element, with runs resolved from the environment (font, foreground style, line limit) |
| Shapes, `Color`, style backgrounds | A shape element: path, fill and stroke |
| `Image` | An image element |
| `Canvas` | A canvas element fed the recorded commands |
| Stock controls | The matching platform control |
| Opacity, clip, shadow, scale, rotation, hit-testing and gesture modifiers | A container element around their content |
| `ScrollView` | A scroll element whose content is a container |
| Everything else | None |

**The pass.** After layout, the host walks the nodes in drawing order with a cursor: the element that is currently the parent, that element's origin in host coordinates, and the next child index.

- A node with an element puts it at the cursor's index in the cursor's parent (inserting or moving only when it is not already there), sets its frame relative to the parent's origin, and pushes whatever appearance changed.
- If that element is a container, the node's children are walked with it as the new parent; otherwise the walk continues in the same parent.
- When the walk leaves a parent, children beyond the cursor's index that belong to nodes no longer present are removed. A node being unmounted also removes its own element.
- Nothing is pushed to the platform that has not changed since the last pass. Each node remembers what it last pushed.

**Representables.** An `NSViewRepresentable` node owns no element of its own. Its `NSView` is a subview of the `NSHostingView`, positioned by setting the view's frame, and AppKit keeps that view's element in step. Its place in the drawing order is fixed by reordering the hosting view's subviews to match the nodes' order. A representable's element therefore always sits directly inside the hosting view's element, and an effect wrapper around a representable does not apply to it in the first version; that is a known gap, to be closed by giving such wrappers a container view of their own.

**Input.** A node that handles gestures installs input handlers on its container element and returns "handled" for what it consumes. Everything else bubbles to the window's root element, where AppKit dispatches it (see "AppKit runtime").

**Text measurement** switches from the test fake to the platform's `measureText`, through an adapter that builds runs from a `Text` and its environment. The headless platform's arithmetic text keeps the layout tests exact.
