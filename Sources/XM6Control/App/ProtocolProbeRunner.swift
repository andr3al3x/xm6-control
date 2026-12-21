import Foundation
import XM6AppCore

/// CLI shell of `ProtocolProbe`, invoked via `XM6Control --probe`
/// (reuses `XM6Control.app`'s signed bundle and Bluetooth permission).
@MainActor
enum ProtocolProbeRunner {
    static func runAndExit() async -> Never {
        setbuf(stdout, nil)
        let outputPath: String? = {
            let args = CommandLine.arguments
            if let idx = args.firstIndex(of: "--output"), idx + 1 < args.count {
                return args[idx + 1]
            }
            return nil
        }()

        var lines: [String] = []
        let probe = ProtocolProbe(transport: IOBluetoothRFCOMMTransport()) { message in
            print(message)
            lines.append(message)
        }
        let succeeded = await probe.run()

        if let outputPath {
            try? lines.joined(separator: "\n").appending("\n").write(toFile: outputPath, atomically: true, encoding: .utf8)
        }
        exit(succeeded ? 0 : 1)
    }
}
