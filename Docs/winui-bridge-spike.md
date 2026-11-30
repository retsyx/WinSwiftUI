# Spike 3.1: Swift driving WinUI 3 through a C++ DLL

Run on 2026-11-30. Code in `Spikes/WinUIBridge`. It answers the four questions that decide whether the UI backend in DESIGN.md section 6.2 is workable. All four came out yes.

## Result

A Swift executable loads a DLL written in C++/WinRT and calls it through a flat C interface. The DLL starts WinUI 3 and shows a window with a menu bar, a text box, a button, a label and a swap-chain panel. The self-test (`run-autotest.ps1`) passes ten checks:

| Question | Evidence |
| --- | --- |
| Can a DLL built with plain `cl`, outside Visual Studio's project system, start WinUI 3 in an unpackaged process and show stock controls? | WinUI's own render of the window shows the menu bar, text box, button and label. |
| Do control events reach Swift through C function pointers? | Button click, menu choice and text change each arrive in Swift with the right payload. |
| Can a Direct3D 11 swap chain present into a `SwapChainPanel`? | About 650 frames presented in 4.5 seconds from a dedicated thread, every `Present` succeeding. |
| Does Swift's main queue, and with it the main actor, run while WinUI owns the message loop? | `DispatchQueue.main.async`, `Task { @MainActor }` and a hop from a background queue all ran, on the main thread. |

## How it is built

1. **Packages.** Unpacked by hand from nuget.org into `Bridge/packages` (ignored by git): `Microsoft.WindowsAppSDK` 1.7.260224002, `Microsoft.Web.WebView2` 1.0.4370.26 (only for its metadata file, which the XAML metadata refers to), and `Microsoft.Windows.CppWinRT` 3.0.260818.1.
2. **Headers.** `cppwinrt.exe` from that package generates C++ headers for the Windows SDK and the Windows App SDK together into `Bridge/generated`. It takes two seconds. Using one generator for both avoids a header version mismatch.
3. **DLL.** `bridge\build.ps1` runs `cl /std:c++20 /LD` on one source file. That one file takes about 85 seconds to compile because of the XAML headers.
4. **Swift.** A SwiftPM package with a C target holding the header and an executable that links the DLL's import library.

## What the real bridge must do

Each of these was learned by running into it.

- **Metadata provider.** The `Application` subclass implements `IXamlMetadataProvider` and forwards to `XamlControlsXamlMetaDataProvider`, after calling its static `Initialize()`. It also merges `XamlControlsResources` into the application resources. Without these, stock controls have no templates.
- **Bootstrap.** `MddBootstrapInitialize2(0x00010007, …)` before anything else, and `Microsoft.WindowsAppRuntime.Bootstrap.dll` beside the executable. The Windows App Runtime must be installed; this machine has versions 1.2 to 1.8. The installer for a shipped app has to guarantee it.
- **Application manifest.** A Swift-built executable has none. The spike supplies `BridgeSpike.exe.manifest` beside the executable, declaring per-monitor DPI awareness and Windows 10 compatibility. Without it the process is not DPI-aware and Windows scales its window as a bitmap. Packaging must embed it.
- **The loop never returns.** `Application::Start` ends the process when the last window closes. Code after the call does not run. Shutdown work belongs in the window-closed callback, which matches macOS, where `NSApplication.run()` does not return either.
- **Main queue.** libdispatch exports the two functions CoreFoundation uses for a foreign run loop: `_dispatch_get_main_queue_handle_4CF()` returns a Win32 event that is signalled when the main queue has work, and `_dispatch_main_queue_callback_4CF()` drains it. The bridge waits on the event with `RegisterWaitForSingleObject` and drains on the UI thread through the `DispatcherQueue`. This is what makes `@MainActor` code run.
- **Rendering thread.** Present from a thread of its own. `Present` waits for vertical sync.
- **Strings.** UTF-8 across the C interface, converted to UTF-16 inside the bridge.
- **Compile time.** The real bridge needs a precompiled header and few translation units.
- **Theme.** Controls came up in the light theme. An app that asks for dark, as LAD does, must set the application's requested theme.

## A trap: screen captures cannot see WinUI content here

`Graphics.CopyFromScreen` and `PrintWindow` both showed the window's frame with a blank white interior, in the Swift version and in a plain C++ control version alike. The content was there: WinUI laid everything out, and `RenderTargetBitmap` rendered the tree with the expected pixels.

So on this machine GDI-based capture does not see WinUI 3's composited output. To check UI output, render in-process with `RenderTargetBitmap` (the spike's `WSU_SPIKE_DUMP` variable writes the pixels to a file). That does not include swap-chain content; checking the 3D viewport on screen will need a Direct3D read-back or a capture through the Desktop Duplication API.

## What this means for `WSUPlatform`

- The seam is a C header with opaque handles and callback tables, as sketched in DESIGN.md. Nothing about Swift's C interop got in the way.
- Elements are created and configured by calls from Swift on the UI thread; events come back as C callbacks on the UI thread. No marshalling layer is needed because Swift's main actor is the UI thread.
- The bridge owns process start-up (bootstrap, apartment, application object) and the message loop. `NSApplication.run()` and SwiftUI's `App.main()` will call into it and not return.
- Verification of UI work needs the in-process render path as a first-class bridge function, not a debugging afterthought.
