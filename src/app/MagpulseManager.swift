import Foundation
import Combine
import SwiftUI
import AppKit
import Darwin
import IOKit.ps

public class MagpulseManager: ObservableObject {
    public static let shared = MagpulseManager()

    // Configuration Paths
    public let confPath = "/tmp/magpulse.conf"
    public let activeFlagPath = "/tmp/magpulse.active"
    public let cursorFlagPath = "/tmp/cursor-led.active"
    public let agyFlagPath = "/tmp/agy-led.active"
    public let helperPath = "/usr/local/bin/magpulse-daemon"
    public let sudoersPath = "/etc/sudoers.d/magpulse"

    // Published State
    @Published public var isMasterEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isMasterEnabled, forKey: "isMasterEnabled")
            syncConfigAsync()
            if !isMasterEnabled {
                stopPulsing()
            }
        }
    }

    @Published public var pulseSpeed: Double {
        didSet {
            UserDefaults.standard.set(pulseSpeed, forKey: "pulseSpeed")
            syncConfigAsync()
        }
    }

    @Published public var selectedColor: PulseColor {
        didSet {
            UserDefaults.standard.set(selectedColor.rawValue, forKey: "selectedColor")
            syncConfigAsync()
        }
    }

    @Published public var hapticOnPause: Bool {
        didSet {
            UserDefaults.standard.set(hapticOnPause, forKey: "hapticOnPause")
        }
    }

    @Published public var agents: [MonitoredAgent] {
        didSet {
            saveAgents()
        }
    }

    @Published public var isHelperInstalled: Bool = false
    @Published public var isPulsing: Bool = false
    @Published public var activeAgentId: String? = nil
    @Published public var isTesting: Bool = false
    @Published public var isShowingCompletionGreen: Bool = false
    @Published public var batteryIsCharging: Bool = false
    @Published public var cursorHooksInstalled: Bool = false
    @Published public var antigravityHooksInstalled: Bool = false
    @Published public var statusMessage: String = "Ready"

    public var effectivePulseColor: PulseColor {
        switch selectedColor {
        case .amber:
            return .amber
        case .green:
            return .green
        case .syncWithBattery:
            return batteryIsCharging ? .amber : .green
        case .progress:
            return isShowingCompletionGreen ? .green : .amber
        }
    }

    // UI Dialog & Alert State
    @Published public var showingCustomAgentSheet: Bool = false
    @Published public var newAgentName: String = ""
    @Published public var newAgentProcess: String = ""
    @Published public var showingHelperAlert: Bool = false
    @Published public var helperAlertMessage: String = ""
    @Published public var showingHookAlert: Bool = false
    @Published public var hookAlertMessage: String = ""

    // Background work queue
    private let monitorQueue = DispatchQueue(label: "com.magpulse.monitor", qos: .utility)
    private var monitorSource: DispatchSourceTimer?
    private var testTimer: Timer?
    private var completionTimer: Timer?

    public init() {
        self.isMasterEnabled = UserDefaults.standard.object(forKey: "isMasterEnabled") as? Bool ?? true
        self.pulseSpeed = UserDefaults.standard.object(forKey: "pulseSpeed") as? Double ?? 2.4
        let colorString = UserDefaults.standard.string(forKey: "selectedColor") ?? PulseColor.amber.rawValue
        self.selectedColor = PulseColor(rawValue: colorString) ?? .amber
        self.hapticOnPause = UserDefaults.standard.object(forKey: "hapticOnPause") as? Bool ?? true

        if let data = UserDefaults.standard.data(forKey: "monitoredAgents"),
           var decoded = try? JSONDecoder().decode([MonitoredAgent].self, from: data) {
            if let cursorIdx = decoded.firstIndex(where: { $0.id == "cursor" }) {
                decoded[cursorIdx].processNames = []
                decoded[cursorIdx].detail = "Cursor IDE AI Agent (via Hooks)"
            }
            if let agyIdx = decoded.firstIndex(where: { $0.id == "antigravity" }) {
                decoded[agyIdx].processNames = []
                decoded[agyIdx].hookPath = "~/.gemini/config/hooks.json"
                decoded[agyIdx].isHookConfigurable = true
                decoded[agyIdx].detail = "Google Antigravity Coding Agent (via Hooks)"
            }
            self.agents = decoded
        } else {
            self.agents = MonitoredAgent.defaults
        }

        // Defer background checks so UI appears instantly without lag
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.syncConfigAsync()
            self?.startBackgroundMonitoring()
        }
    }

    deinit {
        monitorSource?.cancel()
        testTimer?.invalidate()
    }

    // MARK: - Background Monitoring Loop

    public func startBackgroundMonitoring() {
        monitorSource?.cancel()

        let timer = DispatchSource.makeTimerSource(queue: monitorQueue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(750))
        timer.setEventHandler { [weak self] in
            self?.performBackgroundCheck()
        }
        timer.resume()
        monitorSource = timer
    }

    private func performBackgroundCheck() {
        // 1. Check helper & hook status on disk
        let daemonExists = FileManager.default.fileExists(atPath: helperPath)
        let aclcExists = FileManager.default.fileExists(atPath: "/usr/local/bin/aclc")
        let sudoersExists = FileManager.default.fileExists(atPath: sudoersPath) ||
                            FileManager.default.fileExists(atPath: "/etc/sudoers.d/aclc")
        var helperUpToDate = true
        if daemonExists,
           let bundledPath = Bundle.main.path(forResource: "magpulse-daemon", ofType: nil),
           let installedData = try? Data(contentsOf: URL(fileURLWithPath: helperPath)),
           let bundledData = try? Data(contentsOf: URL(fileURLWithPath: bundledPath)) {
            helperUpToDate = (installedData == bundledData)
        }
        let helperOk = (daemonExists || aclcExists) && sudoersExists && helperUpToDate

        let home = NSHomeDirectory()
        let hooksPath = "\(home)/.cursor/hooks.json"
        let startScript = "\(home)/.cursor/hooks/led-start.sh"
        let stopScript = "\(home)/.cursor/hooks/led-stop.sh"
        let hasScripts = FileManager.default.isExecutableFile(atPath: startScript) &&
                         FileManager.default.isExecutableFile(atPath: stopScript)

        var hasConfig = false
        if let data = try? Data(contentsOf: URL(fileURLWithPath: hooksPath)),
           let str = String(data: data, encoding: .utf8) {
            hasConfig = str.contains("led-start.sh")
        }
        let hooksOk = hasScripts && hasConfig

        let agyHooksPath = "\(home)/.gemini/config/hooks.json"
        let agyStartScript = "\(home)/.gemini/config/hooks/agy-led-start.sh"
        let agyStopScript = "\(home)/.gemini/config/hooks/agy-led-stop.sh"
        let hasAgyScripts = FileManager.default.isExecutableFile(atPath: agyStartScript) &&
                            FileManager.default.isExecutableFile(atPath: agyStopScript)
        var hasAgyConfig = false
        if let data = try? Data(contentsOf: URL(fileURLWithPath: agyHooksPath)),
           let str = String(data: data, encoding: .utf8) {
            hasAgyConfig = str.contains("agy-led-start.sh")
        }
        let agyHooksOk = hasAgyScripts && hasAgyConfig

        // 2. Check hook flags and running agent processes
        let cursorFlag = FileManager.default.fileExists(atPath: cursorFlagPath)
        let agyFlag = FileManager.default.fileExists(atPath: agyFlagPath)

        // Query running processes using fast Darwin kernel proc_listpids
        let runningProcesses = getRunningProcesses()
        let isDaemonRunning = runningProcesses.contains { $0.name == "magpulse-daemon" }

        // Identify detected agent
        var detected: String? = nil
        let currentAgents = self.agents
        let enabled = self.isMasterEnabled
        let testing = self.isTesting

        if enabled && !testing {
            if cursorFlag, let cursorAgent = currentAgents.first(where: { $0.id == "cursor" && $0.isEnabled }) {
                detected = cursorAgent.name
            } else if agyFlag, let agyAgent = currentAgents.first(where: { $0.id == "antigravity" && $0.isEnabled }) {
                detected = agyAgent.name
            }

            if detected == nil {
                for agent in currentAgents where agent.isEnabled && !agent.processNames.isEmpty {
                    let matches = agent.processNames.contains { pName in
                        let lower = pName.lowercased()
                        return runningProcesses.contains { proc in
                            guard proc.name == lower else { return false }
                            // Exclude macOS GUI .app bundles (e.g. Claude.app) when matching CLI tools like claude
                            if agent.id == "claude" && proc.path.contains(".app/") {
                                return false
                            }
                            return true
                        }
                    }
                    if matches {
                        detected = agent.name
                        break
                    }
                }
            }
        }

        // Query battery state
        let chargingNow = queryBatteryIsCharging()

        // 3. Dispatch UI state updates to Main Thread
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }

            if self.batteryIsCharging != chargingNow {
                self.batteryIsCharging = chargingNow
                if self.selectedColor == .syncWithBattery {
                    self.syncConfigAsync()
                }
            }
            if self.isHelperInstalled != helperOk {
                self.isHelperInstalled = helperOk
            }
            if self.cursorHooksInstalled != hooksOk {
                self.cursorHooksInstalled = hooksOk
            }
            if self.antigravityHooksInstalled != agyHooksOk {
                self.antigravityHooksInstalled = agyHooksOk
            }

            if self.isTesting { return }

            if let agentName = detected {
                self.activeAgentId = agentName
                if self.isShowingCompletionGreen {
                    self.cancelCompletionGreen()
                }
                if !self.isPulsing {
                    self.isPulsing = true
                    self.statusMessage = "Pulsing for \(agentName)"
                    self.createActiveFlagAsync()
                }
            } else {
                self.activeAgentId = nil
                if self.isPulsing {
                    self.isPulsing = false
                    if self.isMasterEnabled {
                        self.triggerDoubleHapticFeedback()
                    }
                    if self.isMasterEnabled && self.selectedColor == .progress {
                        self.startCompletionGreenPhase()
                    } else {
                        self.statusMessage = self.isMasterEnabled ? "Idle - Monitoring agents" : "Disabled"
                        self.removeActiveFlagAsync()
                    }
                }
            }
        }

        // Ensure daemon is started if helper is installed and daemon isn't running
        if helperOk && !isDaemonRunning && enabled {
            spawnDaemonProcessAsync()
        }
    }

    private func queryBatteryIsCharging() -> Bool {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else {
            return false
        }
        for source in sources {
            if let desc = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any] {
                let isCharging = desc[kIOPSIsChargingKey] as? Bool ?? false
                let isCharged = desc[kIOPSIsChargedKey] as? Bool ?? false
                if isCharging { return true }
                if isCharged { return false }
            }
        }
        return false
    }

    // Fast, in-memory Darwin kernel process scanner (takes < 2ms, zero subprocesses)
    private func getRunningProcesses() -> [(name: String, path: String)] {
        var pids = [pid_t](repeating: 0, count: 2048)
        let bytesReturned = proc_listpids(UInt32(PROC_ALL_PIDS), 0, &pids, Int32(MemoryLayout<pid_t>.stride * pids.count))
        let count = Int(bytesReturned) / MemoryLayout<pid_t>.stride
        var results: [(name: String, path: String)] = []
        results.reserveCapacity(count)

        var nameBuffer = [CChar](repeating: 0, count: 1024)
        var pathBuffer = [CChar](repeating: 0, count: 4096)
        for i in 0..<count {
            let pid = pids[i]
            guard pid > 0 else { continue }
            let len = proc_name(pid, &nameBuffer, UInt32(nameBuffer.count))
            if len > 0 {
                let name = String(cString: nameBuffer).lowercased()
                let pathLen = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
                let path = pathLen > 0 ? String(cString: pathBuffer) : ""
                results.append((name: name, path: path))
            }
        }
        return results
    }

    // MARK: - Pulsing Control

    public func startPulsing(reason: String = "Active") {
        isPulsing = true
        statusMessage = "Pulsing for \(reason)"
        createActiveFlagAsync()
    }

    public func stopPulsing() {
        cancelCompletionGreen()
        isPulsing = false
        statusMessage = isMasterEnabled ? "Idle - Monitoring agents" : "Disabled"
        removeActiveFlagAsync()
    }

    public func triggerTestPulse(duration: Double = 5.0) {
        guard !isTesting else { return }
        cancelCompletionGreen()
        isTesting = true
        statusMessage = "Testing MagSafe LED (\(Int(duration))s)..."
        createActiveFlagAsync()

        testTimer?.invalidate()
        testTimer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { [weak self] _ in
            guard let self = self else { return }
            self.isTesting = false
            if self.isMasterEnabled && self.selectedColor == .progress {
                self.startCompletionGreenPhase()
            } else {
                self.stopPulsing()
            }
        }
    }

    public func triggerDoubleHapticFeedback() {
        guard hapticOnPause else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            if !Self.performTrackpadDoubleActuation() {
                DispatchQueue.main.async {
                    NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
                    }
                }
            }
        }
    }

    private static func performTrackpadDoubleActuation() -> Bool {
        let fwPath = "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"
        guard let handle = dlopen(fwPath, RTLD_LAZY) else { return false }

        typealias MTDeviceCreateListFn = @convention(c) () -> Unmanaged<CFArray>?
        typealias MTDeviceGetDeviceIDFn = @convention(c) (UnsafeMutableRawPointer, UnsafeMutablePointer<UInt64>) -> Int32
        typealias MTActuatorCreateFromDeviceIDFn = @convention(c) (UInt64) -> UnsafeMutableRawPointer?
        typealias MTActuatorOpenFn = @convention(c) (UnsafeMutableRawPointer) -> Int32
        typealias MTActuatorActuateFn = @convention(c) (UnsafeMutableRawPointer, Int32, UInt32, Float, Float) -> Int32
        typealias MTActuatorCloseFn = @convention(c) (UnsafeMutableRawPointer) -> Int32

        guard let s1 = dlsym(handle, "MTDeviceCreateList"),
              let s2 = dlsym(handle, "MTDeviceGetDeviceID"),
              let s3 = dlsym(handle, "MTActuatorCreateFromDeviceID"),
              let s4 = dlsym(handle, "MTActuatorOpen"),
              let s5 = dlsym(handle, "MTActuatorActuate"),
              let s6 = dlsym(handle, "MTActuatorClose") else {
            return false
        }

        let createList = unsafeBitCast(s1, to: MTDeviceCreateListFn.self)
        let getDevID = unsafeBitCast(s2, to: MTDeviceGetDeviceIDFn.self)
        let createActuator = unsafeBitCast(s3, to: MTActuatorCreateFromDeviceIDFn.self)
        let openActuator = unsafeBitCast(s4, to: MTActuatorOpenFn.self)
        let actuate = unsafeBitCast(s5, to: MTActuatorActuateFn.self)
        let closeActuator = unsafeBitCast(s6, to: MTActuatorCloseFn.self)

        guard let listRef = createList()?.takeRetainedValue() else { return false }
        let count = CFArrayGetCount(listRef)
        var fired = false

        for i in 0..<count {
            guard let raw = CFArrayGetValueAtIndex(listRef, i) else { continue }
            let dev = UnsafeMutableRawPointer(mutating: raw)
            var devID: UInt64 = 0
            _ = getDevID(dev, &devID)
            guard let actuator = createActuator(devID) else { continue }
            if openActuator(actuator) == 0 {
                // Pattern: "TUCK TUCK TUCK ..... TUCK TUCK TUCK" (2 bursts of 3)
                for burst in 0..<2 {
                    for tick in 0..<3 {
                        // Dual-impulse 4ms apart reinforces trackpad glass resonance for a louder "TUCK"
                        _ = actuate(actuator, 6, 0, 0, 0)
                        usleep(4_000)
                        _ = actuate(actuator, 6, 0, 0, 0)
                        if tick < 2 {
                            usleep(90_000)
                        }
                    }
                    if burst == 0 {
                        usleep(420_000)
                    }
                }
                _ = closeActuator(actuator)
                fired = true
            }
            Unmanaged<AnyObject>.fromOpaque(actuator).release()
            if fired { break }
        }
        return fired
    }

    private func startCompletionGreenPhase() {
        completionTimer?.invalidate()
        isShowingCompletionGreen = true
        statusMessage = "Task complete — Green (6s)"
        createActiveFlagAsync()
        completionTimer = Timer.scheduledTimer(withTimeInterval: 6.0, repeats: false) { [weak self] _ in
            guard let self = self else { return }
            self.isShowingCompletionGreen = false
            self.statusMessage = self.isMasterEnabled ? "Idle - Monitoring agents" : "Disabled"
            self.removeActiveFlagAsync()
        }
    }

    private func cancelCompletionGreen() {
        completionTimer?.invalidate()
        completionTimer = nil
        if isShowingCompletionGreen {
            isShowingCompletionGreen = false
        }
    }

    private func createActiveFlagAsync() {
        let flag = activeFlagPath
        monitorQueue.async { [weak self] in
            try? "1".write(toFile: flag, atomically: true, encoding: .utf8)
            self?.syncConfigFile()
        }
    }

    private func removeActiveFlagAsync() {
        let flag1 = activeFlagPath
        let flag2 = cursorFlagPath
        let flag3 = agyFlagPath
        monitorQueue.async { [weak self] in
            try? FileManager.default.removeItem(atPath: flag1)
            try? FileManager.default.removeItem(atPath: flag2)
            try? FileManager.default.removeItem(atPath: flag3)
            self?.syncConfigFile()
            self?.resetSMCAsync()
        }
    }

    // MARK: - Config File Sync

    public func syncConfigAsync() {
        monitorQueue.async { [weak self] in
            self?.syncConfigFile()
        }
    }

    private func syncConfigFile() {
        let activeVal = (isMasterEnabled && (isPulsing || isTesting || isShowingCompletionGreen)) ? 1 : 0
        let modeVal = isShowingCompletionGreen ? "solid" : "pulse"
        let resolvedColor = effectivePulseColor == .green ? "green" : "amber"
        let confContent = """
        active=\(activeVal)
        mode=\(modeVal)
        color=\(resolvedColor)
        period=\(String(format: "%.2f", pulseSpeed))
        pwm=12000
        flagfile=\(activeFlagPath)
        """
        try? confContent.write(toFile: confPath, atomically: true, encoding: .utf8)
    }

    private func spawnDaemonProcessAsync() {
        let bin = helperPath
        guard FileManager.default.fileExists(atPath: bin) else { return }

        monitorQueue.async {
            let proc = Process()
            proc.launchPath = "/bin/sh"
            proc.arguments = ["-c", "pgrep -x magpulse-daemon >/dev/null || (nohup sudo -n \(bin) daemon >/dev/null 2>&1 &)"]
            try? proc.run()
        }
    }

    private func resetSMCAsync() {
        let bin = helperPath
        let aclcBin = "/usr/local/bin/aclc"
        monitorQueue.async {
            let proc = Process()
            proc.launchPath = "/bin/sh"
            let target = FileManager.default.fileExists(atPath: aclcBin) ? aclcBin : bin
            proc.arguments = ["-c", "sudo -n \(target) 0 2>/dev/null || true"]
            try? proc.run()
        }
    }

    // MARK: - Helper Setup & Status

    public func installHelper(completion: @escaping (Bool, String?) -> Void) {
        let appBundlePath = Bundle.main.bundlePath
        let projectBin = (appBundlePath as NSString).deletingLastPathComponent + "/magpulse-daemon"
        let sourceBin = Bundle.main.path(forResource: "magpulse-daemon", ofType: nil) ??
                        (FileManager.default.fileExists(atPath: projectBin) ? projectBin : "./magpulse-daemon")

        let user = NSUserName()
        let appleScriptCode = """
        do shell script "pkill -x magpulse-daemon 2>/dev/null || true; mkdir -p /usr/local/bin && cp -f '\(sourceBin)' /usr/local/bin/magpulse-daemon && chmod 755 /usr/local/bin/magpulse-daemon && ln -sf /usr/local/bin/magpulse-daemon /usr/local/bin/aclc && ln -sf /usr/local/bin/magpulse-daemon /usr/local/bin/aclc-pulse && echo '\(user) ALL=(root) NOPASSWD: /usr/local/bin/magpulse-daemon, /usr/local/bin/aclc, /usr/local/bin/aclc-pulse' > /etc/sudoers.d/magpulse && chmod 440 /etc/sudoers.d/magpulse" with administrator privileges
        """

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var errorInfo: NSDictionary?
            if let scriptObject = NSAppleScript(source: appleScriptCode) {
                scriptObject.executeAndReturnError(&errorInfo)
                DispatchQueue.main.async {
                    if let err = errorInfo {
                        let errMsg = err[NSAppleScript.errorMessage] as? String ?? "Authorization cancelled or failed"
                        completion(false, errMsg)
                    } else {
                        self?.isHelperInstalled = true
                        self?.spawnDaemonProcessAsync()
                        completion(true, nil)
                    }
                }
            } else {
                DispatchQueue.main.async { completion(false, "Could not initialize AppleScript") }
            }
        }
    }

    public func uninstallHelper(completion: @escaping (Bool) -> Void) {
        let appleScriptCode = """
        do shell script "rm -f /usr/local/bin/magpulse-daemon /usr/local/bin/aclc /usr/local/bin/aclc-pulse /etc/sudoers.d/magpulse && pkill -x magpulse-daemon 2>/dev/null || true" with administrator privileges
        """
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var errorInfo: NSDictionary?
            if let scriptObject = NSAppleScript(source: appleScriptCode) {
                scriptObject.executeAndReturnError(&errorInfo)
                DispatchQueue.main.async {
                    self?.isHelperInstalled = false
                    completion(errorInfo == nil)
                }
            } else {
                DispatchQueue.main.async { completion(false) }
            }
        }
    }

    // MARK: - Cursor Hooks Management

    public func installCursorHooks() -> Bool {
        let home = NSHomeDirectory()
        let hooksDir = "\(home)/.cursor/hooks"
        let hooksJsonPath = "\(home)/.cursor/hooks.json"

        do {
            try FileManager.default.createDirectory(atPath: hooksDir, withIntermediateDirectories: true)

            let startScript = """
            #!/bin/bash
            cat >/dev/null
            touch /tmp/cursor-led.active
            pgrep -x magpulse-daemon >/dev/null || (nohup sudo -n /usr/local/bin/magpulse-daemon daemon </dev/null >/dev/null 2>&1 &)
            echo '{"continue": true}'
            """

            let stopScript = """
            #!/bin/bash
            cat >/dev/null
            rm -f /tmp/cursor-led.active /tmp/magpulse.active
            pgrep -x magpulse-daemon >/dev/null || (sleep 0.2; sudo -n /usr/local/bin/aclc 0 2>/dev/null || sudo -n /usr/local/bin/magpulse-daemon set 0 2>/dev/null || true)
            echo '{}'
            """

            try startScript.write(toFile: "\(hooksDir)/led-start.sh", atomically: true, encoding: .utf8)
            try stopScript.write(toFile: "\(hooksDir)/led-stop.sh", atomically: true, encoding: .utf8)

            _ = try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: "\(hooksDir)/led-start.sh")
            _ = try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: "\(hooksDir)/led-stop.sh")

            let hookConfig = """
            {
              "version": 1,
              "hooks": {
                "beforeSubmitPrompt": [{ "command": "\(hooksDir)/led-start.sh" }],
                "stop": [{ "command": "\(hooksDir)/led-stop.sh" }]
              }
            }
            """
            try hookConfig.write(toFile: hooksJsonPath, atomically: true, encoding: .utf8)

            DispatchQueue.main.async { self.cursorHooksInstalled = true }
            return true
        } catch {
            return false
        }
    }

    public func removeCursorHooks() -> Bool {
        let home = NSHomeDirectory()
        let startScript = "\(home)/.cursor/hooks/led-start.sh"
        let stopScript = "\(home)/.cursor/hooks/led-stop.sh"
        try? FileManager.default.removeItem(atPath: startScript)
        try? FileManager.default.removeItem(atPath: stopScript)
        try? FileManager.default.removeItem(atPath: cursorFlagPath)
        DispatchQueue.main.async { self.cursorHooksInstalled = false }
        return true
    }

    // MARK: - Antigravity Hooks Management

    public func installAntigravityHooks() -> Bool {
        let home = NSHomeDirectory()
        let configDir = "\(home)/.gemini/config"
        let hooksDir = "\(configDir)/hooks"
        let hooksJsonPath = "\(configDir)/hooks.json"

        do {
            try FileManager.default.createDirectory(atPath: hooksDir, withIntermediateDirectories: true)

            let startScript = """
            #!/bin/bash
            cat >/dev/null
            touch /tmp/agy-led.active
            pgrep -x magpulse-daemon >/dev/null || (nohup sudo -n /usr/local/bin/magpulse-daemon daemon </dev/null >/dev/null 2>&1 &)
            """

            let stopScript = """
            #!/bin/bash
            cat >/dev/null
            rm -f /tmp/agy-led.active /tmp/magpulse.active
            pgrep -x magpulse-daemon >/dev/null || (sleep 0.2; sudo -n /usr/local/bin/aclc 0 2>/dev/null || sudo -n /usr/local/bin/magpulse-daemon set 0 2>/dev/null || true)
            """

            let startPath = "\(hooksDir)/agy-led-start.sh"
            let stopPath = "\(hooksDir)/agy-led-stop.sh"
            try startScript.write(toFile: startPath, atomically: true, encoding: .utf8)
            try stopScript.write(toFile: stopPath, atomically: true, encoding: .utf8)

            _ = try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: startPath)
            _ = try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stopPath)

            var rootObj: [String: Any] = [:]
            if let existingData = try? Data(contentsOf: URL(fileURLWithPath: hooksJsonPath)),
               let existingJson = try? JSONSerialization.jsonObject(with: existingData) as? [String: Any] {
                rootObj = existingJson
            }

            rootObj["magpulse"] = [
                "PreInvocation": [
                    ["type": "command", "command": startPath, "timeout": 5]
                ],
                "PreToolUse": [
                    [
                        "matcher": "ask_question",
                        "hooks": [
                            ["type": "command", "command": stopPath, "timeout": 5]
                        ]
                    ]
                ],
                "PostToolUse": [
                    [
                        "matcher": "ask_question",
                        "hooks": [
                            ["type": "command", "command": startPath, "timeout": 5]
                        ]
                    ]
                ],
                "Stop": [
                    ["type": "command", "command": stopPath, "timeout": 5]
                ]
            ]

            let outData = try JSONSerialization.data(withJSONObject: rootObj, options: [.prettyPrinted, .sortedKeys])
            try outData.write(to: URL(fileURLWithPath: hooksJsonPath))

            DispatchQueue.main.async { self.antigravityHooksInstalled = true }
            return true
        } catch {
            return false
        }
    }

    public func removeAntigravityHooks() -> Bool {
        let home = NSHomeDirectory()
        let configDir = "\(home)/.gemini/config"
        let hooksDir = "\(configDir)/hooks"
        let hooksJsonPath = "\(configDir)/hooks.json"

        try? FileManager.default.removeItem(atPath: "\(hooksDir)/agy-led-start.sh")
        try? FileManager.default.removeItem(atPath: "\(hooksDir)/agy-led-stop.sh")
        try? FileManager.default.removeItem(atPath: agyFlagPath)

        if let existingData = try? Data(contentsOf: URL(fileURLWithPath: hooksJsonPath)),
           var rootObj = try? JSONSerialization.jsonObject(with: existingData) as? [String: Any] {
            rootObj.removeValue(forKey: "magpulse")
            if let outData = try? JSONSerialization.data(withJSONObject: rootObj, options: [.prettyPrinted, .sortedKeys]) {
                try? outData.write(to: URL(fileURLWithPath: hooksJsonPath))
            }
        }

        DispatchQueue.main.async { self.antigravityHooksInstalled = false }
        return true
    }

    // MARK: - Agent Management

    public func toggleAgent(_ agentId: String) {
        if let idx = agents.firstIndex(where: { $0.id == agentId }) {
            agents[idx].isEnabled.toggle()
            if agentId == "cursor" && agents[idx].isEnabled && !cursorHooksInstalled {
                _ = installCursorHooks()
            } else if agentId == "antigravity" && agents[idx].isEnabled && !antigravityHooksInstalled {
                _ = installAntigravityHooks()
            }
        }
    }

    public func addCustomAgent(name: String, processName: String) {
        let newAgent = MonitoredAgent(
            id: UUID().uuidString,
            name: name,
            iconName: "gearshape.fill",
            detail: "Custom agent (\(processName))",
            processNames: [processName],
            hookPath: nil,
            isHookConfigurable: false,
            isEnabled: true,
            isCustom: true
        )
        agents.append(newAgent)
    }

    public func removeAgent(at indexSet: IndexSet) {
        agents.remove(atOffsets: indexSet)
    }

    private func saveAgents() {
        if let encoded = try? JSONEncoder().encode(agents) {
            UserDefaults.standard.set(encoded, forKey: "monitoredAgents")
        }
    }
}
