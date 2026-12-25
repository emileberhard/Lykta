import Dispatch
import Foundation
import Synchronization

final class Shutdown: Sendable {
    static let drainLimit = Duration.seconds(5)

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
