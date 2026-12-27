import Dispatch
import Foundation
import Synchronization
#if canImport(Glibc)
import Glibc
#endif

struct Maintenance: Sendable {
    let path: String

    init(path: String) throws {
        self.path = path
        for file in [path, path + ".waiting"] {
            let descriptor = open(file, O_RDONLY | O_CLOEXEC | O_CREAT | O_NOFOLLOW, 0o600)
            guard descriptor >= 0 else { throw ConfigurationError("Cannot create the gateway admission files.") }
            close(descriptor)
        }
    }

    var waiting: Bool {
        get throws { try Self.read(path + ".waiting") == nil }
    }

    func admit() throws -> FileHandle? {
        try Self.read(path)
    }

    private static func read(_ path: String) throws -> FileHandle? {
        let descriptor = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else { throw ConfigurationError("Cannot open a gateway admission file.") }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        if flock(descriptor, LOCK_SH | LOCK_NB) == 0 { return file }
        guard errno == EWOULDBLOCK else { throw ConfigurationError("Cannot lock a gateway admission file.") }
        return nil
    }
}

final class Shutdown: Sendable {
    static let drainLimit = Duration.seconds(5)

    let maintenance: Maintenance?

    init(maintenance: Maintenance? = nil) {
        self.maintenance = maintenance
    }

    private enum Phase: UInt8, AtomicRepresentable { case running, draining, closing }
    private let phase = Atomic(Phase.running)

    var isRequested: Bool { phase.load(ordering: .acquiring) != .running }
    var isClosing: Bool { phase.load(ordering: .acquiring) == .closing }

    func request() {
        if phase.compareExchange(expected: .running, desired: .draining, ordering: .acquiringAndReleasing).exchanged {
            log("Draining: finishing pushes in flight before closing the listener")
        }
    }

    func startClosing() {
        phase.store(.closing, ordering: .releasing)
    }

    func onSignals(_ numbers: [Int32]) -> [any DispatchSourceSignal] {
        numbers.map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number)
            source.setEventHandler { [self] in request() }
            source.resume()
            return source
        }
    }
}
