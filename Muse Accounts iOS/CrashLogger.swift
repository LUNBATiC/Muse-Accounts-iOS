import SwiftUI
import UIKit

private var crashLogPath = [CChar](repeating: 0, count: 1024)

private func handleUncaughtException(_ exception: NSException) {
    let text = "Exception: \(exception.name.rawValue)\n\(exception.reason ?? "")\n"
        + exception.callStackSymbols.joined(separator: "\n")
        + "\n"
    if let data = text.data(using: .utf8) {
        try? data.write(to: CrashLogger.logURL, options: .atomic)
    }
}

private func handleCrashSignal(_ signalNumber: Int32) {
    crashLogPath.withUnsafeBufferPointer { buffer in
        guard let base = buffer.baseAddress else { return }
        let fd = open(base, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        guard fd >= 0 else { return }
        let header = "Signal: \(signalNumber)\n"
        _ = header.withCString { write(fd, $0, strlen($0)) }
        var frames = [UnsafeMutableRawPointer?](repeating: nil, count: 64)
        let count = frames.withUnsafeMutableBufferPointer { pointer in
            backtrace(pointer.baseAddress, Int32(pointer.count))
        }
        frames.withUnsafeBufferPointer { pointer in
            if let base = pointer.baseAddress {
                backtrace_symbols_fd(base, count, fd)
            }
        }
        close(fd)
    }
    signal(signalNumber, SIG_DFL)
    raise(signalNumber)
}

/// Records why the app last stopped, so the next launch can show it on screen
/// instead of leaving a silent crash. Normal launches are untouched.
enum CrashLogger {
    static var logURL: URL {
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return directory.appendingPathComponent("muse-last-crash.txt")
    }

    static func previousLog() -> String? {
        guard let data = try? Data(contentsOf: logURL),
              let text = String(data: data, encoding: .utf8),
              !text.isEmpty else {
            return nil
        }
        return text
    }

    static func clear() {
        try? FileManager.default.removeItem(at: logURL)
    }

    static func install() {
        let bytes = Array(logURL.path.utf8CString)
        crashLogPath.withUnsafeMutableBufferPointer { destination in
            let count = min(bytes.count, destination.count - 1)
            for index in 0..<count {
                destination[index] = bytes[index]
            }
            destination[count] = 0
        }

        NSSetUncaughtExceptionHandler(handleUncaughtException)

        for sig in [SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGFPE] {
            signal(sig, handleCrashSignal)
        }
    }
}

/// Shown on the first launch after a crash: a plain, minimal screen with the
/// recorded reason and a button that clears it and opens the app again.
struct CrashLogView: View {
    let log: String
    let onContinue: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(log)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
            .background(Color(red: 0.045, green: 0.045, blue: 0.055))
            .navigationTitle("上次闪退记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("继续进入") {
                        onContinue()
                    }
                }
            }
        }
    }
}
