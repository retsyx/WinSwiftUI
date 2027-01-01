# SwiftUI content seen from AppKit (design proposal, work package 3.18)

Written 2026-11-30 against `main` at `7d89e90`, for the lead's review. Nothing here is built; the probes in section 7 are throwaway.

## 0. Summary

On a Mac, SwiftUI content inside an `NSHostingView` is not only layers: some of it is AppKit views. LAD's code and 29 of its tests (in 8 classes) depend on three kinds of those, and on the hosting view taking AppKit's mouse events. The shim has none of them.

The recommendation, in order of soundness:

1. **A SwiftUI `ScrollView` in a hosting view is a real `NSScrollView`.** AppKit's scroll view owns the platform scroll element; SwiftUI's scroll node places the scroll view and puts its content into the document view, as a hosting view does. Representables and nested scroll views inside become subviews of the document view, so `enclosingScrollView`, the clip view's bounds, its notifications and coordinate conversion are AppKit's own. Every macOS release since 10.15 does this (observed; section 2).
2. **The hosting view takes AppKit's mouse events and delivers them into its content**, as the platform would have. Apple documents that a hosting view "coordinates event delivery" and overrides `mouseDown` and its siblings. Without it, no click a test or an app sends through `NSApp.sendEvent` reaches a SwiftUI button.
3. **Light stand-ins: one element-less leaf `NSView` per SwiftUI control**, at the control's frame, so that AppKit's view tree has something at each control, as macOS has had wherever there is evidence (an `NSButton` or `NSSlider` on older releases; on the release LAD's tests were written against, a view at every button, plain ones included). Clicks on a stand-in travel up the responder chain to the hosting view, so a stand-in decides nothing. Borderless and link buttons are `NSButton`s, as on every release. No stand-ins for text, images, shapes or rows.
4. Later and separately: **`TextField` as a real `NSTextField`**, as on every release; LAD's rename tests drive it through the field editor.

Not recommended: imitating one release's private classes, counts or decorations (focus-ring views, popover anchors).

Expected effect, with the AppKit groundwork (an event queue for `postEvent`/`nextEvent`, a clip view that stays within its document): 17 of the Parts sidebar's 19 tests, probably all 19, and the motion slider test pass; the revision picker's 4 and the program pane's 2 also need `/tmp` (cause 2 in PLAN.md); 3 more tests sit behind other causes first. Section 5 has the packages, their files and their tests.

## 1. What LAD relies on

### 1.1 LAD's own code

| Where | What it does with SwiftUI content | AppKit it uses |
| --- | --- | --- |
| `PartsScrollAnchor` (`PartsScrollAnchor.swift`), a representable in `.background` of the Parts list's `VStack`, inside a `ScrollView` | Keeps the list's requested top across layout changes; a clamp caused by a temporarily small viewport must not become the new position | `enclosingScrollView` (from `viewDidMoveToWindow`, `viewDidMoveToSuperview` and `updateNSView`); `scrollView.contentView`; `postsFrameChangedNotifications`, `postsBoundsChangedNotifications`; observers of `NSView.frameDidChangeNotification` and `boundsDidChangeNotification` on the clip view, queue `.main`; `clip.bounds`, `bounds.origin`, `bounds.size`; `clip.constrainBoundsRect(_:)`; `clip.scroll(to:)`; `scroll.reflectScrolledClipView(_:)`; `hitTest` returning nil |
| `PartDropContentAnchorView` (`PartTreeDrop.swift`), a flipped representable in `.background` of the same `VStack` | Converts a drag's window location into the list content's coordinates, which `onGeometryChange(... .named(contentSpace))` fills with folder frames | `convert(_:from: nil)`; `visibleRect` (must be clipped by the scroll viewport, or a drop over the header matches a folder scrolled out of sight); `window`; `enclosingScrollView` |
| `PartDropDestinationView.nextScrollStep` (`PartTreeDrop.swift`), a representable in `.background` of the whole pane, outside the `ScrollView` | Scrolls the list while a drag hovers within 28 points of its edge | `drop.contentAnchor?.enclosingScrollView`; `clip.visibleRect`, `clip.bounds`, `clip.convert(_:from: nil)`, `constrainBoundsRect`, `scroll(to:)`, `reflectScrolledClipView`; a `Timer` in the common modes |
| `PromptFilePathDropRegion` | `editor.enclosingScrollView` of an `NSTextView` inside LAD's own `NSScrollView` representable | Pure AppKit; works today |

In the shim the representables' views are subviews of the hosting view, so `enclosingScrollView` is nil: the anchor disconnects and the drag never scrolls, silently (probe P5 shows it). `visibleRect` is clipped by the hosting view, not by the scroll viewport.

### 1.2 The view-tree shapes the tests look for

All of these tests build an `NSHostingView` in a window of their own and search its descendants.

- **S1, a scroll view.** `descendants(host).compactMap { $0 as? NSScrollView }`: the first one, or the first whose `documentView.bounds.height > 1800` and `contentSize.height > 50`, or whose document is 1.5 times wider than `contentSize`. Then `documentView`, `documentView.bounds`, `isFlipped`, `contentSize`, `documentVisibleRect`, `contentView.scroll(to:)` and `reflectScrolledClipView`, `frame`, `host.convert(_:from:)`, `isHiddenOrHasHiddenAncestor`. The same `NSScrollView` object must survive updates that keep the `ScrollView` (`remainingProgram === program`).
- **S2, leaves in the document.** `descendants(document)` where `subviews.isEmpty && !isHiddenOrHasHiddenAncestor`, each converted to the host's coordinates. Parts: width over 120, height 20 to 45 (20 to 40 in the scroll tests), grouped by mid-Y within 1 point, the narrowest of each group taken as the row's button; the count must equal the number of rows, every one of 137 rows in one test. Revision picker: width and height over 5, de-duplicated, exactly two per row, the first more than twice as wide as the second.
- **S3, leaves anywhere in the host.** The prompt's remove buttons: leaves of 19 by 19 points (after the button's `.offset`). The motion slider: every descendant wider than three quarters of the host and lower than 30 points must have the same frame ("its keyboard proxy and focus ring share it").
- **S4, AppKit control classes.** An `NSButton` among the host's descendants for a `.borderless` SwiftUI `Button` (header's Save New); an editable `NSTextField` for a SwiftUI `TextField`, with `currentEditor()` an `NSTextView`, `stringValue`, `alignment`, `placeholderString`, `window.makeFirstResponder(field)`.
- **S5, events.** A synthetic `leftMouseDown`/`leftMouseUp` at a leaf's centre, through `NSApp.sendEvent` or `window.sendEvent`, after `host.hitTest` at that point returned non-nil; the release is queued first with `NSApp.postEvent(_:atStart:)` and fetched back with `nextEvent(matching:until:inMode:dequeue:)`. Shift-clicks read `NSApp.currentEvent?.modifierFlags` inside the button's action. The slider gets a down, ten `leftMouseDragged` and an up, 15 ms apart. Return and Escape go as `keyDown` through `NSApp.sendEvent` to the field editor.
- **S6, drops.** Dragging-destination methods are called directly on the view found by `registeredDraggedTypes` and frame; nothing in the SwiftUI content may register a text type.

### 1.3 Test by test

"A" to "E" are the packages of section 5: A, AppKit groundwork (clip view, event queue); B, `ScrollView` as `NSScrollView`; C, AppKit events into SwiftUI; D, control stand-ins; E, `TextField` as `NSTextField`.

| Tests | Fail today at | Needs | Also blocked by |
| --- | --- | --- | --- |
| `PartsSidebarInteractionTests`, 8 click tests | `rowFrames`: no `NSScrollView` | S1, S2, S5: A, B, C, D | nothing known |
| `PartsSidebarInteractionTests.testNativeTextDrops…`, `testDroppingDraggedParts…` | `rowFrames` | S1, S2, S6, the anchor's geometry: B, D | nothing known |
| `PartsSidebarScrollTests.testNewRevision…`, `testNestedChildSelection…`, `testNearBottomSelection…`, `testExplicitScrollAfterViewportClamp…` | `partsScroll`: no `NSScrollView` | S1, `PartsScrollAnchor` working, the clip view constrained when frames change: A, B | nothing known |
| `PartsSidebarScrollTests.testHoverOpensClosedFolder…` | `partsScroll` | S1, the anchor's conversion: B | the hover `Timer` must fire while the test awaits |
| `PartsSidebarScrollTests.testWorkspaceMeasurements…` | `partsScroll` | S1 inside `WorkspaceView`'s split view: A, B | `ProjectSidebarSplitViewTests`' divider failures may reach it |
| `PartsSidebarScrollTests.testStationaryDragScrolls…` | `partsScroll` | S1, `nextScrollStep`: A, B | `RunLoop.main.run(mode: .eventTracking, …)` must fire a common-modes timer (probe P4) |
| `PartsSidebarScrollTests.testScrolledPartDrop…` | `partsScroll` | S1, S2 over all 137 rows: B, D | nothing known |
| `PartsSidebarScrollTests.testClickingVisibleNestedChild…` | `partsScroll` | S1, S2, S5: A, B, C, D | nothing known |
| `ProjectRevisionPickerViewTests.testClickingAVersionRow…` | `rowFrames` | S1 (with a `LazyVStack`), S2 exactly two per row, S5 through `window.sendEvent`: B, C, D | writes `/tmp/lad-version-picker-rows.png` (cause 2) |
| `ProjectRevisionPickerViewTests`, the 3 rename tests | `rowFrames` | as above, plus S4's text field and keys: E | `/tmp` snapshots (cause 2) |
| `ProjectSidebarLayoutTests` (2) | `programScroll`: no `NSScrollView` | S1 twice (vertical, and both axes), frames following window size: A, B | `/tmp` snapshots (cause 2) |
| `AssemblyMotionSliderInteractionTests` (1) | `sliderFrame`: no descendant at the slider | S3, S5's drag with slider semantics: C, D | nothing known |
| `PromptImageAttachmentTests.testMultipleImageCards…` | the decoded thumbnails draw no pixels | S3 (19 by 19), S5: A, C, D | its image cause first |
| `WorkspaceHeaderTests.testLongDesignName…` | "The file doesn't exist" (a 220-character name: long paths, decision 4) | S4 `NSButton` and `NSTextField`, S5: A, C, D, E | long paths first |
| `ConversationSearchTests.testSearchField…` | traps at `NSApplication.unhide` | S4 `NSTextField` with placeholder and field editor, S1 for the conversation: B, E | `unhide` first |

Do **not** share this cause:

- `ProjectActivityImageViewTests` (3 failing, 2 trapped): the image is an `NSImageView` representable, not inside a `ScrollView`; the failure is that the captured bitmap has no image pixels (`cacheDisplay` of the platform's rendering, the same family as `PromptImageAttachmentTests`' thumbnails). The 2 traps are `postEvent`, which package A implements; they then reach the same pixel check.
- `ProjectSidebarSplitViewTests` (3): LAD's own `NSSplitView` representable and its divider fractions after resizing.
- `AgentPermissionNativeTests` (4): an `NSAlert` sheet's buttons are the platform dialog's, not `NSButton` subviews of the alert window (`Panels/Alerts.swift`).
- `WorkspaceHeaderTests.testWindowButtons…`: the frame view's `hitTest` returns nil, so the standard window buttons are not hit; `testFullScreen…` traps at `toggleFullScreen`.
- `ProjectRenameOutsideClickTests.testClickingBlankWorkspace…`: plain AppKit, no SwiftUI.

Out of reach of this design: anything that depends on the exact number of decorative views a given macOS release adds (none of LAD's tests requires more than one per control, by their own de-duplication), a drag started from SwiftUI content by synthetic events (refused, section 4.4), and a `nextEvent` that waits for real platform events (section 5, package A).

## 2. What macOS does

Apple documents almost nothing about which parts of SwiftUI content are AppKit views. Each statement below is marked.

### 2.1 Documented by Apple

- `NSHostingView`: "A hosting view acts as a bridge between your SwiftUI views and your AppKit interface. During layout, the hosting view reports the content size preferences ... The hosting view also coordinates event delivery." It overrides `mouseDown`, `mouseUp`, `mouseDragged`, `mouseMoved`, `rightMouseDown`, `otherMouseDown`, `scrollWheel`, `magnify`, `cursorUpdate`, `hitTest(_:)`, `menu(for:)`, `acceptsFirstMouse(for:)`, `didAddSubview(_:)`, `willRemoveSubview(_:)`, `isFlipped`, `accessibilityHitTest(_:)`, `accessibilityChildren()` ([NSHostingView](https://developer.apple.com/documentation/swiftui/nshostingview)). That it adds subviews of its own, and handles mouse events for its content, follows from those overrides; what the subviews are is not said.
- `NSClipView` "holds the document view of an `NSScrollView`, clipping the document view to its frame, handling the details of scrolling in an efficient manner, and updating the `NSScrollView` when the document view's size or position changes"; `viewFrameChanged(_:)` and `viewBoundsChanged(_:)` handle the two notifications; `documentRect` is "the document view's frame, adjusted to the size of the clip view if the document view is smaller"; `constrainBoundsRect(_:)` "constrains the bounds of the clip view while the user is magnifying and scrolling" ([NSClipView](https://developer.apple.com/documentation/appkit/nsclipview), [constrainBoundsRect](https://developer.apple.com/documentation/appkit/nsclipview/constrainboundsrect(_:))).
- `enclosingScrollView`: the nearest ancestor scroll view ([enclosingScrollView](https://developer.apple.com/documentation/appkit/nsview/enclosingscrollview)).

### 2.2 Observed, and citable

**SwiftUI-Introspect** ([siteline/swiftui-introspect](https://github.com/siteline/swiftui-introspect)), a widely used open-source library that finds the AppKit view behind a SwiftUI view in the live hierarchy and declares, per macOS release, where one exists:

| SwiftUI | AppKit view | macOS releases |
| --- | --- | --- |
| `ScrollView` | `NSScrollView` | 10.15 to 27, every release |
| `List` | `NSTableView` | 10.15 to 27 |
| `TextField` | `NSTextField` | 10.15 to 27 |
| `Slider` | `NSSlider` | 10.15 to 26; "On macOS 27, sliders are not backed by `NSSlider`" |
| `Toggle` (default style) | `NSButton` | 10.15 to 26; not on 27 |
| `Button` | `NSButton` | 10.15 to 15 for the default style (no `buttonStyle`), bordered, borderless and link; from 26, "only the `.borderless` and `.link` button styles"; `.plain` is not listed on any release |
| `Text`, `Image`, shapes, stacks, `Color` | none ("No underlying view") | |

So the stable part, every release, is: a `ScrollView` is an `NSScrollView`, a `TextField` an `NSTextField`, a borderless or link `Button` an `NSButton`. The rest moved between releases.

**LAD's own tests**, written against a Mac by LAD's author (release not stated), show on that Mac:

- The first `NSScrollView` among the hosting view's descendants is the `ScrollView`'s, and a representable inside the scroll content is inside its document view (`PartsScrollAnchor` needs `enclosingScrollView`; the tests read `documentView`).
- The document is flipped. `testStationaryDragScrollsAtBothEdgesAndStopsOnExit` expects a drag held near the window's bottom edge to increase `documentVisibleRect.minY`; with `nextScrollStep`'s arithmetic that holds only if the clip view, and so the document view, is flipped. (Inference from a test that passes on the Mac.)
- Every SwiftUI button, including `.plain` ones that no release backs with an `NSButton`, has at least one leaf `NSView` at its rendered frame, after `.offset` (the 19 by 19 remove buttons). Some frames are duplicated: "Decorative focus views may share those bounds", "Deduplicate native focus decorations", and for the slider "its keyboard proxy and focus ring share it".
- Text, images, shapes and backgrounds have no views: each revision row has exactly two leaves, its two buttons, though it also shows a checkmark image, its name and, when selected, a rounded background.
- In the Parts list, "a surrounding row can span its visibility button as well": something row-sized exists in some rows (a popover's anchor, probably; inference).

### 2.3 Inference

- The leaf views at plain buttons are keyboard-focus proxies and focus-ring views: AppKit's key-view loop and focus ring work on views, and the test comments call them that. Their classes are private and not named in any public source found.
- On the Mac the document view holds the scroll content's layers the way a hosting view does, and SwiftUI's scroll offset follows the clip view's bounds both ways (LAD's anchor moves the clip view's bounds and expects SwiftUI content to follow).
- What the leaf search finds on a Mac, per row: the name button's proxy (and perhaps a focus-ring view at the same frame), the visibility button's (25 points wide, filtered out), the disclosure triangle's (narrow), and possibly a row-wide view; the test's de-duplication and "narrowest per row" exist to see through those differences. Nothing it does requires more than one leaf per button.

## 3. A design for `ScrollView`

### 3.1 Shape

When the host has an owner view (a hosting view, or a sheet's content view), a `ScrollView`'s node makes three AppKit views and keeps them for its lifetime:

- `_HostingScrollView`, an internal `NSScrollView` subclass: no background (`drawsBackground = false`), no border, `hasVerticalScroller`/`hasHorizontalScroller` from the scroll axes and indicator visibility;
- its ordinary `NSClipView`;
- `_HostingDocumentView`, an internal flipped `NSView`, the document view, whose `_hostedElement` is a container the node makes: the scroll content's elements go there, exactly as a hosting view's content goes in its own hosted element.

The scroll view is a subview of its **AppKit container**: the nearest enclosing `ScrollView`'s document view, or else the host's owner view. Representables inside the content attach to the same rule, so a representable inside a `ScrollView` is a subview of the document view and `enclosingScrollView` finds `_HostingScrollView`. A nested `ScrollView` is a subview of the outer one's document view.

The scroll view's element is placed by the host (`_elementIsPlacedByHost`), at the scroll node's place in the drawing order, as a representable's is now. The element tree is then:

```text
hosting view's element
└ hosted element (SwiftUI's root container)
   ├ … SwiftUI elements
   ├ scroll view's element            placed by the commit step
   │  └ clip view's element            AppKit
   │     └ scroll element              AppKit (the clip view's hosted element)
   │        └ document view's element  AppKit, placed by the clip view at the document's size
   │           └ content container     the document's hosted element, made by SwiftUI
   │              ├ … the content's elements
   │              ├ a representable's element   placed by the commit step
   │              └ a nested scroll view's element
   └ …
```

Probe P1 builds exactly this tree with today's AppKit and SPI and checks that AppKit's coordinate conversion of a view in the document agrees with where the platform shows the matching element, before and after scrolling.

### 3.2 Who owns the platform scroll element

**AppKit's scroll view does.** The scroll node owns no element of its own in this mode.

- The offset then has one owner, the clip view's bounds origin, which is what LAD sets, reads and observes. AppKit already keeps the platform element and the bounds in step both ways, with the notifications, and that is tested (3.13A, `ScrollViewTests`).
- The other way round (SwiftUI's element, with the AppKit views as an element-less façade) needs the façade's clip view to stop making its own scroll element, two implementations of every clip-view behaviour, and a second path for the notifications; and a representable inside it would need an element parent the façade does not have.
- Hosts with no owner view (a popover's content today, and the headless tests' hosts) keep the present path: the node owns a scroll element and a content container. The mode is decided at each commit from `host.ownerView`; a change of owner (a sheet's content gets its holder view after it was built) switches it, carrying the offset over.

### 3.3 Geometry and coordinates

In host coordinates, as layout computes them:

- The scroll view's frame is the scroll node's frame less its AppKit container's origin. The clip view fills it (AppKit's `tile`).
- The document view's frame is `(0, 0, W, H)`: along a scroll axis, the content's length; across, the viewport's. AppKit keeps a document smaller than the viewport at its top-left, which is SwiftUI's rule along a scroll axis; across, the document is as wide as the viewport and SwiftUI places the content centred inside it, so AppKit never has anything to scroll on an axis SwiftUI does not scroll, and no new SPI is needed for axes.
- The document's top-left in host coordinates is the scroll node's origin less the offset. It is the commit cursor's origin for the content's elements and the origin of the AppKit container for views inside. A view inside therefore has the same frame in the document however far the content scrolls: scrolling moves the clip view's bounds and the platform's offset, and re-places nothing.
- Both the document and the clip view are flipped, so `documentVisibleRect.minY` is the distance scrolled from the top, which is what LAD's tests compute with (2.2).
- `convert(_:to: nil)`, `visibleRect` and `hitTest` are AppKit's own over hosting view, scroll view, clip view, document view and the views inside. They agree with what is shown as long as no transform lies between them; a `scaleEffect` or `rotationEffect` around a scroll view moves its elements but not its AppKit frame, as for a representable today.

### 3.4 Keeping the offset in step

The clip view's bounds origin is the truth; the node's `contentOffset` mirrors it.

- **AppKit to SwiftUI.** The node observes the clip view's bounds (an internal `NSClipView` subclass overriding `bounds`, or the bounds notification). Whatever moved them (the user through the platform, the app through `scroll(to:)`, AppKit constraining them), the node takes the new origin as its offset and asks for a pass with `invalidate()`. It never changes the tree from inside the notification.
- **SwiftUI to AppKit.** `ScrollViewReader.scrollTo` and anything else that sets an offset (`_ScrollableNode.scroll(to:)`) call `clip.scroll(to:)` and `reflectScrolledClipView`, which push to the platform and post the bounds notification. A flag set around the call makes the node ignore the echo. `scrollPosition`, `defaultScrollAnchor` and `onScrollGeometryChange`, which the runtime does not have yet, would set and read the offset the same way.
- **Layout.** In `place(at:size:)` the node sets the document's frame first, then the scroll view's, then reads the clip view's origin, which AppKit has constrained by then (package A), and places the content at its origin less that offset. One pass, unless an observer (LAD's anchor) moves the bounds again in response, which costs one more.
- **Re-entrancy.** A block observer with queue `.main` runs inside `post` (probe P3). So LAD's anchor runs inside SwiftUI's layout when that layout sets the scroll view's frame, and calls `clip.scroll(to:)` there. The node must only record the new origin and invalidate; the host's existing round limit stops a pair of observers that never agree. LAD's comment ("Inserting Measurements can briefly enlarge the native clip view before it reaches its final size. That temporary clamp must not become a new scroll") shows the Mac has the same transient clamp and LAD copes with it.

### 3.5 Notifications and `constrainBoundsRect`

- Bounds and frame notifications come from `NSView`'s own setters; live-scroll notifications (`willStartLiveScroll`, `didLiveScroll`, `didEndLiveScroll`) come from the clip view's platform scroll element, as now.
- AppKit's clip view keeps its bounds inside the document when its own frame or the document's frame changes ("updating the `NSScrollView` when the document view's size or position changes"). The shim's does not (probe P2: a 100-point viewport scrolled to 900 of 1000 and then grown to 250 still shows 900 to 1150). LAD's `testNewRevision…` and `testExplicitScrollAfterViewportClamp…` depend on it. That belongs to AppKit (package A), and `documentRect`'s documented adjustment with it.
- `constrainBoundsRect` is AppKit's existing implementation; the node never overrides it.

### 3.6 Nested scroll views, lazy stacks, other hosts

- **Nested.** The inner scroll view is a subview of the outer document view; its element is placed in the outer content container; everything composes by the AppKit-container rule.
- **Lazy stacks.** They are laid out eagerly today (`LazyNodes.swift`), so every row has its nodes, its stand-ins and its representables. When laziness comes, these follow the nodes, as on a Mac, where rows far outside the viewport have no views either. The scroll node should then tell its content the visible rectangle from the clip view's bounds.
- **Hosts.** A SwiftUI scene's window is a shim `NSWindow` whose content view is an `NSHostingView` (`SceneRuntime.swift`), so scenes get the AppKit mode. (The shim has no `NSHostingController`; when it gets one, its view is a hosting view and the same holds.) A sheet in an AppKit window has a holder view as owner (`PresentationNodes.swift`), so it does too. A popover's content has no owner view (the open item of 3.12: "AppKit views inside a popover are still not shown"), so a `ScrollView` there keeps the element-only path: in LAD's real app the revision list, which is in a popover, would still have no `NSScrollView`. Giving popover content an owner view closes that and is worth doing for representables anyway (section 5). The commands host and menu content are never laid out and are unaffected.

### 3.7 Cost

- **Elements.** Today a `ScrollView` costs 2 (scroll element, content container). In AppKit mode it costs 5: the scroll view's and clip view's containers, the scroll element, the document view's container and the content container. LAD shows about eight scroll views at once: some 24 more empty containers in a window.
- **Views.** 3 AppKit views per scroll view.
- **Passes.** A user's scroll: one SwiftUI pass, as today (geometry readers and named coordinate spaces follow the offset), with no element moved. A frame change that makes AppKit constrain the offset: at most one more pass; an app observer that answers (LAD's anchor) can add one.
- **Per frame.** Setting AppKit frames during layout runs AppKit's frame setter (element sync, display scheduling, tracking-area invalidation, a notification). For the three scroll views' frames that is nothing; for stand-ins (section 4) it matters, and they turn frame notifications off.

### 3.8 Commit step changes

- A node that shows an AppKit view and hosts SwiftUI content inside it (the scroll node in AppKit mode) is committed like a representable, then its content is committed into the content container with a cursor whose origin is the document's top-left in host coordinates. The content node (`_ScrollContentNode`) has no element in this mode (`elementFrame` nil), so its children go straight into that cursor.
- While walking, the commit step collects, for each AppKit container, the hosted views met in drawing order, and reorders the container's subviews only when the order differs. AppKit's `hitTest` then finds the frontmost, as SwiftUI's drawing does. (Today representables are subviews in the order they were attached.)

## 4. Leaf views for the tests

### 4.1 What the leaf search needs

- In a `ScrollView`'s document view: exactly one leaf per button and other control, at the control's frame, so that "narrowest per row" is the row's main button and the revision rows have exactly two. Representables inside the content are subviews too; LAD's two in the Parts list are as tall as the list and fall outside the height filter.
- Elsewhere in the host: one leaf per control at its frame (the 19-point remove buttons; the slider, alone across the pane).
- Nothing at text, images, shapes or backgrounds, or the revision rows would have more than two leaves.
- `host.hitTest` at the leaf's centre non-nil; a click sent there doing what a click does.

### 4.2 Recommendation: build minimal stand-ins

Yes, but only these, and as the last SwiftUI package of the set:

- **Which.** One leaf per control that SwiftUI shows: `Button` of every style, `Toggle`, `Slider`, `Stepper`, `Picker`, `Link`, `Menu`, `ColorPicker`, `DatePicker`, a `ProgressView`'s indicator, and a `DisclosureGroup`'s indicator (LAD's test calls it a "disclosure button"). Not `TextField`, `SecureField` or `TextEditor` (4.5).
- **Class.** An internal element-less `NSView` subclass; for `.borderless` and `.link` buttons, an internal element-less `NSButton` subclass with the label's text as `title` and `performClick(_:)` performing the button, because those two styles are `NSButton`s on every release (2.2) and LAD's header test looks for one. In the same way an `NSSwitch` for a toggle in the switch style and an `NSProgressIndicator` for a `ProgressView` (Introspect declares both for macOS 11 to 27), and an `NSPopUpButton` for a `Menu` (pull-down, titled by its label, its items made when `menu` is asked for) and a menu-style `Picker` (pop-up; Introspect: macOS 11 to 26). An `HSplitView` or a `VSplitView` is an `NSSplitView` with an empty arranged subview at each pane; the panes' content stays in the split view's container, behind it. No other per-release classes, no `NSSlider`, no duplicate focus-ring views, no row-wide views.
- **Frame.** What the Mac's AppKit control would cover: a button's whole frame, label included (the pressable's frame after offsets); a toggle with its label (an `NSButton` check box includes its title), but a switch without it; a slider's track or a progress indicator only (neither has a label). In the AppKit container's coordinates, updated by the commit step, in drawing order.
- **Element.** None: a stand-in costs the platform nothing, draws nothing, intercepts no real pointer input and adds nothing to the accessibility tree (the control's own element is already named by its label, `ControlLabels.swift`). This needs `_ownsPlatformElement` to be overridable outside AppKit (it is internal; probe P1 overrides it through `@testable`). Stand-ins also set `postsFrameChangedNotifications = false`.
- **Hit testing.** `hitTest` answers the stand-in inside its bounds, and nil when the control's content does not take hits (`allowsHitTesting(false)` above it, or hidden). A disabled control's stand-in is still hit, as an `NSButton` is.
- **Responder.** `acceptsFirstResponder` false, so a click does not take first responder from the field editor; `isAccessibilityElement()` false.
- **Hidden.** Hidden with the control's content (`.hidden()`, a hidden ancestor).
- **Events.** A stand-in handles none, but for a split view's: it is hit at its dividers only, and a divider dragged there, or moved with `setPosition(_:ofDividerAt:)`, moves SwiftUI's. `NSResponder`'s default sends a mouse event up the responder chain (`NSResponder._forward`): stand-in, document view, clip view, scroll view, hosting view. The hosting view then delivers it by location (4.3). So a click on a stand-in is exactly a click at that point.

This is a sound general behaviour, not one Mac's internals, in this sense: wherever there is evidence, macOS has put some AppKit view at each SwiftUI control (an `NSButton`, `NSSlider` or `NSTextField` on the releases Introspect covers; on the release LAD's tests were written against, a view at every button, plain ones included, and a "keyboard proxy" at the slider), plausibly because AppKit's key-view loop and focus ring need one (inference), and app code and libraries (Introspect, LAD's tests) find controls through them. What changes between releases, the classes and the decorations, is left out. The weak point is plain buttons on older releases, where no public source shows a view; a stand-in there is more than some Macs had. The alternative, building nothing, leaves 14 of LAD's tests red for a reason no Mac user would see.

### 4.3 What a click or drag sent through AppKit does

`NSHostingView` overrides `mouseDown`, `mouseDragged`, `mouseUp`, the right and other buttons' versions, and `scrollWheel`, as Apple's does. For an event that **did not come from the platform** (the platform has already offered its own events to SwiftUI's elements, which declined them), it:

1. Converts the location to host coordinates (AppKit's conversion, so scroll offsets are already in it).
2. Finds the target as the platform would: the frontmost node with an element that takes presses under the point, walking the node tree in reverse drawing order, honouring hidden content, `allowsHitTesting`, clip shapes, content shapes, and scroll viewports (a point outside a viewport reaches nothing inside it). The rules are the seam's (`Elements.swift`, `wsu_element_set_hit_testable`).
3. Delivers as the platform would: `pointerDown` to the target's input handlers, then to its ancestors' while a handler returns false; the element that takes the down receives the drags and the up (AppKit already routes them to the view that took the down, so they come back to the hosting view).
4. For a stock control, which the platform operates itself, performs the control's own response through its `ControlHandlers`: a button's `activated` on an up inside; a check box's, switch's or toggle button's `valueChanged` with the flipped value; a slider's `editingChanged(true)` on the down, `valueChanged` with the value under the pointer on the down and each drag (the knob's travel being the track less its height, as `NSSlider` measures it; inference), and `editingChanged(false)` on the up; a field's `focus()`. A pop-up picker, stepper, colour well or date picker clicked this way calls `unimplemented()` with its name until someone needs it.

`NSApp.sendEvent` sets `currentEvent` around the dispatch, so LAD's shift-click reads its modifier flags inside the action.

Events from the platform must be marked on the `NSEvent` (as keys are, by `platformKey`), so that the hosting view does not deliver them twice. AppKit's dispatch should also stop calling `capturePointer()` on the platform root for an event the platform did not send.

### 4.4 What synthetic input must never do

This is the user's machine (`CLAUDE.md`). Delivering into handlers is in-process, but a few handlers reach the platform:

SwiftUI's handlers call the platform for these directly today (`element.capturePointer()` in `_PressableNode`, `beginDrag` in `_DragNode`). Package C routes those few calls through a runtime helper that knows whether a synthetic dispatch is under way:

- A drag source that sees a synthetic drag pass its threshold would call `beginDrag`, which on WinUI starts a system drag loop. Under synthetic dispatch this traps by name instead ("a drag started by events sent through AppKit"). LAD's tests never do it: they call the destination methods directly.
- `capturePointer()`/`releasePointer()` during synthetic dispatch are recorded by the dispatcher (which already sends the drags and the up to the element that took the down) and not passed to the platform.
- No path may move the real pointer or inject input (`SendInput`, UI Automation invoke). None does.

### 4.5 Text fields

LAD's rename tests find the SwiftUI `TextField` as an editable `NSTextField`, make it first responder, edit through `currentEditor()` (an `NSTextView`), and send Return and Escape to it. A stand-in cannot give that: the field editor must edit the real field. The shim's AppKit already has a complete `NSTextField` with a field editor and the delegate calls in AppKit's order (3.13A). So a `TextField` in a host with an owner view should be a real `NSTextField` (an internal subclass), hosted as a representable is, with the binding, `@FocusState` as first responder, `onSubmit` as its action, `onExitCommand` as `cancelOperation:`, `prompt` as `placeholderString`, `textFieldStyle` as bezel and background, `multilineTextAlignment` as `alignment`. Every macOS release does this (2.2). It replaces the element path of `_TextFieldNode` in that mode, touches focus and measuring, and is its own package (E), after the others.

## 5. The plan

Packages in order. "Turns green" assumes the packages before it, and is what the test table of 1.3 predicts, not a measurement.

| Package | Owns | Does | Turns green |
| --- | --- | --- | --- |
| **3.18A AppKit groundwork** | `Sources/AppKit/Controls/ScrollElements.swift`, `Containers.swift` (`NSClipView`), `NSApplication.swift` (event queue), `Runtime/InputDispatch.swift`, `NSEvent.swift`, `NSView.swift` (SPI only); `Tests/AppKitTests` | The clip view constrains its bounds when its frame or the document's frame changes, posting the bounds notification; `documentRect` as documented. `postEvent(_:atStart:)` and `nextEvent(matching:until:inMode:dequeue:)` over the application's own queue of posted events, which the loop drains when nobody takes them (it cannot return the platform's events, which arrive by callback: stated in its doc comment). Platform-originated mouse events marked; no platform capture for the others. `_ownsPlatformElement` made public SPI. `.eventTracking` and `.modalPanel` made common modes of the main run loop, so that `.common` timers fire while it runs in them (probe P4), from AppKit and not in `Sources/FoundationCompat`, which 2.8B holds. | No LAD test on its own; `postEvent` stops trapping (3 `ProjectActivityImageViewTests`, 1 `PromptImageAttachmentTests`, which then reach their pixel checks) |
| **3.18B `ScrollView` as `NSScrollView`** | `Sources/SwiftUI/Runtime/ScrollNodes.swift`, `Hosting.swift` (AppKit container lookup, attach), `Commit.swift` (hosted content, subview order), a new `Runtime/AppKitContainers.swift`; `Tests/SwiftUITests` (`ScrollElementTests`, `HostingTests`, a new class) | Section 3: the two modes, the views, the element tree, offsets both ways, `ScrollViewReader`, indicators, nested scroll views, mode switch on owner change; representables attach to the nearest AppKit container in drawing order | `PartsSidebarScrollTests` `testNewRevision…`, `testNestedChildSelection…`, `testNearBottomSelection…`, `testExplicitScrollAfterViewportClamp…`, `testHoverOpensClosedFolder…` (5), probably `testWorkspaceMeasurements…` and `testStationaryDragScrolls…` (2, risks 6 and 7); `ProjectSidebarLayoutTests` (2) once `/tmp` maps. LAD's `PartsScrollAnchor` and drag scrolling start working |
| **3.18C AppKit events into SwiftUI** | `Sources/SwiftUI/AppKitBridge/NSViewRepresentable.swift` (`NSHostingView` overrides), a new `Runtime/AppKitEvents.swift` (hit test over nodes, delivery, capture, control responses), `Runtime/DragDropNodes.swift` (refuse platform drags under synthetic dispatch); `Tests/SwiftUITests` | Section 4.3 and 4.4 | None alone (the tests find their targets through stand-ins) |
| **3.18D Control stand-ins** | A new `Runtime/StandIns.swift`; hooks in `ButtonNodes.swift`, `ControlNodes.swift`, `ComposedNodes.swift` (disclosure indicator); `Commit.swift` (frames and order, shared with B); `Tests/SwiftUITests` | Section 4.2 | `PartsSidebarInteractionTests` (10), `PartsSidebarScrollTests` `testScrolledPartDrop…`, `testClickingVisibleNestedChild…` (2), `AssemblyMotionSliderInteractionTests` (1); `ProjectRevisionPickerViewTests.testClickingAVersionRow…` once `/tmp` maps |
| **3.18E `TextField` as `NSTextField`** | `Runtime/ControlNodes.swift` (`_TextFieldNode`), `Runtime/DataFlow.swift` (focus), `AppKit/NSTextField` hooks if needed | Section 4.5 | `ProjectRevisionPickerViewTests`' 3 rename tests once `/tmp` maps; with A to D, `WorkspaceHeaderTests.testLongDesignName…` once long paths work and `ConversationSearchTests.testSearchField…` once `unhide` exists |
| Popover content gets an owner view (the open item of 3.12) | `Runtime/PresentedHost.swift`, `PresentationNodes.swift` | A popover's content is shown in a view, so representables, scroll views and stand-ins exist there as in a sheet | No test; LAD's real revision list and material picker |

A and B can run in parallel (different modules). C can run beside B (it reads node frames, which B does not change). D needs B's AppKit-container rule and commit ordering, so it follows B. E follows D.

Rough size: A small; B the largest (a mode in a central node, its tests on the headless platform); C medium; D small once B and C exist; E medium.

### 5.1 Risks

1. **Re-entrancy in layout.** AppKit's notifications run synchronously inside SwiftUI's layout (probe P3), and app code answers them by scrolling. The node must only record and invalidate; convergence relies on AppKit's constraint being idempotent and on the host's round limit. A pair of observers that disagree would loop until the limit, every display pass.
2. **Two scroll paths.** AppKit mode and element mode must keep one `measure` and `place`, and tests in both, or they drift.
3. **Synthetic hit testing beside the platform's.** The hosting view's dispatch reimplements the seam's hit-testing rules in Swift, over nodes. Where it disagrees with WinUI, a synthetic click lands differently from a real one. The alternative is a seam function that asks the platform what is under a point, which is the seam's and so Fable's to decide.
4. **Synthetic input reaching the platform.** `beginDrag` and pointer capture from handlers run during synthetic dispatch must be refused or kept in-process (4.4). A miss here could start a real drag loop on the user's machine.
5. **Fragile counts.** LAD's revision test wants exactly two leaves per row. Any later stand-in inside a row (a text field's, a menu's) changes that. The rule "one per control, none for anything else" must stay written down and tested.
6. **Run-loop modes.** `testStationaryDragScrolls…` runs `RunLoop.main` in `.eventTracking` and expects a timer added for `.common` to fire. Today it does not (probe P4: `run` returns false at once). AppKit must register its modes as common modes; if Windows' Foundation offers no way to, the test stays red.
7. **Neighbouring causes.** `testWorkspaceMeasurements…` lives in `WorkspaceView`'s split view, whose divider tests fail today; `/tmp`, long paths, image pixels and `unhide` sit in front of 9 of the tests in 1.3.
8. **Moving target.** Apple changes what is backed by what between releases (2.2). The design copies only what has held on every release, plus one view per control; it should not chase the rest.
9. **Elements and accessibility.** The scroll view's and clip view's containers are empty WinUI panels; they must not surface as extra nodes to assistive technology (AppKit's views do not push accessibility unless they are elements, `ViewElements.swift`), which the package should check with the bridge.
10. **The slider's height.** `AssemblyMotionSliderInteractionTests` looks for a frame lower than 30 points. A mini `NSSlider` is about 15; the shim's slider takes the height WinUI's template measures (`Bridge/src/Measure.cpp`), possibly 32. If so the stand-in, which takes the control's frame, is too tall for the test. To check with `WSU_TRACE_MEASURE=1` before promising that test.

## 6. Answers in brief

1. **What LAD relies on.** `enclosingScrollView` from representables inside a SwiftUI `ScrollView`; the clip view's bounds, its frame and bounds notifications, `constrainBoundsRect`, `scroll(to:)`, `reflectScrolledClipView`, `visibleRect` and conversion from window coordinates; an `NSScrollView` among the hosting view's descendants with a flipped document view the size of the content; leaf views at each control's frame (one per button is enough for every test); `NSButton` for a borderless button and `NSTextField` with a field editor for a text field; mouse events sent through AppKit reaching SwiftUI buttons and sliders; `postEvent` and `nextEvent`. 29 tests in 8 classes depend on it; 9 of them also wait on another cause (`/tmp`, long paths, image pixels, `unhide`). Not this cause: `ProjectActivityImageViewTests` (pixels), `ProjectSidebarSplitViewTests` (divider fractions), `AgentPermissionNativeTests` (alert buttons), and `WorkspaceHeaderTests`' window-button and full-screen tests.
2. **What macOS does.** Documented: the hosting view handles AppKit mouse events and has subviews; the clip view's behaviour. Observed (Introspect, every release): `ScrollView` is `NSScrollView`, `TextField` is `NSTextField`, borderless and link buttons are `NSButton`; other controls were AppKit controls until 15, 26 or 27. Observed (LAD's tests): leaf views at every button, plain ones included, with duplicates; none at text, images, shapes. Inference: those leaves are focus proxies; the document view is flipped.
3. **`ScrollView`.** A real `NSScrollView` when the host has a view; AppKit owns the platform scroll element and the offset (the clip view's bounds), SwiftUI follows it and moves it through `scroll(to:)`; the document view hosts the content's elements as a hosting view does; representables and nested scroll views are its subviews; five elements instead of two, no extra pass for a user's scroll.
4. **Leaves.** Build light, element-less stand-ins, one per control, `NSButton` for borderless and link buttons; clicks go up the responder chain to the hosting view, which delivers them as the platform would. Make `TextField` a real `NSTextField` separately. Do not imitate per-release classes or decorations.
5. **Plan.** A (AppKit groundwork) and B (`ScrollView`) first, C (events) beside B, then D (stand-ins), then E (text fields), and popover owner views when convenient.

## 7. Probes

Two throwaway test classes, committed on this branch, run on the headless platform:

- `Tests/AppKitTests/Probe318Tests.swift`
  - **P1** builds the element tree of 3.1 by hand (a host-placed `NSScrollView`, a document view with a hosted content container, an element-less view in the document) and checks the nesting, that AppKit's conversion and the platform's agree before and after scrolling, that AppKit's hit testing finds the element-less view, and that a user's scroll moves the clip view's bounds.
  - **P2** records that the clip view does not constrain its bounds when the viewport grows or the document shrinks.
  - **P3** records that a `.main`-queue block observer runs inside `post` on the main thread.
  - **P4** records whether running `RunLoop.main` in `.eventTracking` fires a `.common` timer.
- `Tests/SwiftUITests/Probe318SwiftUITests.swift`
  - **P5** records that a representable inside a `ScrollView` is a subview of the hosting view with no `enclosingScrollView`, and that the hosting view has no other AppKit descendants.
  - **P6** records that a click sent with `NSWindow.sendEvent` reaches no SwiftUI button.

Run on 2026-11-30 (`swift test --filter AppKitTests.Probe318Tests`, then `--filter SwiftUITests.Probe318SwiftUITests`): all 6 pass as written, which means:

- **P1:** the nested tree of 3.1 works with today's AppKit and SPI. A view 400 points down the document is at (20, 430) in the host both to AppKit and to the platform, and at (20, 80) after scrolling 350; `documentVisibleRect` is (0, 350, 200, 100); AppKit's hit testing returns the element-less view inside the viewport and the host outside it; a user's scroll of 50 moves the clip view's bounds to 300.
- **P2:** after the viewport grows from 100 to 250 at 900 of 1000, the clip view still shows 900 to 1150; after the document shrinks to 500, still 900. Package A's first item.
- **P3:** the observer ran inside `post`. Section 3.4's re-entrancy is real.
- **P4:** `RunLoop.main.run(mode: .eventTracking, before:)` returned false at once and the timer for `.common` never fired. Apple documents that "for Cocoa applications, this set includes the default, modal, and event tracking modes by default" ([Run Loops](https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/Multithreading/RunLoopManagement/RunLoopManagement.html), table 3-1), so on a Mac such a timer fires there. So `testStationaryDragScrolls…` needs AppKit to register `.eventTracking` (and `.modalPanel`) as common modes on the main run loop, and needs `run(mode:before:)` to wait in that mode rather than return; package A, to be checked against what swift-corelibs-foundation exposes (`CFRunLoopAddCommonMode`).
- **P5:** the representable's view is a direct subview of the hosting view, at y = 1120 (40 rows of 28) in the hosting view's coordinates, with no `enclosingScrollView`; the hosting view's only AppKit descendant is that view.
- **P6:** a plain button under the point is not clicked by `NSWindow.sendEvent`, and AppKit's hit view there is the hosting view itself.

## 8. Sources

- Apple: [Run Loops, Threading Programming Guide](https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/Multithreading/RunLoopManagement/RunLoopManagement.html) (the common modes), [NSHostingView](https://developer.apple.com/documentation/swiftui/nshostingview), [NSClipView](https://developer.apple.com/documentation/appkit/nsclipview), [constrainBoundsRect(_:)](https://developer.apple.com/documentation/appkit/nsclipview/constrainboundsrect(_:)), [enclosingScrollView](https://developer.apple.com/documentation/appkit/nsview/enclosingscrollview).
- SwiftUI-Introspect: [README](https://github.com/siteline/swiftui-introspect), and its view types for [ScrollView](https://github.com/siteline/swiftui-introspect/blob/main/Sources/ViewTypes/ScrollView.swift), [Button](https://github.com/siteline/swiftui-introspect/blob/main/Sources/ViewTypes/Button.swift), [List](https://github.com/siteline/swiftui-introspect/blob/main/Sources/ViewTypes/List.swift), [Slider](https://github.com/siteline/swiftui-introspect/blob/main/Sources/ViewTypes/Slider.swift), [Toggle](https://github.com/siteline/swiftui-introspect/blob/main/Sources/ViewTypes/Toggle.swift), [TextField](https://github.com/siteline/swiftui-introspect/blob/main/Sources/ViewTypes/TextField.swift).
- On SwiftUI's own rendering moving from platform views to layers (iOS 26, `_UIGraphicsView` and `CGDrawingView` replaced by layers; why text and shapes have no views): [Kyle-Ye's note](https://gist.github.com/Kyle-Ye/636a3aeb345304532db4f9028d53592e).
- LAD at `Apps/LAD/Upstream` (commit `8c6a808`): the sources and tests named in section 1, and the results of the 2026-11-30 20:25 run in `Apps/LAD/test-results`.

## 9. The lead's ruling (2026-11-30)

The proposal is accepted, with one change.

- **Sections 3 and 4.2, 4.4 and 4.5 stand as written.** AppKit owns the platform scroll element; the clip view's bounds origin is the truth. One element-less stand-in per control, with no row-wide views, focus decorations or classes per release. A `TextField` becomes a real `NSTextField`, in its own package.
- **Section 4.3 changes: the hit test is the platform's.** Rather than re-implement the seam's hit-testing rules in Swift over nodes (risk 3), a mouse event that did not come from the platform asks the platform which element a press at that point would reach. One rule, the platform's, decides real and synthetic clicks alike.
  - **The seam addition, an amendment to version 2:** `wsu_window_element_at(WSUWindow window, WSUPoint point)` returns the element a press at `point` (in the window's content coordinates) would reach under the press rule (A1), or NULL. The handle is borrowed.
  - **Swift:** `PlatformWindow.element(at:) -> (any PlatformElement)?`.
  - **The headless platform** answers with its own press hit test. **The bridge** answers with `window_hit_test(…, HitTest::Press)`.
  - **The hosting view** maps the element back to the node that made it (a weak map the commit step keeps), then delivers to that node's handlers, and runs a stock control's own response, as section 4.3 describes.
  - It is an amendment and not version 3, because version 2 landed today and every build script copies the DLL it builds. `BridgeTableTests` stays strict, so a DLL without the function is refused by name.
- **Order:** A and B in parallel, and C beside B, which carries the seam amendment. Then D, then E, and popover owner views when convenient.
- **The probes** (`Probe318Tests`, `Probe318SwiftUITests`) stay on the proposal's branch and are not merged.
