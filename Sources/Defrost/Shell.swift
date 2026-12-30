import Foundation

enum Shell {
    struct Output: Sendable {
        var code: Int32
        var out: String
        var err: String
        var pid: Int32
        var timedOut: Bool
        var ok: Bool { code == 0 && !timedOut }
    }

    private static let queue = DispatchQueue(label: "defrost.shell", qos: .utility, attributes: .concurrent)

    /// Runs a program and waits for it off the main thread. It is stopped if it takes longer than `timeout`.
    static func run(_ path: String, _ args: [String], timeout: TimeInterval = 15, input: String? = nil) async -> Output {
        await withCheckedContinuation { done in
            queue.async {
                let p = Process(), out = Pipe(), err = Pipe()
                p.executableURL = URL(fileURLWithPath: path)
                p.arguments = args
                p.standardOutput = out; p.standardError = err; p.standardInput = FileHandle.nullDevice
                let into = input.map { _ in Pipe() }
                if let into { p.standardInput = into }
                do { try p.run() } catch {
                    done.resume(returning: Output(code: 127, out: "", err: error.localizedDescription, pid: 0, timedOut: false)); return
                }
                let pid = p.processIdentifier
                if let into, let input { DispatchQueue.global().async { try? into.fileHandleForWriting.write(contentsOf: Data(input.utf8)); try? into.fileHandleForWriting.close() } }
                let late = Flag()
                let timer = DispatchWorkItem { if p.isRunning { late.set(); p.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
                var errData = Data()
                let errDone = DispatchSemaphore(value: 0)
                DispatchQueue.global().async { errData = err.fileHandleForReading.readDataToEndOfFile(); errDone.signal() }
                let data = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit(); timer.cancel(); errDone.wait()
                done.resume(returning: Output(code: p.terminationStatus, out: String(decoding: data, as: UTF8.self),
                                              err: String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines),
                                              pid: pid, timedOut: late.isSet))
            }
        }
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock(); private var value = false
        func set() { lock.withLock { value = true } }
        var isSet: Bool { lock.withLock { value } }
    }
}
