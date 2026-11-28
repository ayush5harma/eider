import EiderPairing
import Foundation

/// The pairing service the app uses: `PairingInstaller` from EiderPairing, reached through
/// LocalDevVPN's loopback address. 10.7.0.1 is the "Device IP" LocalDevVPN 1.3.0 showed on the
/// owner's iPhone (2026-11-28); 49152 is the RemotePairing port that installed the probe from the
/// Mac over Wi-Fi the same day.
struct AppPairing: PairingService {
    static let host = "10.7.0.1"
    static let port: UInt16 = 49152

    func validate(pairingFile: Data) throws -> String {
        try RemotePairingFile(data: pairingFile).hostIdentifier
    }

    func check(pairingFile: Data) async -> PairingReadiness {
        let file: RemotePairingFile
        do {
            file = try RemotePairingFile(data: pairingFile)
        } catch {
            return .refused(error.localizedDescription)
        }
        switch await PairingInstaller(pairingFile: file, host: Self.host, port: Self.port).check() {
        case .ready: return .ready
        case .unreachable(let reason): return .vpnOff(reason)
        case .refused(let reason): return .refused(reason)
        }
    }

    func install(ipaAt: URL, bundleIdentifier: String, pairingFile: Data,
                 progress: @escaping @Sendable (PairingStage) -> Void) async throws {
        let installer = PairingInstaller(pairingFile: try RemotePairingFile(data: pairingFile),
                                         host: Self.host, port: Self.port)
        try await installer.install(ipa: ipaAt, bundleID: bundleIdentifier) { step in
            progress(Self.stage(step))
        }
    }

    private static func stage(_ step: PairingInstallProgress) -> PairingStage {
        switch step {
        case .connecting: return .connecting
        case .uploading(let sent, let total): return .uploading(sent: sent, total: total)
        case .installing(let percent): return .installing(percent: percent)
        case .finished: return .finished
        }
    }
}
