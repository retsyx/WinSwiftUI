import Synchronization
import WSUObjectiveC
import XCTest

// Classes as `objc-lower` leaves them when they are generic, nested in a
// generic type, or private in another type: the token in the class's body
// runs the class's registrations, which name it `Self`, for each concrete
// class when its first instance is made (Sources/ObjectiveC/Lowering.swift).
// Each test uses classes or type arguments of its own, so that no other
// test's instances have registered them.

/// How many times each class's registrations ran, by the class.
private let registrationRuns = Mutex<[ObjectIdentifier: Int]>([:])
/// The classes whose registrations take a while, so that the first
/// instances other threads make arrive while they run.
private let slowRegistrations = Mutex<Set<ObjectIdentifier>>([])

/// Called by each class's registrations, before they register anything.
private func noteRegistration(_ cls: AnyClass) {
    registrationRuns.withLock { $0[ObjectIdentifier(cls), default: 0] += 1 }
    if slowRegistrations.withLock({ $0.contains(ObjectIdentifier(cls)) }) { Thread.sleep(forTimeInterval: 0.2) }
}

private func registrationCount(_ cls: AnyClass) -> Int {
    registrationRuns.withLock { $0[ObjectIdentifier(cls)] ?? 0 }
}

private struct Choice<Value: Hashable> {
    var selection: Value

    final class Coordinator { private let __objcToken: WSUObjectiveC._ObjCToken? = WSUObjectiveC._objcEnsure((), Coordinator.self, Coordinator.__objcLowered_Choice_Coordinator);
        var choice: Choice
        var chosen: [Int] = []
        init(_ choice: Choice) { self.choice = choice }
        func choose(_ segment: Int) { chosen.append(segment) }
    }
}

private class Row<Item> { private let __objcToken: WSUObjectiveC._ObjCToken? = WSUObjectiveC._objcEnsure((), Row.self, Row.__objcLowered_Row);
    var picked: [String] = []
    var title = ""
    func pick(_ sender: Any?) { picked.append("row") }
}

private final class IntRow: Row<Int> { private let __objcToken: WSUObjectiveC._ObjCToken? = WSUObjectiveC._objcEnsure(());
    override func pick(_ sender: Any?) { picked.append("int row") }
    func more() { picked.append("more") }
}

private class Wide<Item, Other>: Row<[Item]> { private let __objcToken: WSUObjectiveC._ObjCToken? = WSUObjectiveC._objcEnsure((), Wide.self, Wide.__objcLowered_Wide);
    func wider() { picked.append("wider") }
}

/// A class private in another type, and one private in a type that is
/// private in a generic one: their registrations are in their bodies, which
/// alone can name them and their private methods.
private enum Monitor {
    private final class Presenter { private let __objcToken: WSUObjectiveC._ObjCToken? = WSUObjectiveC._objcEnsure((), Presenter.self, Presenter.__objcLowered_Monitor_Presenter);
        private nonisolated static func __objcLowered_Monitor_Presenter() {
            noteRegistration(Self.self)
            WSUObjectiveC._objcRegisterMethod(Self.self, "changed:") { o, a in o.changed(a[0] as String) }
        }
        private(set) var changes: [String] = []
        private func changed(_ what: String) { changes.append(what) }
        var summary: String { changes.joined(separator: ",") }
    }

    private struct Watch<Item> {
        private final class Inner { private let __objcToken: WSUObjectiveC._ObjCToken? = WSUObjectiveC._objcEnsure((), Inner.self, Inner.__objcLowered_Monitor_Watch_Inner);
            private nonisolated static func __objcLowered_Monitor_Watch_Inner() {
                noteRegistration(Self.self)
                WSUObjectiveC._objcRegisterMethod(Self.self, "describe") { o, a in o.describe() }
            }
            private func describe() -> String { "\(Item.self)" }
        }
        static func make() -> AnyObject { Inner() }
    }

    static func makePresenter() -> (object: AnyObject, summary: () -> String) {
        let presenter = Presenter()
        return (presenter, { presenter.summary })
    }
    static func makeWatch<Item>(of: Item.Type) -> AnyObject { Watch<Item>.make() }
}

extension Choice.Coordinator {
    fileprivate nonisolated static func __objcLowered_Choice_Coordinator() {
        noteRegistration(Self.self)
        WSUObjectiveC._objcRegisterMethod(Self.self, "choose:") { o, a in o.choose(a[0] as Int) }
    }
}
extension Row {
    fileprivate nonisolated static func __objcLowered_Row() {
        noteRegistration(Self.self)
        WSUObjectiveC._objcRegisterKnownClass(Self.self)
        WSUObjectiveC._objcRegisterMethod(Self.self, "title") { o, a in o.title }
        WSUObjectiveC._objcRegisterMethod(Self.self, "setTitle:") { o, a in o.title = a[0] }
        WSUObjectiveC._objcRegisterMethod(Self.self, "pick:") { o, a in o.pick(a[0] as Any?) }
    }
}
extension IntRow {
    fileprivate nonisolated static func __objcLowered_IntRow() {
        WSUObjectiveC._objcRegisterMethod(IntRow.self, "more") { o, a in o.more() }
    }
}
extension Wide {
    fileprivate nonisolated static func __objcLowered_Wide() {
        noteRegistration(Self.self)
        WSUObjectiveC._objcRegisterMethod(Self.self, "wider") { o, a in o.wider() }
    }
}

final class GenericRegistrationTests: XCTestCase {
    // What the module's registrations do for a class that is not generic.
    override class func setUp() {
        IntRow.__objcLowered_IntRow()
    }

    func testEachConcreteClassIsRegisteredWhenItsFirstInstanceIsMade() {
        // Nothing answers for a class no instance of which was made.
        XCTAssertFalse(_objcInstancesRespond(Choice<Int8>.Coordinator.self, to: "choose:"))
        XCTAssertEqual(registrationCount(Choice<Int8>.Coordinator.self), 0)

        let bytes = Choice<Int8>.Coordinator(Choice(selection: 1))
        XCTAssertTrue(_objcResponds(bytes, to: "choose:"))
        XCTAssertTrue(_objcInstancesRespond(Choice<Int8>.Coordinator.self, to: "choose:"))
        // Another choice of arguments is another class, with nothing yet.
        XCTAssertFalse(_objcInstancesRespond(Choice<String>.Coordinator.self, to: "choose:"))
        XCTAssertEqual(registrationCount(Choice<String>.Coordinator.self), 0)

        let strings = Choice<String>.Coordinator(Choice(selection: "a"))
        XCTAssertTrue(_objcSend(bytes, "choose:", [2]).wasHandled)
        XCTAssertTrue(_objcSend(strings, "choose:", [5]).wasHandled)
        XCTAssertEqual(bytes.chosen, [2])
        XCTAssertEqual(strings.chosen, [5])

        // Later instances run nothing again.
        for value in 0..<50 { _ = Choice<Int8>.Coordinator(Choice(selection: Int8(value))) }
        _ = Choice<String>.Coordinator(Choice(selection: "b"))
        XCTAssertEqual(registrationCount(Choice<Int8>.Coordinator.self), 1)
        XCTAssertEqual(registrationCount(Choice<String>.Coordinator.self), 1)
    }

    func testASubclassIsSentWhatItsGenericSuperclassRegistered() {
        // Making the subclass's instance makes its superclass's part too.
        let row = IntRow()
        XCTAssertEqual(registrationCount(Row<Int>.self), 1)
        XCTAssertTrue(_objcSend(row, "pick:", [nil]).wasHandled)
        XCTAssertTrue(_objcSend(row, "more").wasHandled)
        XCTAssertEqual(row.picked, ["int row", "more"])
        _objcSend(row, "setTitle:", ["first"])
        XCTAssertEqual(_objcSend(row, "title").value as? String, "first")
        XCTAssertTrue(_objcInstancesRespond(IntRow.self, to: "pick:"))
        XCTAssertTrue(_objcInstancesRespond(Row<Int>.self, to: "pick:"))
        XCTAssertFalse(_objcInstancesRespond(Row<Int>.self, to: "more"))
        // The superclass with other arguments is no superclass of it.
        XCTAssertFalse(_objcInstancesRespond(Row<UInt16>.self, to: "pick:"))

        // A generic class below a generic class: each registers its own.
        XCTAssertFalse(_objcInstancesRespond(Wide<Int16, Bool>.self, to: "wider"))
        let wide = Wide<Int16, Bool>()
        XCTAssertEqual(registrationCount(Wide<Int16, Bool>.self), 1)
        XCTAssertEqual(registrationCount(Row<[Int16]>.self), 1)
        XCTAssertTrue(_objcSend(wide, "wider").wasHandled)
        XCTAssertTrue(_objcSend(wide, "pick:", [nil]).wasHandled)
        XCTAssertEqual(wide.picked, ["wider", "row"])
        XCTAssertFalse(_objcInstancesRespond(Row<[Int16]>.self, to: "wider"))
        XCTAssertFalse(_objcResponds(Wide<Int32, Bool>(), to: "missing"))
        XCTAssertEqual(registrationCount(Wide<Int16, Bool>.self), 1)
        XCTAssertEqual(registrationCount(Wide<Int32, Bool>.self), 1)
    }

    func testAClassPrivateInAnotherTypeIsRegisteredFromItsBody() {
        let first = Monitor.makePresenter()
        XCTAssertEqual(registrationCount(type(of: first.object)), 1)
        XCTAssertTrue(_objcSend(first.object, "changed:", ["moved"]).wasHandled)
        let second = Monitor.makePresenter()
        XCTAssertTrue(_objcSend(second.object, "changed:", ["saved"]).wasHandled)
        XCTAssertTrue(_objcSend(first.object, "changed:", ["closed"]).wasHandled)
        XCTAssertEqual(first.summary(), "moved,closed")
        XCTAssertEqual(second.summary(), "saved")
        XCTAssertEqual(registrationCount(type(of: first.object)), 1)

        // Private in a private type of a generic one: a class for each choice of arguments.
        let ints = Monitor.makeWatch(of: Int.self), strings = Monitor.makeWatch(of: String.self)
        XCTAssertFalse(type(of: ints) == type(of: strings))
        XCTAssertEqual(_objcSend(ints, "describe").value as? String, "Int")
        XCTAssertEqual(_objcSend(strings, "describe").value as? String, "String")
        _ = Monitor.makeWatch(of: Int.self)
        XCTAssertEqual(registrationCount(type(of: ints)), 1)
        XCTAssertEqual(registrationCount(type(of: strings)), 1)
    }

    func testFirstInstancesMadeOnSeveralThreadsAtOnce() {
        // Every thread's instance is registered by the time it is made,
        // though the first to come is still registering when the others
        // do, and the registrations ran once.
        slowRegistrations.withLock {
            $0 = [ObjectIdentifier(Choice<UInt64>.Coordinator.self), ObjectIdentifier(Wide<UInt64, UInt64>.self),
                  ObjectIdentifier(Row<[UInt64]>.self)]
        }
        let threads = 16
        let handled = Mutex(0)
        let ready = DispatchSemaphore(value: 0)
        let start = DispatchSemaphore(value: 0)
        let group = DispatchGroup()
        for thread in 0..<threads {
            group.enter()
            Thread.detachNewThread {
                ready.signal()
                start.wait()
                let coordinator = Choice<UInt64>.Coordinator(Choice(selection: UInt64(thread)))
                let wide = Wide<UInt64, UInt64>()
                if _objcSend(coordinator, "choose:", [thread]).wasHandled, coordinator.chosen == [thread],
                   _objcSend(wide, "wider").wasHandled, _objcSend(wide, "pick:", [nil]).wasHandled {
                    handled.withLock { $0 += 1 }
                }
                group.leave()
            }
        }
        for _ in 0..<threads { ready.wait() }
        for _ in 0..<threads { start.signal() }
        XCTAssertEqual(group.wait(timeout: .now() + 60), .success)
        XCTAssertEqual(handled.withLock { $0 }, threads)
        XCTAssertEqual(registrationCount(Choice<UInt64>.Coordinator.self), 1)
        XCTAssertEqual(registrationCount(Wide<UInt64, UInt64>.self), 1)
        XCTAssertEqual(registrationCount(Row<[UInt64]>.self), 1)
    }
}
