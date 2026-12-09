import NetworkExtension

class PacketTunnelProvider: ExtensionProvider {
    override func startTunnel(options: [String: NSObject]?) async throws {
        NSLog("H?C1")
        do {
            try await super.startTunnel(options: options)
        } catch {
            WidgetShared.saveServiceStatus("stopped")
            throw error
        }
        // the home screen widget follows the tunnel, also while the app does not run
        WidgetShared.saveServiceStatus("started")
    }

    override func stopTunnel(with reason: NEProviderStopReason) async {
        await super.stopTunnel(with: reason)
        WidgetShared.saveServiceStatus("stopped")
    }

    override func handleAppMessage(_ messageData: Data) async -> Data? {
        await super.handleAppMessage(messageData)
    }
}

