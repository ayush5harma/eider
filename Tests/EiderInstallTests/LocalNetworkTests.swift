import Foundation
import Network
import XCTest
@testable import EiderInstall

final class LocalNetworkTests: XCTestCase {
    private typealias Address = LocalNetwork.InterfaceAddress

    private let loopback = Address(interface: "lo0", bytes: [127, 0, 0, 1], isLoopback: true)

    private func candidates(_ addresses: [Address]) -> [String] {
        LocalNetwork.installAddresses(from: addresses).map(\.description)
    }

    func testWiFiThenTheHotspotThenLoopback() {
        let wifi = Address(interface: "en0", bytes: [192, 168, 1, 40])
        let hotspot = Address(interface: "bridge100", bytes: [172, 20, 10, 1])
        let vpn = Address(interface: "utun2", bytes: [100, 71, 46, 91])

        XCTAssertEqual(candidates([loopback, vpn, hotspot, wifi]), ["192.168.1.40", "172.20.10.1", "127.0.0.1"])
        XCTAssertEqual(candidates([loopback, vpn, hotspot]), ["172.20.10.1", "127.0.0.1"])
        XCTAssertEqual(candidates([Address(interface: "en0", bytes: [10, 1, 2, 3])]), ["10.1.2.3", "127.0.0.1"])
    }

    /// The owner's iPhone on mobile data, as its log listed it on 2026-12-29: no Wi-Fi address,
    /// and one private address, on a loopback VPN's tunnel that never completes a connection
    /// from the phone to itself.
    func testAPhoneOnMobileDataWithAVPNServesFromLoopback() {
        let addresses = [
            loopback,
            Address(interface: "pdp_ip0", bytes: [192, 0, 0, 2]),
            Address(interface: "utun0", bytes: [192, 0, 0, 6]),
            Address(interface: "en2", bytes: [169, 254, 212, 166]),
            Address(interface: "utun11", bytes: [192, 0, 0, 6]),
            Address(interface: "utun8", bytes: [10, 7, 1, 1]),
        ]
        XCTAssertEqual(LocalNetwork.installAddresses(from: addresses),
                       [DeviceAddress(interface: "lo0", bytes: [127, 0, 0, 1])])
    }

    /// Only an interface that is up, on the local network and private; never a tunnel, and never
    /// the carrier's address, which is often in 10/8 too.
    func testNoTunnelCellularOrDownInterfaceIsACandidate() {
        let cellular = Address(interface: "pdp_ip0", bytes: [10, 36, 10, 2])
        let tunnel = Address(interface: "utun3", bytes: [100, 71, 46, 91])
        let ipsec = Address(interface: "ipsec0", bytes: [10, 8, 0, 2])
        let linkLocal = Address(interface: "en9", bytes: [169, 254, 98, 80])
        let wifiDown = Address(interface: "en0", bytes: [192, 168, 1, 40], isUp: false)
        let ipv6 = Address(interface: "en0", bytes: [0xFD] + [UInt8](repeating: 1, count: 15))
        XCTAssertEqual(candidates([cellular, tunnel, ipsec, linkLocal, wifiDown, ipv6]), ["127.0.0.1"])
        XCTAssertEqual(candidates([]), ["127.0.0.1"])
    }

    // MARK: Which candidate serves

    private let wifi = DeviceAddress(interface: "en0", bytes: [192, 168, 1, 40])
    private let hotspot = DeviceAddress(interface: "bridge100", bytes: [172, 20, 10, 1])
    private let local = DeviceAddress(interface: "lo0", bytes: [127, 0, 0, 1])

    private func choose(_ results: [(DeviceAddress, LocalRootAuthority.ProbeResult)]) async
        -> LocalRootAuthority.ServingChoice {
        await LocalRootAuthority.choose(from: results.map(\.0)) { address in
            results.first { $0.0 == address }!.1
        }
    }

    func testTheFirstAddressThatAnswersServes() async {
        let first = await choose([(wifi, .ok), (local, .ok)])
        XCTAssertEqual(first, .serve(wifi, trusted: true))
        let timedOut = await choose([(wifi, .unreachable), (local, .ok)])
        XCTAssertEqual(timedOut, .serve(local, trusted: true))
        // Local Network off does not stop an install that can go through loopback.
        let denied = await choose([(wifi, .localNetworkDenied), (hotspot, .localNetworkDenied), (local, .ok)])
        XCTAssertEqual(denied, .serve(local, trusted: true))
    }

    func testAnUntrustedAnswerIsUsedOnlyWhenNoneIsTrusted() async {
        let later = await choose([(wifi, .untrusted), (local, .ok)])
        XCTAssertEqual(later, .serve(local, trusted: true))
        let none = await choose([(wifi, .untrusted), (local, .untrusted)])
        XCTAssertEqual(none, .serve(wifi, trusted: false))
    }

    func testLocalNetworkIsBlamedOnlyForADeniedLANAddress() async {
        let denied = await choose([(wifi, .localNetworkDenied), (local, .unreachable)])
        XCTAssertEqual(denied, .localNetworkDenied)
        let timedOut = await choose([(wifi, .unreachable), (local, .unreachable)])
        XCTAssertEqual(timedOut, .noAnswer)
        let empty = await choose([])
        XCTAssertEqual(empty, .noAnswer)
    }

    /// URLSession reports a connection iOS refused for want of Local Network permission as "not
    /// connected to the internet"; a timeout is not that, and loopback needs no permission.
    func testOnlyARefusedLANConnectionReadsAsLocalNetworkDenied() {
        func classify(_ code: URLError.Code, _ address: DeviceAddress) -> LocalRootAuthority.ProbeResult {
            LocalRootAuthority.classify(URLError(code), at: address)
        }
        XCTAssertEqual(classify(.notConnectedToInternet, wifi), .localNetworkDenied)
        XCTAssertEqual(classify(.notConnectedToInternet, local), .unreachable)
        XCTAssertEqual(classify(.timedOut, wifi), .unreachable)
        XCTAssertEqual(classify(.cannotConnectToHost, wifi), .unreachable)
        XCTAssertEqual(classify(.serverCertificateUntrusted, wifi), .untrusted)
        XCTAssertEqual(classify(.secureConnectionFailed, local), .untrusted)
    }

    func testPrivateRanges() {
        for private_ in [[10, 0, 0, 1], [172, 16, 0, 1], [172, 31, 255, 254], [192, 168, 0, 1], [100, 64, 0, 1],
                         [100, 127, 255, 254], [172, 20, 10, 2]] as [[UInt8]] {
            XCTAssertTrue(LocalNetwork.isPrivate(private_), "\(private_)")
        }
        for other in [[172, 32, 0, 1], [172, 15, 255, 255], [100, 128, 0, 1], [100, 63, 0, 1], [8, 8, 8, 8],
                      [127, 0, 0, 1], [169, 254, 1, 1], [192, 169, 0, 1]] as [[UInt8]] {
            XCTAssertFalse(LocalNetwork.isPrivate(other), "\(other)")
        }
    }

    func testConstraintBytesAreNetworkThenMask() {
        XCTAssertEqual(LocalNetwork.constraintBytes(network: [127, 0, 0, 1], prefix: 32),
                       [127, 0, 0, 1, 255, 255, 255, 255])
        XCTAssertEqual(LocalNetwork.constraintBytes(network: [172, 16, 0, 0], prefix: 12),
                       [172, 16, 0, 0, 255, 240, 0, 0])
        XCTAssertEqual(LocalNetwork.constraintBytes(network: [100, 64, 0, 0], prefix: 10),
                       [100, 64, 0, 0, 255, 192, 0, 0])
    }

    /// The accept predicate: only loopback and the device's own addresses get an answer.
    func testOnlyTheDevicesOwnAddressesAreAccepted() {
        let own = [loopback, Address(interface: "en0", bytes: [192, 168, 1, 40])]
        func accepted(_ host: String) -> Bool {
            LocalHTTPServer.isFromThisDevice(.hostPort(host: NWEndpoint.Host(host), port: 443), ownAddresses: own)
        }
        XCTAssertTrue(accepted("127.0.0.1"))
        XCTAssertTrue(accepted("127.0.0.2"))
        XCTAssertTrue(accepted("::1"))
        XCTAssertTrue(accepted("192.168.1.40"))
        XCTAssertTrue(accepted("::ffff:192.168.1.40"))
        // Another machine on the same Wi-Fi.
        XCTAssertFalse(accepted("192.168.1.41"))
        XCTAssertFalse(accepted("::ffff:192.168.1.41"))
        XCTAssertFalse(accepted("8.8.8.8"))
        XCTAssertFalse(accepted("fe80::1"))
        XCTAssertFalse(LocalHTTPServer.isFromThisDevice(.service(name: "a", type: "_http._tcp", domain: "local.",
                                                                 interface: nil), ownAddresses: own))
    }

    func testThisMacsAddressesIncludeLoopbackAndItsInstallAddress() throws {
        let all = LocalNetwork.interfaceAddresses()
        XCTAssertTrue(all.contains { $0.bytes == [127, 0, 0, 1] && $0.isLoopback })
        let address = try macInstallAddress()
        XCTAssertTrue(all.contains { $0.bytes == address.bytes && $0.interface == address.interface })
        XCTAssertEqual(LocalNetwork.installAddresses().last?.description, "127.0.0.1")
        XCTAssertTrue(LocalNetwork.isOwnAddress(address.bytes, ownAddresses: all))
    }
}
