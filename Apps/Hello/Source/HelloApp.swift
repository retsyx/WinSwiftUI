import SwiftUI

// A small SwiftUI app written as it would be for macOS, with nothing in it
// that knows about Windows. It is the general layer's smoke test: if this
// shows a window with working controls, the whole stack under it is joined
// up (SwiftUI, AppKit, the platform seam, the native bridge).

@main
struct HelloApp: App {
    var body: some Scene {
        WindowGroup("Hello") {
            ContentView()
        }
        .defaultSize(width: 520, height: 420)

        Settings {
            SettingsView()
        }
    }
}

struct ContentView: View {
    @State private var name = ""
    @State private var count = 0
    @State private var isRounded = true
    @State private var level = 0.5
    @State private var flavour = "Vanilla"

    private let flavours = ["Vanilla", "Chocolate", "Pistachio"]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("WinSwiftUI")
                .font(.largeTitle)
            Text("An unmodified SwiftUI view, shown by WinUI 3.")
                .foregroundStyle(.secondary)

            Divider()

            HStack {
                TextField("Your name", text: $name)
                Button("Greet") { count += 1 }
                    .keyboardShortcut(.defaultAction)
            }

            Text(greeting)
                .font(.headline)

            Toggle("Rounded corners", isOn: $isRounded)

            HStack {
                Text("Strength")
                Slider(value: $level)
            }

            Picker("Flavour", selection: $flavour) {
                ForEach(flavours, id: \.self) { Text($0) }
            }

            RoundedRectangle(cornerRadius: isRounded ? 16 : 0)
                .fill(Color.accentColor.opacity(0.2 + 0.8 * level))
                .frame(height: 60)
                .overlay(Text(flavour).foregroundStyle(.white))

            Spacer()
        }
        .padding(20)
        .frame(minWidth: 380, minHeight: 360)
        .navigationTitle("Hello")
    }

    private var greeting: String {
        let who = name.isEmpty ? "world" : name
        return count == 0 ? "Press Greet." : "Hello, \(who)! (\(count))"
    }
}

struct SettingsView: View {
    @AppStorage("showsDetails") private var showsDetails = false

    var body: some View {
        Form {
            Toggle("Show details", isOn: $showsDetails)
        }
        .padding(20)
        .frame(width: 320)
    }
}
