// FanGuard —— 菜单栏风扇控制 + 外接硬盘监控
//
// 菜单栏：小风扇图标 + 实时转速
// 面板：滑块调速 / 静音·自动·游戏 / 温度折叠
// 设置：开机自启 + 外接硬盘列表增删（推出自动隐藏，接入自动出现）

import Cocoa
import Darwin
import Foundation

// MARK: - 常量

let kPollFast = 1.0
let kPollDrives = 5.0
let kFanMinDefault = 1000.0
let kFanMaxDefault = 4900.0

// MARK: - 基础工具

func runProcess(_ path: String, _ args: [String]) -> Data? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let out = Pipe()
    p.standardOutput = out
    p.standardError = Pipe()
    do { try p.run() } catch { return nil }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return data
}

func plistDict(_ data: Data?) -> [String: Any]? {
    guard let data = data, !data.isEmpty else { return nil }
    guard let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) else { return nil }
    return obj as? [String: Any]
}

func num(_ v: Any?) -> Int? {
    if let n = v as? NSNumber { return n.intValue }
    if let s = v as? String { return Int(s) }
    return nil
}

func num64(_ v: Any?) -> Int64? {
    if let n = v as? NSNumber { return n.int64Value }
    if let s = v as? String { return Int64(s) }
    return nil
}

func logLine(_ s: String) {
    let ts = ISO8601DateFormatter().string(from: Date())
    let line = "[\(ts)] \(s)\n"
    let url = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Logs/FanGuard.log")
    if let fh = try? FileHandle(forWritingTo: url) {
        fh.seekToEndOfFile()
        fh.write(line.data(using: .utf8)!)
        try? fh.close()
    } else {
        try? line.data(using: .utf8)!.write(to: url)
    }
}

func gb(_ bytes: Int64) -> String {
    String(format: "%.1f", Double(bytes) / 1_000_000_000.0)
}

// MARK: - 风扇

struct FanInfo {
    var rpm: Double = 0
    var min: Double = kFanMinDefault
    var max: Double = kFanMaxDefault
    var target: Double = 0
    var mode: String = "auto"
    var modeText: String {
        switch mode {
        case "manual": return "手动"
        case "system": return "系统"
        default:       return "自动"
        }
    }
}

struct MacTemps {
    var cpu: Double?
    var gpu: Double?
}

func fanctlPath() -> String? {
    Bundle.main.resourceURL?.appendingPathComponent("fanctl").path
}

func readFanInfo() -> FanInfo? {
    guard let path = fanctlPath(), let data = runProcess(path, ["read"]),
          let text = String(data: data, encoding: .utf8) else { return nil }
    for line in text.split(separator: "\n") where line.hasPrefix("fan0 ") {
        var info = FanInfo()
        for field in line.split(separator: " ") {
            let kv = field.split(separator: "=", maxSplits: 1)
            guard kv.count == 2 else { continue }
            let k = String(kv[0]), v = String(kv[1])
            switch k {
            case "rpm":    info.rpm = Double(v) ?? 0
            case "min":    info.min = Double(v) ?? kFanMinDefault
            case "max":    info.max = Double(v) ?? kFanMaxDefault
            case "target": info.target = Double(v) ?? 0
            case "mode":   info.mode = v
            default: break
            }
        }
        return info
    }
    return nil
}

func readMacTemps() -> MacTemps? {
    guard let path = fanctlPath(), let data = runProcess(path, ["temps"]),
          let text = String(data: data, encoding: .utf8) else { return nil }
    var t = MacTemps()
    for field in text.split(whereSeparator: { $0 == " " || $0 == "\n" }) {
        let kv = field.split(separator: "=", maxSplits: 1)
        guard kv.count == 2 else { continue }
        switch String(kv[0]) {
        case "cpu": t.cpu = Double(kv[1])
        case "gpu": t.gpu = Double(kv[1])
        default: break
        }
    }
    return t
}

// MARK: - 外接硬盘

struct VolumeInfo {
    let name: String
    let mount: String
    let total: Int64
    let free: Int64
}

struct DriveInfo {
    var id: String = ""
    var diskID: String = ""
    var name: String = ""
    var totalBytes: Int64 = 0
    var tempC: Double?
    var smartStatus: String = ""
    var percentageUsed: Int?
    var powerOnHours: Int?
    var mediaErrors: Int?
    var unsafeShutdowns: Int?
    var spare: Int?
    var volumes: [VolumeInfo] = []

    var tempText: String { tempC.map { String(format: "%.0f°C", $0) } ?? "--" }
    var healthText: String {
        switch smartStatus {
        case "Verified", "Passed", "OK": return "正常"
        case "", "Not Supported":        return "未知"
        default:                          return smartStatus
        }
    }
    var totalAll: Int64 { volumes.reduce(0) { $0 + $1.total } }
    var freeAll: Int64  { volumes.reduce(0) { $0 + $1.free } }
    var usedAll: Int64  { max(0, totalAll - freeAll) }
}

/// 枚举所有已连接的外接物理盘
func readConnectedDrives() -> [DriveInfo] {
    var result: [DriveInfo] = []
    for n in 0..<16 {
        let node = "/dev/disk\(n)"
        guard let d0 = plistDict(runProcess("/usr/sbin/diskutil", ["info", "-plist", node])) else { continue }
        var d = d0
        // 桥接芯片偶尔返回 Not Supported，稍等重试一次，避免面板闪 --
        if (d["SMARTDeviceSpecificKeysMayVaryNotGuaranteed"] as? [String: Any]) == nil {
            usleep(200_000)
            if let d2 = plistDict(runProcess("/usr/sbin/diskutil", ["info", "-plist", node])) { d = d2 }
        }
        if (d["WholeDisk"] as? Bool) != true { continue }
        if (d["Internal"] as? Bool) == true { continue }
        if (d["VirtualOrPhysical"] as? String) == "Virtual" { continue }
        let size = num64(d["TotalSize"]) ?? 0
        guard size > 0 else { continue }
        let media = (d["MediaName"] as? String) ?? ""
        let display = media.isEmpty ? "未命名硬盘" : media

        var st = DriveInfo()
        st.diskID = node
        st.name = display
        st.totalBytes = size
        st.id = "\(media)|\(size)"
        st.smartStatus = (d["SMARTStatus"] as? String) ?? ""
        if let sm = d["SMARTDeviceSpecificKeysMayVaryNotGuaranteed"] as? [String: Any] {
            st.tempC = num(sm["TEMPERATURE"]).map { Double($0) - 273.15 }
            st.percentageUsed = num(sm["PERCENTAGE_USED"])
            st.powerOnHours = num(sm["POWER_ON_HOURS_0"])
            st.mediaErrors = num(sm["MEDIA_ERRORS_0"])
            st.unsafeShutdowns = num(sm["UNSAFE_SHUTDOWNS_0"])
            st.spare = num(sm["AVAILABLE_SPARE"])
        }
        st.volumes = readVolumes(diskID: node)
        result.append(st)
    }
    return result
}

func readVolumes(diskID: String) -> [VolumeInfo] {
    let target = diskID.replacingOccurrences(of: "/dev/", with: "")
    var dfMap: [String: (Int64, Int64)] = [:]
    if let data = runProcess("/bin/df", ["-Pk"]), let text = String(data: data, encoding: .utf8) {
        for line in text.split(separator: "\n").dropFirst() {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 6, let t = Int64(parts[1]), let f = Int64(parts[3]) else { continue }
            dfMap[parts[5...].joined(separator: " ")] = (t * 1024, f * 1024)
        }
    }
    var result: [VolumeInfo] = []
    let fm = FileManager.default
    guard let names = try? fm.contentsOfDirectory(atPath: "/Volumes") else { return [] }
    for name in names {
        let mount = "/Volumes/\(name)"
        guard let vd = plistDict(runProcess("/usr/sbin/diskutil", ["info", "-plist", mount])) else { continue }
        let parent = (vd["ParentWholeDisk"] as? String) ?? ""
        let container = (vd["APFSContainerReference"] as? String) ?? parent
        var belongs = (parent == target)
        if !belongs, !container.isEmpty,
           let cd = plistDict(runProcess("/usr/sbin/diskutil", ["info", "-plist", "/dev/\(container)"])) {
            for s in (cd["APFSPhysicalStores"] as? [[String: Any]]) ?? [] {
                if let phys = s["APFSPhysicalStore"] as? String {
                    let whole = phys.replacingOccurrences(of: "s\\d+$", with: "", options: .regularExpression)
                    if whole == target { belongs = true; break }
                }
            }
        }
        guard belongs, let cap = dfMap[mount] else { continue }
        let volName = (vd["VolumeName"] as? String) ?? name
        result.append(VolumeInfo(name: volName, mount: mount, total: cap.0, free: cap.1))
    }
    result.sort { $0.mount < $1.mount }
    return result
}

// MARK: - 硬盘列表存储

final class DriveStore {
    struct Entry: Codable {
        var id: String
        var name: String
    }

    private let key = "monitoredDrives"
    private let seededKey = "driveStoreSeeded"
    private(set) var entries: [Entry] = []

    init() { load() }

    private func load() {
        if let data = UserDefaults.standard.data(forKey: key),
           let e = try? JSONDecoder().decode([Entry].self, from: data) {
            entries = e
        }
    }

    func save() {
        if let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    func contains(_ id: String) -> Bool { entries.contains { $0.id == id } }

    func add(_ e: Entry) {
        guard !contains(e.id) else { return }
        entries.append(e)
        save()
    }

    func remove(_ id: String) {
        entries.removeAll { $0.id == id }
        save()
    }

    /// 首次运行：把当前连接的所有外接盘加入列表
    func seedIfNeeded(from drives: [DriveInfo]) {
        if UserDefaults.standard.bool(forKey: seededKey) { return }
        UserDefaults.standard.set(true, forKey: seededKey)
        for d in drives where !contains(d.id) {
            entries.append(Entry(id: d.id, name: d.name))
        }
        save()
    }
}

// MARK: - 开机自启

enum LoginItem {
    static var plistPath: String {
        NSHomeDirectory() + "/Library/LaunchAgents/com.local.diskguard.plist"
    }
    static var enabled: Bool {
        FileManager.default.fileExists(atPath: plistPath)
    }

    static func set(_ on: Bool) {
        let fm = FileManager.default
        if on {
            let dir = (plistPath as NSString).deletingLastPathComponent
            try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let app = Bundle.main.bundlePath
            let plist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
                <key>Label</key>
                <string>com.local.diskguard</string>
                <key>ProgramArguments</key>
                <array>
                    <string>/usr/bin/open</string>
                    <string>-a</string>
                    <string>\(app)</string>
                </array>
                <key>RunAtLoad</key>
                <true/>
                <key>ProcessType</key>
                <string>Interactive</string>
            </dict>
            </plist>
            """
            try? plist.write(toFile: plistPath, atomically: true, encoding: .utf8)
            runProcess("/bin/launchctl", ["bootstrap", "gui/\(getuid())", plistPath])
        } else {
            runProcess("/bin/launchctl", ["bootout", "gui/\(getuid())/com.local.diskguard"])
            try? fm.removeItem(atPath: plistPath)
        }
    }
}

// MARK: - 风扇助手

final class FanHelper {
    static let confPath = "/tmp/diskgard-fan.conf"
    static let plistPath = "/Library/LaunchDaemons/com.local.diskguard.fan.plist"

    var installed: Bool { FileManager.default.fileExists(atPath: Self.plistPath) }

    var running: Bool {
        guard installed else { return false }
        guard let data = runProcess("/bin/launchctl", ["print", "system/com.local.diskguard.fan"]),
              let text = String(data: data, encoding: .utf8) else { return false }
        return text.contains("state = running")
    }

    func setManual(_ rpm: Double) {
        write("manual", rpm)
        logLine("风扇 -> 手动 \(Int(rpm))")
    }

    func setAuto() {
        write("auto", 0)
        logLine("风扇 -> 自动")
    }

    func heartbeat(_ rpm: Double) { write("manual", rpm) }

    private func write(_ mode: String, _ rpm: Double) {
        let ts = Int(Date().timeIntervalSince1970)
        try? "\(mode) \(Int(rpm)) \(ts)\n".write(toFile: Self.confPath, atomically: true, encoding: .utf8)
    }

    func install(completion: @escaping (Bool, String) -> Void) {
        guard let script = Bundle.main.resourceURL?.appendingPathComponent("install-fan-helper.sh").path else {
            completion(false, "缺少安装脚本")
            return
        }
        let inner = "/bin/bash '\(script)'"
        let escaped = inner
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let apple = "do shell script \"\(escaped)\" with prompt \"安装 FanGuard 风扇助手（只需一次）\" with administrator privileges"
        DispatchQueue.global().async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = ["-e", apple]
            let errPipe = Pipe()
            p.standardError = errPipe
            var ok = false
            var msg = ""
            do {
                try p.run()
                p.waitUntilExit()
                ok = p.terminationStatus == 0
                msg = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            } catch {
                msg = "无法调用 osascript"
            }
            DispatchQueue.main.async { completion(ok, msg) }
        }
    }
}

// MARK: - 主面板

/// 能感知"开始/结束拖动"的滑块
final class TrackingSlider: NSSlider {
    var onTracking: ((Bool) -> Void)?
    override func mouseDown(with event: NSEvent) {
        onTracking?(true)
        super.mouseDown(with: event)
        onTracking?(false)
    }
}

final class FanPanelVC: NSViewController {
    var onSlider: ((Double) -> Void)?
    var onPreset: ((Int) -> Void)?
    var onInstall: (() -> Void)?
    var onQuit: (() -> Void)?
    var onSettings: (() -> Void)?

    private let rpmLabel = NSTextField(labelWithString: "-- RPM")
    private let modeLabel = NSTextField(labelWithString: "")
    private let slider = TrackingSlider()
    private var dragging = false
    private var suppressLabelUntil = Date.distantPast
    private let presets = NSSegmentedControl()
    private let tempsButton = NSButton()
    private let tempsStack = NSStackView()
    private let diskStack = NSStackView()
    private let cpuLabel = NSTextField(labelWithString: "CPU  --")
    private let gpuLabel = NSTextField(labelWithString: "GPU  --")
    private let installButton = NSButton()
    private var tempsHidden = true

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 340))
        root.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.distribution = .fill
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            root.widthAnchor.constraint(equalToConstant: 320),
        ])

        let caption = NSTextField(labelWithString: "Mac 风扇")
        caption.font = .systemFont(ofSize: 11, weight: .medium)
        caption.textColor = .secondaryLabelColor

        let gear = NSButton(title: "⚙", target: self, action: #selector(gearTapped))
        gear.isBordered = false
        gear.font = .systemFont(ofSize: 14)
        gear.toolTip = "设置"

        let header = NSStackView()
        header.orientation = .horizontal
        header.spacing = 6
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        header.addArrangedSubview(caption)
        header.addArrangedSubview(spacer)
        header.addArrangedSubview(gear)
        header.widthAnchor.constraint(equalToConstant: 288).isActive = true

        rpmLabel.font = .monospacedDigitSystemFont(ofSize: 30, weight: .semibold)
        rpmLabel.alignment = .left
        rpmLabel.widthAnchor.constraint(equalToConstant: 288).isActive = true
        rpmLabel.setContentHuggingPriority(.required, for: .horizontal)
        modeLabel.font = .systemFont(ofSize: 11)
        modeLabel.textColor = .secondaryLabelColor

        slider.minValue = kFanMinDefault
        slider.maxValue = kFanMaxDefault
        slider.isContinuous = true
        slider.target = self
        slider.action = #selector(sliderChanged)
        slider.onTracking = { [weak self] active in
            guard let self else { return }
            self.dragging = active
            if !active { self.suppressLabelUntil = Date().addingTimeInterval(1.5) }
        }
        slider.widthAnchor.constraint(equalToConstant: 288).isActive = true

        presets.segmentCount = 3
        presets.setLabel("静音", forSegment: 0)
        presets.setLabel("自动", forSegment: 1)
        presets.setLabel("游戏", forSegment: 2)
        presets.trackingMode = .selectOne
        presets.target = self
        presets.action = #selector(presetChanged)
        presets.selectedSegment = 1
        presets.widthAnchor.constraint(equalToConstant: 288).isActive = true

        tempsButton.title = "▸ 温度"
        tempsButton.isBordered = false
        tempsButton.font = .systemFont(ofSize: 12)
        tempsButton.target = self
        tempsButton.action = #selector(toggleTemps)

        tempsStack.orientation = .vertical
        tempsStack.alignment = .leading
        tempsStack.spacing = 3
        diskStack.orientation = .vertical
        diskStack.alignment = .leading
        diskStack.spacing = 2
        tempsStack.addArrangedSubview(diskStack)
        for l in [cpuLabel, gpuLabel] {
            l.font = .systemFont(ofSize: 11)
            l.textColor = .secondaryLabelColor
            tempsStack.addArrangedSubview(l)
        }
        tempsStack.isHidden = true

        let sep1 = NSBox(); sep1.boxType = .separator
        sep1.widthAnchor.constraint(equalToConstant: 288).isActive = true
        let sep2 = NSBox(); sep2.boxType = .separator
        sep2.widthAnchor.constraint(equalToConstant: 288).isActive = true

        installButton.title = "安装风扇助手（一次授权）"
        installButton.bezelStyle = .rounded
        installButton.font = .systemFont(ofSize: 11)
        installButton.target = self
        installButton.action = #selector(installTapped)

        let bottom = NSStackView()
        bottom.orientation = .horizontal
        bottom.spacing = 8
        let quit = NSButton(title: "退出", target: self, action: #selector(quitTapped))
        quit.bezelStyle = .rounded
        quit.font = .systemFont(ofSize: 11)
        let spacer2 = NSView()
        spacer2.setContentHuggingPriority(.defaultLow, for: .horizontal)
        bottom.addArrangedSubview(installButton)
        bottom.addArrangedSubview(spacer2)
        bottom.addArrangedSubview(quit)
        bottom.widthAnchor.constraint(equalToConstant: 288).isActive = true

        stack.addArrangedSubview(header)
        stack.addArrangedSubview(rpmLabel)
        stack.addArrangedSubview(modeLabel)
        stack.addArrangedSubview(slider)
        stack.addArrangedSubview(presets)
        stack.setCustomSpacing(2, after: header)
        stack.setCustomSpacing(10, after: rpmLabel)
        stack.setCustomSpacing(12, after: slider)
        stack.addArrangedSubview(sep1)
        stack.setCustomSpacing(14, after: sep1)
        stack.addArrangedSubview(tempsButton)
        stack.setCustomSpacing(6, after: tempsButton)
        stack.addArrangedSubview(tempsStack)
        stack.addArrangedSubview(sep2)

        // 弹性占位：把底部行压到底部，避免 gravity 分布把它浮到中间
        let flex = NSView()
        flex.setContentHuggingPriority(.defaultLow, for: .vertical)
        flex.heightAnchor.constraint(greaterThanOrEqualToConstant: 0).isActive = true
        stack.addArrangedSubview(flex)
        stack.addArrangedSubview(bottom)

        self.view = root
    }

    @objc private func sliderChanged() {
        let v = slider.doubleValue
        setRPMText(v)
        onSlider?(v)
    }
    @objc private func presetChanged() { onPreset?(presets.selectedSegment) }
    @objc private func gearTapped() { onSettings?() }
    @objc private func toggleTemps() {
        tempsHidden.toggle()
        tempsStack.isHidden = tempsHidden
        tempsButton.title = tempsHidden ? "▸ 温度" : "▾ 温度"
    }
    @objc private func installTapped() { onInstall?() }
    @objc private func quitTapped() { onQuit?() }

    func update(fan: FanInfo?, temps: MacTemps?, drives: [DriveInfo],
                helperInstalled: Bool, helperRunning: Bool,
                overrideManualRPM: Double?, overrideAuto: Bool) {
        if let fan = fan {
            let shownRPM: Double
            if let r = overrideManualRPM { shownRPM = r }
            else if overrideAuto { shownRPM = fan.rpm }
            else if fan.mode == "manual" { shownRPM = fan.target }
            else { shownRPM = fan.rpm }
            if !dragging, Date() > suppressLabelUntil {
                rpmLabel.stringValue = String(format: "%.0f RPM", (shownRPM / 10).rounded() * 10)
            }
            slider.minValue = fan.min
            slider.maxValue = fan.max
            if let r = overrideManualRPM {
                if !dragging { slider.doubleValue = min(max(r, fan.min), fan.max) }
                modeLabel.stringValue = "手动 · \(Int(fan.min))–\(Int(fan.max)) RPM"
                presets.selectedSegment = abs(r - fan.min) < 80 ? 0 : (abs(r - fan.max) < 80 ? 2 : -1)
            } else if overrideAuto {
                slider.doubleValue = fan.min
                modeLabel.stringValue = "自动 · \(Int(fan.min))–\(Int(fan.max)) RPM"
                presets.selectedSegment = 1
            } else {
                modeLabel.stringValue = "\(fan.modeText) · \(Int(fan.min))–\(Int(fan.max)) RPM"
                let pos = fan.mode == "auto" ? fan.min : fan.target
                if !dragging, slider.cell?.isHighlighted != true {
                    slider.doubleValue = min(max(pos, fan.min), fan.max)
                }
                if fan.mode == "auto" {
                    presets.selectedSegment = 1
                } else if abs(fan.target - fan.min) < 80 {
                    presets.selectedSegment = 0
                } else if abs(fan.target - fan.max) < 80 {
                    presets.selectedSegment = 2
                } else {
                    presets.selectedSegment = -1
                }
            }
            slider.isEnabled = helperInstalled && helperRunning
        } else {
            rpmLabel.stringValue = "无风扇"
            slider.isEnabled = false
        }

        // 硬盘行：只显示当前已连接（已加入列表）的盘；推出即消失
        for v in diskStack.arrangedSubviews {
            diskStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        if drives.isEmpty {
            let l = NSTextField(labelWithString: "无外接硬盘")
            l.font = .systemFont(ofSize: 11)
            l.textColor = .secondaryLabelColor
            diskStack.addArrangedSubview(l)
        } else {
            for d in drives {
                let cap = d.totalAll > 0 ? "\(gb(d.usedAll)) / \(gb(d.totalAll)) GB" : "未挂载"
                let l = NSTextField(labelWithString: "\(d.name)  \(d.tempText)  ·  \(cap)")
                l.font = .systemFont(ofSize: 11)
                l.textColor = .secondaryLabelColor
                l.lineBreakMode = .byTruncatingTail
                diskStack.addArrangedSubview(l)
            }
        }
        cpuLabel.stringValue = temps?.cpu.map { String(format: "CPU  %.0f°C", $0) } ?? "CPU  --"
        gpuLabel.stringValue = temps?.gpu.map { String(format: "GPU  %.0f°C", $0) } ?? "GPU  --"

        let ready = helperInstalled && helperRunning
        installButton.isHidden = ready
        installButton.title = helperInstalled ? "助手未运行，点此修复" : "安装风扇助手（一次授权）"
        presets.isEnabled = ready
        slider.isEnabled = ready
    }

    func setSliderValue(_ v: Double) {
        slider.doubleValue = min(max(v, slider.minValue), slider.maxValue)
    }

    func setRPMText(_ rpm: Double, hold: Bool = false) {
        rpmLabel.stringValue = String(format: "%.0f RPM", rpm)
        if hold { suppressLabelUntil = Date().addingTimeInterval(2.5) }
    }

    func setPreset(_ idx: Int) { presets.selectedSegment = idx }
}

// MARK: - 设置窗口

final class SettingsWindowController: NSWindowController {
    private let store: DriveStore
    private var connected: [DriveInfo] = []
    var onChanged: (() -> Void)?
    var onUninstall: (() -> Void)?
    var onTutorial: (() -> Void)?

    private let loginSwitch = NSSwitch()
    private let driveStack = NSStackView()
    private let addButton = NSButton()

    init(store: DriveStore) {
        self.store = store
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 480),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "FanGuard 设置"
        w.isReleasedWhenClosed = false
        w.center()
        super.init(window: w)
        buildUI()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func buildUI() {
        guard let content = window?.contentView else { return }
        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.distribution = .fill
        root.spacing = 10
        root.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        root.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            root.topAnchor.constraint(equalTo: content.topAnchor),
            root.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.widthAnchor.constraint(equalToConstant: 400),
        ])

        let general = NSTextField(labelWithString: "通用")
        general.font = .boldSystemFont(ofSize: 13)

        let loginRow = NSStackView()
        loginRow.orientation = .horizontal
        loginRow.spacing = 8
        loginRow.widthAnchor.constraint(equalToConstant: 360).isActive = true
        let loginLabel = NSTextField(labelWithString: "开机自启")
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        loginSwitch.target = self
        loginSwitch.action = #selector(toggleLogin)
        loginRow.addArrangedSubview(loginLabel)
        loginRow.addArrangedSubview(spacer)
        loginRow.addArrangedSubview(loginSwitch)

        let sep = NSBox(); sep.boxType = .separator
        sep.widthAnchor.constraint(equalToConstant: 360).isActive = true

        let drivesTitle = NSTextField(labelWithString: "监控的硬盘")
        drivesTitle.font = .boldSystemFont(ofSize: 13)

        driveStack.orientation = .vertical
        driveStack.alignment = .leading
        driveStack.spacing = 6

        addButton.title = "＋ 添加当前已连接的硬盘"
        addButton.bezelStyle = .rounded
        addButton.font = .systemFont(ofSize: 11)
        addButton.target = self
        addButton.action = #selector(addConnected)

        let note = NSTextField(wrappingLabelWithString: "推出硬盘后，它的数据会自动从面板消失；重新接入会自动出现。")
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor
        note.preferredMaxLayoutWidth = 360

        let close = NSButton(title: "关闭", target: self, action: #selector(closeTapped))
        close.bezelStyle = .rounded

        root.addArrangedSubview(general)
        root.addArrangedSubview(loginRow)
        root.addArrangedSubview(sep)
        root.addArrangedSubview(drivesTitle)
        root.addArrangedSubview(driveStack)
        root.addArrangedSubview(addButton)
        root.addArrangedSubview(note)

        let settingsFlex = NSView()
        settingsFlex.setContentHuggingPriority(.defaultLow, for: .vertical)
        root.addArrangedSubview(settingsFlex)

        let tutorial = NSButton(title: "重新观看教程", target: self, action: #selector(tutorialTapped))
        tutorial.bezelStyle = .rounded
        root.addArrangedSubview(tutorial)

        let uninstall = NSButton(title: "卸载 FanGuard…", target: self, action: #selector(uninstallTapped))
        uninstall.bezelStyle = .rounded
        uninstall.hasDestructiveAction = true
        root.addArrangedSubview(uninstall)

        root.addArrangedSubview(close)
    }

    func present(connected: [DriveInfo]) {
        self.connected = connected
        reload()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func reload() {
        loginSwitch.state = LoginItem.enabled ? .on : .off
        for v in driveStack.arrangedSubviews {
            driveStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        if store.entries.isEmpty {
            let l = NSTextField(labelWithString: "尚未添加硬盘")
            l.font = .systemFont(ofSize: 11)
            l.textColor = .secondaryLabelColor
            driveStack.addArrangedSubview(l)
        }
        for e in store.entries {
            let online = connected.contains { $0.id == e.id }
            let row = NSStackView()
            row.orientation = .horizontal
            row.spacing = 8
            row.widthAnchor.constraint(equalToConstant: 360).isActive = true

            let name = NSTextField(labelWithString: e.name)
            name.lineBreakMode = .byTruncatingTail
            name.font = .systemFont(ofSize: 12)
            let status = NSTextField(labelWithString: online ? "已连接" : "未接入")
            status.font = .systemFont(ofSize: 11)
            status.textColor = online ? .systemGreen : .secondaryLabelColor
            let remove = NSButton(title: "移除", target: self, action: #selector(removeDrive(_:)))
            remove.identifier = NSUserInterfaceItemIdentifier(e.id)
            remove.bezelStyle = .rounded
            remove.font = .systemFont(ofSize: 11)

            let spacer = NSView()
            spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
            row.addArrangedSubview(name)
            row.addArrangedSubview(spacer)
            row.addArrangedSubview(status)
            row.addArrangedSubview(remove)
            driveStack.addArrangedSubview(row)
        }
        addButton.isEnabled = connected.contains { !store.contains($0.id) }
    }

    @objc private func toggleLogin() {
        LoginItem.set(loginSwitch.state == .on)
    }

    @objc private func addConnected() {
        for d in connected where !store.contains(d.id) {
            store.add(DriveStore.Entry(id: d.id, name: d.name))
        }
        reload()
        onChanged?()
    }

    @objc private func removeDrive(_ sender: NSButton) {
        if let id = sender.identifier?.rawValue {
            store.remove(id)
            reload()
            onChanged?()
        }
    }

    @objc private func tutorialTapped() { onTutorial?() }
    @objc private func uninstallTapped() { onUninstall?() }
    @objc private func closeTapped() { window?.close() }
}

// MARK: - 新手教程

final class TutorialWindowController: NSWindowController, NSWindowDelegate {
    var onFinish: (() -> Void)?
    private var finished = false
    private var page = 0

    private struct Page {
        let symbol: String
        let title: String
        let body: String
    }

    private let pages: [Page] = [
        Page(symbol: "fan", title: "欢迎使用 FanGuard",
             body: "FanGuard 常驻在菜单栏，帮你控制 Mac 风扇，并随时查看外接硬盘的温度与容量。"),
        Page(symbol: "slider.horizontal.3", title: "调风扇",
             body: "菜单栏显示实时转速。点一下打开面板：拖动滑块即可调速，也可以用「静音 / 自动 / 游戏」三个预设。"),
        Page(symbol: "thermometer.medium", title: "看温度",
             body: "面板里点「▸ 温度」展开：Mac 的 CPU / GPU 温度，以及每块已连接外接硬盘的温度和容量。"),
        Page(symbol: "externaldrive", title: "外接硬盘",
             body: "设置里可以添加或移除要监控的硬盘。推出硬盘后数据自动消失，重新接入会自动出现。"),
        Page(symbol: "gearshape", title: "设置与首次授权",
             body: "点面板右上角的 ⚙ 进入设置：开机自启、管理硬盘、重看教程、卸载。\n第一次调速会要求安装一次风扇助手，只需授权一次。"),
    ]

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let bodyLabel = NSTextField(wrappingLabelWithString: "")
    private let pageLabel = NSTextField(labelWithString: "")
    private let prevButton = NSButton()
    private let nextButton = NSButton()

    init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 400),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "FanGuard 新手教程"
        w.isReleasedWhenClosed = false
        w.center()
        super.init(window: w)
        w.delegate = self
        buildUI()
        render()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func buildUI() {
        guard let content = window?.contentView else { return }
        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.distribution = .fill
        root.spacing = 12
        root.edgeInsets = NSEdgeInsets(top: 28, left: 28, bottom: 24, right: 28)
        root.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            root.topAnchor.constraint(equalTo: content.topAnchor),
            root.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.widthAnchor.constraint(equalToConstant: 440),
        ])

        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.widthAnchor.constraint(equalToConstant: 44).isActive = true
        iconView.heightAnchor.constraint(equalToConstant: 44).isActive = true

        titleLabel.font = .systemFont(ofSize: 20, weight: .semibold)
        bodyLabel.font = .systemFont(ofSize: 13)
        bodyLabel.textColor = .secondaryLabelColor
        bodyLabel.preferredMaxLayoutWidth = 384
        bodyLabel.widthAnchor.constraint(equalToConstant: 384).isActive = true

        pageLabel.font = .systemFont(ofSize: 11)
        pageLabel.textColor = .tertiaryLabelColor

        prevButton.title = "上一步"
        prevButton.bezelStyle = .rounded
        prevButton.target = self
        prevButton.action = #selector(prevTapped)

        nextButton.title = "下一步"
        nextButton.bezelStyle = .rounded
        nextButton.keyEquivalent = "\r"
        nextButton.target = self
        nextButton.action = #selector(nextTapped)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let bottom = NSStackView()
        bottom.orientation = .horizontal
        bottom.spacing = 8
        bottom.widthAnchor.constraint(equalToConstant: 384).isActive = true
        bottom.addArrangedSubview(pageLabel)
        bottom.addArrangedSubview(spacer)
        bottom.addArrangedSubview(prevButton)
        bottom.addArrangedSubview(nextButton)

        let flex = NSView()
        flex.setContentHuggingPriority(.defaultLow, for: .vertical)

        root.addArrangedSubview(iconView)
        root.addArrangedSubview(titleLabel)
        root.addArrangedSubview(bodyLabel)
        root.addArrangedSubview(flex)
        root.addArrangedSubview(bottom)
    }

    private func render() {
        let p = pages[page]
        iconView.image = NSImage(systemSymbolName: p.symbol, accessibilityDescription: nil)
        iconView.contentTintColor = .controlAccentColor
        titleLabel.stringValue = p.title
        bodyLabel.stringValue = p.body
        pageLabel.stringValue = "\(page + 1) / \(pages.count)"
        prevButton.isEnabled = page > 0
        nextButton.title = page == pages.count - 1 ? "开始使用" : "下一步"
    }

    @objc private func prevTapped() {
        guard page > 0 else { return }
        page -= 1
        render()
    }

    @objc private func nextTapped() {
        if page < pages.count - 1 {
            page += 1
            render()
        } else {
            window?.close()
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard !finished else { return }
        finished = true
        onFinish?()
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var panel: FanPanelVC!
    private var settings: SettingsWindowController!
    private var timer: Timer?
    private let helper = FanHelper()
    private let store = DriveStore()
    private var tutorial: TutorialWindowController?
    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?

    private var fan: FanInfo?
    private var temps: MacTemps?
    private var allDrives: [DriveInfo] = []
    private var tick = 0

    private var userMode: String?
    private var userRPM: Double = 0
    private var userTime = Date.distantPast
    private var mismatchSince: Date?

    // 模式防抖：连续 2 次读到同一模式才切换显示
    private var stableMode: String?
    private var pendingMode: String?
    private var pendingCount = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "fan", accessibilityDescription: "风扇")
            button.imagePosition = .imageLeading
            button.title = " –"
            button.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            button.target = self
            button.action = #selector(togglePopover)
            button.sendAction(on: [.leftMouseUp])
        }

        panel = FanPanelVC()
        panel.loadViewIfNeeded()
        panel.onSlider = { [weak self] rpm in
            guard let self, self.helper.installed, let fan = self.fan else { return }
            self.userMode = "manual"; self.userRPM = rpm; self.userTime = Date()
            self.helper.setManual(rpm)
            self.panel.setSliderValue(rpm)
            self.panel.setPreset(abs(rpm - fan.min) < 80 ? 0 : (abs(rpm - fan.max) < 80 ? 2 : -1))
        }
        panel.onPreset = { [weak self] idx in
            guard let self, self.helper.installed, let fan = self.fan else { return }
            switch idx {
            case 0:
                self.userMode = "manual"; self.userRPM = fan.min; self.userTime = Date()
                self.helper.setManual(fan.min)
                self.panel.setSliderValue(fan.min); self.panel.setPreset(0)
                self.panel.setRPMText(fan.min, hold: true)
            case 1:
                self.userMode = "auto"; self.userTime = Date()
                self.helper.setAuto()
                self.panel.setSliderValue(fan.min); self.panel.setPreset(1)
                self.panel.setRPMText(fan.min, hold: true)
            case 2:
                self.userMode = "manual"; self.userRPM = fan.max; self.userTime = Date()
                self.helper.setManual(fan.max)
                self.panel.setSliderValue(fan.max); self.panel.setPreset(2)
                self.panel.setRPMText(fan.max, hold: true)
            default: break
            }
        }
        panel.onInstall = { [weak self] in self?.installHelper() }
        panel.onQuit = { [weak self] in
            self?.helper.setAuto()
            NSApp.terminate(nil)
        }
        panel.onSettings = { [weak self] in
            guard let self else { return }
            self.settings.present(connected: self.allDrives)
        }

        settings = SettingsWindowController(store: store)
        settings.onChanged = { [weak self] in self?.refresh() }
        settings.onUninstall = { [weak self] in self?.confirmUninstall() }
        settings.onTutorial = { [weak self] in self?.showTutorial() }

        popover = NSPopover()
        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = panel
        popover.contentSize = NSSize(width: 320, height: 340)

        // 点到别的 App / 桌面时自动收起（`.transient` 在部分场景不触发）
        NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil, queue: .main) { [weak self] _ in
            self?.popover?.performClose(nil)
        }

        // Esc 关闭
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53, self?.popover?.isShown == true {
                self?.popover?.performClose(nil)
                return nil
            }
            return event
        }

        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: kPollFast, repeats: true) { [weak self] _ in
            self?.refresh()
        }

        // 改名后刷新开机自启项里的 App 路径
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            if LoginItem.enabled { LoginItem.set(false); LoginItem.set(true) }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self else { return }
            if !UserDefaults.standard.bool(forKey: "seenTutorial") {
                self.showTutorial()
            } else if !self.helper.installed {
                self.promptInstall()
            }
        }
        logLine("FanGuard 启动")
    }

    @objc private func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
            startDismissMonitors()
        }
    }

    // MARK: 点击外部收起

    private func startDismissMonitors() {
        stopDismissMonitors()
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.closeIfClickOutside()
        }
        localClickMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            self?.closeIfClickOutside()
            return event
        }
    }

    private func stopDismissMonitors() {
        if let m = globalClickMonitor { NSEvent.removeMonitor(m) }
        if let m = localClickMonitor { NSEvent.removeMonitor(m) }
        globalClickMonitor = nil
        localClickMonitor = nil
    }

    private func closeIfClickOutside() {
        guard popover.isShown, let win = popover.contentViewController?.view.window else { return }
        let loc = NSEvent.mouseLocation
        if win.frame.contains(loc) { return }
        // 点在菜单栏风扇图标上时不在这里处理，交给按钮自身的 toggle
        if let btnWin = statusItem.button?.window, btnWin.frame.contains(loc) { return }
        popover.performClose(nil)
    }

    func popoverDidClose(_ notification: Notification) {
        stopDismissMonitors()
    }

    private func refresh() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let fan = readFanInfo()
            let temps = readMacTemps()
            var drives: [DriveInfo]? = nil
            if self.tick % Int(kPollDrives / kPollFast) == 0 {
                let d = readConnectedDrives()
                drives = d
            }
            self.tick += 1
            DispatchQueue.main.async {
                if let fan = fan {
                    self.fan = fan
                    if self.stableMode == fan.mode {
                        self.pendingCount = 0
                    } else if self.pendingMode == fan.mode {
                        self.pendingCount += 1
                    } else {
                        self.pendingMode = fan.mode
                        self.pendingCount = 1
                    }
                    if self.stableMode == nil || self.pendingCount >= 3 {
                        self.stableMode = fan.mode
                        self.pendingCount = 0
                    }
                }
                if let temps = temps { self.temps = temps }
                if let drives = drives {
                    self.allDrives = drives
                    self.store.seedIfNeeded(from: drives)
                }
                // 只有"用户明确要手动"或"启动时本来就是手动"才维持手动；
                // 选择自动时绝不写手动，否则会把自动顶回手动。
                if self.helper.installed, let f = self.fan {
                    if self.userMode == "manual" {
                        self.helper.heartbeat(self.userRPM)
                    } else if self.userMode == nil, self.stableMode == "manual" {
                        self.helper.heartbeat(f.target > 0 ? f.target : f.rpm)
                    }
                }
                self.updateUI()
            }
        }
    }

    private func updateUI() {
        if let button = statusItem.button {
            let title = fan.map { String(format: "%4.0f", $0.rpm).replacingOccurrences(of: " ", with: "\u{2007}") } ?? " –"
            button.title = title
            button.toolTip = fan.map { "\($0.modeText) · \(Int($0.rpm)) RPM" } ?? ""
        }
        let shown = allDrives.filter { store.contains($0.id) }
        let (manualRPM, autoMode) = overrideState()
        var displayFan = fan
        if let sm = stableMode { displayFan?.mode = sm }
        panel.update(fan: displayFan, temps: temps, drives: shown,
                     helperInstalled: helper.installed, helperRunning: helper.running,
                     overrideManualRPM: manualRPM, overrideAuto: autoMode)
    }

    private func overrideState() -> (Double?, Bool) {
        guard let m = userMode else { return (nil, false) }
        let matches: Bool
        switch m {
        case "manual":
            matches = (stableMode == "manual" && abs((fan?.target ?? -9999) - userRPM) < 80)
        case "auto":
            matches = (stableMode == "auto")
        default:
            matches = false
        }
        if matches {
            mismatchSince = nil
        } else {
            if mismatchSince == nil { mismatchSince = Date() }
            if Date().timeIntervalSince(mismatchSince!) > 15 {
                userMode = nil
                mismatchSince = nil
                return (nil, false)
            }
        }
        return (m == "manual" ? userRPM : nil, m == "auto")
    }

    private func showTutorial() {
        if tutorial == nil {
            let t = TutorialWindowController()
            t.onFinish = { [weak self] in
                guard let self else { return }
                UserDefaults.standard.set(true, forKey: "seenTutorial")
                self.tutorial = nil
                if !self.helper.installed { self.promptInstall() }
            }
            tutorial = t
        }
        tutorial?.showWindow(nil)
        tutorial?.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func promptInstall() {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "安装风扇助手（只需一次）"
        a.informativeText = "macOS 要求风扇调速由系统助手完成。\n\n输入一次管理员密码后，以后拖滑块、切模式都不再询问——和 Macs Fan Control 一样。"
        a.alertStyle = .informational
        a.addButton(withTitle: "安装")
        a.addButton(withTitle: "稍后")
        if a.runModal() == .alertFirstButtonReturn { installHelper() }
    }

    private func installHelper() {
        helper.install { [weak self] ok, msg in
            guard let self else { return }
            if ok {
                logLine("风扇助手安装成功")
                self.helper.setAuto()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.refresh() }
            } else {
                let alert = NSAlert()
                alert.messageText = "风扇助手安装失败"
                var text = msg.isEmpty ? "已取消或权限不足" : msg
                if let log = try? String(contentsOfFile: "/tmp/diskgard-install.log", encoding: .utf8) {
                    let tail = log.split(separator: "\n").suffix(8).joined(separator: "\n")
                    if !tail.isEmpty { text += "\n\n安装日志：\n" + tail }
                }
                let scriptPath = Bundle.main.resourceURL?.appendingPathComponent("install-fan-helper.sh").path ?? ""
                text += "\n\n也可以手动执行：\nsudo bash \"" + scriptPath + "\""
                alert.informativeText = text
                alert.runModal()
            }
            self.refresh()
        }
    }

    private func confirmUninstall() {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "卸载 FanGuard？"
        a.informativeText = "将移除：\n• 风扇助手（系统守护进程，并恢复风扇自动）\n• 开机自启项\n• 硬盘列表与配置\n• 日志\n• FanGuard.app 本身\n\n此操作不可恢复。"
        a.alertStyle = .warning
        let un = a.addButton(withTitle: "卸载")
        un.hasDestructiveAction = true
        a.addButton(withTitle: "取消")
        if a.runModal() == .alertFirstButtonReturn { performUninstall() }
    }

    private func performUninstall() {
        let finish: () -> Void = {
            LoginItem.set(false)
            UserDefaults.standard.removePersistentDomain(forName: Bundle.main.bundleIdentifier ?? "com.local.diskguard")
            let fm = FileManager.default
            let home = NSHomeDirectory()
            for p in ["/tmp/diskgard-fan.conf", "/tmp/diskgard-fan.alive",
                      home + "/Library/Logs/FanGuard.log",
                      home + "/Library/Logs/DiskGuard.log",
                      home + "/Library/Preferences/com.local.diskguard.plist",
                      home + "/Library/Saved Application State/com.local.diskguard.savedState"] {
                try? fm.removeItem(atPath: p)
            }
            // 退出后删除 App 自身
            let path = Bundle.main.bundlePath
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", "(sleep 1.5; rm -rf '\(path)') >/dev/null 2>&1 &"]
            try? p.run()
            logLine("已卸载")
            NSApp.terminate(nil)
        }

        guard helper.installed,
              let script = Bundle.main.resourceURL?.appendingPathComponent("uninstall-fan-helper.sh").path else {
            finish()
            return
        }
        let inner = "/bin/bash '\(script)'"
        let escaped = inner
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let apple = "do shell script \"\(escaped)\" with prompt \"卸载 FanGuard 风扇助手\" with administrator privileges"
        DispatchQueue.global().async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = ["-e", apple]
            let errPipe = Pipe()
            p.standardError = errPipe
            var ok = false
            var msg = ""
            do {
                try p.run()
                p.waitUntilExit()
                ok = p.terminationStatus == 0
                msg = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            } catch { msg = "无法调用 osascript" }
            DispatchQueue.main.async {
                if ok { finish() }
                else {
                    let a = NSAlert()
                    a.messageText = "卸载失败"
                    a.informativeText = msg.isEmpty ? "已取消或权限不足" : msg
                    a.runModal()
                }
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if helper.installed { helper.setAuto() }
        logLine("FanGuard 退出")
    }
}

// MARK: - 入口

func dumpMode() -> Never {
    if let fan = readFanInfo() {
        print("风扇: \(Int(fan.rpm)) RPM · \(fan.modeText)（\(Int(fan.min))–\(Int(fan.max))）")
    }
    if let t = readMacTemps() {
        print("CPU: \(t.cpu.map { String(format: "%.0f", $0) } ?? "--")°C  GPU: \(t.gpu.map { String(format: "%.0f", $0) } ?? "--")°C")
    }
    for d in readConnectedDrives() {
        print("硬盘: \(d.name) \(d.tempText) · \(gb(d.usedAll)) / \(gb(d.totalAll)) GB · \(d.healthText) [\(d.id)]")
    }
    exit(0)
}

if CommandLine.arguments.contains("--dump") {
    dumpMode()
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
