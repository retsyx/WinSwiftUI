import XCTest
import WSUImageIO

/// The source-level contract apps rely on: option dictionaries written as
/// literals keyed by the `kCGImage…` constants cast to CFDictionary, and
/// property dictionaries cast back to Swift dictionaries.
final class ImageIOTests: XCTestCase {
    func testOptionDictionariesCastToCFDictionary() {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        XCTAssertEqual(options.count, 1)
        XCTAssertEqual(options[kCGImageSourceShouldCache] as? Bool, false)

        let maximumDimension = 320
        let thumbnail = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumDimension
        ] as CFDictionary
        XCTAssertEqual(thumbnail.count, 4)
        XCTAssertEqual(thumbnail[kCGImageSourceThumbnailMaxPixelSize] as? Int, 320)
        XCTAssertEqual(thumbnail[kCGImageSourceCreateThumbnailWithTransform] as? Bool, true)
    }

    func testPropertyDictionariesCastToSwiftDictionaries() {
        // What CGImageSourceCopyPropertiesAtIndex must return for these casts
        // to work: NSNumber values under the property keys.
        let properties: CFDictionary = [kCGImagePropertyPixelWidth: NSNumber(value: 640),
                                        kCGImagePropertyPixelHeight: NSNumber(value: 480),
                                        kCGImagePropertyOrientation: NSNumber(value: 6)]
        let byKey = properties as? [CFString: Any]
        XCTAssertEqual((byKey?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue, 640)
        XCTAssertEqual(byKey?[kCGImagePropertyPixelHeight] as? Int, 480)
        XCTAssertEqual((byKey?[kCGImagePropertyOrientation] as? NSNumber)?.intValue, 6)

        let byString = properties as? [String: Any]
        XCTAssertEqual((byString?[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue, 640)
        XCTAssertEqual((byString?[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue,
                       Int(CGImagePropertyOrientation.right.rawValue))
    }

    func testSourcesAndDestinationsAreCreatedFromData() {
        let bytes = Data([137, 80, 78, 71, 13, 10, 26, 10])
        XCTAssertNotNil(CGImageSourceCreateWithData(bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary))
        XCTAssertNotNil(CGImageSourceCreateWithData(bytes as CFData, nil))

        let encoded = NSMutableData()
        XCTAssertNotNil(CGImageDestinationCreateWithData(encoded, "public.png" as CFString, 1, nil))
        // A destination must be asked for at least one image.
        XCTAssertNil(CGImageDestinationCreateWithData(encoded, "public.png" as CFString, 0, nil))
        XCTAssertEqual((encoded as Data).count, 0)
    }

    func testTypeIdentifiersBridgeToStrings() {
        let identifier: CFString? = "public.jpeg"
        XCTAssertEqual(identifier as String?, "public.jpeg")
        XCTAssertEqual(kCGImagePropertyPixelWidth as String, "PixelWidth")
    }
}
