import Foundation
import Combine
import NetworkExtension

enum VPNManagerAlertType: String {
    case RequestVPNPermission
    case RequestNotificationPermission
    case EmptyConfiguration
    case StartCommandServer
    case CreateService
    case StartService
}

struct VPNManagerAlert {
    let alert: VPNManagerAlertType?
    let message: String?
}

class VPNManager: ObservableObject {
    private var cancelBag: Set<AnyCancellable> = []

    private var observer: NSObjectProtocol?
    private var manager = NEVPNManager.shared()
    private var loaded: Bool = false

    static let shared: VPNManager = VPNManager()

    @Published private(set) var state: NEVPNStatus = .invalid
    @Published private(set) var alert: VPNManagerAlert = .init(alert: nil, message: nil)

    init() {
        observer = NotificationCenter.default.addObserver(
            forName: .NEVPNStatusDidChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self else { return }
            guard let connection = notification.object as? NEVPNConnection else { return }
            // Ignore other apps' VPN sessions; only mirror our loaded manager.
            guard connection === self.manager.connection else { return }
            self.state = connection.status
        }
    }

    deinit {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func clearAlert() {
        if Thread.isMainThread {
            alert = .init(alert: nil, message: nil)
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.alert = .init(alert: nil, message: nil)
            }
        }
    }

    func setup() async throws {
        do {
            try await loadVPNPreference()
            loaded = true
        } catch {
            loaded = false
            throw error
        }
    }

    private func loadVPNPreference() async throws {
        let managers = try await NETunnelProviderManager.loadAllFromPreferences()
        if let manager = managers.first {
            await MainActor.run {
                self.manager = manager
                // After relaunch NEVPNStatusDidChange may not fire; read the live tunnel status.
                self.state = manager.connection.status
            }
            return
        }
        let newManager = NETunnelProviderManager()
        let proto = NETunnelProviderProtocol()
        proto.providerBundleIdentifier = Bundle.main.baseBundleIdentifier + ".HiddifyPacketTunnel"
        proto.serverAddress = "localhost"
        newManager.protocolConfiguration = proto
        newManager.localizedDescription = "Hiddify"
        try await newManager.saveToPreferences()
        try await newManager.loadFromPreferences()
        await MainActor.run {
            self.manager = newManager
            self.state = newManager.connection.status
        }
    }

    private func enableVPNManager() async throws {
        manager.isEnabled = true
        if let proto = manager.protocolConfiguration as? NETunnelProviderProtocol {
            let includeAll = VPNConfig.shared.includeAllNetworks
            proto.includeAllNetworks = includeAll
            if includeAll {
                proto.excludeLocalNetworks = VPNConfig.shared.excludeLocalNetworks
                if #available(iOS 14.2, *) {
                    proto.enforceRoutes = VPNConfig.shared.enforceRoutes
                }
            } else {
                proto.excludeLocalNetworks = false
                if #available(iOS 14.2, *) {
                    proto.enforceRoutes = false
                }
            }
        }
        applyOnDemand(VPNConfig.shared.alwaysOn)

        do {
            try await manager.saveToPreferences()
            try await manager.loadFromPreferences()
        } catch {
            print(error.localizedDescription)
        }
        applyOnDemand(VPNConfig.shared.alwaysOn)
        try await manager.saveToPreferences()
        try await manager.loadFromPreferences()
    }
    func syncTunnelPreferences() async {
        guard loaded else { return }
        var changed = false
        if let proto = manager.protocolConfiguration as? NETunnelProviderProtocol {
            let includeAll = VPNConfig.shared.includeAllNetworks
            let excludeLocal = includeAll ? VPNConfig.shared.excludeLocalNetworks : false
            let enforce = includeAll ? VPNConfig.shared.enforceRoutes : false
            if proto.includeAllNetworks != includeAll {
                proto.includeAllNetworks = includeAll
                changed = true
            }
            if proto.excludeLocalNetworks != excludeLocal {
                proto.excludeLocalNetworks = excludeLocal
                changed = true
            }
            if #available(iOS 14.2, *), proto.enforceRoutes != enforce {
                proto.enforceRoutes = enforce
                changed = true
            }
        }
        if !VPNConfig.shared.alwaysOn && manager.isOnDemandEnabled {
            applyOnDemand(false)
            changed = true
        }
        guard changed else { return }
        do {
            try await manager.saveToPreferences()
            try await manager.loadFromPreferences()
        } catch {
            NSLog("hiddify: failed to persist tunnel preferences: \(error.localizedDescription)")
        }
    }

    /// Always-on is iOS On-Demand with a rule that connects on any network. It is turned on
    /// only by connect, and disconnect() turns it off, so the system never brings the tunnel
    /// back after the user stopped it.
    private func applyOnDemand(_ on: Bool) {
        if on {
            let rule = NEOnDemandRuleConnect()
            rule.interfaceTypeMatch = .any
            rule.probeURL = URL(string: "http://captive.apple.com")
            manager.onDemandRules = [rule]
        } else {
            manager.onDemandRules = []
        }
        manager.isOnDemandEnabled = on
    }

    func setAlwaysOn(_ on: Bool) async {
        VPNConfig.shared.alwaysOn = on
        guard loaded, manager.isOnDemandEnabled != on else { return }
        // Turning it on while disconnected waits for the next connect: On-Demand would
        // start the tunnel right away, without the user asking to connect.
        if on && state != .connected && state != .connecting && state != .reasserting { return }
        applyOnDemand(on)
        do {
            try await manager.saveToPreferences()
        } catch {
            NSLog("hiddify: failed to save Always-On VPN preference: \(error.localizedDescription)")
        }
    }

    var isAnyVPNConnected: Bool {
        guard let cfDict = CFNetworkCopySystemProxySettings() else { return false }
        let nsDict = cfDict.takeRetainedValue() as NSDictionary
        guard let keys = nsDict["__SCOPED__"] as? NSDictionary else {
            return false
        }
        for case let key as String in keys.allKeys {
            if key == "tap" || key == "tun" || key == "ppp" || key == "ipsec" || key == "ipsec0" || key.hasPrefix("utun") {
                return true
            }
        }
        return false
    }

    func reset() async {
        await MainActor.run {
            self.loaded = false
        }
        let currentStatus = await MainActor.run { self.manager.connection.status }
        if currentStatus != .disconnected && currentStatus != .invalid {
            await disconnectAndWait(timeoutSeconds: 6.0)
        }
        await MainActor.run {
            self.manager = .shared()
        }
        do {
            let managers = try await NETunnelProviderManager.loadAllFromPreferences()
            for item in managers {
                try await item.removeFromPreferences()
            }
            try await loadVPNPreference()
            await MainActor.run {
                self.loaded = true
            }
        } catch {
            NSLog("hiddify: failed to reset VPN preferences: \(error.localizedDescription)")
        }
    }

    func connect(with config: String, grpcServiceModePort: Int, disableMemoryLimit: Bool = false) async throws {
        try await enableVPNManager()
        let options: [String: NSObject] = [
            "Config": config as NSString,
            "GrpcServiceModePort": NSNumber(value: grpcServiceModePort),
            "DisableMemoryLimit": (disableMemoryLimit ? "YES" : "NO") as NSString,
            "includeAllNetworks": NSNumber(value: VPNConfig.shared.includeAllNetworks),
        ]
        try manager.connection.startVPNTunnel(options: options)
    }

    private func disableOnDemandAndStop() async {
        let hadOnDemand = await MainActor.run { () -> Bool in
            if self.manager.isOnDemandEnabled {
                self.manager.isOnDemandEnabled = false
                self.manager.onDemandRules = []
                return true
            }
            return false
        }
        if hadOnDemand {
            do {
                try await manager.saveToPreferences()
                try await manager.loadFromPreferences()
            } catch {
                NSLog("hiddify: failed to disable On-Demand on disconnect: \(error.localizedDescription)")
            }
        }
        await MainActor.run {
            self.manager.connection.stopVPNTunnel()
        }
    }

    func disconnect() {
        Task {
            await self.disableOnDemandAndStop()
        }
    }

    func disconnectAndWait(timeoutSeconds: Double = 6.0) async {
        await disableOnDemandAndStop()
        let maxIterations = Int((timeoutSeconds / 0.05).rounded())
        for _ in 0..<maxIterations {
            let current = await MainActor.run { self.manager.connection.status }
            if current == .disconnected || current == .invalid {
                break
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    /// Status map matching StatusEventHandler / Dart `CoreStatus.fromEvent`.
    func statusPayload() -> [String: String] {
        switch state {
        case .reasserting, .connecting:
            return ["status": "Starting"]
        case .connected:
            return ["status": "Started"]
        case .disconnecting:
            return ["status": "Stopping"]
        case .disconnected, .invalid:
            return ["status": "Stopped"]
        @unknown default:
            return ["status": "Stopped"]
        }
    }
}

