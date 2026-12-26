import Foundation

/// This program started again, as the headless platform recorded it.
public struct HeadlessInstance: Equatable, Sendable {
    public var arguments: [String]
    public var environment: [String: String]
}

extension HeadlessPlatform {
    /// One of `programs`, or this process itself.
    public func program(withProcessIdentifier identifier: Int32) -> PlatformProgram? {
        if let program = programs.first(where: { $0.processIdentifier == identifier }) { return program }
        let process = ProcessInfo.processInfo
        guard identifier == process.processIdentifier, let path = Bundle.main.executablePath else { return nil }
        return PlatformProgram(processIdentifier: identifier, name: process.processName, executablePath: path, launchDate: startDate)
    }

    public func isProgramActive(_ identifier: Int32) -> Bool {
        if identifier == ProcessInfo.processInfo.processIdentifier { return isApplicationActive }
        return !isApplicationActive && activeProgram == identifier
    }

    /// Moves activation to one of `programs`, if this app is active: only
    /// then may it.
    public func activateProgram(_ identifier: Int32) -> Bool {
        guard isApplicationActive, programs.contains(where: { $0.processIdentifier == identifier }) else { return false }
        activeProgram = identifier
        userSwitchesToAnotherApplication()
        return true
    }

    public func allowActivation(ofProgram identifier: Int32) {
        programsAllowedToActivate.append(identifier)
    }

    /// The app becomes active, if `activatesWithoutWindow`.
    public func activateWithoutWindow() {
        guard activatesWithoutWindow, !isApplicationActive else { return }
        isActiveWithoutWindow = true
        delegate?.applicationDidChangeActive(true)
    }

    /// Records the request; nothing is started.
    public func startAnotherInstance(arguments: [String], environment: [String: String]) -> PlatformLaunch? {
        instances.append(HeadlessInstance(arguments: arguments, environment: environment))
        return opensSucceed ? PlatformLaunch(processIdentifier: nil) : nil
    }
}
