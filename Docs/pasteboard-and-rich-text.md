# Pasteboards and rich text

## Pasteboards

`NSPasteboard.general` is the system clipboard; every other name, `withUniqueName()` included, is a pasteboard of the process, kept in memory, which never touches the clipboard (`Sources/AppKit/Runtime/PasteboardStores.swift`). `releaseGlobally()` forgets a named pasteboard: the name then names a new, empty one.

The clipboard holds one flat list of types, given to the platform by uniform type identifier. The headless platform keeps them as given. The bridge puts them in Windows' formats (`Bridge/src/Clipboard.cpp`, bridge version 7), which drags use too:

| Type | Windows clipboard format |
| --- | --- |
| `public.utf8-plain-text` | CF_UNICODETEXT |
| `public.file-url` | CF_HDROP; several files are newline-separated URLs |
| `public.png` | "PNG", and CF_DIBV5 for programs that read only bitmaps |
| `public.html` | "HTML Format" (CF_HTML): a header of UTF-8 byte offsets, the body's contents marked as the fragment; read back as the HTML document without the header |
| `public.rtf` | "Rich Text Format" |
| any other type, such as `net.daringfireball.markdown` | the registered format of the type's own name, holding the exact bytes |

Another program's registered format is read as the type of its name.

A drag's file promises (`NSFilePromiseProvider`) are paths in the file drop list, in a folder of the drag's own in the temporary folder, which the delegate writes when the drag is released over another program; inside the app the drag carries the provider's pasteboard types only (Bridge/INTERFACE-RULINGS.md, version 9).

## Rich text

`NSAttributedString.data(from:documentAttributes:)` and `rtf(from:documentAttributes:)` write plain text, RTF and HTML from the shim's own attributes (`Sources/AppKit/DocumentText.swift`, `RTFWriter.swift`, `HTMLWriter.swift`). The system font is written as Segoe UI and the monospaced one as Cascadia Mono with Consolas after it, the families the platform shows them in. RTF is 7-bit, with `\uN?` for everything beyond ASCII; HTML is one `p` per paragraph and one `span` per run, in inline CSS, sizes in pixels a point each. Reading RTF, RTFD and HTML, and writing RTFD and word processor formats, trap.
