# Other applications

How `NSWorkspace` finds, describes and starts the programs that open documents. Built for LAD 42d43fe, whose library opens a document with the app the system would use or one chosen from Open With, after reading the app's bundle.

## An application is a bundle

Mac code knows an application by the URL of its bundle, and reads the bundle: `Bundle(url:)` for the identifier and `CFBundleDocumentTypes`, `FileManager.displayName(atPath:)` for its name, `NSWorkspace.icon(forFile:)` for its icon. A Windows program has no bundle. The layer makes one for each program it is asked about (`Sources/AppKit/Runtime/ApplicationBundles.swift`):

```text
%LOCALAPPDATA%\WinSwiftUI\Applications\<identifier>\<digest>\<Name>.app\Contents\Info.plist
%LOCALAPPDATA%\WinSwiftUI\Applications\<identifier>\Application.plist
```

A real folder with a real Info.plist, so Windows Foundation reads it with no pin: `CFBundleIdentifier`, `CFBundleName`, `CFBundleDisplayName`, `CFBundlePackageType` `APPL`, `CFBundleDocumentTypes`, and under the layer's own key `WSUApplication` what starts the program (`ExecutablePath` or `AppUserModelID`) and the extensions the document types were made from. The pinned `resourceValues` says it is an application and a package, and `displayName(atPath:)` drops the `.app` (Docs/mac-file-semantics.md, "What a file is").

**A bundle is never rewritten.** Measured: Windows Foundation reads a bundle's Info.plist once and keeps it by the bundle's URL for the life of the process, even after the folder has gone. A bundle changed in place would be read as it first was, and an app would be refused for a document the system had just said it opens. So a bundle's folder is named by a digest (FNV-1a, 64 bits) of its Info.plist: the same facts give the same URL in every process, other facts another bundle, and old bundles stay. What is known of a program now is in `Application.plist` beside them, which only the layer reads and which is written again; the newest bundle is made from it, and a bundle of any age starts the program where the record says it is.

**What a program opens is learned one question at a time.** Windows answers "what opens `.pdf`", not "what does this program open". Each answer adds its extension to the program's record, with what the registry says outright (`HKCR\Applications\<exe>\SupportedTypes`; a packaged app's `Capabilities\FileAssociations`). The first time a program is found to open one more kind it gets a new bundle, and from then on every question gives that one. Once, in between, the same program can have two URLs in one process: a selection of documents of two kinds, of which the program was not yet known to open the second, misses it in Open With until the next time.

**Only bundles in the layer's folder start anything.** A folder elsewhere with the layer's key in its Info.plist is not an application to `open(_:withApplicationAt:)`, and neither is a Mac's own bundle. A program's `.exe` is taken directly.

## Which programs (`Sources/WSUBridgePlatform/WindowsApplications.swift`)

The seam is `PlatformServices`' Applications part (`Sources/WSUPlatform/Applications.swift`): Swift only, no change to the bridge's C interface. The bridge platform calls the shell itself.

- **Open With's list** for an extension is `SHAssocEnumHandlers` with its recommended handlers; for a URL scheme, `SHAssocEnumHandlersForProtocolByApplication`. A handler the shell cannot name (a removed program) is skipped.
- **The default** is `AssocQueryStringW` (the user's choice): the packaged app it names, or its executable. No program when the association is the file itself (`"%1"`, as for `.exe` and `.bat`) or the prompt to pick one (`OpenWith.exe`). The default comes first in the list.
- **`UTType` forms** ask for each of the type's extensions, the preferred one first: Windows registers programs for extensions, not types.
- **A packaged app** (Notepad, Photos) has no path of its own: it is known by its application user model identifier (`IObjectWithAppUserModelID` on the handler), started by it, and its icon and name are its entry's in `shell:AppsFolder`.

**Identifiers.** A packaged app's is its application user model identifier with every character a bundle identifier cannot hold written `-`: `Microsoft.WindowsNotepad-8wekyb3d8bbwe-App`. A classic program's is its executable's file name, `Code.exe`, which is what Windows registers such a program under (`HKCR\Applications\Code.exe`); two installations share it, as two copies of a Mac app share a bundle identifier. No Mac identifier ever matches one, so a list of Mac apps an app refuses by identifier (LAD's terminals and installers) refuses nothing here; see roles.

**Roles.** Windows does not say whether a program views or edits a type. Every extension is declared with role `Editor`, except those of files that run when opened, where the program is declared their `Shell`: an extension Windows itself counts as dangerous to open (`AssocIsDangerous`: `.bat`, `.js`, `.msi`, `.reg`, ...) or whose type is an executable or a script (`.py`, `.sh`). That is by the kind of file, not by the program: Windows does not say that Notepad shows a `.bat` and the command processor runs it. `LSItemContentTypes` lists the declared types of the extensions, so a program registered for `.txt` edits whatever conforms to plain text, as on a Mac.

## Opening

`NSWorkspace.open(_:withApplicationAt:configuration:)`, in both forms, asks the shell's handler for the program to open the files (`IAssocHandler::Invoke` with the files as a data object): exactly what choosing it under Open With does, for classic and packaged programs alike, with Windows' own checks. When the shell lists no handler for the program and the first file's extension, or the configuration has arguments, the program is started itself: `ShellExecuteExW` with the arguments and the files, or `IApplicationActivationManager` for a packaged app. The `NSRunningApplication` returned has the bundle's identifier, URL and name; its process identifier is -1 unless Windows started a process and said which.

`NSWorkspace.OpenConfiguration` is declared as Apple documents it, less `appleEvent`. `arguments` are honoured for a classic program. `activates`, `addsToRecentItems`, `promptsUserIfNeeded` and `allowsRunningApplicationSubstitution` are the shell's to decide. `createsNewApplicationInstance` and `environment` are carried out for the application itself (below), and for another stop with the option's name, as `hides`, `hidesOthers`, `isForPrinting`, an `architecture` or `requiresUniversalLinks` do for any.

**The application itself**, by `Bundle.main.bundleURL` (the folder of its executable) or its executable: the instance that runs opens the files, or with none does what a click on its Dock icon does. With `createsNewApplicationInstance` the program is started again (`CreateProcessW`), with this process's environment and what `environment` adds, the files before the `arguments`.

An `NSOpenPanel` whose allowed types include an application's shows programs (`*.exe`) and returns the bundle of the one chosen.

## What an application is started with

Files and URLs on the command line, which is also how Explorer hands them over, reach `application(_:open:)` as on a Mac: between `applicationWillFinishLaunching` and `applicationDidFinishLaunching`, in one call. SwiftUI keeps back those a scene takes (`handlesExternalEvents(matching:)`) until the app has launched; the rest go to the delegate. An app that opens documents itself needs `openWindow` before it has a window, and learns it from its `Commands`, which a Mac evaluates for the menu bar as the app launches: so the first scene's commands are evaluated once before `applicationDidFinishLaunching`, with no window and no menu bar.

The windows of the launch, restored or the first scene's, open after that and before `applicationDidFinishLaunching`, which comes from the event loop, once the tasks their content starts as it appears have begun. An app can so find the restored window that shows a file it was given, rather than open another for it. When the delegate was given files and no window is restored, the first scene's window waits until the app has launched, and opens only if the app has opened none.

## Running applications

Windows does not tell an application from another program, so `NSRunningApplication(processIdentifier:)` finds any program of the user's session (`Sources/WSUBridgePlatform/WindowsPrograms.swift`). Its name is its executable's, its bundle the executable's folder. It is terminated once no process has its identifier and its start time.

**Activation.** Windows activates windows, and lets only the program the user is working with say which. `activate(options:)` and `activate(from:options:)` of another application bring its front window forward, and return false when it has none or Windows refuses. `NSApp.yieldActivation(to:)` is `AllowSetForegroundWindow`: it lets the other come forward by itself. `NSApp.activate` with no window on screen activates a hidden window of the platform's, so that an application the user has just started is active before it has a window, as on a Mac.

**Apple events** do not exist here. `NSAppleEventDescriptor` carries only what an application sends itself, and of those only `kAEReopenApplication`, which does what a Dock click does. Any other event, or another target, stops with its name.

**Disks.** `NSWorkspace.didMountNotification` and `didUnmountNotification` are posted on the workspace's own notification center when a drive letter comes or goes (`WM_DEVICECHANGE`). A volume mounted in a folder has none and is not told of.

## Icons

`icon(forFile:)` of a bundle is the program's: the shell's picture of the executable or of the packaged app's entry (`IShellItemImageFactory`). `icon(for: UTType)` is the icon Windows shows for the type's preferred extension, asked for by name alone (`SHGetFileInfoW` with `SHGFI_USEFILEATTRIBUTES`), at the system's large size; a type of directory, packages included, gets the folder's.

## A Mac's applications

Mac code also names a Mac's own applications by their paths (`/System/Applications/TextEdit.app`; LAD's tests open documents with it). Such a path names the bundle of the Windows program that plays the application's part, in the same way and at the same places as a Mac's `/tmp` names the user's temporary folder (Docs/path-form.md): it keeps its spelling, and is converted where it reaches the file system (`_wsuWin32Path`, and the pinned Foundation members through `_wsuFileSystemPath`, `Bundle(path:)` and `Bundle(url:)` among them) and in `NSWorkspace`. A path inside the bundle (`.../TextEdit.app/Contents/Info.plist`) is the same path in the bundle that stands for it.

- **Which paths**: an application's bundle, a name ending in `.app` compared without regard to case, directly in `/Applications`, `/Applications/Utilities`, `/System/Applications`, `/System/Applications/Utilities`, `/System/Library/CoreServices` or `/System/Library/CoreServices/Applications`.
- **Which program** (`Sources/AppKit/Runtime/MacApplications.swift`): only applications a Mac comes with are known, each with its bundle identifier and the kinds of item it is for. The program is the one the platform knows by the identifier (the headless platform's Mac applications), or else the one that opens the first of those kinds any program opens, the user's default first: TextEdit is whatever opens `.txt` (Notepad on most machines), Safari the default browser, Mail the default for `mailto`, Preview whatever opens `.pdf`. Script Editor and Terminal run what they open and nothing plays their part on Windows. Any other application, or one no program plays, names nothing.
- **Who answers**: the conversions are below AppKit and the answer needs the platform's programs, so WSUDarwin asks a resolver (`_wsuMacApplicationResolver`) that AppKit sets before `main`, from a C initializer that runs when a program links it (`Sources/CWSUAppKitSupport`), as the bridge platform makes itself the default. Without AppKit, or with no platform to ask, such a path names nothing. The resolver runs on the main thread; another thread waits for it.

The bundle is the program's, as `NSWorkspace` gives it: its identifier, name and document types are the Windows program's (`FileManager.displayName(atPath:)` of TextEdit's path is "Notepad"), and `bundleURL` of `Bundle(url:)` is the stand-in's, where a Mac's would be the path asked for.

## Tests

The headless platform's programs are a fixed list a test can replace; by default a few every Mac has (TextEdit, Preview, Safari, QuickTime Player, Script Editor, Terminal) with Apple's identifiers, because the tests of a Mac app expect them. It records opens and starts nothing, and keeps its bundles in a folder of its own in the temporary directory. `WSUBridgePlatformTests.WindowsApplicationsTests` reads this machine's real associations for `.txt` and prepares an open as far as the handler, without invoking it.

**Opening for real is not tested**, by rule: no test starts a program but its own. The code from `IAssocHandler::Invoke` on, `ShellExecuteExW` and `IApplicationActivationManager` have never run. Nor is activation of another program, `yieldActivation` or activation without a window: a test may not take the foreground.

## Not covered

- Mac paths of applications a Mac does not come with, and Apple's bundle identifiers on Windows (`urlForApplication(withBundleIdentifier: "com.apple.TextEdit")`), name nothing.
- `NSRunningApplication` of another program: its icon, hiding, terminating it, its activation policy, and `runningApplications(withBundleIdentifier:)`.
- A program registered for a type only through `OpenWithProgids` is known to open it once the system has been asked about that type.
- The panel for applications opens where the dialog last was: a Mac's `/Applications` names nothing.
