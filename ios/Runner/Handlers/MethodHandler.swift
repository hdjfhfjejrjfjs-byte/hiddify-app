import Flutter
import HiddifyCore

public class MethodHandler: NSObject, FlutterPlugin {

    public static let name = "\(Bundle.main.serviceIdentifier)/method"

    public static func register(with registrar: FlutterPluginRegistrar) {
        let channel = FlutterMethodChannel(name: Self.name, binaryMessenger: registrar.messenger())
        let instance = MethodHandler()
        registrar.addMethodCallDelegate(instance, channel: channel)
        instance.channel = channel
    }

    private var channel: FlutterMethodChannel?

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        @Sendable func mainResult(_ res: Any?) async {
            await MainActor.run {
                result(res)
            }
        }

        func replyOnMain(_ res: Any?) {
            if Thread.isMainThread {
                result(res)
            } else {
                DispatchQueue.main.async {
                    result(res)
                }
            }
        }

        switch call.method {
        case "get_grpc_server_public_key":
            // Flutter calls handlers on the main thread; a call into the core never runs there
            DispatchQueue.global(qos: .userInitiated).async {
                let key = MobileGetServerPublicKey()
                DispatchQueue.main.async {
                    result(FlutterStandardTypedData(bytes: key ?? Data()))
                }
            }
        case "setup":
            Task {
                guard
                    let args = call.arguments as? [String: Any?],
                    let baseDir = args["baseDir"] as? String,
                    let workingDir = args["workingDir"] as? String,
                    let tempDir = args["tempDir"] as? String,
                    let mode = args["mode"] as? Int,
                    let grpcPort = args["grpcPort"] as? Int
                else {
                    await mainResult(FlutterError(code: "INVALID_ARGS", message: nil, details: nil))
                    return
                }
                let debug = (args["debug"] as? NSNumber)?.boolValue ?? (args["debug"] as? Bool) ?? false
                FilePath.setDebugMode(debug)
                VPNConfig.shared.baseDir = baseDir
                VPNConfig.shared.workingDir = workingDir
                VPNConfig.shared.tempDir = tempDir
                var error: NSError?
                let opts = MobileSetupOptions()
                opts.basePath = baseDir
                opts.workingDir = workingDir
                opts.tempDir = tempDir
                opts.listen = "127.0.0.1:\(grpcPort)"
                opts.secret = ""
                opts.debug = debug
                opts.mode = mode // 1 = mTLS, 3/4 = insecure
                opts.fixAndroidStack = false
                MobileSetup(opts, nil, &error)
                SharedLogMirror.shared.syncNow()

                if let error {
                    await mainResult(FlutterError(code: String(error.code), message: error.localizedDescription, details: nil))
                    return
                }
                do {
                    try await VPNManager.shared.setup()
                    await mainResult(VPNManager.shared.statusPayload())
                } catch {
                    await mainResult(FlutterError(code: "SETUP", message: error.localizedDescription, details: nil))
                }
            }
        case "setup_vpn":
            // Reload NE preferences and publish the live tunnel status (app relaunch / resume).
            Task {
                do {
                    try await VPNManager.shared.setup()
                    await mainResult(VPNManager.shared.statusPayload())
                } catch {
                    await mainResult(FlutterError(code: "SETUP", message: error.localizedDescription, details: nil))
                }
            }
        case "start":
            Task {
                guard
                    let args = call.arguments as? [String: Any?],
                    let path = args["path"] as? String,
                    let name = args["name"] as? String,
                    let grpcPort = args["grpcPort"] as? Int
                else {
                    await mainResult(FlutterError(code: "INVALID_ARGS", message: nil, details: nil))
                    return
                }
                if let debug = (args["debug"] as? NSNumber)?.boolValue ?? (args["debug"] as? Bool) {
                    FilePath.setDebugMode(debug)
                }
                VPNConfig.shared.activeConfigPath = path
                VPNConfig.shared.activeProfileName = name
                VPNConfig.shared.grpcServiceModePort = grpcPort
                if let includeAll = (args["includeAllNetworks"] as? NSNumber)?.boolValue ?? (args["includeAllNetworks"] as? Bool) {
                    VPNConfig.shared.includeAllNetworks = includeAll
                }
                if let excludeLocal = (args["excludeLocalNetworks"] as? NSNumber)?.boolValue ?? (args["excludeLocalNetworks"] as? Bool) {
                    VPNConfig.shared.excludeLocalNetworks = excludeLocal
                }
                if let enforceRoutes = (args["enforceRoutes"] as? NSNumber)?.boolValue ?? (args["enforceRoutes"] as? Bool) {
                    VPNConfig.shared.enforceRoutes = enforceRoutes
                }

                do {
                    try await VPNManager.shared.setup()
                    try await VPNManager.shared.connect(
                        with: path,
                        grpcServiceModePort: grpcPort,
                        disableMemoryLimit: VPNConfig.shared.disableMemoryLimit
                    )
                    SharedLogMirror.shared.syncNow()
                    await mainResult(true)
                } catch {
                    SharedLogMirror.shared.syncNow()
                    await mainResult(FlutterError(code: "SETUP_CONNECTION", message: error.localizedDescription, details: nil))
                }
            }
        case "stop":
            MobileCancelStart()
            Task {
                await VPNManager.shared.disconnectAndWait()
                SharedLogMirror.shared.syncNow()
                await mainResult(true)
            }
        case "set_always_on":
            guard let on = call.arguments as? Bool else {
                replyOnMain(FlutterError(code: "INVALID_ARGS", message: nil, details: nil))
                return
            }
            Task {
                await VPNManager.shared.setAlwaysOn(on)
                await mainResult(true)
            }
        case "set_kill_switch":
            guard let args = call.arguments as? [String: Any?] else {
                replyOnMain(FlutterError(code: "INVALID_ARGS", message: nil, details: nil))
                return
            }
            if let includeAll = (args["includeAllNetworks"] as? NSNumber)?.boolValue
                ?? (args["includeAllNetworks"] as? Bool)
                ?? (args["on"] as? NSNumber)?.boolValue
                ?? (args["on"] as? Bool) {
                VPNConfig.shared.includeAllNetworks = includeAll
            }
            if let excludeLocal = (args["excludeLocalNetworks"] as? NSNumber)?.boolValue
                ?? (args["excludeLocalNetworks"] as? Bool)
                ?? (args["allowLan"] as? NSNumber)?.boolValue
                ?? (args["allowLan"] as? Bool) {
                VPNConfig.shared.excludeLocalNetworks = excludeLocal
            }
            if let enforceRoutes = (args["enforceRoutes"] as? NSNumber)?.boolValue ?? (args["enforceRoutes"] as? Bool) {
                VPNConfig.shared.enforceRoutes = enforceRoutes
            }
            Task {
                if let strictAlwaysOn = (args["strictAlwaysOn"] as? NSNumber)?.boolValue ?? (args["strictAlwaysOn"] as? Bool) {
                    await VPNManager.shared.setAlwaysOn(strictAlwaysOn)
                }
                await VPNManager.shared.syncTunnelPreferences()
                await mainResult(true)
            }
        case "reset":
            Task {
                await VPNManager.shared.reset()
                await mainResult(true)
            }
        default:
            replyOnMain(FlutterMethodNotImplemented)
        }
    }
}

