import Observation
import XCTest
@testable import WSUSwiftUI

// Views, scenes and bridges written the way an app writes them. Most of the
// value of this file is that it compiles: it exercises the overload sets and
// builders against ordinary app code. The tests then build the view values,
// without running them, and check their shape.

// MARK: - Fixtures

@Observable
private final class Document {
    var title = "Untitled"
    var showGrid = true
    var zoom = 1.0
    var mode = Mode.shaded
    var prompt = ""
}

private final class Session: ObservableObject {
    @Published var isEnabled = false
    @Published var names: [String] = ["a", "b"]
}

private enum Mode: String, CaseIterable, Identifiable {
    case shaded, edges, wireframe
    var id: String { rawValue }
}

private struct Item: Identifiable, Hashable, Codable {
    var id = UUID()
    var name: String
}

private struct TitleKey: FocusedValueKey {
    typealias Value = Document
}

extension FocusedValues {
    fileprivate var document: Document? {
        get { self[TitleKey.self] }
        set { self[TitleKey.self] = newValue }
    }
}

private struct HeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// A custom layout used as a container.
private struct CenteredLayout: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.replacingUnspecifiedDimensions().width,
               height: proposal.height ?? subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let size = subviews[1].sizeThatFits(.unspecified)
        subviews[1].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: ProposedViewSize(size))
        subviews[0].place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center,
                          proposal: ProposedViewSize(width: max(0, bounds.width - size.width - spacing), height: nil))
    }
}

private struct ReorderDelegate: DropDelegate {
    let session: Session
    @Binding var isTargeted: Bool

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: []) && session.isEnabled }
    func dropEntered(info: DropInfo) { isTargeted = true }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: info.location.y > 10 ? .move : .forbidden) }
    func dropExited(info: DropInfo) { isTargeted = false }
    func performDrop(info: DropInfo) -> Bool { !info.itemProviders(for: []).isEmpty }
}

private final class NativeView: NSView {
    var text = ""
}

/// A representable with a coordinator class and every optional requirement.
private struct NativeEditor: NSViewRepresentable {
    @Binding var text: String

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NativeView {
        let view = NativeView()
        context.coordinator.write = { text = $0 }
        return view
    }

    func updateNSView(_ view: NativeView, context: Context) {
        view.text = text
        _ = context.environment.colorScheme
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NativeView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }

    static func dismantleNSView(_ view: NativeView, coordinator: Coordinator) {
        coordinator.write = nil
    }

    @MainActor final class Coordinator: NSObject {
        var write: ((String) -> Void)?
    }
}

/// A representable that takes every default.
private struct NativeAnchor: NSViewRepresentable {
    func makeNSView(context: Context) -> NativeView { NativeView() }
    func updateNSView(_ view: NativeView, context: Context) {}
    static func dismantleNSView(_ view: NativeView, coordinator: ()) {}
}

// MARK: - Views

private struct Icon: View {
    var body: some View {
        Canvas { context, size in
            let scale = min(size.width, size.height) / 24
            context.translateBy(x: (size.width - 24 * scale) / 2, y: (size.height - 24 * scale) / 2)
            context.scaleBy(x: scale, y: scale)
            var outline = Path()
            outline.move(to: CGPoint(x: 3.5, y: 4))
            outline.addLine(to: CGPoint(x: 3.5, y: 19.5))
            outline.addArc(center: CGPoint(x: 12, y: 13), radius: 8, startAngle: .degrees(200), endAngle: .degrees(338), clockwise: false)
            outline.closeSubpath()
            context.stroke(outline, with: .foreground, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
            context.fill(Path(ellipseIn: CGRect(x: 16.8, y: -0.3, width: 8.4, height: 8.4)), with: .color(.red))
            context.fill(Path(roundedRect: CGRect(x: 7, y: 13.5, width: 10, height: 6.2), cornerRadius: 0.6), with: .foreground)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

private struct Row: View {
    let item: Item
    let isSelected: Bool
    @Binding var renaming: UUID?
    @Binding var draft: String
    @FocusState private var focused: Bool
    @State private var hovered = false
    @State private var showsPicker = false

    var body: some View {
        HStack(spacing: 2) {
            if renaming == item.id {
                TextField("Name", text: $draft)
                    .font(.system(size: 11, weight: isSelected ? .medium : .regular))
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .accessibilityLabel("Rename \(item.name)")
                    .onSubmit { renaming = nil }
                    .onExitCommand { renaming = nil }
                    .onChange(of: focused) { _, isFocused in
                        if !isFocused { renaming = nil }
                    }
                    .task {
                        await Task.yield()
                        if !Task.isCancelled { focused = true }
                    }
            } else {
                Button { renaming = item.id } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "cube").font(.system(size: 12))
                        Text(item.name).font(.system(size: 11)).lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(isSelected ? Color.accentColor : Color.white.opacity(0.86))
                        Spacer(minLength: 2)
                    }
                    .padding(.leading, 5).padding(.vertical, 7)
                    .contentShape(Rectangle())
                    .onDrag { NSItemProvider() }
                }
                .buttonStyle(.plain)
                .help(item.name)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityValue(isSelected ? "Selected" : "")
            }
            Image(systemName: hovered ? "eye.slash" : "eye")
                .overlay(alignment: .bottomTrailing) {
                    if hovered {
                        Image(systemName: "minus.circle.fill").font(.system(size: 7))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(Color.black, Color.accentColor)
                            .offset(x: 3, y: 3)
                    }
                }
                .frame(width: 25, height: 28)
        }
        .background(isSelected ? Color.accentColor.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 5))
        .popover(isPresented: $showsPicker, arrowEdge: .trailing) { Text("Picker") }
        .onHover { hovered = $0 }
        .contextMenu {
            Section {
                Button("Rename") { renaming = item.id }
                Button("Remove", role: .destructive) {}.disabled(!isSelected)
            }
            Menu("Move To") {
                ForEach(Mode.allCases) { mode in Button(mode.rawValue) {} }
            }
        }
        .id(item.id)
    }
}

private struct Workspace: View {
    @Bindable var document: Document
    @ObservedObject var session: Session
    @StateObject private var ownSession = Session()
    @State private var items = [Item(name: "bracket"), Item(name: "plate")]
    @State private var selection: Item?
    @State private var renaming: UUID?
    @State private var draft = ""
    @State private var contentHeight: CGFloat = 48
    @State private var error: String?
    @State private var isTargeted = false
    @AppStorage("workerThreads") private var threads = 0
    @SceneStorage("workspaceTab") private var tab = "parts"
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var field: FieldID?

    private enum FieldID { case search, name }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
            HSplitView {
                sidebar.frame(minWidth: 180, idealWidth: 230, maxWidth: 340, maxHeight: .infinity)
                viewer.frame(minWidth: 540, maxWidth: .infinity, maxHeight: .infinity)
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.secondary).help(error)
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .background(Color.black)
        .focusedSceneValue(\.document, document)
        .focusedSceneObject(session)
        .onChange(of: document.title) { _, _ in error = nil }
        .onChange(of: items.count, initial: true) { _, count in contentHeight = CGFloat(count) * 24 }
        .onChange(of: selection) { error = nil }
        .onDisappear { error = nil }
        .sheet(item: $selection) { item in Text(item.name).padding() }
        .alert("Couldn’t open image", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) { error = nil }
        } message: {
            Text(error ?? "")
        }
        .navigationTitle(document.title)
        .preferredColorScheme(.dark)
        .tint(Color.accentColor)
        .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
        .onOpenURL { url in openWindow(id: "project", value: Item(name: url.lastPathComponent)) }
    }

    private var header: some View {
        CenteredLayout(spacing: 14) {
            Text(document.title)
                .font(.system(size: 13, weight: .semibold)).lineLimit(1)
                .frame(maxWidth: .infinity)
                .overlay(alignment: .bottom) {
                    if let message = error {
                        Group {
                            if items.isEmpty {
                                Button { error = nil } label: { Text(message).underline() }
                                    .buttonStyle(.plain)
                                    .accessibilityHint("Choose how to save")
                            } else { Text(message) }
                        }
                        .font(.system(size: 10)).offset(y: 14)
                        .accessibilityLabel(items.isEmpty ? message : "Error: \(message)")
                    }
                }
            HStack(spacing: 14) {
                Button { dismiss() } label: {
                    Label("Save New", systemImage: "square.and.arrow.down").frame(height: 30)
                }
                .help("Save the latest design as a new file (⌘S)")
                .keyboardShortcut("s", modifiers: [.command, .shift])
                Button("Export", action: export)
                    .buttonStyle(.borderedProminent).disabled(items.isEmpty)
                    .keyboardShortcut(items.isEmpty ? nil : KeyboardShortcut(.return, modifiers: .command))
            }
            .fixedSize()
            .padding(.trailing, 16)
        }
        .buttonStyle(.borderless)
        .frame(height: 52)
        .background(NativeAnchor())
    }

    private var sidebar: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    ForEach(items) { item in
                        Row(item: item, isSelected: selection == item, renaming: $renaming, draft: $draft)
                    }
                    ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                        Text("\(index + 1) of \(items.count): \(item.name)").tag(index)
                    }
                    ForEach(0..<3) { index in
                        if index > 0 { Text("×") }
                        Text(Double(index), format: .number.precision(.fractionLength(0...1)))
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("content")) } action: { _ in }
                .background(GeometryReader { geometry in
                    Color.clear.preference(key: HeightKey.self, value: geometry.size.height)
                })
                .coordinateSpace(name: "content")
            }
            .frame(height: min(210, max(40, contentHeight)))
            .onPreferenceChange(HeightKey.self) { height in
                if height.isFinite, abs(contentHeight - height) >= 0.5 { contentHeight = height }
            }
            .onChange(of: items.count) { _, _ in
                withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onDrop(of: [], delegate: ReorderDelegate(session: session, isTargeted: $isTargeted))
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Parts")
        .accessibilityIdentifier("partsSidebar-\(items.count)")
    }

    private var viewer: some View {
        ZStack(alignment: .topLeading) {
            NativeEditor(text: $document.prompt).frame(height: 78)
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Show Grid", isOn: $document.showGrid)
                Toggle("Enabled", isOn: $session.isEnabled)
                Toggle(isOn: $ownSession.isEnabled) { Icon().frame(width: 19, height: 19) }
                Picker("Display", selection: $document.mode) {
                    ForEach(Mode.allCases) { mode in Text(mode.rawValue.capitalized).tag(mode) }
                    Divider()
                    Text("Other").tag(Mode.wireframe).disabled(true)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 270)
                Slider(value: $document.zoom, in: 0.1...8, onEditingChanged: { _ in })
                    .controlSize(.mini)
                    .accessibilityValue("\(document.zoom.formatted()) times")
                TextField("Zoom", value: $document.zoom, format: .number.precision(.fractionLength(0...2)))
                    .textFieldStyle(.roundedBorder).frame(width: 64)
                    .focused($field, equals: .name)
                ProgressView().controlSize(.small)
                DisclosureGroup("More") { LabeledContent(document.title) { Text("value").foregroundStyle(.secondary) } }
                ViewThatFits(in: .vertical) {
                    Text(document.title).fixedSize(horizontal: false, vertical: true)
                    ScrollView([.horizontal, .vertical]) { Text(document.title).textSelection(.enabled) }
                }
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(36), spacing: 10), count: 6), alignment: .leading, spacing: 10) {
                    ForEach(Mode.allCases) { _ in
                        RoundedRectangle(cornerRadius: 5)
                            .fill(Color.red)
                            .strokeBorder(.white.opacity(0.22), lineWidth: 1)
                            .frame(width: 32, height: 32)
                    }
                }
            }
            .padding(22)
            if items.isEmpty {
                ContentUnavailableView("No parts yet", systemImage: "cube.transparent")
            }
        }
    }

    private func export() {
        threads += 1
        tab = "export"
        field = .search
    }
}

private struct SettingsPane: View {
    @State private var choice = Mode.shaded
    @State private var custom = ""
    @State private var showsCustom = false

    var body: some View {
        Form {
            Section("Display") {
                Picker("Mode", selection: $choice) {
                    Text("Shaded").tag(Mode.shaded)
                    if choice == .edges { Text("Edges").tag(Mode.edges) }
                    Text("Automatic (\(ProcessInfo.processInfo.activeProcessorCount) cores)").tag(Mode.wireframe)
                }
                .pickerStyle(.menu)
                .task(id: choice) { await Task.yield() }
            }
            Menu {
                Section("Model") {
                    Picker("Model", selection: $custom) {
                        ForEach(1...max(1, 3), id: \.self) { n in Text("\(n)").tag("\(n)") }
                    }.pickerStyle(.inline).labelsHidden()
                    Button("Custom model…") { showsCustom = true }
                }
                Section {
                    Text("Loading models…").disabled(true)
                }
            } label: {
                Text(custom).lineLimit(1).frame(maxWidth: 240, alignment: .trailing)
            }
            .menuStyle(.borderlessButton).menuIndicator(.visible)
            .fixedSize(horizontal: true, vertical: true).layoutPriority(1)
            .popover(isPresented: $showsCustom) { Text("Custom").padding(16).frame(width: 340) }
        }
        .formStyle(.grouped)
        .frame(width: 650, height: 620)
    }
}

// MARK: - Scenes

private struct WindowRoot: View {
    @Binding var request: Item?
    var body: some View {
        Text(request?.name ?? "New")
    }
}

private struct AppCommands: Commands {
    @ObservedObject var session: Session
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.document) private var document: Document?
    @FocusedObject private var focusedSession: Session?

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Design") { openWindow(id: "project", value: Item(name: "new")) }
                .keyboardShortcut("n")
            Menu("Open Recent") {
                ForEach(session.names, id: \.self) { name in Button(name) {}.help(name) }
                Divider()
                Button("Clear Menu") {}
            }.disabled(session.names.isEmpty)
        }
        CommandGroup(after: .textEditing) {
            Button("Find…") {}.keyboardShortcut("f").disabled(document == nil)
        }
        CommandGroup(replacing: .help) {
            Button("Help") {}.keyboardShortcut("?", modifiers: .command)
        }
        CommandMenu("Design") {
            Button("Isometric") {}.keyboardShortcut("0").disabled(document == nil)
            Toggle("Show Grid", isOn: Binding(get: { document?.showGrid ?? true }, set: { document?.showGrid = $0 }))
            Toggle("Section", isOn: Binding(get: { focusedSession?.isEnabled ?? false },
                                            set: { focusedSession?.isEnabled = $0 }))
        }
    }
}

private final class AppDelegate: NSObject {
    let session = Session()
}

private struct TestApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    init() {}

    var body: some Scene {
        WindowGroup("Designs", id: "project", for: Item.self) { $request in
            WindowRoot(request: $request)
        }
        .defaultSize(width: 1440, height: 900)
        .windowStyle(.hiddenTitleBar)
        .commands { AppCommands(session: delegate.session) }
        Settings { SettingsPane().preferredColorScheme(.dark) }
    }
}

// MARK: - Tests

/// Builds a view value outside any actor: constructing views and applying
/// modifiers must not need the main actor.
private func makeBadge(_ count: Int) -> some View {
    Text("\(count)")
        .font(.system(size: 9, design: .monospaced))
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(Color.red.opacity(0.1), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.red, lineWidth: 1))
        .opacity(count > 0 ? 1 : 0.5)
}

@MainActor
final class ViewConstructionTests: XCTestCase {
    func testBuilderKeepsEveryChildInOrder() {
        @ViewBuilder func content(_ flag: Bool) -> some View {
            Text("first")
            if flag { Divider() } else { Spacer() }
            if flag { Text("only when set") }
            ForEach(0..<2) { Text("\($0)") }
        }
        let tuple = content(true) as? TupleView<(Text, _ConditionalContent<Divider, Spacer>, Text?, ForEach<Range<Int>, Int, Text>)>
        XCTAssertNotNil(tuple)
        XCTAssertEqual(tuple?._children.count, 4)
        XCTAssertTrue(tuple?._children[0] is Text)
        XCTAssertEqual(tuple?.value.0, Text("first"))
        if case .trueContent? = tuple?.value.1._storage {} else { XCTFail("expected the first branch") }
        XCTAssertNotNil(tuple?.value.2)

        let other = content(false) as? TupleView<(Text, _ConditionalContent<Divider, Spacer>, Text?, ForEach<Range<Int>, Int, Text>)>
        if case .falseContent? = other?.value.1._storage {} else { XCTFail("expected the second branch") }
        XCTAssertNil(other?.value.2)

        // A tuple made directly, not by the builder, is enumerated by reflection.
        XCTAssertEqual(TupleView((Text("a"), Divider(), 3))._children.count, 2)
    }

    func testModifiersWrapTheViewInModifiedContent() {
        let framed = Text("x").frame(width: 10, height: 20, alignment: .leading)
        let content = framed as? ModifiedContent<Text, _FrameModifier>
        XCTAssertEqual(content?.content, Text("x"))
        XCTAssertEqual(content?.modifier.width, 10)
        XCTAssertEqual(content?.modifier.alignment, .leading)

        let padded = Text("x").padding(.horizontal, 8) as? ModifiedContent<Text, _PaddingModifier>
        XCTAssertEqual(padded?.modifier.insets, EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8))
        XCTAssertNil((Text("x").padding() as? ModifiedContent<Text, _PaddingModifier>)?.modifier.insets)

        let fonted = Divider().font(.caption) as? ModifiedContent<Divider, _EnvironmentKeyWritingModifier<Font?>>
        var environment = EnvironmentValues()
        if let fonted { environment[keyPath: fonted.modifier.keyPath] = fonted.modifier.value }
        XCTAssertEqual(environment.font, .caption)

        let labelled = Divider().accessibilityLabel("Separator")
        XCTAssertTrue(type(of: labelled) == ModifiedContent<Divider, AccessibilityAttachmentModifier>.self)
        XCTAssertTrue(framed is any _PrimitiveView)
    }

    func testTextKeepsItsOwnModifiersAsText() {
        let text: Text = Text("a").bold().foregroundColor(.red) + Text(verbatim: "b").italic()
        XCTAssertEqual(text._plainString, "ab")
        // The same call on another view goes through the environment.
        XCTAssertFalse(type(of: Divider().bold()) == Divider.self)
    }

    func testCompositeViewsBuildTheirBodies() {
        let document = Document()
        let workspace = Workspace(document: document, session: Session())
        XCTAssertFalse(workspace is any _PrimitiveView)
        _ = workspace.body
        _ = SettingsPane().body
        _ = Icon().body

        var renaming: UUID?
        var draft = "x"
        let row = Row(item: Item(name: "bracket"), isSelected: true,
                      renaming: Binding(get: { renaming }, set: { renaming = $0 }),
                      draft: Binding(get: { draft }, set: { draft = $0 }))
        _ = row.body
        XCTAssertTrue(row.body is any _PrimitiveView)
    }

    func testViewsCanBeBuiltOffTheMainActor() async {
        let name = await Task.detached { String(describing: type(of: makeBadge(3))) }.value
        XCTAssertTrue(name.contains("ModifiedContent"))
    }

    func testShapesChainFillAndStroke() {
        let view = RoundedRectangle(cornerRadius: 5).fill(Color.red.opacity(0.08)).strokeBorder(Color.red, lineWidth: 1)
        XCTAssertEqual(view.strokeStyle.lineWidth, 1)
        XCTAssertEqual(view.background.style, Color.red.opacity(0.08))
        XCTAssertEqual(view.shape.cornerSize, CGSize(width: 5, height: 5))
        XCTAssertEqual(Circle().stroke(Color.black, lineWidth: 2).strokeStyle.lineWidth, 2)
        _ = Rectangle().fill()
        _ = Capsule().strokeBorder(lineWidth: 2)
        _ = Rectangle().body
    }

    func testCanvasRendererDrawsIntoAContext() {
        let icon = Icon().body
        // The canvas is the innermost content of the modified view.
        let mirror = Mirror(reflecting: icon)
        XCTAssertEqual(mirror.children.count, 2)

        let canvas = Canvas { context, size in
            context.scaleBy(x: size.width, y: size.height)
            context.fill(Path(CGRect(x: 0, y: 0, width: 1, height: 1)), with: .color(.blue))
        }
        var context = GraphicsContext()
        canvas.renderer(&context, CGSize(width: 10, height: 20))
        XCTAssertEqual(context._list.operations.count, 1)
        XCTAssertEqual(context.transform._apply(CGPoint(x: 1, y: 1)), CGPoint(x: 10, y: 20))
    }

    func testCustomLayoutMeasuresAndPlacesItsSubviews() {
        /// A subview of a fixed size that records where it is placed.
        final class FixedSubview: _LayoutSubviewProxy {
            let size: CGSize
            var placement: (position: CGPoint, anchor: UnitPoint, proposal: ProposedViewSize)?
            init(_ size: CGSize) { self.size = size }
            override func sizeThatFits(_ proposal: ProposedViewSize) -> CGSize { size }
            override func place(at position: CGPoint, anchor: UnitPoint, proposal: ProposedViewSize) {
                placement = (position, anchor, proposal)
            }
        }
        let name = FixedSubview(CGSize(width: 120, height: 18)), actions = FixedSubview(CGSize(width: 200, height: 30))
        let subviews = LayoutSubviews([LayoutSubview(_proxy: name), LayoutSubview(_proxy: actions)], layoutDirection: .leftToRight)
        XCTAssertEqual(subviews.count, 2)
        XCTAssertEqual(subviews[1..<2].first, subviews[1])
        XCTAssertEqual(Array(subviews[[1, 0]]), [subviews[1], subviews[0]])

        let layout = CenteredLayout(spacing: 14)
        var cache: Void = layout.makeCache(subviews: subviews)
        let size = layout.sizeThatFits(proposal: ProposedViewSize(width: 900, height: nil), subviews: subviews, cache: &cache)
        XCTAssertEqual(size, CGSize(width: 900, height: 30))

        let bounds = CGRect(x: 0, y: 0, width: 900, height: 52)
        layout.placeSubviews(in: bounds, proposal: ProposedViewSize(bounds.size), subviews: subviews, cache: &cache)
        XCTAssertEqual(actions.placement?.position, CGPoint(x: 900, y: 26))
        XCTAssertEqual(actions.placement?.anchor, .trailing)
        XCTAssertEqual(name.placement?.position, CGPoint(x: 450, y: 26))
        XCTAssertEqual(name.placement?.proposal, ProposedViewSize(width: 686, height: nil))
        XCTAssertNil(layout.explicitAlignment(of: HorizontalAlignment.center, in: bounds, proposal: .unspecified,
                                              subviews: subviews, cache: &cache))
    }

    func testScenesAndCommandsBuild() {
        // The app's own body reads the application delegate, which only the
        // running app makes; declaring it is what is checked here.
        _ = TestApp()
        let commands = AppCommands(session: Session()).body
        XCTAssertEqual((commands as? any _PrimitiveCommands).map { Mirror(reflecting: $0).children.count }, 1)
        _ = Settings { SettingsPane() }.defaultSize(width: 650, height: 620).windowResizability(.contentSize)
        XCTAssertNil(FocusedValue(\.document).wrappedValue)

        let group = WindowGroup("Designs", id: "project", for: Item.self) { $request in WindowRoot(request: $request) }
        XCTAssertEqual(group._id, "project")
        XCTAssertEqual(group._title, Text("Designs"))
        var presented: Item? = Item(name: "a")
        let root = group._content._content(Binding(get: { presented }, set: { presented = $0 }))
        root.request = nil
        XCTAssertNil(presented)
    }

    func testRepresentableDefaultsAndHosting() {
        XCTAssertTrue(NativeAnchor.Coordinator.self == Void.self)
        XCTAssertTrue(NativeEditor.NSViewType.self == NativeView.self)
        NativeAnchor().makeCoordinator()
        let context = NSViewRepresentableContext<NativeAnchor>(
            coordinator: (), transaction: Transaction(), environment: EnvironmentValues())
        let anchor = NativeAnchor()
        let view = anchor.makeNSView(context: context)
        XCTAssertNil(anchor.sizeThatFits(.unspecified, nsView: view, context: context))

        let host = NSHostingView(rootView: SettingsPane().preferredColorScheme(.dark))
        XCTAssertEqual(host.sizingOptions, .standardBounds)
        host.sizingOptions = []
        host.rootView = SettingsPane().preferredColorScheme(.light)
        XCTAssertTrue(host.sizingOptions.isEmpty)

        let platform = NSColor()
        XCTAssertEqual(Color(nsColor: platform), Color(nsColor: platform))
        XCTAssertNotEqual(Color(nsColor: platform), Color(nsColor: NSColor()))
    }

    func testObjectWrappers() {
        let session = Session()
        let observed = ObservedObject(wrappedValue: session)
        observed.projectedValue.isEnabled.wrappedValue = true
        XCTAssertTrue(session.isEnabled)

        var made = 0
        let owned = StateObject(wrappedValue: { made += 1; return Session() }())
        XCTAssertEqual(made, 0)
        XCTAssertTrue(owned.wrappedValue === owned.wrappedValue)
        XCTAssertEqual(made, 1)

        let document = Document()
        let bindable = Bindable(document)
        bindable.title.wrappedValue = "Bracket"
        XCTAssertEqual(document.title, "Bracket")
        XCTAssertEqual(bindable.projectedValue.zoom.wrappedValue, 1)

        var environment = EnvironmentValues()
        environment[Document.self] = document
        XCTAssertTrue(environment[Document.self] === document)
    }
}
