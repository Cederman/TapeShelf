// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

// The test controls both halves of an open and can keep a released output
// around to replay a callback that was already in flight.
@MainActor final class CaptureFixture: CaptureBackend {
    final class Connection: CaptureConnection {
        let output: CaptureOutput
        private var reply: ((Result<any CaptureConnection,CaptureEnd>) -> Void)?
        private var pending = [(CaptureEnd) -> Void]()
        private(set) var stops = 0
        private(set) var release: CaptureEnd?
        var automaticStop = false

        init(_ output: CaptureOutput, _ reply: @escaping (Result<any CaptureConnection,CaptureEnd>) -> Void) {
            self.output = output
            self.reply = reply
        }

        func resolve(_ failure: CaptureEnd? = nil) {
            guard let reply else { preconditionFailure("An open can only resolve once.") }
            self.reply = nil
            if let failure {
                release = failure
                reply(.failure(failure))
            } else { reply(.success(self)) }
        }

        func stop(_ completion: @escaping (CaptureEnd) -> Void) {
            if let release { completion(release); return }
            if pending.isEmpty { stops += 1 }
            pending.append(completion)
            if automaticStop { finish() }
        }

        func finish(_ result: CaptureEnd = .stopped) {
            precondition(!pending.isEmpty && release == nil)
            release = result
            let callbacks = pending
            pending.removeAll()
            callbacks.forEach { $0(result) }
        }
    }

    var sources: [CaptureSource] = [.elgato]
    private(set) var opens = [Connection]()
    var latest: Connection { opens.last! }

    func discover(_ completion: @escaping ([CaptureSource]) -> Void) { completion(sources) }
    func open(_ request: CaptureRequest, output: CaptureOutput,
              completion: @escaping (Result<any CaptureConnection,CaptureEnd>) -> Void) {
        precondition(opens.last == nil || opens.last?.release != nil, "A connection still owns the input.")
        precondition(request == output.request)
        opens.append(Connection(output,completion))
    }
}
