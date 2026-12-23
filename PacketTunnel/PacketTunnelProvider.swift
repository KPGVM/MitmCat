import NetworkExtension
import os

final class PacketTunnelProvider: NEPacketTunnelProvider {
    private static let proxyPort: UInt16 = 11451
    private static let ifaceIP = "10.7.1.1"
    private static let peerIP = "10.7.0.1"
    private static let subnetMask = "255.255.255.255"
    // Must match BodyStorage in the app target.
    private static let appGroupID = "group.sb.moe.mitmcat"
    private static let bodyDirectoryName = "bodies"

    private let logger = Logger(subsystem: "sb.moe.mitmcat.tunnel", category: "PacketTunnel")
    private var proxyRunning = false

    override func startTunnel(
        options: [String: NSObject]?,
        completionHandler: @escaping (Error?) -> Void
    ) {
        let ipv4 = NEIPv4Settings(
            addresses: [Self.ifaceIP],
            subnetMasks: [Self.subnetMask]
        )
        ipv4.includedRoutes = [
            NEIPv4Route(destinationAddress: Self.peerIP, subnetMask: Self.subnetMask)
        ]
        ipv4.excludedRoutes = [.default()]

        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: Self.peerIP)
        settings.mtu = 1500
        settings.ipv4Settings = ipv4

        let proxy = NEProxySettings()
        proxy.httpEnabled = true
        proxy.httpServer = NEProxyServer(address: "127.0.0.1", port: Int(Self.proxyPort))
        proxy.httpsEnabled = true
        proxy.httpsServer = NEProxyServer(address: "127.0.0.1", port: Int(Self.proxyPort))
        proxy.excludeSimpleHostnames = false
        proxy.exceptionList = ["127.0.0.1", "localhost"]
        // Empty string matches all domains globally even when the default IPv4 route is excluded.
        proxy.matchDomains = [""]
        settings.proxySettings = proxy

        // Without the App Group entitlement (sideload builds) only previews are kept.
        if let container = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: Self.appGroupID
        ) {
            let bodyPath = container.appendingPathComponent(Self.bodyDirectoryName, isDirectory: true).path
            let stored = bodyPath.withCString { mitmcat_set_body_dir($0) }
            logger.log("Body storage result: \(stored, privacy: .public)")
        } else {
            logger.log("App Group unavailable, storing body previews only")
        }

        let logPath = (NSTemporaryDirectory() as NSString)
            .appendingPathComponent("mitmcat-go.log")
        let result = logPath.withCString { path in
            mitmcat_start(Int32(Self.proxyPort), path)
        }
        guard result == 0 else {
            logger.error("mitmcat_start failed: \(result, privacy: .public)")
            completionHandler(TunnelError.proxyStartFailed)
            return
        }
        proxyRunning = true

        logger.log("Applying tunnel settings, proxy=127.0.0.1:\(Self.proxyPort, privacy: .public)")
        setTunnelNetworkSettings(settings) { [weak self] error in
            guard let self else { return }
            if let error {
                self.logger.error("setTunnelNetworkSettings failed: \(error.localizedDescription, privacy: .public)")
                if self.proxyRunning {
                    mitmcat_stop()
                    self.proxyRunning = false
                }
                completionHandler(error)
                return
            }
            self.reflectPackets()
            self.logger.log("Proxy started on 127.0.0.1:\(Self.proxyPort, privacy: .public)")
            completionHandler(nil)
        }
    }

    override func stopTunnel(
        with reason: NEProviderStopReason,
        completionHandler: @escaping () -> Void
    ) {
        logger.log("Stopping tunnel: \(reason.rawValue)")
        if proxyRunning {
            mitmcat_stop()
            proxyRunning = false
        }
        completionHandler()
    }

    override func handleAppMessage(_ messageData: Data, completionHandler: ((Data?) -> Void)?) {
        let command = String(decoding: messageData, as: UTF8.self)
        if command.hasPrefix("__captures_since__:") {
            let suffix = command.dropFirst("__captures_since__:".count)
            let afterID = Int64(suffix) ?? 0
            completionHandler?(takeCString(mitmcat_captures_since_json(afterID)))
            return
        }
        switch command {
        case "__captures__":
            completionHandler?(takeCString(mitmcat_captures_json()))
        case "__clear_captures__":
            mitmcat_clear_captures()
            completionHandler?(Data("ok".utf8))
        case "__log__":
            completionHandler?(takeCString(mitmcat_log_tail()))
        case "__clear_log__":
            mitmcat_clear_log()
            completionHandler?(Data("ok".utf8))
        default:
            completionHandler?(nil)
        }
    }

    private func takeCString(_ pointer: UnsafeMutablePointer<CChar>?) -> Data? {
        guard let pointer else { return nil }
        defer { mitmcat_free_string(pointer) }
        return Data(String(cString: pointer).utf8)
    }

    /// Loopback tunnel: swap IPv4 source/destination and write the packet back.
    /// This keeps the local proxy reachable from inside the device without
    /// routing normal traffic through the tunnel.
    private func reflectPackets() {
        packetFlow.readPackets { [weak self] packets, protocols in
            guard let self else { return }
            var reflected = packets
            for index in reflected.indices
            where protocols[index].int32Value == AF_INET && reflected[index].count >= 20 {
                reflected[index].withUnsafeMutableBytes { raw in
                    guard let words = raw.baseAddress?.assumingMemoryBound(to: UInt32.self) else {
                        return
                    }
                    let source = words[3]
                    words[3] = words[4]
                    words[4] = source
                }
            }
            self.packetFlow.writePackets(reflected, withProtocols: protocols)
            self.reflectPackets()
        }
    }
}

private enum TunnelError: Error {
    case proxyStartFailed
}
