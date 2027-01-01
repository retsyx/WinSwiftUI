// The system-declared types: identifier, the types it conforms to directly,
// and its filename extensions and MIME types with the preferred one first.

private func declare(
    _ identifier: String, _ supertypes: [String], ext: [String] = [], mime: [String] = [], _ description: String? = nil
) -> TypeRecord {
    TypeRecord(identifier: identifier, supertypes: supertypes, extensions: ext, mimeTypes: mime, description: description)
}

let systemDeclarations: [TypeRecord] = [
    // Abstract base types.
    declare("public.item", []),
    declare("public.content", []),
    declare("public.composite-content", ["public.content"]),
    declare("public.data", ["public.item"]),
    declare("public.resolvable", []),
    declare("public.executable", ["public.item"]),

    // The file system.
    declare("public.directory", ["public.item"]),
    declare("public.folder", ["public.directory"], "folder"),
    declare("public.volume", ["public.folder"], "volume"),
    declare("public.disk-image", ["public.data"], "disk image"),
    declare("com.apple.mount-point", ["public.item", "public.resolvable"]),
    declare("public.symlink", ["public.item", "public.resolvable"], "symbolic link"),
    declare("com.apple.alias-file", ["public.data", "public.resolvable"], "alias"),
    declare("com.apple.bookmark", ["public.data", "public.resolvable"]),
    declare("com.apple.package", ["public.directory"], "package"),
    declare("com.apple.bundle", ["public.directory"], "bundle"),
    declare("com.apple.plugin", ["com.apple.bundle", "com.apple.package"], "plug-in"),
    declare("com.apple.metadata-importer", ["com.apple.plugin"], ext: ["mdimporter"]),
    declare("com.apple.quicklook-generator", ["com.apple.plugin"], ext: ["qlgenerator"]),
    declare("com.apple.xpc-service", ["com.apple.bundle", "com.apple.package"], ext: ["xpc"]),
    declare("com.apple.framework", ["com.apple.bundle"], ext: ["framework"], "framework"),
    declare("com.apple.application", ["public.executable"], "application"),
    declare("com.apple.application-bundle", ["com.apple.application", "com.apple.bundle", "com.apple.package"], ext: ["app"], "application"),
    declare("com.apple.application-and-system-extension", ["com.apple.plugin"], ext: ["appex"]),
    declare("com.apple.systempreference.prefpane", ["com.apple.plugin"], ext: ["prefpane"]),
    declare("public.unix-executable", ["public.data", "public.executable"], "Unix executable"),
    declare("com.microsoft.windows-executable", ["public.data", "public.executable"], ext: ["exe"],
            mime: ["application/x-msdownload"], "Windows executable"),

    // Locations.
    declare("public.url", ["public.data"], "URL"),
    declare("public.file-url", ["public.url"], "file URL"),
    declare("com.apple.internet-location", ["public.data"]),
    declare("com.apple.web-internet-location", ["com.apple.internet-location"], ext: ["webloc"]),
    declare("public.bookmark", []),

    // Text.
    declare("public.text", ["public.data", "public.content"], "text"),
    declare("public.plain-text", ["public.text"], ext: ["txt", "text"], mime: ["text/plain"], "plain text"),
    declare("public.utf8-plain-text", ["public.plain-text"], "plain text"),
    declare("public.utf16-external-plain-text", ["public.plain-text"]),
    declare("public.utf16-plain-text", ["public.plain-text"]),
    declare("public.delimited-values-text", ["public.text"]),
    declare("public.comma-separated-values-text", ["public.delimited-values-text"], ext: ["csv"], mime: ["text/csv"], "CSV document"),
    declare("public.tab-separated-values-text", ["public.delimited-values-text"], ext: ["tsv"], mime: ["text/tab-separated-values"]),
    declare("public.utf8-tab-separated-values-text", ["public.tab-separated-values-text", "public.utf8-plain-text"]),
    declare("public.rtf", ["public.text"], ext: ["rtf"], mime: ["text/rtf", "application/rtf"], "rich text"),
    declare("com.apple.rtfd", ["com.apple.package", "public.composite-content"], ext: ["rtfd"]),
    declare("com.apple.flat-rtfd", ["public.data", "public.composite-content"]),
    declare("public.html", ["public.text"], ext: ["html", "htm"], mime: ["text/html"], "HTML document"),
    declare("public.xml", ["public.text"], ext: ["xml"], mime: ["application/xml", "text/xml"], "XML document"),
    declare("public.yaml", ["public.text"], ext: ["yaml", "yml"], mime: ["application/x-yaml"], "YAML document"),
    declare("public.json", ["public.text"], ext: ["json"], mime: ["application/json"], "JSON document"),
    declare("public.log", ["public.text"], ext: ["log"], "log file"),
    declare("com.apple.property-list", ["public.data"], ext: ["plist"], "property list"),
    declare("com.apple.xml-property-list", ["public.xml", "com.apple.property-list"]),
    declare("com.apple.binary-property-list", ["com.apple.property-list"]),
    declare("com.apple.webarchive", ["public.data", "public.composite-content"], ext: ["webarchive"]),

    // Source code.
    declare("public.source-code", ["public.plain-text"], "source code"),
    declare("public.assembly-source", ["public.source-code"], ext: ["s", "asm"]),
    declare("public.c-source", ["public.source-code"], ext: ["c"], mime: ["text/x-c"]),
    declare("public.objective-c-source", ["public.source-code"], ext: ["m"]),
    declare("public.swift-source", ["public.source-code"], ext: ["swift"]),
    declare("public.c-plus-plus-source", ["public.source-code"], ext: ["cpp", "cc", "cxx", "c++"]),
    declare("public.objective-c-plus-plus-source", ["public.source-code"], ext: ["mm"]),
    declare("public.c-header", ["public.source-code"], ext: ["h"]),
    declare("public.c-plus-plus-header", ["public.source-code"], ext: ["hpp", "hh", "hxx", "h++"]),
    declare("public.script", ["public.source-code"], "script"),
    declare("com.apple.applescript.text", ["public.script"], ext: ["applescript"]),
    declare("com.apple.applescript.script", ["public.data", "public.script"], ext: ["scpt"]),
    declare("com.apple.applescript.script-bundle", ["com.apple.bundle", "com.apple.package", "public.script"], ext: ["scptd"]),
    declare("com.netscape.javascript-source", ["public.script", "public.executable"], ext: ["js", "mjs"], mime: ["text/javascript", "application/javascript"]),
    declare("public.shell-script", ["public.script"], ext: ["sh", "command"]),
    declare("public.perl-script", ["public.shell-script"], ext: ["pl", "pm"]),
    declare("public.python-script", ["public.shell-script"], ext: ["py"], mime: ["text/x-python-script"]),
    declare("public.ruby-script", ["public.shell-script"], ext: ["rb"]),
    declare("public.php-script", ["public.shell-script"], ext: ["php"], mime: ["text/php"]),
    declare("public.make-source", ["public.script"]),

    // Documents.
    declare("com.adobe.pdf", ["public.data", "public.composite-content"], ext: ["pdf"], mime: ["application/pdf"], "PDF document"),
    declare("org.idpf.epub-container", ["public.data", "public.composite-content"], ext: ["epub"], mime: ["application/epub+zip"]),
    declare("public.spreadsheet", ["public.content"]),
    declare("public.presentation", ["public.composite-content"]),
    declare("public.database", []),
    declare("public.font", ["public.data"], "font"),

    // Images.
    declare("public.image", ["public.data", "public.content"], "image"),
    declare("public.jpeg", ["public.image"], ext: ["jpeg", "jpg", "jpe"], mime: ["image/jpeg"], "JPEG image"),
    declare("public.png", ["public.image"], ext: ["png"], mime: ["image/png"], "PNG image"),
    declare("public.tiff", ["public.image"], ext: ["tiff", "tif"], mime: ["image/tiff"], "TIFF image"),
    declare("com.compuserve.gif", ["public.image"], ext: ["gif"], mime: ["image/gif"], "GIF image"),
    declare("com.microsoft.bmp", ["public.image"], ext: ["bmp", "dib"], mime: ["image/bmp"], "Windows bitmap image"),
    declare("com.microsoft.ico", ["public.image"], ext: ["ico"], mime: ["image/vnd.microsoft.icon"], "Windows icon image"),
    declare("com.apple.icns", ["public.image"], ext: ["icns"], "Apple icon image"),
    declare("public.camera-raw-image", ["public.image"]),
    declare("public.svg-image", ["public.image", "public.xml"], ext: ["svg", "svgz"], mime: ["image/svg+xml"], "SVG image"),
    declare("public.heif-standard", ["public.image"]),
    declare("public.heif", ["public.heif-standard"], ext: ["heif", "hif"], mime: ["image/heif"], "HEIF image"),
    declare("public.heic", ["public.heif-standard"], ext: ["heic"], mime: ["image/heic"], "HEIF image"),
    declare("org.webmproject.webp", ["public.image"], ext: ["webp"], mime: ["image/webp"], "WebP image"),
    declare("com.adobe.illustrator.ai-image", ["public.image"], ext: ["ai"], "Adobe Illustrator document"),
    declare("public.xbitmap-image", ["public.image"], ext: ["xbm"], mime: ["image/x-xbitmap"], "X bitmap image"),
    declare("com.apple.live-photo", []),

    // 3D content.
    declare("public.3d-content", ["public.content"]),
    declare("com.pixar.universal-scene-description", ["public.3d-content", "public.data"], ext: ["usd", "usda", "usdc"]),
    declare("com.pixar.universal-scene-description-mobile", ["public.3d-content", "public.data"], ext: ["usdz"], mime: ["model/vnd.usdz+zip"]),
    declare("com.apple.reality", ["public.data"], ext: ["reality"]),
    declare("com.apple.scenekit.scene", ["public.3d-content", "public.data"], ext: ["scn"]),
    declare("com.apple.arobject", ["public.data"], ext: ["arobject"]),

    // Audio and video.
    declare("public.audiovisual-content", ["public.data", "public.content"]),
    declare("public.movie", ["public.audiovisual-content"], "movie"),
    declare("public.video", ["public.movie"], "video"),
    declare("public.audio", ["public.audiovisual-content"], "audio"),
    declare("com.apple.quicktime-movie", ["public.movie"], ext: ["mov", "qt"], mime: ["video/quicktime"], "QuickTime movie"),
    declare("public.mpeg", ["public.movie"], ext: ["mpg", "mpeg", "mpe"], mime: ["video/mpeg"]),
    declare("public.mpeg-2-video", ["public.video"], ext: ["m2v"]),
    declare("public.mpeg-2-transport-stream", ["public.movie"], ext: ["ts"], mime: ["video/mp2t"]),
    declare("public.mp3", ["public.audio"], ext: ["mp3"], mime: ["audio/mpeg"], "MP3 audio"),
    declare("public.mpeg-4", ["public.movie"], ext: ["mp4", "mpg4"], mime: ["video/mp4"], "MPEG-4 movie"),
    declare("public.mpeg-4-audio", ["public.mpeg-4", "public.audio"], ext: ["m4a"], mime: ["audio/mp4", "audio/x-m4a"]),
    declare("com.apple.protected-mpeg-4-audio", ["public.audio"], ext: ["m4p"]),
    declare("com.apple.protected-mpeg-4-video", ["com.apple.m4v-video"], ext: ["m4v"]),
    declare("com.apple.m4v-video", ["public.mpeg-4"]),
    declare("public.avi", ["public.movie"], ext: ["avi"], mime: ["video/avi", "video/x-msvideo"]),
    declare("public.aiff-audio", ["public.aifc-audio"], ext: ["aiff", "aif"], mime: ["audio/aiff"]),
    declare("public.aifc-audio", ["public.audio"], ext: ["aifc"]),
    declare("com.microsoft.waveform-audio", ["public.audio"], ext: ["wav", "wave"], mime: ["audio/vnd.wave", "audio/wav"], "Waveform audio"),
    declare("public.midi-audio", ["public.audio"], ext: ["mid", "midi"], mime: ["audio/midi"]),
    declare("public.playlist", []),
    declare("public.m3u-playlist", ["public.text", "public.playlist"], ext: ["m3u", "m3u8"]),

    // Archives.
    declare("public.archive", []),
    declare("org.gnu.gnu-zip-archive", ["public.data", "public.archive"], ext: ["gz", "gzip"], mime: ["application/gzip", "application/x-gzip"]),
    declare("public.bzip2-archive", ["public.data", "public.archive"], ext: ["bz2", "bzip2"], mime: ["application/x-bzip2"]),
    declare("public.zip-archive", ["com.pkware.zip-archive"], ext: ["zip"], mime: ["application/zip"], "ZIP archive"),
    declare("com.pkware.zip-archive", ["public.data", "public.archive"]),
    declare("com.apple.archive", ["public.data", "public.archive"], ext: ["aar"]),
    declare("public.tar-archive", ["public.data", "public.archive"], ext: ["tar"], mime: ["application/x-tar"]),

    // Personal information and security.
    declare("public.message", []),
    declare("public.contact", []),
    declare("public.vcard", ["public.text", "public.contact"], ext: ["vcf", "vcard"], mime: ["text/vcard", "text/directory"]),
    declare("public.to-do-item", []),
    declare("public.calendar-event", []),
    declare("public.email-message", ["public.message"], ext: ["eml"], mime: ["message/rfc822"]),
    declare("com.rsa.pkcs-12", ["public.data"], ext: ["p12", "pfx"], mime: ["application/x-pkcs12"]),
    declare("public.x509-certificate", ["public.data"], ext: ["cer", "crt"], mime: ["application/x-x509-ca-cert"]),
]

extension UTType {
    private static func system(_ identifier: String) -> UTType {
        UTType(identifier) ?? UTType(exportedAs: identifier)
    }

    // Abstract base types.
    public static let item = system("public.item")
    public static let content = system("public.content")
    public static let compositeContent = system("public.composite-content")
    public static let data = system("public.data")
    public static let resolvable = system("public.resolvable")
    public static let executable = system("public.executable")

    // The file system.
    public static let directory = system("public.directory")
    public static let folder = system("public.folder")
    public static let volume = system("public.volume")
    public static let diskImage = system("public.disk-image")
    public static let mountPoint = system("com.apple.mount-point")
    public static let symbolicLink = system("public.symlink")
    public static let aliasFile = system("com.apple.alias-file")
    public static let urlBookmarkData = system("com.apple.bookmark")
    public static let package = system("com.apple.package")
    public static let bundle = system("com.apple.bundle")
    public static let pluginBundle = system("com.apple.plugin")
    public static let spotlightImporter = system("com.apple.metadata-importer")
    public static let quickLookGenerator = system("com.apple.quicklook-generator")
    public static let xpcService = system("com.apple.xpc-service")
    public static let framework = system("com.apple.framework")
    public static let application = system("com.apple.application")
    public static let applicationBundle = system("com.apple.application-bundle")
    public static let applicationExtension = system("com.apple.application-and-system-extension")
    public static let systemPreferencesPane = system("com.apple.systempreference.prefpane")
    public static let unixExecutable = system("public.unix-executable")
    public static let exe = system("com.microsoft.windows-executable")

    // Locations.
    public static let url = system("public.url")
    public static let fileURL = system("public.file-url")
    public static let internetLocation = system("com.apple.internet-location")
    public static let bookmark = system("public.bookmark")

    // Text.
    public static let text = system("public.text")
    public static let plainText = system("public.plain-text")
    public static let utf8PlainText = system("public.utf8-plain-text")
    public static let utf16ExternalPlainText = system("public.utf16-external-plain-text")
    public static let utf16PlainText = system("public.utf16-plain-text")
    public static let delimitedText = system("public.delimited-values-text")
    public static let commaSeparatedText = system("public.comma-separated-values-text")
    public static let tabSeparatedText = system("public.tab-separated-values-text")
    public static let utf8TabSeparatedText = system("public.utf8-tab-separated-values-text")
    public static let rtf = system("public.rtf")
    public static let rtfd = system("com.apple.rtfd")
    public static let flatRTFD = system("com.apple.flat-rtfd")
    public static let html = system("public.html")
    public static let xml = system("public.xml")
    public static let yaml = system("public.yaml")
    public static let json = system("public.json")
    public static let log = system("public.log")
    public static let propertyList = system("com.apple.property-list")
    public static let xmlPropertyList = system("com.apple.xml-property-list")
    public static let binaryPropertyList = system("com.apple.binary-property-list")
    public static let webArchive = system("com.apple.webarchive")

    // Source code.
    public static let sourceCode = system("public.source-code")
    public static let assemblyLanguageSource = system("public.assembly-source")
    public static let cSource = system("public.c-source")
    public static let objectiveCSource = system("public.objective-c-source")
    public static let swiftSource = system("public.swift-source")
    public static let cPlusPlusSource = system("public.c-plus-plus-source")
    public static let objectiveCPlusPlusSource = system("public.objective-c-plus-plus-source")
    public static let cHeader = system("public.c-header")
    public static let cPlusPlusHeader = system("public.c-plus-plus-header")
    public static let script = system("public.script")
    public static let appleScript = system("com.apple.applescript.text")
    public static let osaScript = system("com.apple.applescript.script")
    public static let osaScriptBundle = system("com.apple.applescript.script-bundle")
    public static let javaScript = system("com.netscape.javascript-source")
    public static let shellScript = system("public.shell-script")
    public static let perlScript = system("public.perl-script")
    public static let pythonScript = system("public.python-script")
    public static let rubyScript = system("public.ruby-script")
    public static let phpScript = system("public.php-script")
    public static let makefile = system("public.make-source")

    // Documents.
    public static let pdf = system("com.adobe.pdf")
    public static let epub = system("org.idpf.epub-container")
    public static let spreadsheet = system("public.spreadsheet")
    public static let presentation = system("public.presentation")
    public static let database = system("public.database")
    public static let font = system("public.font")

    // Images.
    public static let image = system("public.image")
    public static let jpeg = system("public.jpeg")
    public static let png = system("public.png")
    public static let tiff = system("public.tiff")
    public static let gif = system("com.compuserve.gif")
    public static let bmp = system("com.microsoft.bmp")
    public static let ico = system("com.microsoft.ico")
    public static let icns = system("com.apple.icns")
    public static let rawImage = system("public.camera-raw-image")
    public static let svg = system("public.svg-image")
    public static let heif = system("public.heif")
    public static let heic = system("public.heic")
    public static let webP = system("org.webmproject.webp")
    public static let livePhoto = system("com.apple.live-photo")

    // 3D content.
    public static let threeDContent = system("public.3d-content")
    public static let usd = system("com.pixar.universal-scene-description")
    public static let usdz = system("com.pixar.universal-scene-description-mobile")
    public static let realityFile = system("com.apple.reality")
    public static let sceneKitScene = system("com.apple.scenekit.scene")
    public static let arReferenceObject = system("com.apple.arobject")

    // Audio and video.
    public static let audiovisualContent = system("public.audiovisual-content")
    public static let movie = system("public.movie")
    public static let video = system("public.video")
    public static let audio = system("public.audio")
    public static let quickTimeMovie = system("com.apple.quicktime-movie")
    public static let mpeg = system("public.mpeg")
    public static let mpeg2Video = system("public.mpeg-2-video")
    public static let mpeg2TransportStream = system("public.mpeg-2-transport-stream")
    public static let mp3 = system("public.mp3")
    public static let mpeg4Movie = system("public.mpeg-4")
    public static let mpeg4Audio = system("public.mpeg-4-audio")
    public static let appleProtectedMPEG4Audio = system("com.apple.protected-mpeg-4-audio")
    public static let appleProtectedMPEG4Video = system("com.apple.protected-mpeg-4-video")
    public static let avi = system("public.avi")
    public static let aiff = system("public.aiff-audio")
    public static let wav = system("com.microsoft.waveform-audio")
    public static let midi = system("public.midi-audio")
    public static let playlist = system("public.playlist")
    public static let m3uPlaylist = system("public.m3u-playlist")

    // Archives.
    public static let archive = system("public.archive")
    public static let gzip = system("org.gnu.gnu-zip-archive")
    public static let bz2 = system("public.bzip2-archive")
    public static let zip = system("public.zip-archive")
    public static let appleArchive = system("com.apple.archive")

    // Personal information and security.
    public static let message = system("public.message")
    public static let contact = system("public.contact")
    public static let vCard = system("public.vcard")
    public static let toDoItem = system("public.to-do-item")
    public static let calendarEvent = system("public.calendar-event")
    public static let emailMessage = system("public.email-message")
    public static let pkcs12 = system("com.rsa.pkcs-12")
    public static let x509Certificate = system("public.x509-certificate")
}
