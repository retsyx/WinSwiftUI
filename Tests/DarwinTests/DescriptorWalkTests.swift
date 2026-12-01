import Foundation
import WSUDarwin
import XCTest

/// Walking down a tree one directory at a time, as code that refuses links
/// does: each level made with `mkdirat` and opened with `openat` and
/// `O_NOFOLLOW` relative to the level above.
final class DescriptorWalkTests: DarwinTestCase {
    func testADirectoryMadeAtADescriptorOpensThroughItWithoutFollowing() throws {
        var descriptor = open(path(""), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(descriptor, 0, "the root opens: errno \(errno)")
        guard descriptor >= 0 else { return }
        for component in ["renders", "inner"] {
            XCTAssertEqual(mkdirat(descriptor, component, 0o700), 0, "\(component) is made: errno \(errno)")
            let next = openat(descriptor, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            let reason = errno
            close(descriptor)
            XCTAssertGreaterThanOrEqual(next, 0, "\(component) opens through its parent: errno \(reason)")
            guard next >= 0 else { return }
            descriptor = next
        }
        // A file made in the innermost level, as an atomic write does.
        let file = openat(descriptor, ".tmp", O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        XCTAssertGreaterThanOrEqual(file, 0, "a private file is made there: errno \(errno)")
        if file >= 0 {
            close(file)
            XCTAssertEqual(renameat(descriptor, ".tmp", descriptor, "screenshot.png"), 0, "and renamed: errno \(errno)")
        }
        close(descriptor)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path("renders/inner/screenshot.png")))
    }

    /// The root as LAD names it: `realpath`, then a file URL's `path`.
    func testTheWalkFromARootNamedByRealpath() throws {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        XCTAssertNotNil(realpath(path(""), &buffer), "errno \(errno)")
        let root = URL(fileURLWithPath: String(cString: buffer), isDirectory: true)
        let target = root.appendingPathComponent("renders/\(UUID().uuidString).png").standardizedFileURL
        XCTAssertTrue(target.path.hasPrefix(root.path + "/"), "\(target.path) is under \(root.path)")
        let relative = String(target.path.dropFirst(root.path.count + 1))
        let components = relative.split(separator: "/").dropLast().map(String.init)
        XCTAssertEqual(components, ["renders"], "from \(root.path) and \(target.path)")
        var descriptor = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(descriptor, 0, "\(root.path) opens: errno \(errno)")
        guard descriptor >= 0 else { return }
        for component in components {
            _ = mkdirat(descriptor, component, 0o700)
            let next = openat(descriptor, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            let reason = errno
            close(descriptor)
            XCTAssertGreaterThanOrEqual(next, 0, "\(component) opens: errno \(reason)")
            guard next >= 0 else { return }
            descriptor = next
        }
        close(descriptor)
    }

    func testADirectoryThatAlreadyExistsOpensThroughItsParent() throws {
        try FileManager.default.createDirectory(atPath: path("renders"), withIntermediateDirectories: false)
        let root = open(path(""), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(root, 0)
        guard root >= 0 else { return }
        defer { close(root) }
        XCTAssertEqual(mkdirat(root, "renders", 0o700), -1)
        XCTAssertEqual(errno, EEXIST)
        let next = openat(root, "renders", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(next, 0, "errno \(errno)")
        if next >= 0 { close(next) }
    }
}
