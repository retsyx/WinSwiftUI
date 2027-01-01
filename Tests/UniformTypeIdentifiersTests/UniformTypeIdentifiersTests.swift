import Foundation
@testable import WSUUniformTypeIdentifiers
import XCTest

final class UniformTypeIdentifiersTests: XCTestCase {
    func testLookUpByIdentifier() {
        XCTAssertEqual(UTType("public.png"), .png)
        XCTAssertEqual(UTType("PUBLIC.PNG"), .png)
        XCTAssertEqual(UTType.png.identifier, "public.png")
        XCTAssertNil(UTType("NSStringPboardType"))
        XCTAssertNil(UTType("com.example.nothing-declares-this"))
    }

    func testFilenameExtensions() {
        XCTAssertEqual(UTType(filenameExtension: "png"), .png)
        XCTAssertEqual(UTType(filenameExtension: "JPG"), .jpeg)
        XCTAssertEqual(UTType.jpeg.preferredFilenameExtension, "jpeg")
        XCTAssertEqual(UTType.png.preferredFilenameExtension, "png")
        XCTAssertEqual(UTType.png.preferredMIMEType, "image/png")
        XCTAssertEqual(UTType(mimeType: "application/json"), .json)
        XCTAssertNil(UTType.image.preferredFilenameExtension)
        XCTAssertEqual(UTType.jpeg.tags[.filenameExtension], ["jpeg", "jpg", "jpe"])
    }

    func testImagesOfKindsAnAppMayNotReadAreStillImages() throws {
        // Declared by the system on a Mac, where an app that reads some
        // images tells these apart by name (LAD refuses them as images it
        // cannot read).
        for (identifier, fileExtension) in [("com.adobe.illustrator.ai-image", "ai"), ("public.xbitmap-image", "xbm")] {
            let type = try XCTUnwrap(UTType(identifier))
            XCTAssertTrue(type.conforms(to: .image), identifier)
            XCTAssertFalse(type.conforms(to: .png))
            XCTAssertEqual(UTType(filenameExtension: fileExtension), type)
            XCTAssertEqual(type.preferredFilenameExtension, fileExtension)
            XCTAssertFalse(try XCTUnwrap(type.localizedDescription).isEmpty)
        }
        XCTAssertEqual(UTType(mimeType: "image/x-xbitmap")?.identifier, "public.xbitmap-image")
    }

    func testConformance() {
        XCTAssertTrue(UTType.png.conforms(to: .image))
        XCTAssertTrue(UTType.png.conforms(to: .data))
        XCTAssertTrue(UTType.png.conforms(to: .item))
        XCTAssertTrue(UTType.png.conforms(to: .png))
        XCTAssertFalse(UTType.png.conforms(to: .text))
        XCTAssertTrue(UTType.utf8PlainText.conforms(to: .text))
        XCTAssertTrue(UTType.json.conforms(to: .text))
        XCTAssertTrue(UTType.fileURL.conforms(to: .url))
        XCTAssertTrue(UTType.package.conforms(to: .directory))
        XCTAssertFalse(UTType.package.conforms(to: .data))
        XCTAssertTrue(UTType.image.isSupertype(of: .png))
        XCTAssertTrue(UTType.png.isSubtype(of: .image))
        XCTAssertFalse(UTType.png.isSubtype(of: .png))
        XCTAssertTrue(UTType.svg.supertypes.isSuperset(of: [.image, .xml, .text, .data, .content, .item]))
        XCTAssertEqual(UTType(filenameExtension: "svgz"), .svg)
    }

    /// An extension nothing declares gets a dynamic type, as on macOS, so that
    /// `UTType(filenameExtension: "step")` is never nil.
    func testUndeclaredExtensionGetsADynamicType() throws {
        let step = try XCTUnwrap(UTType(filenameExtension: "step"))
        XCTAssertTrue(step.isDynamic)
        XCTAssertFalse(step.isDeclared)
        XCTAssertTrue(step.identifier.hasPrefix("dyn."))
        XCTAssertEqual(step.preferredFilenameExtension, "step")
        XCTAssertTrue(step.conforms(to: .data))
        XCTAssertFalse(step.conforms(to: .image))
        XCTAssertEqual(UTType(filenameExtension: "STEP"), step)

        // The identifier alone is enough to get the type back.
        let again = try XCTUnwrap(UTType(step.identifier))
        XCTAssertEqual(again, step)
        XCTAssertEqual(again.preferredFilenameExtension, "step")

        XCTAssertNil(UTType(filenameExtension: ""))
        XCTAssertEqual(UTType(filenameExtension: "png", conformingTo: .text)?.isDynamic, true)
    }

    func testExportedTypes() {
        let type = UTType(exportedAs: "studio.example.part-nodes")
        XCTAssertEqual(type.identifier, "studio.example.part-nodes")
        XCTAssertEqual(UTType("studio.example.part-nodes"), type)
        XCTAssertFalse(type.conforms(to: .fileURL))
        XCTAssertFalse(type.isDynamic)

        let child = UTType(exportedAs: "studio.example.drawing", conformingTo: .image)
        XCTAssertTrue(child.conforms(to: .image))
        XCTAssertTrue(child.conforms(to: .data))
    }

    func testDeclarationsFromAnInfoDictionary() {
        TypeRegistry.shared.loadDeclarations(from: [
            "UTExportedTypeDeclarations": [[
                "UTTypeIdentifier": "studio.example.design",
                "UTTypeConformsTo": ["com.apple.package"],
                "UTTypeDescription": "Example design",
                "UTTypeTagSpecification": ["public.filename-extension": ["exdesign"]],
            ]],
        ])
        let design = UTType(filenameExtension: "exdesign", conformingTo: .package)
        XCTAssertEqual(design?.identifier, "studio.example.design")
        XCTAssertEqual(design?.localizedDescription, "Example design")
        XCTAssertEqual(design?.conforms(to: .directory), true)
        // The default supertype is `.data`, which a package is not.
        XCTAssertEqual(UTType(filenameExtension: "exdesign")?.isDynamic, true)
    }

    func testCodableAndDescription() throws {
        let data = try JSONEncoder().encode([UTType.png, .jpeg])
        XCTAssertEqual(String(decoding: data, as: UTF8.self), #"["public.png","public.jpeg"]"#)
        XCTAssertEqual(try JSONDecoder().decode([UTType].self, from: data), [.png, .jpeg])
        XCTAssertEqual("\(UTType.png)", "public.png")
        XCTAssertEqual(Set([UTType.png, UTType("public.png")!]).count, 1)
    }

    func testEverySystemConstantIsDeclared() {
        let constants: [UTType] = [
            .item, .content, .data, .directory, .folder, .package, .bundle, .application, .url, .fileURL, .text,
            .plainText, .utf8PlainText, .rtf, .html, .xml, .json, .sourceCode, .pythonScript, .pdf, .image, .jpeg,
            .png, .tiff, .gif, .bmp, .svg, .heic, .webP, .threeDContent, .usdz, .movie, .audio, .mp3, .archive,
            .zip, .gzip, .font, .exe, .symbolicLink, .log, .yaml, .propertyList,
        ]
        for type in constants {
            XCTAssertTrue(type.isDeclared, "\(type.identifier) is not in the table")
        }
    }
}
