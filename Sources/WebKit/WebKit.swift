// WSUWebKit: stands in for Apple's WebKit.
//
// A `WKWebView` shows its page with the engine of the platform seam
// (`WebEngine` in WSUPlatform: Microsoft Edge WebView2 through the native
// bridge), off screen: a view that is in no window loads, runs the app's
// scripts and gives pictures of itself, as a Mac's does. A web view put in a
// window is not offered yet, and traps.
//
// What a page is kept apart from, as on a Mac:
//
// - It draws in processes of the engine's own, which end when the web view
//   is let go, whatever they are doing, and with the app.
// - `WKWebsiteDataStore.nonPersistent()` keeps its data to a folder of the
//   web view's own in the temporary folder, removed with it. The persistent
//   store is not offered, and a web view made with it traps.
// - `allowsContentJavaScript = false` stops the scripts a page brings, while
//   `callAsyncJavaScript` in a world of the app's own still runs. Such a web
//   view loads only pages of the app's own URL schemes: those are the pages
//   whose scripts the engine can be told to stop.
// - The navigation delegate decides on every navigation, of the page and of
//   its frames, before anything is requested.
// - Requests for a scheme of the app's own go to its `WKURLSchemeHandler` and
//   nowhere else.
// - Nothing a page does puts a window on the desktop: new windows, script
//   dialogs, downloads and prompts are refused, as a web view without a UI
//   delegate refuses them.
//
// Where the engine cannot start (no WebView2 Runtime on the machine, no
// bridge in the program) a load fails with an error that says so.

@_exported import WSUAppKit
