//
//  AppDelegate.swift
//  SpeedNetMonitor
//
//  Created by Đinh Công on 01/11/25.
//
//  Lightweight macOS menu bar network speed monitor:
//  - Reads raw interface byte counters from kernel via getifaddrs
//  - Handles 32-bit counter wrap-around and monotonic clock timing
//  - Tracks the active interface with highest traffic
//  - Supports EMA smoothing, Mbps / MB/s, EN / VI, Launch at Login (macOS 13+)
//

import Cocoa
import ServiceManagement

enum SettingsKey {
    static let showUpload = "showUpload"
    static let showDownload = "showDownload"
    static let useMBs = "useMBs"
    static let language = "language"
    static let uploadCorrection = "uploadCorrection"
    static let downloadCorrection = "downloadCorrection"
    static let launchAtLogin = "launchAtLogin"
}

private nonisolated final class NetworkSampler: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.reviewos.SpeedNetMonitor.NetworkMonitorQueue", qos: .utility)
    private var timer: DispatchSourceTimer?

    private var lastBytesInPerIf: [String: UInt64] = [:]
    private var lastBytesOutPerIf: [String: UInt64] = [:]
    private var lastTimestamp: TimeInterval = 0

    private let smoothingEnabled: Bool
    private let smoothingAlpha: Double
    private var smoothedUpBps: Double = 0.0
    private var smoothedDownBps: Double = 0.0

    private var uploadCorrection: Double
    private var downloadCorrection: Double
    private let debugLoggingEnabled: Bool

    private let interfaceBlacklist = ["lo", "bnep", "pan", "awdl", "bridge", "utun", "llw", "ap", "anpi"]

    init(
        uploadCorrection: Double,
        downloadCorrection: Double,
        smoothingEnabled: Bool = true,
        smoothingAlpha: Double = 0.45,
        debugLoggingEnabled: Bool = false
    ) {
        self.uploadCorrection = uploadCorrection
        self.downloadCorrection = downloadCorrection
        self.smoothingEnabled = smoothingEnabled
        self.smoothingAlpha = smoothingAlpha
        self.debugLoggingEnabled = debugLoggingEnabled
    }

    func start(onUpdate: @escaping @Sendable (Double, Double) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { return }

            self.timer?.cancel()

            let initialPerIf = self.getPerInterfaceStats()
            self.lastBytesInPerIf = initialPerIf.mapValues { $0.bytesIn }
            self.lastBytesOutPerIf = initialPerIf.mapValues { $0.bytesOut }
            self.lastTimestamp = ProcessInfo.processInfo.systemUptime

            let source = DispatchSource.makeTimerSource(queue: self.queue)
            source.schedule(deadline: .now() + 1.0, repeating: 1.0, leeway: .milliseconds(50))
            source.setEventHandler { [weak self] in
                guard let self = self else { return }
                let (upBps, downBps) = self.sampleSpeed()
                onUpdate(upBps, downBps)
            }
            self.timer = source
            source.resume()
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.timer?.cancel()
            self?.timer = nil
        }
    }

    private func sampleSpeed() -> (Double, Double) {
        let currentPerIf = getPerInterfaceStats()
        let now = ProcessInfo.processInfo.systemUptime
        let rawDeltaTime = now - lastTimestamp
        lastTimestamp = now

        // Reset baseline after system sleep/wake or unexpected clock anomaly
        if rawDeltaTime <= 0 || rawDeltaTime > 10.0 {
            for (name, cur) in currentPerIf {
                lastBytesInPerIf[name] = cur.bytesIn
                lastBytesOutPerIf[name] = cur.bytesOut
            }
            smoothedUpBps = 0.0
            smoothedDownBps = 0.0
            return (0.0, 0.0)
        }

        let deltaTime = max(rawDeltaTime, 0.1)

        var bestInDelta: UInt64 = 0
        var bestOutDelta: UInt64 = 0
        var bestIfName: String = "none"

        for (name, cur) in currentPerIf {
            let lastIn = lastBytesInPerIf[name] ?? cur.bytesIn
            let lastOut = lastBytesOutPerIf[name] ?? cur.bytesOut

            // if_data counters on macOS are 32-bit (u_int32_t); handle wrap-around cleanly.
            let inDelta = Self.byteDelta(current: cur.bytesIn, previous: lastIn)
            let outDelta = Self.byteDelta(current: cur.bytesOut, previous: lastOut)
            let totalDelta = inDelta &+ outDelta

            if totalDelta > (bestInDelta &+ bestOutDelta) {
                bestInDelta = inDelta
                bestOutDelta = outDelta
                bestIfName = name
            }
        }

        for (name, cur) in currentPerIf {
            lastBytesInPerIf[name] = cur.bytesIn
            lastBytesOutPerIf[name] = cur.bytesOut
        }

        let rawDownBps = Double(bestInDelta) / deltaTime
        let rawUpBps = Double(bestOutDelta) / deltaTime

        let correctedDownBps = rawDownBps * downloadCorrection
        let correctedUpBps = rawUpBps * uploadCorrection

        if debugLoggingEnabled && (bestInDelta > 0 || bestOutDelta > 0) {
            let rawUpMbps = (rawUpBps * 8.0) / 1_000_000.0
            let rawDownMbps = (rawDownBps * 8.0) / 1_000_000.0
            let corrUpMbps = (correctedUpBps * 8.0) / 1_000_000.0
            let corrDownMbps = (correctedDownBps * 8.0) / 1_000_000.0
            print(String(
                format: "[%@] Δt=%.2fs | RAW: ↑%.1f ↓%.1f | CORR: ↑%.1f ↓%.1f Mbps",
                bestIfName, deltaTime, rawUpMbps, rawDownMbps, corrUpMbps, corrDownMbps
            ))
        }

        if smoothingEnabled {
            smoothedUpBps = (smoothingAlpha * correctedUpBps) + ((1.0 - smoothingAlpha) * smoothedUpBps)
            smoothedDownBps = (smoothingAlpha * correctedDownBps) + ((1.0 - smoothingAlpha) * smoothedDownBps)
            return (smoothedUpBps, smoothedDownBps)
        } else {
            return (correctedUpBps, correctedDownBps)
        }
    }

    private static func byteDelta(current: UInt64, previous: UInt64) -> UInt64 {
        if current >= previous {
            return current - previous
        }
        // Handle 32-bit unsigned counter wrap-around (every ~4 GiB)
        if previous <= UInt64(UInt32.max) && current <= UInt64(UInt32.max) {
            return (UInt64(UInt32.max) - previous) + current + 1
        }
        return 0
    }

    private func getPerInterfaceStats() -> [String: (bytesIn: UInt64, bytesOut: UInt64)] {
        var result: [String: (UInt64, UInt64)] = [:]

        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0 else {
            return result
        }
        defer { freeifaddrs(ifaddr) }

        var ptr = ifaddr
        while let currentPtr = ptr {
            let ifa = currentPtr.pointee
            ptr = ifa.ifa_next

            guard let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK) else {
                continue
            }

            let flags = Int32(ifa.ifa_flags)
            let isUp = (flags & IFF_UP) == IFF_UP
            let isRunning = (flags & IFF_RUNNING) == IFF_RUNNING
            let isLoopback = (flags & IFF_LOOPBACK) == IFF_LOOPBACK

            guard isUp && isRunning && !isLoopback else {
                continue
            }

            let name = String(cString: ifa.ifa_name)
            if interfaceBlacklist.contains(where: { name.hasPrefix($0) }) {
                continue
            }

            if let dataPtr = ifa.ifa_data {
                let data = dataPtr.assumingMemoryBound(to: if_data.self)
                let ibytes = UInt64(data.pointee.ifi_ibytes)
                let obytes = UInt64(data.pointee.ifi_obytes)
                result[name] = (ibytes, obytes)
            }
        }

        return result
    }
}

@main
class AppDelegate: NSObject, NSApplicationDelegate {

    private let debugLoggingEnabled = false

    private var uploadCorrection: Double = 0.95
    private var downloadCorrection: Double = 0.95

    private var statusItem: NSStatusItem!
    private var menu: NSMenu!
    private var networkSampler: NetworkSampler?

    private var showUpload: Bool = true
    private var showDownload: Bool = true
    private var useMBs: Bool = false
    private var currentLang: String = "en"
    private var launchAtLoginEnabled: Bool = false

    private var lastDisplayedUpBps: Double = 0.0
    private var lastDisplayedDownBps: Double = 0.0

    private var showUploadMenuItem: NSMenuItem!
    private var showDownloadMenuItem: NSMenuItem!
    private var unitMbsMenuItem: NSMenuItem!
    private var unitMBsMenuItem: NSMenuItem!
    private var languageMenuItemEN: NSMenuItem!
    private var languageMenuItemVI: NSMenuItem!
    private var launchAtLoginMenuItem: NSMenuItem!
    private var quitMenuItem: NSMenuItem!

    private let textFont = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular)
    private let iconFont = NSFont.systemFont(ofSize: 9, weight: .bold)
    private var textAttributes: [NSAttributedString.Key: Any]!
    private var iconAttributes: [NSAttributedString.Key: Any]!

    private let localizedStrings: [String: [String: String]] = [
        "en": [
            "menu_showUpload": "Show Upload Speed",
            "menu_showDownload": "Show Download Speed",
            "menu_unit_mbs": "Unit: Mbps",
            "menu_unit_MBs": "Unit: MB/s",
            "menu_language": "Language",
            "menu_language_en": "English",
            "menu_language_vi": "Tiếng Việt",
            "menu_launch_at_login": "Launch at Login",
            "menu_quit": "Quit"
        ],
        "vi": [
            "menu_showUpload": "Hiển thị Tốc độ Upload",
            "menu_showDownload": "Hiển thị Tốc độ Download",
            "menu_unit_mbs": "Đơn vị: Mbps",
            "menu_unit_MBs": "Đơn vị: MB/s",
            "menu_language": "Ngôn ngữ",
            "menu_language_en": "English",
            "menu_language_vi": "Tiếng Việt",
            "menu_launch_at_login": "Khởi động cùng máy",
            "menu_quit": "Thoát"
        ]
    ]

    func applicationWillFinishLaunching(_ notification: Notification) {
        for window in NSApplication.shared.windows {
            window.close()
        }
    }

    func applicationDidFinishLaunching(_ aNotification: Notification) {
        loadSettings()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.alignment = .right
        textAttributes = [
            .font: textFont,
            .foregroundColor: NSColor.black,
            .paragraphStyle: paragraphStyle
        ]
        iconAttributes = [
            .font: iconFont,
            .foregroundColor: NSColor.black
        ]

        setupMenu()
        statusItem.menu = menu
        syncLaunchAtLoginState()

        updateDisplay(upBps: 0, downBps: 0)
        startNetworkMonitor()
    }

    func applicationWillTerminate(_ notification: Notification) {
        networkSampler?.stop()
    }

    private func getString(forKey key: String) -> String {
        return localizedStrings[currentLang]?[key] ?? localizedStrings["en"]![key]!
    }

    func loadSettings() {
        let defaults = UserDefaults.standard

        if defaults.object(forKey: SettingsKey.showUpload) == nil {
            defaults.set(true, forKey: SettingsKey.showUpload)
        }
        if defaults.object(forKey: SettingsKey.showDownload) == nil {
            defaults.set(true, forKey: SettingsKey.showDownload)
        }
        if defaults.object(forKey: SettingsKey.useMBs) == nil {
            defaults.set(false, forKey: SettingsKey.useMBs)
        }
        if defaults.object(forKey: SettingsKey.uploadCorrection) == nil {
            defaults.set(0.95, forKey: SettingsKey.uploadCorrection)
        }
        if defaults.object(forKey: SettingsKey.downloadCorrection) == nil {
            defaults.set(0.95, forKey: SettingsKey.downloadCorrection)
        }
        if defaults.object(forKey: SettingsKey.launchAtLogin) == nil {
            defaults.set(false, forKey: SettingsKey.launchAtLogin)
        }

        showUpload = defaults.bool(forKey: SettingsKey.showUpload)
        showDownload = defaults.bool(forKey: SettingsKey.showDownload)
        useMBs = defaults.bool(forKey: SettingsKey.useMBs)
        uploadCorrection = defaults.double(forKey: SettingsKey.uploadCorrection)
        downloadCorrection = defaults.double(forKey: SettingsKey.downloadCorrection)
        launchAtLoginEnabled = defaults.bool(forKey: SettingsKey.launchAtLogin)

        uploadCorrection = max(0.5, min(1.5, uploadCorrection))
        downloadCorrection = max(0.5, min(1.5, downloadCorrection))

        if let savedLang = defaults.string(forKey: SettingsKey.language) {
            currentLang = savedLang
        } else {
            let systemLang = Locale.preferredLanguages.first ?? "en"
            currentLang = systemLang.starts(with: "vi") ? "vi" : "en"
        }
    }

    func saveSettings() {
        let defaults = UserDefaults.standard
        defaults.set(showUpload, forKey: SettingsKey.showUpload)
        defaults.set(showDownload, forKey: SettingsKey.showDownload)
        defaults.set(useMBs, forKey: SettingsKey.useMBs)
        defaults.set(currentLang, forKey: SettingsKey.language)
        defaults.set(uploadCorrection, forKey: SettingsKey.uploadCorrection)
        defaults.set(downloadCorrection, forKey: SettingsKey.downloadCorrection)
        defaults.set(launchAtLoginEnabled, forKey: SettingsKey.launchAtLogin)
    }

    func setupMenu() {
        menu = NSMenu()

        showUploadMenuItem = NSMenuItem(title: "", action: #selector(toggleShowUpload), keyEquivalent: "")
        showUploadMenuItem.target = self
        menu.addItem(showUploadMenuItem)

        showDownloadMenuItem = NSMenuItem(title: "", action: #selector(toggleShowDownload), keyEquivalent: "")
        showDownloadMenuItem.target = self
        menu.addItem(showDownloadMenuItem)

        menu.addItem(NSMenuItem.separator())

        unitMbsMenuItem = NSMenuItem(title: "", action: #selector(setUnitMbs), keyEquivalent: "")
        unitMbsMenuItem.target = self
        menu.addItem(unitMbsMenuItem)

        unitMBsMenuItem = NSMenuItem(title: "", action: #selector(setUnitMBs), keyEquivalent: "")
        unitMBsMenuItem.target = self
        menu.addItem(unitMBsMenuItem)

        menu.addItem(NSMenuItem.separator())

        let languageMenu = NSMenu()
        languageMenuItemEN = NSMenuItem(title: getString(forKey: "menu_language_en"), action: #selector(setLanguageEnglish), keyEquivalent: "")
        languageMenuItemEN.target = self
        languageMenu.addItem(languageMenuItemEN)

        languageMenuItemVI = NSMenuItem(title: getString(forKey: "menu_language_vi"), action: #selector(setLanguageVietnamese), keyEquivalent: "")
        languageMenuItemVI.target = self
        languageMenu.addItem(languageMenuItemVI)

        let languageMenuItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        languageMenuItem.submenu = languageMenu
        menu.addItem(languageMenuItem)

        menu.addItem(NSMenuItem.separator())

        launchAtLoginMenuItem = NSMenuItem(title: "", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        launchAtLoginMenuItem.target = self
        menu.addItem(launchAtLoginMenuItem)

        menu.addItem(NSMenuItem.separator())

        quitMenuItem = NSMenuItem(title: "", action: #selector(terminateApp), keyEquivalent: "q")
        quitMenuItem.target = self
        menu.addItem(quitMenuItem)

        updateMenuTitles()
        updateMenuState()
    }

    func updateMenuTitles() {
        showUploadMenuItem.title = getString(forKey: "menu_showUpload")
        showDownloadMenuItem.title = getString(forKey: "menu_showDownload")
        unitMbsMenuItem.title = getString(forKey: "menu_unit_mbs")
        unitMBsMenuItem.title = getString(forKey: "menu_unit_MBs")

        if let languageParentItem = menu.items.first(where: { $0.submenu != nil }) {
            languageParentItem.title = getString(forKey: "menu_language")
        }

        launchAtLoginMenuItem.title = getString(forKey: "menu_launch_at_login")
        quitMenuItem.title = getString(forKey: "menu_quit")
    }

    func updateMenuState() {
        showUploadMenuItem.state = showUpload ? .on : .off
        showDownloadMenuItem.state = showDownload ? .on : .off
        unitMbsMenuItem.state = useMBs ? .off : .on
        unitMBsMenuItem.state = useMBs ? .on : .off
        languageMenuItemEN.state = (currentLang == "en") ? .on : .off
        languageMenuItemVI.state = (currentLang == "vi") ? .on : .off
        launchAtLoginMenuItem.state = launchAtLoginEnabled ? .on : .off
    }

    @objc func toggleShowUpload() {
        showUpload.toggle()
        saveSettings()
        updateMenuState()
        updateDisplay(upBps: lastDisplayedUpBps, downBps: lastDisplayedDownBps)
    }

    @objc func toggleShowDownload() {
        showDownload.toggle()
        saveSettings()
        updateMenuState()
        updateDisplay(upBps: lastDisplayedUpBps, downBps: lastDisplayedDownBps)
    }

    @objc func setUnitMbs() {
        useMBs = false
        saveSettings()
        updateMenuState()
        updateDisplay(upBps: lastDisplayedUpBps, downBps: lastDisplayedDownBps)
    }

    @objc func setUnitMBs() {
        useMBs = true
        saveSettings()
        updateMenuState()
        updateDisplay(upBps: lastDisplayedUpBps, downBps: lastDisplayedDownBps)
    }

    @objc func setLanguageEnglish() {
        currentLang = "en"
        saveSettings()
        updateMenuTitles()
        updateMenuState()
    }

    @objc func setLanguageVietnamese() {
        currentLang = "vi"
        saveSettings()
        updateMenuTitles()
        updateMenuState()
    }

    private func syncLaunchAtLoginState() {
        if #available(macOS 13.0, *) {
            let service = SMAppService.mainApp
            let systemEnabled = (service.status == .enabled)

            if debugLoggingEnabled {
                print("Syncing login item state. System is: \(systemEnabled)")
            }

            if launchAtLoginEnabled != systemEnabled {
                launchAtLoginEnabled = systemEnabled
                saveSettings()
            }

            updateMenuState()
        } else {
            launchAtLoginMenuItem.isHidden = true
        }
    }

    @objc func toggleLaunchAtLogin() {
        guard #available(macOS 13.0, *) else { return }

        let newState = !launchAtLoginEnabled

        if debugLoggingEnabled {
            print("Requesting launch at login state: \(newState)")
        }

        let service = SMAppService.mainApp

        do {
            if newState {
                try service.register()
            } else {
                try service.unregister()
            }
            syncLaunchAtLoginState()
        } catch {
            print("Error setting login item: \(error.localizedDescription)")
            syncLaunchAtLoginState()
        }
    }

    @objc func terminateApp() {
        networkSampler?.stop()
        NSApplication.shared.terminate(self)
    }

    func startNetworkMonitor() {
        let sampler = NetworkSampler(
            uploadCorrection: uploadCorrection,
            downloadCorrection: downloadCorrection,
            smoothingEnabled: true,
            smoothingAlpha: 0.45,
            debugLoggingEnabled: debugLoggingEnabled
        )
        networkSampler = sampler
        sampler.start { [weak self] upBps, downBps in
            DispatchQueue.main.async {
                self?.updateDisplay(upBps: upBps, downBps: downBps)
            }
        }
    }

    private func updateDisplay(upBps: Double, downBps: Double) {
        lastDisplayedUpBps = upBps
        lastDisplayedDownBps = downBps

        let upValue = upBps.isFinite && upBps > 0 ? UInt64(upBps) : 0
        let downValue = downBps.isFinite && downBps > 0 ? UInt64(downBps) : 0

        statusItem.button?.title = ""
        statusItem.button?.image = createStatusImage(upBytesPerSecond: upValue, downBytesPerSecond: downValue)
        statusItem.button?.imagePosition = .imageOnly
    }

    func formatSpeedValue(bytesPerSecond: UInt64) -> String {
        let bitsPerSecond = Double(bytesPerSecond) * 8.0
        let megabits = bitsPerSecond / 1_000_000.0
        let megabytes = Double(bytesPerSecond) / 1_000_000.0

        let value = useMBs ? megabytes : megabits

        if value < 10.0 {
            return String(format: "%.2f", value)
        } else if value < 100.0 {
            return String(format: "%.1f", value)
        } else {
            return String(format: "%.0f", value)
        }
    }

    func createStatusImage(upBytesPerSecond: UInt64, downBytesPerSecond: UInt64) -> NSImage {
        let totalHeight: CGFloat = 22.0
        let showUp = showUpload
        let showDown = showDownload
        let tAttrs = textAttributes!
        let iAttrs = iconAttributes!

        // Keep a compact clickable icon if both upload and download are hidden
        if !showUp && !showDown {
            let placeholder: NSString = "⬆︎⬇︎"
            let size = placeholder.size(withAttributes: iAttrs)
            let totalWidth = ceil(size.width) + 6.0
            let image = NSImage(size: NSSize(width: totalWidth, height: totalHeight), flipped: false) { _ in
                let y = (totalHeight - size.height) / 2.0
                placeholder.draw(at: NSPoint(x: 3.0, y: y), withAttributes: iAttrs)
                return true
            }
            image.isTemplate = true
            return image
        }

        let unit = useMBs ? "MB/s" : "Mbps"
        let upString = "\(formatSpeedValue(bytesPerSecond: upBytesPerSecond)) \(unit)" as NSString
        let downString = "\(formatSpeedValue(bytesPerSecond: downBytesPerSecond)) \(unit)" as NSString

        // Stable minimum width avoids constant menu bar horizontal jitter
        let templateString = "88.88 \(unit)" as NSString
        let minTextWidth = templateString.size(withAttributes: tAttrs).width
        let upWidth = showUp ? upString.size(withAttributes: tAttrs).width : 0
        let downWidth = showDown ? downString.size(withAttributes: tAttrs).width : 0
        let textWidth = ceil(max(minTextWidth, max(upWidth, downWidth)))

        let arrowX: CGFloat = 2.0
        let textX: CGFloat = 12.0
        let totalWidth = textX + textWidth + 2.0

        let image = NSImage(size: NSSize(width: totalWidth, height: totalHeight), flipped: false) { _ in
            if showUp && showDown {
                ("⬆︎" as NSString).draw(at: NSPoint(x: arrowX, y: 11.0), withAttributes: iAttrs)
                ("⬇︎" as NSString).draw(at: NSPoint(x: arrowX, y: 0.0), withAttributes: iAttrs)

                let upRect = NSRect(x: textX, y: 11.0, width: textWidth, height: 10.0)
                upString.draw(in: upRect, withAttributes: tAttrs)

                let downRect = NSRect(x: textX, y: 1.0, width: textWidth, height: 10.0)
                downString.draw(in: downRect, withAttributes: tAttrs)
            } else if showUp {
                let arrowHeight = ("⬆︎" as NSString).size(withAttributes: iAttrs).height
                ("⬆︎" as NSString).draw(at: NSPoint(x: arrowX, y: (totalHeight - arrowHeight) / 2.0), withAttributes: iAttrs)

                let singleRect = NSRect(x: textX, y: 6.0, width: textWidth, height: 10.0)
                upString.draw(in: singleRect, withAttributes: tAttrs)
            } else {
                let arrowHeight = ("⬇︎" as NSString).size(withAttributes: iAttrs).height
                ("⬇︎" as NSString).draw(at: NSPoint(x: arrowX, y: (totalHeight - arrowHeight) / 2.0), withAttributes: iAttrs)

                let singleRect = NSRect(x: textX, y: 6.0, width: textWidth, height: 10.0)
                downString.draw(in: singleRect, withAttributes: tAttrs)
            }
            return true
        }

        image.isTemplate = true
        return image
    }
}
