import NetworkExtension

class PacketTunnelProvider: ExtensionProvider {
    override func startTunnel(options: [String: NSObject]?) async throws {
        NSLog("H?C1")
        try await super.startTunnel(options: options)
    }

    override func handleAppMessage(_ messageData: Data) async -> Data? {
        await super.handleAppMessage(messageData)
    }
}

