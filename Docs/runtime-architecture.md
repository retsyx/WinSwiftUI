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
- An `NSView` that overrides `draw(_:)` also owns a canvas element filling it. `needsDisplay` replays `draw(_:)` into the canvas's command list. A view larger than 8192 device pixels on either axis (a long document) has a canvas over only a part of it: what is visible of it with as much again each way, given to `draw(_:)` as the dirty rectangle and drawn again when what is visible leaves it (`Runtime/ViewElements.swift`).
- An `NSHostingView` owns the element that SwiftUI's nodes attach their elements to.
- A SwiftUI node owns an element only when it has something to show or intercept: text, a shape, an image, a control, a canvas, a clip, an opacity, a transform, or input handlers. Layout-only nodes own none.
- An `NSViewRepresentable` node inserts its `NSView` as a subview of the `NSHostingView` and positions it from SwiftUI's layout. The view's element is placed among SwiftUI's own elements, at the node's place in the drawing order.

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
- `body` runs inside `withObservationTracking`, so reading an `@Observable` model subscribes the node. The next evaluation ends that subscription (`Runtime/ObservedReading.swift`): Observation itself ends one only when something it read changes, so a node updated often would leave one behind each time. `ObservableObject` wrappers subscribe to `objectWillChange`. A state box's `didChange` marks its node dirty.
- Reconciling compares types. Same type at the same position: the child is updated with the new value. Different type: the child is replaced, and the old one disappears (running `onDisappear`, cancelling tasks).
- `ForEach` reconciles by identifier, keeping nodes for identifiers that persist. `id(_:)` replaces the node when its value changes.
- A node whose view value is rebuilt by its parent is updated again: bodies under it are evaluated again, as the runtime does not prove a child unchanged. Its layout is kept when the value leaves it as it was (below).
- `equatable()` (`Runtime/EquatableNodes.swift`) is where the app proves it: an update from above stops at an `EquatableView` whose new value equals the old, and nothing under it is visited. What is under it is still refreshed by its own state, by what it observes, and by a binding stored in the view whose value changed. A change of the environment goes down through it by itself (`_ViewHost.updatesOnlyEnvironment`): bodies are kept, except those whose `@Environment` properties read what changed. Environments are compared value by value, objects by identity; a closure is the same only while it is the same closure value.

**2. Layout.** From the root, with the window's content size.

- Layout is SwiftUI's protocol: a parent proposes a size, the child answers with the size it takes, and the parent places it.
- Every unary node answers `sizeThatFits(_:)` and accepts `place(in:)`. Results are cached per proposal and kept from one pass to the next. Each node has a layout stamp, which changes for the node and every node above it when the node first takes a value, takes one that changes its layout, is refreshed, or is removed (its parent's), or when a representable's view invalidates its intrinsic size; sizes, guides and a container's items are kept while the stamp is unchanged. A new value leaves the stamp alone when the node has no layout of its own (a body, a tuple, a modifier that does not affect layout: their items are their children's, whose stamps speak for them), or when the node can tell that its layout inputs are the same: a text's resolved text, a stack's `Layout` value and layout direction, a padding's or frame's modifier (compared field by field, `Runtime/SameValue.swift`), a shape, an image's natural size, a control's look, a `ForEach`'s order. A representable is measured again at the proposals it has answered and keeps its stamp if every answer is the same. So a pass after a change measures the changed nodes and the path above them, a body evaluated again with nothing changed measures nothing, and placement still visits the whole tree. A change inside a `GeometryReader` stops at the reader, whose size is the same whatever it holds (`layoutIgnoresContent`). A text node also keeps the platform's measurements while its resolved text is unchanged.
- Containers run a `Layout` value over proxies of their items. The built-in stacks and grids are themselves `Layout` types, so an app's own `Layout` uses the same path.
- Leaves measure themselves: text and stock controls through the platform, images by their size, shapes and colours by taking what is offered.
- Placement carries the origin relative to the nearest ancestor that owns an element, because that is the coordinate space the element is positioned in.

**3. Commit.** Nodes whose frame or appearance changed push it to their elements. Preferences are gathered upward. Callbacks that depend on layout (`GeometryReader`, `onGeometryChange`, `onPreferenceChange`) run now, and if they change state, another pass follows. A `GeometryReader` makes its content again, before anything is committed, when its frame changed or when a named coordinate space it asked about (`frame(in:)`, `bounds(of:)`) now answers otherwise; a scroll view's space, its visible area, is one, so content that depends on what is in view is made in the update that scrolls. A pass that keeps re-triggering itself is cut off after a fixed number of rounds with a diagnostic.

### What is platform-independent

Everything in steps 1 and 2 except leaf measurement. The runtime reaches the platform through one protocol, so tests supply a fake that measures text at a fixed width per character and records element operations. The core is tested by building a view, running a pass, and asserting on frames and on the recorded operations.

Because the headless platform's numbers are not WinUI's, layout must not depend on what a platform happens to report where SwiftUI's own rule decides. Two such rules, each learnt from a real window:

- **What stretches is SwiftUI's to say.** A slider, a text field, a secure field, an editor and a linear progress view take all the width they are offered: offered an infinite width, they report it, whatever the platform's ideal width (`_stretchesAcross` in `Runtime/ControlNodes.swift`). WinUI's slider has an ideal width of 18 points, so a stack that asked the platform judged it no more flexible than a label and sized it first.
- **A guide is explicit only where some view set it.** A stack's alignment line is reported as its explicit guide only when a child's guide is explicit (`Layout/Containers.swift`); otherwise the default merge carries it up through every container, and a frame aligns its content by it.

Three switches help when a real window looks wrong or slow: `WSU_TRACE_MEASURE=1` prints every platform control measurement (kind, title, proposal, answer), `WSU_TRACE_LAYOUT=1` prints each hosting view's node tree with the frame of every node after its first passes, and `WSU_TRACE_UPDATE=1` prints a line per pass with the time spent updating, laying out and committing, the bodies refreshed, the nodes updated, the sizes computed and the platform's text measurements. `Scripts\snapshot-app.ps1` keeps an app's whole output beside its pictures.

### Controls and their labels

SwiftUI draws a stock control's label itself, so that the label can be any view in the app's font and colour: over a button, beside a check box, a switch, a slider or a picker. To assistive technology the control and its label are one element, as on macOS: the platform control is named by the label's text and the drawn label is hidden (`Runtime/ControlLabels.swift`; the bridge puts a control element's name on the WinUI control itself). A control is measured without its label, as its padding and its height with one line of its own text; the label's size is the label's.

### Gestures, focus and input

- A node with tap, press, drag, hover or drop handling owns an element with input callbacks. Recognition (tap against drag, exclusivity, simultaneity) is done in Swift from raw pointer events.
- An event a node does not handle continues to its ancestors, in the bridge and then in AppKit's responder chain.
- `@FocusState` and `focused(_:)` map to element focus. Keyboard shortcuts on buttons and menu commands are matched in the window's key preview.

### Scenes

`App.main()` collects the app's scenes and commands, starts the AppKit application, and creates windows as shim `NSWindow` objects with `NSHostingView` content. Commands become the window's menu bar. `openWindow`, `@SceneStorage`, `onOpenURL` and focused values are implemented in this layer on top of AppKit windows.

As built (`Sources/SwiftUI/Scenes`):

- **Windows.** A scene's window takes its first size from the scene or, failing that, from its content; its title, colour scheme and smallest size follow what the content asks for after every pass. The content is measured before the window exists, so everything measurable must be measurable out of a window.
- **Menu bar.** Windows has a menu bar per window, not per application, so each window gets its own, built from its scene's commands (`CommandsRuntime.swift`), but for a settings window, which has none, as on a Mac and as Windows' settings windows have none inside the standard menus as Windows arranges them (`StandardMenus.swift`): File, Edit, View, the app's own menus, Window, Help. Commands are evaluated like views, in a host of the window's own that is never laid out, with the window's environment and the focused values of the window's content. AppKit shows it through `NSWindow._menuBar` while the app has set no `NSApp.mainMenu`.
- **Keyboard shortcuts.** The hosting view is offered every key as a key equivalent and performs the button whose shortcut it is, asking what the content presents first; a sheet keeps keys from what is under it.
- **Opened URLs.** A window that is open takes a URL only if its content claims it with `handlesExternalEvents(preferring:allowing:)`; otherwise the URL opens a new window of the scene whose `handlesExternalEvents(matching:)` covers it. Its `onOpenURL` actions then run. What no scene takes goes to the app delegate.
- **Started again while running.** The second launch hands over to the first, which comes forward, and opens a window as at launch if it has none.
- **Restoration** (`SceneRestoration.swift`). The windows open when the app ends come back at its next launch, in place of the first scene's window: each with its scene, the value it presents, its `@SceneStorage` values and its frame, zoomed if it was, the key window in front. They are kept in `<defaults store>.savedState.plist` beside the app's defaults, written a second after a change and as the app terminates, so an app that ended abnormally comes back too. A window the user closes does not come back, nor one whose `isRestorable` the app set to false; but where an app quits with its last window (Windows), the windows that close as it quits do, unless another window stays or opens: closing the last window is how a Windows user quits. A settings window, which has no menu bar on Windows, comes back over a window of the first scene.

## AppKit runtime

- `NSApplication.run()` starts the bridge's loop and does not return. The bridge's callbacks become delegate calls.
- The taskbar stands for the Dock: the app's icon and badge are on its windows' taskbar buttons, and a request for the user's attention (`requestUserAttention(_:)`) flashes the button of one window, the main window if the app has one, where a Mac bounces the Dock icon; the app's becoming active ends it (`Bridge/INTERFACE-RULINGS.md`, "Version 13").
- A window's display pass (`Runtime/WindowRuntime.swift`) lays out, updates tracking areas, draws and commits layers, in AppKit's order. Views asking for layout or display schedule one on the main queue; a window ordered in is displayed before the call returns, as AppKit displays a window before it shows, so what a hosting view shows, its representables' views among it, exists by then.
- Bridge input callbacks on a view's element are turned into `NSEvent` objects and delivered as AppKit does: `hitTest` from the window's content view finds the target for pointer events; key events go to the first responder; unhandled events travel the responder chain.
- A view's element takes pointer input over its whole frame only if the view could respond; `hitTest` returning nil lets the event through to whatever is behind, which LAD's overlay views rely on.
- Target and action, standard actions and notifications go through the Objective-C compatibility runtime (DESIGN.md section 6.7).
- Drawing classes (`NSBezierPath`, `NSColor.setFill`, `NSImage.draw`, `NSGraphicsContext`) record into the current canvas. A view that asks its drawing context for `cgContext` draws from then on into a bitmap of its dirty rectangle at the backing scale, recorded as one image over what came before (`NSGraphicsContext.cgContext`).
- Layers (`Runtime/LayerTree.swift`). A view's own layer is shown by its element: clip, opacity and hidden state as the element's, background, contents and border on its canvas under what `draw(_:)` records, and its shadow by an element behind everything the view shows. Its sublayers (and a `CAShapeLayer`'s path) are drawn in a sublayer host, in front of the view's canvas and behind its subviews, which on a Mac are sublayers among the others. Each layer draws its shadow, background, contents, shape, sublayers by `zPosition`, then border; consecutive drawing shares a canvas, in the host's coordinates and as large as what it draws. A layer with opacity below 1 or that masks to its bounds is a container, faded as one group and clipped; a shadow is the platform's shadow of an element whose own content is clipped away by an empty clip (a canvas with the layer drawn on it, or an empty container clipped to the shadow path). Each layer's geometry is one affine transform; a transform's perspective is left out. AppKit's backing layer of a flipped view is geometry-flipped, so sublayers use the view's coordinates. Layers do not announce changes: at each commit, the end of a turn of the loop, a layer-backed view compares a snapshot of its tree with the last and redraws when it differs. Nothing animates: a change shows whole at that commit, so `CATransaction`'s duration and disabled actions change nothing on screen.
- Text (`TextKit/`). A text view that can be edited when it enters a window shows the platform's editor, which holds, lays out, scrolls and draws its text; its layout manager answers from the editor's lines. Any other text (a text view that cannot be edited, and every standalone layout manager) is laid out in-process, TextKit 1's way. A scroll view's document view that shows the editor is kept the clip view's size, since the editor scrolls; one that draws its text is placed in the clip view's scroll element at its own size, which follows its text however the storage is edited, as any document view is:
  - Lines come from Core Graphics's text engine (`CGContext.layoutParagraph`, `CoreGraphics/TextParagraph.swift`): one paragraph at a time, broken by DirectWrite at the width the container, text blocks, padding and indents leave, each line as high as its fonts need, with the line heights of the platform's text elements. A paragraph laid out at a width is as high as SwiftUI's `Text` of the same text measures there. The first line is broken at its own indent's width; a tab is laid out as a space stretched to its tab stop. `NSFont`'s `ascender`, `descender` and `leading` are the engine's for a line of the font (the descent takes in the line gap, so the leading is zero), so that they describe its line fragments as on a Mac.
  - Text that runs from right to left (`CoreGraphics/TextDirection.swift`) is resolved and placed by DirectWrite, told which way the paragraph runs (its style, or its first strong letter, found by Windows' ICU); only paragraphs with such text, or marked so, take this path. String drawing runs every paragraph from left to right, so the layout manager draws what runs one way at a time, between invisible marks that keep it so.
  - The layout manager (`TextLayoutEngine.swift`) stacks the lines into line fragments: paragraph spacing before a paragraph, and line spacing after every line but the text's last, as TextKit 1 does. Paragraphs that list the same text block object are one block: the block says where its text goes (`rectForLayout`) and how large it is around it (`boundsRect`); a table's cells ask the table, which places them in columns, and a row is as high as its tallest cell. These are called through the classes, so subclasses decide.
  - Non-contiguous layout (`NonContiguousLayout.swift`). A layout manager that allows it cuts the text into pieces of about 4096 characters, between top-level paragraphs and blocks and between the rows of a long top-level table, and lays out a piece only when its glyphs or the part of the container it takes are asked about (a text view draws only what shows). A piece laid out by itself is laid out as in the whole text; the others are estimated, a line a paragraph for so many characters, scaled by the first piece laid out. A piece laid out takes the difference from its estimate out of the estimates of its neighbours not laid out, so the pieces laid out, and the text that shows, stay where they are; only what those cannot absorb moves what follows, and the text view resizes at the end of the turn.
  - A text view that cannot be edited is laid out by its layout manager outside a window too: it is as large as that layout says, and moves and scrolls by lines and pages itself (`scrollToEndOfDocument`, `pageDown`, ...), laying out first what it is about to show.
  - Drawing (`drawBackground`, `drawGlyphs`) goes to the current graphics context: blocks through their `drawBackground(withFrame:…)`; background colours, temporary attributes' colours and the selection through `fillBackgroundRectArray`; glyphs as string drawing, a stretch between tabs at a time, each at its place on its line. A text view that draws its text does this in its `draw(_:)`, and selects, copies and follows links with the mouse and keys itself (`TextViewDrawing.swift`).
  - Finding (`TextFinder.swift`). A text view that uses the find bar has an `NSTextFinder` of its own; the scroll view shows the finder's bar, built from AppKit's own controls, above or below the clip view (`NSScrollView.tile()`, as a table's header). A match is shown by selecting it; a text view that draws its text draws an incremental search's matches under them. Nothing is dimmed and no find indicator is drawn. One search string serves the whole process.
- Tables (`Tables/`). `NSTableView` and `NSOutlineView` are view-based, built from AppKit's own views on the platform's elements; the platform has no part in them but scrolling.
  - The table is the document view of a clip view, flipped, as wide as its columns and as high as its rows and never smaller than the clip view, so that the background, a click and a drop reach it everywhere. Its header view is not its subview: the scroll view shows it above the clip view (`NSScrollView.tile()`), and the table keeps its bounds scrolled sideways with the clip view.
  - Only the rows in view, and two beyond each end, have views: an `NSTableRowView` each, holding the delegate's cell views. The clip view tells its document view when it scrolls or changes size (`NSView._clipViewGeometryDidChange`), and the table makes and lets go of row views there and then. Cell views that leave are kept by identifier for `makeView(withIdentifier:owner:)`. A row whose view holds the first responder keeps it out of view. A row view's frame is its row's rectangle moved onto the window's pixels, so that what neighbouring rows draw meets without a seam at fractional scales; `rect(ofRow:)` stays in points.
  - The table draws nothing itself, so that a long table has no canvas as long as itself: a background view kept over the visible part draws the background, grid and selected columns (through the table's `drawBackground(inClipRect:)` and the rest), each row view draws its own background, selection and separator, and the mark of a drop between rows is a small view in front.
  - Rows are loaded lazily. `reloadData()` marks them and sets the row views aside (they stay on screen until the next layout replaces them); the data source is asked when rows are next needed. Rows are one height unless the delegate may give heights (`_objcOptional`), in which case every row is asked once per reload.
  - An outline is a table whose rows are the items of a tree in view. It overrides the hooks through which a table asks about rows (`_ask…`, `_tell…` in `NSTableView`), keeps an entry per item it was given (items known by identity) and the set of expanded items, and its selection follows items, not row numbers. A row's disclosure button is a subview of its row view.
  - Clicks on labels and images come to the table up the responder chain, which selects on the press as a Mac's does and starts a drag of the rows through `beginDraggingSession` when the data source writes them to the pasteboard. An editable text field in a cell is the platform's field and takes its click itself.
  - To assistive technology the table is a list and each row view a list item that says whether it is selected, selects on its default action and, in an outline, opens and closes by a named action.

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
- `measure` and `size(of:for:)` must be pure functions of the proposal and the node's current state. Results are cached per proposal until the node's layout stamp changes, so state that changes a node's size must reach it through `update` or `refresh`, or the node must call `invalidateLayout()` and `host.setNeedsLayout()`. A new kind of node changes its stamp on every value unless it says otherwise: one whose items are its children's answers false to `hasLayoutOfItsOwn`, and one that can tell its layout inputs are unchanged sets `keepsLayout` in `update`. One whose children's values do not depend on its environment answers true to `passesOnItsValue`, so that an update of the environment alone stays one below it. Only what its own sizes, guides, spacing, priority and layout values are worked out from counts, environment included.
- Children are created and updated only through `reconcile(_:with:environment:)`, which handles replacement, mounting and unmounting.
- A node that owns children overrides `children` to list them all, in view order. If it draws them in another order, it also overrides `drawingChildren`.
- A view that its container measures and does not show, a candidate `ViewThatFits` has not chosen, is *left out* (`_ViewNode.isLeftOut`): it keeps its nodes and state, and the commit step passes over it, so it has no element, stand-in or AppKit view in its container; it takes no focus or shortcut, does not appear, presents nothing, and its preferences and focused values are not gathered. Layout decides it, and a round of the update observers follows when it changes.
- Side effects belong in `didMount`, `willUnmount`, `treeDidUpdate` and `treeDidLayout`, not in `update` or `measure`. A node that needs the last two registers with `host.observeUpdates(_:)` or `host.observeLayout(_:)` in `didMount`.
- State changes go through `invalidate()`, which is safe from any thread and takes effect in the host's next pass. Nothing mutates the tree in the middle of a pass.
- A value that travels up the tree is a preference: override `reducePreference(_:into:)` to write or transform one, and read with `preference(_:)`.
- Anything that needs the platform goes through `_Platform`. If a view needs a new platform service, add it to the protocol with a doc comment and give the test fake a simple arithmetic implementation.

**Tests.** Each node gets tests in the style of the existing ones: build a view, run a pass with the fake platform, assert exact frames or the order of callbacks. The fake measures text at 10 points per character and 20 per line, so expected frames are computed by hand in a comment.

## From nodes to elements: the commit step

The update and layout steps leave every node with a frame in the host's coordinates. The commit step makes the platform's element tree agree with it. It is in `Sources/SwiftUI/Runtime/Commit.swift` and is tested against the headless platform in `Tests/SwiftUITests/CommitTests.swift`.

**The host.** A `_ViewHost` made with `init(services:)` measures through the platform and shows its content in `rootElement`, a container the host's owner supplies. A host with no root element only lays out, which is how most tests use it. `update()` ends with one `commit()`, after the tree has settled.

**Which nodes own an element.** A node that has something to show or to intercept conforms to `_ElementNode`. Everything else owns nothing and costs the platform nothing.

| Node | Element | Holds its content's elements |
| --- | --- | --- |
| Text | A text element, with runs resolved from the environment | no |
| Shapes, `Color`, `Divider`, style backgrounds | A shape element: path, fill and stroke | no |
| Opacity, clip, scale, rotation, hidden, hit testing | A container around the content (`_EffectElementNode`) | yes |
| `Image`, `Canvas`, stock controls | The matching platform element | no |
| `ScrollView` in a host without an owner view (a test host) | A scroll element and a content container | yes |
| `ScrollView` in a host with an owner view (a hosting view, a sheet, a popover) | None of its own: an `NSScrollView` (below) | yes, in its document view's hosted element |

**The pass.** The host walks the nodes in drawing order with a cursor: the element that is currently the parent, that element's origin in host coordinates, and the children gathered for it so far.

- A node with an element has it made the first time (`makeElement`), appended to the cursor's children, and given its frame relative to the cursor's origin. Then `updateElement` pushes what the element shows.
- If the element holds content, the nodes under it are walked with it as the new parent; otherwise the walk goes on in the same parent.
- When the walk leaves a parent, its children are arranged: elements no longer wanted are removed, and the rest are inserted or moved only where the order differs.
- Nothing is pushed that has not changed. The step remembers each element's frame and children; each node remembers what else it last pushed.
- An unmounted node drops its element, which leaves the platform's tree when its parent is next arranged.

**Drawing order.** `children` is view order, which preferences and state depend on. The walk uses `drawingChildren`, which differs in two places: a background is drawn before its content, and a container draws its items by z-index (`_drawingOrder(of:)`).

**Resolving values.** A node resolves what it shows when it is updated, because the answers depend on its environment, and hands the platform plain values. `Runtime/Resolve.swift` turns colours (system colours by colour scheme), shape styles (the foreground style and its levels, tint, separator), fonts (text styles at macOS's sizes), paths and `Text` (runs and layout options) into the platform's types. Measuring uses the same resolved text as drawing, so the two agree.

### Giving a node an element

1. Conform the node class to `_ElementNode` (a leaf) or `_EffectElementNode` (a container around its content).
2. `makeElement(_:)` returns the right kind from the platform. It is called once.
3. In `update(_:)`, resolve what will be shown from the view and `environment`, and store it.
4. `updateElement(_:size:)` compares what is stored with what was last pushed, pushes the difference, and remembers it. It is called on every commit, so it must do nothing when nothing changed.
5. Handlers that the platform calls (a control's value changing, a pointer event) are installed in `makeElement` and read the node's current state when they fire; they change app state through bindings and actions, which invalidates nodes in the usual way. They never touch the tree directly.

A leaf's frame is the node's `frame`. An effect's is `layoutBounds`: the union of its content's items.

**Representables.** An `NSViewRepresentable` node owns no element of its own. Its `NSView` is a subview of its nearest **AppKit container**: the document view of the closest enclosing `ScrollView` in AppKit mode, else the host's owner view. The view's own element, which AppKit makes, is placed by the commit step at the node's place in the drawing order (`NSView._elementIsPlacedByHost`), and the commit step keeps each container's subviews in drawing order. An effect around a representable therefore applies to it; a transform around one moves its element but not its AppKit frame.

**`ScrollView` as AppKit sees it** (work package 3.18B; `Docs/design/swiftui-seen-from-appkit.md`, section 3). In a host with an owner view a `ScrollView` is a real `NSScrollView` (`_HostingScrollView`), with a clip view that reports its bounds and a flipped document view whose hosted element holds the content's elements, so that a representable inside finds its `enclosingScrollView` and app code can watch and move the clip view's bounds as on a Mac. AppKit owns the platform scroll element and the offset: the clip view's bounds origin is the truth, the node records it and invalidates when it moves, and moves the node makes itself (`ScrollViewReader`) go through `scroll(to:)` and `reflectScrolledClipView`, with the echo ignored. In a host without an owner view the node keeps its own scroll element; one `measure` and one `place` serve both modes, and a change of owner switches mode, keeping the offset.

**`TextField` as AppKit sees it** (work package 3.18E; the design's section 4.5; `Runtime/TextFieldViews.swift`). In a host with an owner view a `TextField` is a real `NSTextField` (`_HostingTextField`; a `SecureField` an `NSSecureTextField`), hosted as a representable's view is, so that Mac code finds it, makes it first responder and edits it through its field editor. The binding is `stringValue` (the user's edits arrive through `textDidChange(_:)`), `@FocusState` is the window's first responder both ways (AppKit tells a view when the first responder enters or leaves it, `NSView._firstResponderDidChange`), `onSubmit` is the field's action, `onExitCommand` is `cancelOperation(_:)`, the prompt or title is `placeholderString`, and style, alignment, enabled state, control size, font and colour are the field's. In a host without an owner view the node keeps its platform field; one `measure` serves both, and a change of owner switches mode, keeping the text, the selection and the focus. A field on the vertical axis stays an element in both modes.

**Escape** (work package 3.19; `Runtime/ExitCommands.swift`). Escape runs the nearest `onExitCommand` around the view that has focus, as on a Mac, by two paths: a key on a platform element bubbles to its host's root element, whose key handler runs the focused node's exit command (controls, in any host); a key on an AppKit view inside a hosting view, or inside a popover's or a sheet's content view, is interpreted by AppKit, and `cancelOperation(_:)` reaches that view, which runs the exit command of the node whose view holds the first responder, or of the focused node. With no handler, or nothing focused, the key goes on as before; in a popover the platform, or the popover's window on a `cancelOperation(_:)` nothing took, closes the popover.

**Key presses** (`Runtime/KeyPresses.swift`). `onKeyPress` actions run before the focused control or the first responder has the key: a window offers each key to the views in it (`NSView._takesKeyBeforeFirstResponder(_:)`, an addition to AppKit's API for this) after key equivalents, whether the platform previews the key or an app sends the event to the window, and a view that shows SwiftUI content sends it from the node that has focus upward until an action returns `.handled`. A key that is a shortcut in the window's menu bar, which the platform matches later, is not offered.

**Accessibility** (`Runtime/AccessibilityNodes.swift`). The platform describes its elements to assistive technology, so what a modifier says goes on an element. `accessibilityRepresentation` (`Runtime/AccessibilityRepresentation.swift`) hides the view and gives the represented views elements in a wholly transparent container that takes no input; their text has a plain element with the text as its label, and they are placed and committed only when they change, since an app may represent thousands of rows it does not draw. `accessibilityVoiceOverEnabled` is whether a screen reader runs (AppKit's `Runtime/ScreenReader.swift`): Windows' system parameter for it, or Narrator's own note in the registry.

**Input.** A node that handles gestures installs input handlers on its element and returns "handled" for what it consumes. Everything else bubbles to the window's root element, where AppKit dispatches it (see "AppKit runtime"). A mouse event an app sends through AppKit (`NSApp.sendEvent`, `postEvent`) rather than one the platform sent reaches an `NSHostingView` (or a popover's or sheet's content view), which asks the platform which element a press there would reach (`PlatformWindow.element(at:)`), finds the node that made it, and delivers as the platform would, running a stock control's own response (`Runtime/AppKitEvents.swift`, work package 3.18C). Nothing it does reaches the platform as input: pointer capture is kept in-process, and a drag started this way traps by name.

**Popovers** (`Runtime/PresentationNodes.swift`; AppKit's `Panels/Popovers.swift`). Presented from an AppKit window, a popover's content is in an AppKit window of its own, as on a Mac: a `_NSPopoverWindow`, a panel and a child window of the presenting window, with no platform window. Its root element is what the platform shows as the popover, and takes the input that reaches it as a window's root does; its content view (`_PresentedContentView`, as a sheet's) holds the content's root element and is its host's owner view from the first pass, so representables, `NSScrollView`s, `NSTextField`s and stand-ins are there as in a hosting view. `view.window` inside is the popover's window, whose coordinates are the popover's own and whose frame is where the platform put it on screen. It has its own first responder, which holds the platform focus of the window it is shown in; that window previews its keys and stays the application's key window, the popover's window answers `isKeyWindow` as it does, and keys and untargeted actions go to the popover's first responder first while one of its views holds it. Closing it, by the binding or the user, takes the first responder from its views first. A host in no view (a test's) still hands the popover's root element to the platform directly.
