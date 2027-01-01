// FanGuard —— 菜单栏风扇控制 + 外接硬盘监控
//
// 菜单栏：小风扇图标 + 实时转速
// 面板：滑块调速 / 静音·自动·游戏 / 温度折叠
// 设置：开机自启 + 外接硬盘列表增删（推出自动隐藏，接入自动出现）

import Cocoa
import Darwin
import Foundation
import CryptoKit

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


// MARK: - 传感器（CPU 各核 / GPU / 内存）

struct SensorReading {
    let key: String
    let name: String
    let group: String
    let value: Double
}

struct SensorSnapshot {
    var readings: [SensorReading] = []

    private func maxValue(prefix: String) -> Double? {
        readings.filter { $0.key.hasPrefix(prefix) }.map { $0.value }.max()
    }
    var pMax: Double? { maxValue(prefix: "Tp") }
    var eMax: Double? { maxValue(prefix: "Te") }
    var gpuMax: Double? { maxValue(prefix: "Tg") }
    var memMax: Double? { maxValue(prefix: "Tm") }
}

let sensorNames: [String: String] = [
    "Tp01": "P-core 1", "Tp05": "P-core 2", "Tp09": "P-core 3", "Tp0D": "P-core 4",
    "Tp0V": "P-core 5", "Tp0Y": "P-core 6", "Tp0b": "P-core 7", "Tp0e": "P-core 8",
    "Te05": "E-core 1", "Te0S": "E-core 2", "Te09": "E-core 3", "Te0H": "E-core 4",
    "Tg1U": "GPU 1", "Tg1k": "GPU 2", "Tg0K": "GPU 3", "Tg0L": "GPU 4",
    "Tg0d": "GPU 5", "Tg0e": "GPU 6", "Tg0j": "GPU 7", "Tg0k": "GPU 8",
    "Tm0p": "Memory 1", "Tm1p": "Memory 2", "Tm2p": "Memory 3",
]

func sensorGroup(_ key: String) -> String {
    if key.hasPrefix("Tp") { return "CPU 性能核" }
    if key.hasPrefix("Te") { return "CPU 能效核" }
    if key.hasPrefix("Tg") { return "GPU" }
    if key.hasPrefix("Tm") { return "内存" }
    return "其他"
}

func readSensors() -> SensorSnapshot? {
    guard let path = fanctlPath(), let data = runProcess(path, ["sensors"]),
          let text = String(data: data, encoding: .utf8) else { return nil }
    var snap = SensorSnapshot()
    for line in text.split(separator: "\n") {
        let parts = line.split(separator: " ")
        guard parts.count == 2, let v = Double(parts[1]) else { continue }
        let key = String(parts[0])
        guard key.hasPrefix("Tp") || key.hasPrefix("Te") ||
              key.hasPrefix("Tg") || key.hasPrefix("Tm") else { continue }
        snap.readings.append(SensorReading(
            key: key,
            name: sensorNames[key] ?? key,
            group: sensorGroup(key),
            value: v))
    }
    snap.readings.sort { $0.key < $1.key }
    return snap
}

// MARK: - 温度控制

struct TempControlSettings {
    var source: String = "avg"
    var startTemp: Double = 55
    var fullTemp: Double = 85

    static func load() -> TempControlSettings {
        let d = UserDefaults.standard
        var s = TempControlSettings()
        if let src = d.string(forKey: "tempControlSource") { s.source = src }
        if d.object(forKey: "tempControlStart") != nil { s.startTemp = d.double(forKey: "tempControlStart") }
        if d.object(forKey: "tempControlFull") != nil { s.fullTemp = d.double(forKey: "tempControlFull") }
        if s.startTemp < 20 { s.startTemp = 55 }
        if s.fullTemp <= s.startTemp { s.fullTemp = s.startTemp + 10 }
        return s
    }

    func save() {
        let d = UserDefaults.standard
        d.set(source, forKey: "tempControlSource")
        d.set(startTemp, forKey: "tempControlStart")
        d.set(fullTemp, forKey: "tempControlFull")
    }
}

let kTempSources: [(id: String, name: String)] = [
    ("avg", "平均（部件最高温）"),
    ("max", "全部最高"),
    ("cpu_p", "CPU 性能核"),
    ("cpu_e", "CPU 能效核"),
    ("gpu", "GPU"),
    ("mem", "内存"),
]

func tempSourceName(_ id: String) -> String {
    kTempSources.first { $0.id == id }?.name ?? id
}

func temperatureForSource(_ sensors: SensorSnapshot?, source: String) -> Double? {
    guard let s = sensors else { return nil }
    let vals = [s.pMax, s.eMax, s.gpuMax, s.memMax].compactMap { $0 }
    switch source {
    case "cpu_p": return s.pMax
    case "cpu_e": return s.eMax
    case "gpu":   return s.gpuMax
    case "mem":   return s.memMax
    case "max":   return vals.max()
    default:
        guard !vals.isEmpty else { return nil }
        return vals.reduce(0, +) / Double(vals.count)
    }
}

func rpmForTemperature(_ temp: Double, settings: TempControlSettings, min minRPM: Double, max maxRPM: Double) -> Double {
    if maxRPM <= minRPM { return minRPM }
    if temp <= settings.startTemp { return minRPM }
    if temp >= settings.fullTemp { return maxRPM }
    let span = max(1, settings.fullTemp - settings.startTemp)
    let ratio = (temp - settings.startTemp) / span
    return minRPM + (maxRPM - minRPM) * ratio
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
        if st.volumes.isEmpty {
            // 瞬时失败（刚唤醒/卷正在挂载）时重试一次
            usleep(250_000)
            st.volumes = readVolumes(diskID: node)
        }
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
    static let ctlPath = "/Library/PrivilegedHelperTools/diskgard-fanctl"
    static let plistPath = "/Library/LaunchDaemons/com.local.diskguard.fan.plist"

    var installed: Bool { FileManager.default.fileExists(atPath: Self.plistPath) }

    private var cachedNeedsUpdate: Bool?

    /// 已安装的助手是否过旧（旧版不识别 M5 的小写模式键）
    var needsUpdate: Bool {
        guard installed else { return false }
        if let c = cachedNeedsUpdate { return c }
        let out = runProcess(Self.ctlPath, ["version"])
            .flatMap { String(data: $0, encoding: .utf8) } ?? ""
        let n = !out.contains("fanctl 3")
        cachedNeedsUpdate = n
        return n
    }

    func resetVersionCache() { cachedNeedsUpdate = nil }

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
    var onMoreSensors: (() -> Void)?

    private let rpmLabel = NSTextField(labelWithString: "-- RPM")
    private let actualLabel = NSTextField(labelWithString: "实际 --")
    private let modeLabel = NSTextField(labelWithString: "")
    private let slider = TrackingSlider()
    private var dragging = false
    private var suppressLabelUntil = Date.distantPast
    private let presets = NSSegmentedControl()
    private let tempsButton = NSButton()
    private let tempsStack = NSStackView()
    private let diskStack = NSStackView()
    private let warnLabel = NSTextField(labelWithString: "⚠︎ 实际转速未响应，可能被系统接管")
    private let pLabel = NSTextField(labelWithString: "CPU 性能核  --")
    private let eLabel = NSTextField(labelWithString: "CPU 能效核  --")
    private let gLabel = NSTextField(labelWithString: "GPU  --")
    private let mLabel = NSTextField(labelWithString: "内存  --")
    private let moreButton = NSButton()
    private let installButton = NSButton()
    private var tempsHidden = false

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 380))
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
        rpmLabel.widthAnchor.constraint(equalToConstant: 200).isActive = true
        warnLabel.font = .systemFont(ofSize: 11)
        warnLabel.textColor = .systemOrange
        warnLabel.isHidden = true
        rpmLabel.setContentHuggingPriority(.required, for: .horizontal)
        actualLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        actualLabel.textColor = .secondaryLabelColor
        actualLabel.alignment = .left
        actualLabel.widthAnchor.constraint(equalToConstant: 80).isActive = true
        actualLabel.setContentHuggingPriority(.required, for: .horizontal)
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

        presets.segmentCount = 4
        presets.setLabel("静音", forSegment: 0)
        presets.setLabel("自动", forSegment: 1)
        presets.setLabel("游戏", forSegment: 2)
        presets.setLabel("温控", forSegment: 3)
        presets.trackingMode = .selectOne
        presets.target = self
        presets.action = #selector(presetChanged)
        presets.selectedSegment = 1
        presets.widthAnchor.constraint(equalToConstant: 288).isActive = true

        tempsButton.title = "▾ 温度"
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
        for l in [pLabel, eLabel, gLabel, mLabel] {
            l.font = .systemFont(ofSize: 11)
            l.textColor = .secondaryLabelColor
            tempsStack.addArrangedSubview(l)
        }
        moreButton.title = "更多传感器…"
        moreButton.isBordered = false
        moreButton.font = .systemFont(ofSize: 11)
        moreButton.target = self
        moreButton.action = #selector(moreSensorsTapped)
        tempsStack.addArrangedSubview(moreButton)
        tempsStack.isHidden = false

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
        let rpmRow = NSStackView()
        rpmRow.orientation = .horizontal
        rpmRow.alignment = .firstBaseline
        rpmRow.spacing = 8
        rpmRow.addArrangedSubview(rpmLabel)
        rpmRow.addArrangedSubview(actualLabel)
        rpmRow.widthAnchor.constraint(equalToConstant: 288).isActive = true
        stack.addArrangedSubview(rpmRow)
        stack.addArrangedSubview(modeLabel)
        stack.addArrangedSubview(warnLabel)
        stack.addArrangedSubview(slider)
        stack.addArrangedSubview(presets)
        stack.setCustomSpacing(2, after: header)
        stack.setCustomSpacing(10, after: rpmRow)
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
    @objc private func moreSensorsTapped() { onMoreSensors?() }
    @objc private func toggleTemps() {
        tempsHidden.toggle()
        tempsStack.isHidden = tempsHidden
        tempsButton.title = tempsHidden ? "▸ 温度" : "▾ 温度"
    }
    @objc private func installTapped() { onInstall?() }
    @objc private func quitTapped() { onQuit?() }

    func update(fan: FanInfo?, temps: MacTemps?, sensors: SensorSnapshot?, drives: [DriveInfo],
                displayRPM: Double, warning: Bool,
                tempControlActive: Bool, tempSourceName: String?,
                tempReading: Double?, tempTargetRPM: Double?,
                helperInstalled: Bool, helperRunning: Bool, helperNeedsUpdate: Bool,
                overrideManualRPM: Double?, overrideAuto: Bool) {
        if let fan = fan {
            // 大号数字 = 设定/目标转速；旁边小数字 = 实际转速
            let targetShown: Double
            if dragging {
                targetShown = slider.doubleValue
            } else if tempControlActive {
                targetShown = tempTargetRPM ?? fan.min
            } else {
                targetShown = fan.target > 0 ? fan.target : displayRPM
            }
            rpmLabel.stringValue = String(format: "%.0f RPM", (targetShown / 10).rounded() * 10)
            actualLabel.stringValue = String(format: "实际 %.0f", displayRPM)
            slider.minValue = fan.min
            slider.maxValue = fan.max
            if tempControlActive {
                if !dragging {
                    slider.doubleValue = min(max(tempTargetRPM ?? fan.min, fan.min), fan.max)
                }
                let t = tempReading.map { String(format: "%.0f°C", $0) } ?? "--"
                modeLabel.stringValue = "温控 · \(tempSourceName ?? "") \(t)"
                presets.selectedSegment = 3
            } else if let r = overrideManualRPM {
                if !dragging { slider.doubleValue = min(max(r, fan.min), fan.max) }
                modeLabel.stringValue = "手动"
                presets.selectedSegment = abs(r - fan.min) < 80 ? 0 : (abs(r - fan.max) < 80 ? 2 : -1)
            } else if overrideAuto {
                slider.doubleValue = fan.min
                modeLabel.stringValue = "自动 · 由系统控制"
                presets.selectedSegment = 1
            } else {
                modeLabel.stringValue = fan.mode == "manual" ? "手动" : "自动 · 由系统控制"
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
                let tempText = d.tempC == nil ? "无温度" : d.tempText
                let l = NSTextField(labelWithString: "\(d.name)  \(tempText)  ·  \(cap)")
                l.font = .systemFont(ofSize: 11)
                l.textColor = .secondaryLabelColor
                l.lineBreakMode = .byTruncatingTail
                if d.tempC == nil { l.toolTip = "该硬盘不提供 SMART 温度" }
                diskStack.addArrangedSubview(l)
            }
        }
        pLabel.stringValue = sensors?.pMax.map { String(format: "CPU 性能核  %.0f°C", $0) } ?? "CPU 性能核  --"
        eLabel.stringValue = sensors?.eMax.map { String(format: "CPU 能效核  %.0f°C", $0) } ?? "CPU 能效核  --"
        gLabel.stringValue = sensors?.gpuMax.map { String(format: "GPU  %.0f°C", $0) } ?? "GPU  --"
        mLabel.stringValue = sensors?.memMax.map { String(format: "内存  %.0f°C", $0) } ?? "内存  --"

        warnLabel.isHidden = !warning
        let ready = helperInstalled && helperRunning && !helperNeedsUpdate
        installButton.isHidden = ready
        if helperNeedsUpdate {
            installButton.title = "更新风扇助手（支持 M5）"
        } else {
            installButton.title = helperInstalled ? "助手未运行，点此修复" : "安装风扇助手（一次授权）"
        }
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
    var onCheckUpdate: (() -> Void)?
    var onDustClean: (() -> Void)?

    private let loginSwitch = NSSwitch()
    private let driveStack = NSStackView()
    private let addButton = NSButton()
    private let tempPopup = NSPopUpButton()
    private let startStepper = NSStepper()
    private let fullStepper = NSStepper()
    private let startValueLabel = NSTextField(labelWithString: "55°C")
    private let fullValueLabel = NSTextField(labelWithString: "85°C")
    private let reportSwitch = NSButton(checkboxWithTitle: "自动发送错误日志到 bob0430.org", target: nil, action: nil)
    private let reportButton = NSButton()
    private let updateButton = NSButton()
    private let autoUpdateSwitch = NSButton(checkboxWithTitle: "启动时自动检查更新", target: nil, action: nil)
    private let dustButton = NSButton()

    init(store: DriveStore) {
        self.store = store
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 980),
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

        let tempTitle = NSTextField(labelWithString: "温度控制")
        tempTitle.font = .boldSystemFont(ofSize: 13)

        tempPopup.removeAllItems()
        for src in kTempSources { tempPopup.addItem(withTitle: src.name) }
        tempPopup.target = self
        tempPopup.action = #selector(tempSettingsChanged)
        tempPopup.widthAnchor.constraint(equalToConstant: 200).isActive = true

        let sourceRow = NSStackView()
        sourceRow.orientation = .horizontal
        sourceRow.spacing = 8
        sourceRow.widthAnchor.constraint(equalToConstant: 360).isActive = true
        let sourceLabel = NSTextField(labelWithString: "感应来源")
        let sourceSpacer = NSView()
        sourceSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        sourceRow.addArrangedSubview(sourceLabel)
        sourceRow.addArrangedSubview(sourceSpacer)
        sourceRow.addArrangedSubview(tempPopup)

        startStepper.minValue = 30
        startStepper.maxValue = 90
        startStepper.increment = 5
        startStepper.valueWraps = false
        startStepper.target = self
        startStepper.action = #selector(tempSettingsChanged)
        fullStepper.minValue = 35
        fullStepper.maxValue = 100
        fullStepper.increment = 5
        fullStepper.valueWraps = false
        fullStepper.target = self
        fullStepper.action = #selector(tempSettingsChanged)

        func tempRow(_ title: String, _ label: NSTextField, _ stepper: NSStepper) -> NSStackView {
            let row = NSStackView()
            row.orientation = .horizontal
            row.spacing = 6
            row.widthAnchor.constraint(equalToConstant: 360).isActive = true
            let l = NSTextField(labelWithString: title)
            let sp = NSView()
            sp.setContentHuggingPriority(.defaultLow, for: .horizontal)
            label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            label.widthAnchor.constraint(equalToConstant: 48).isActive = true
            label.alignment = .right
            row.addArrangedSubview(l)
            row.addArrangedSubview(sp)
            row.addArrangedSubview(label)
            row.addArrangedSubview(stepper)
            return row
        }
        let startRow = tempRow("起始温度", startValueLabel, startStepper)
        let fullRow = tempRow("满转温度", fullValueLabel, fullStepper)

        let tempNote = NSTextField(wrappingLabelWithString: "低于起始温度用最低转速；达到满转温度用最高转速，中间线性过渡。按面板上的「温控」预设生效。")
        tempNote.font = .systemFont(ofSize: 11)
        tempNote.textColor = .secondaryLabelColor
        tempNote.preferredMaxLayoutWidth = 360

        root.addArrangedSubview(tempTitle)
        root.addArrangedSubview(sourceRow)
        root.addArrangedSubview(startRow)
        root.addArrangedSubview(fullRow)
        root.addArrangedSubview(tempNote)

        let reportTitle = NSTextField(labelWithString: "错误报告")
        reportTitle.font = .boldSystemFont(ofSize: 13)
        reportSwitch.target = self
        reportSwitch.action = #selector(toggleAutoReport)
        reportSwitch.font = .systemFont(ofSize: 12)
        reportButton.title = "发送诊断日志"
        reportButton.bezelStyle = .rounded
        reportButton.font = .systemFont(ofSize: 11)
        reportButton.target = self
        reportButton.action = #selector(sendReportTapped)
        let reportNote = NSTextField(wrappingLabelWithString: "出错时会自动把版本、macOS 版本、机型和最近日志发到 bob0430.org（不含文件内容）。")
        reportNote.font = .systemFont(ofSize: 11)
        reportNote.textColor = .secondaryLabelColor
        reportNote.preferredMaxLayoutWidth = 360

        root.addArrangedSubview(reportTitle)
        root.addArrangedSubview(reportSwitch)
        root.addArrangedSubview(reportButton)
        root.addArrangedSubview(reportNote)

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

        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        let versionLabel = NSTextField(labelWithString: "FanGuard \(version)（build \(build)）")
        versionLabel.font = .systemFont(ofSize: 11)
        versionLabel.textColor = .tertiaryLabelColor
        root.addArrangedSubview(versionLabel)

        autoUpdateSwitch.target = self
        autoUpdateSwitch.action = #selector(toggleAutoUpdate)
        autoUpdateSwitch.font = .systemFont(ofSize: 12)
        updateButton.title = "检查更新…"
        updateButton.bezelStyle = .rounded
        updateButton.font = .systemFont(ofSize: 11)
        updateButton.target = self
        updateButton.action = #selector(checkUpdateTapped)
        root.addArrangedSubview(autoUpdateSwitch)
        root.addArrangedSubview(updateButton)

        let dustTitle = NSTextField(labelWithString: "除尘清洁")
        dustTitle.font = .boldSystemFont(ofSize: 13)
        dustButton.title = "除尘清洁（满速 60 秒）…"
        dustButton.bezelStyle = .rounded
        dustButton.font = .systemFont(ofSize: 11)
        dustButton.target = self
        dustButton.action = #selector(dustButtonTapped)
        let dustNote = NSTextField(wrappingLabelWithString: "风扇全速运转 60 秒，把风道里的浮尘吹出，结束后自动恢复之前的模式。Mac 风扇是单向电机，不支持倒转。")
        dustNote.font = .systemFont(ofSize: 11)
        dustNote.textColor = .secondaryLabelColor
        dustNote.preferredMaxLayoutWidth = 360
        root.addArrangedSubview(dustTitle)
        root.addArrangedSubview(dustButton)
        root.addArrangedSubview(dustNote)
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
        reportSwitch.state = ErrorReporter.autoEnabled ? .on : .off
        autoUpdateSwitch.state = autoCheckUpdatesEnabled ? .on : .off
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

        let ts = TempControlSettings.load()
        if let idx = kTempSources.firstIndex(where: { $0.id == ts.source }) {
            tempPopup.selectItem(at: idx)
        }
        startStepper.integerValue = Int(ts.startTemp)
        fullStepper.integerValue = Int(ts.fullTemp)
        startValueLabel.stringValue = "\(Int(ts.startTemp))°C"
        fullValueLabel.stringValue = "\(Int(ts.fullTemp))°C"
    }

    @objc private func tempSettingsChanged() {
        var ts = TempControlSettings.load()
        let idx = tempPopup.indexOfSelectedItem
        if idx >= 0 && idx < kTempSources.count { ts.source = kTempSources[idx].id }
        var start = Double(startStepper.integerValue)
        var full = Double(fullStepper.integerValue)
        if start < 30 { start = 30 }
        if start > 90 { start = 90 }
        if full <= start + 4 {
            full = start + 5
            fullStepper.integerValue = Int(full)
        }
        if full > 100 { full = 100 }
        if full <= start + 4 {
            start = full - 5
            startStepper.integerValue = Int(start)
        }
        ts.startTemp = start
        ts.fullTemp = full
        ts.save()
        startValueLabel.stringValue = "\(Int(start))°C"
        fullValueLabel.stringValue = "\(Int(full))°C"
        onChanged?()
    }

    @objc private func toggleAutoUpdate() {
        UserDefaults.standard.set(autoUpdateSwitch.state == .on, forKey: "autoCheckUpdates")
    }

    @objc private func checkUpdateTapped() { onCheckUpdate?() }

    @objc private func dustButtonTapped() { onDustClean?() }

    @objc private func toggleAutoReport() {
        UserDefaults.standard.set(reportSwitch.state == .on, forKey: "autoReportErrors")
    }

    @objc private func sendReportTapped() {
        reportButton.isEnabled = false
        ErrorReporter.send(kind: "manual") { [weak self] ok in
            self?.reportButton.isEnabled = true
            let a = NSAlert()
            a.messageText = ok ? "已发送" : "发送失败"
            a.informativeText = ok ? "诊断日志已发送到 bob0430.org。" : "请检查网络后再试。"
            a.runModal()
        }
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
             body: "菜单栏显示实时转速。点一下打开面板：拖动滑块即可调速，也可以用「静音 / 自动 / 游戏 / 温控」四个预设。"),
        Page(symbol: "thermometer.medium", title: "看温度",
             body: "面板里点「▸ 温度」展开：Mac 的 CPU / GPU 温度，以及每块已连接外接硬盘的温度和容量。"),
        Page(symbol: "externaldrive", title: "外接硬盘",
             body: "设置里可以添加或移除要监控的硬盘。推出硬盘后数据自动消失，重新接入会自动出现。"),
        Page(symbol: "gearshape", title: "设置与首次授权",
             body: "点面板右上角的 ⚙ 进入设置：开机自启、管理硬盘、温度控制、重看教程、卸载。\n第一次调速会要求安装一次风扇助手，只需授权一次。"),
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

// MARK: - 传感器窗口

final class SensorWindowController: NSWindowController {
    private let textView = NSTextView()

    init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 520),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "FanGuard 传感器"
        w.isReleasedWhenClosed = false
        w.center()
        super.init(window: w)
        let scroll = NSScrollView(frame: w.contentView?.bounds ?? .zero)
        scroll.autoresizingMask = [.width, .height]
        scroll.hasVerticalScroller = true
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.textContainerInset = NSSize(width: 12, height: 12)
        scroll.documentView = textView
        w.contentView?.addSubview(scroll)
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(fan: FanInfo?, actualRPM: Double, _ sensors: SensorSnapshot?, drives: [DriveInfo]) {
        var lines: [String] = []
        if let f = fan {
            lines.append("风扇")
            lines.append("  实际  \(String(format: "%.0f", actualRPM)) RPM")
            lines.append("  目标  \(String(format: "%.0f", f.target)) RPM")
            lines.append("  模式  \(f.modeText)")
            lines.append("")
        }
        for g in ["CPU 性能核", "CPU 能效核", "GPU", "内存"] {
            let rs = sensors?.readings.filter { $0.group == g } ?? []
            if rs.isEmpty { continue }
            lines.append(g)
            for r in rs {
                let key = r.key.padding(toLength: 5, withPad: " ", startingAt: 0)
                if r.name == r.key {
                    lines.append("  \(key)  \(String(format: "%.0f", r.value))°C")
                } else {
                    let name = r.name.padding(toLength: 14, withPad: " ", startingAt: 0)
                    lines.append("  \(key)  \(name)  \(String(format: "%.0f", r.value))°C")
                }
            }
            lines.append("")
        }
        if !drives.isEmpty {
            lines.append("外接硬盘")
            for d in drives {
                let cap = d.totalAll > 0 ? "\(gb(d.usedAll)) / \(gb(d.totalAll)) GB" : "未挂载"
                lines.append("  \(d.name)  \(d.tempText)  ·  \(cap)")
            }
        }
        if lines.isEmpty { lines = ["暂无传感器数据"] }
        textView.string = lines.joined(separator: "\n")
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
    private var sensors: SensorSnapshot?
    private var sensorWindow: SensorWindowController?
    private var allDrives: [DriveInfo] = []
    private var tick = 0
    private var updateWindow: UpdateProgressWindowController?
    private var updateInProgress = false
    private var refreshing = false

    private var userMode: String?
    private var userRPM: Double = 0
    private var tempControlEnabled = UserDefaults.standard.bool(forKey: "tempControlEnabled")
    private var tempSettings = TempControlSettings.load()
    private var tempReading: Double?
    private var tempTargetRPM: Double?
    private var smoothedReadings: [String: Double] = [:]
    private var lastTempControlTemp: Double?
    private var tempGoalRPM: Double?
    private var userTime = Date.distantPast
    private var mismatchSince: Date?
    private var displayRPMValue: Double = 0
    private var untrackedSince: Date?
    private var warnUntracked = false

    // 模式防抖：连续 2 次读到同一模式才切换显示
    private var stableMode: String?
    private var pendingMode: String?
    private var pendingCount = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        logLine("didFinishLaunching: 开始")
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        logLine("didFinishLaunching: statusItem 已建")
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "fan", accessibilityDescription: "风扇")
            button.imagePosition = .imageLeading
            button.title = " –"
            button.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            button.target = self
            button.action = #selector(togglePopover)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        logLine("didFinishLaunching: 准备 panel")
        panel = FanPanelVC()
        _ = panel.view
        logLine("didFinishLaunching: panel 已建")
        panel.onSlider = { [weak self] rpm in
            guard let self, self.helper.installed, let fan = self.fan else { return }
            self.disableTempControl()
            self.userMode = "manual"; self.userRPM = rpm; self.userTime = Date()
            self.helper.setManual(rpm)
            self.panel.setSliderValue(rpm)
            self.panel.setPreset(abs(rpm - fan.min) < 80 ? 0 : (abs(rpm - fan.max) < 80 ? 2 : -1))
        }
        panel.onPreset = { [weak self] idx in
            guard let self, self.helper.installed, let fan = self.fan else { return }
            if idx == 3 {
                self.enableTempControl()
                self.panel.setPreset(3)
                return
            }
            self.disableTempControl()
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
        panel.onMoreSensors = { [weak self] in self?.showSensors() }
        panel.onSettings = { [weak self] in
            guard let self else { return }
            self.settings.present(connected: self.allDrives)
        }

        settings = SettingsWindowController(store: store)
        settings.onChanged = { [weak self] in
            guard let self else { return }
            self.tempSettings = TempControlSettings.load()
            self.lastTempControlTemp = nil
            self.tempGoalRPM = nil
            self.refresh()
        }
        settings.onUninstall = { [weak self] in self?.confirmUninstall() }
        settings.onTutorial = { [weak self] in self?.showTutorial() }
        settings.onCheckUpdate = { [weak self] in self?.checkForUpdates(manual: true) }
        settings.onDustClean = { [weak self] in self?.startDustClean() }

        popover = NSPopover()
        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = panel
        popover.contentSize = NSSize(width: 320, height: 380)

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
            } else if self.helper.needsUpdate {
                self.promptUpdateHelper()
            }
        }
        logLine("FanGuard 启动")
        ErrorReporter.heartbeat()
        _ = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in ErrorReporter.heartbeat() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { ErrorReporter.sendCrashIfPending() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.consumeUpdateResult() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 6.0) { [weak self] in
            guard let self else { return }
            if autoCheckUpdatesEnabled { self.checkForUpdates(manual: false) }
        }
    }

    @objc private func togglePopover() {
        guard let button = statusItem.button else { return }
        if NSApp.currentEvent?.type == .rightMouseUp { showStatusMenu(); return }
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
        if refreshing { return }
        refreshing = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let fan = readFanInfo()
            let temps = readMacTemps()
            let sensors = readSensors()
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
                    // 迟滞：变化超过 30 转才更新，避免数字每秒跳动
                    if self.displayRPMValue <= 0 || abs(fan.rpm - self.displayRPMValue) >= 30 {
                        self.displayRPMValue = fan.rpm
                    }
                    if fan.mode == "manual" && (fan.target - fan.rpm) > 500 {
                        if self.untrackedSince == nil { self.untrackedSince = Date() }
                        self.warnUntracked = Date().timeIntervalSince(self.untrackedSince!) > 5
                    } else {
                        self.untrackedSince = nil
                        self.warnUntracked = false
                    }
                }
                if let temps = temps { self.temps = temps }
                if let sensors = sensors { self.sensors = self.smoothedSensorSnapshot(sensors) }
                if let drives = drives {
                    self.allDrives = drives
                    self.store.seedIfNeeded(from: drives)
                }
                if let end = self.dustEndDate {
                    if Date() >= end { self.finishDust() }
                    else { self.dustController?.update(remaining: end.timeIntervalSinceNow, total: 60) }
                }
                // 温控模式：按当前温度与曲线计算目标转速
                if self.tempControlEnabled {
                    let t = temperatureForSource(self.sensors, source: self.tempSettings.source)
                    self.tempReading = t
                    let lo = self.fan?.min ?? kFanMinDefault
                    let hi = self.fan?.max ?? kFanMaxDefault
                    if let t = t {
                        // 回差 1°C：温度变化不足 1°C 不重算目标
                        if self.lastTempControlTemp == nil || abs(t - self.lastTempControlTemp!) >= 2.5 {
                            self.lastTempControlTemp = t
                            self.tempGoalRPM = rpmForTemperature(t, settings: self.tempSettings, min: lo, max: hi)
                        }
                        if let goal = self.tempGoalRPM {
                            if let prev = self.tempTargetRPM {
                                // 每秒最多变 60 RPM，避免忽快忽慢
                                self.tempTargetRPM = prev + max(-60.0, min(60.0, goal - prev))
                            } else {
                                self.tempTargetRPM = goal
                            }
                        } else {
                            self.tempTargetRPM = lo
                        }
                    } else {
                        self.tempTargetRPM = lo
                    }
                } else {
                    self.tempReading = nil
                    self.tempTargetRPM = nil
                    self.lastTempControlTemp = nil
                    self.tempGoalRPM = nil
                }
                if ProcessInfo.processInfo.environment["FANGUARD_TEMP_DEBUG"] == "1" {
                    let line = String(format: "%.2f %.0f %.0f %.0f\n", self.tempReading ?? -1, self.tempGoalRPM ?? -1, self.tempTargetRPM ?? -1, self.fan?.rpm ?? -1)
                    let u = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Logs/FanGuard-temp-debug.log")
                    if let h = try? FileHandle(forWritingTo: u) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close() }
                    else { try? line.write(to: u, atomically: true, encoding: .utf8) }
                }
                // 只有"用户明确要手动"或"启动时本来就是手动"才维持手动；
                // 选择自动时绝不写手动，否则会把自动顶回手动。
                if self.helper.installed, let f = self.fan {
                    if self.tempControlEnabled, let target = self.tempTargetRPM {
                        self.helper.heartbeat(target)
                    } else if self.userMode == "manual" {
                        self.helper.heartbeat(self.userRPM)
                    } else if self.userMode == nil, self.stableMode == "manual" {
                        self.helper.heartbeat(f.target > 0 ? f.target : f.rpm)
                    }
                }
                self.refreshing = false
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
        panel.update(fan: displayFan, temps: temps, sensors: sensors, drives: shown,
                     displayRPM: displayRPMValue, warning: warnUntracked,
                     tempControlActive: tempControlEnabled && helper.installed,
                     tempSourceName: tempSourceName(tempSettings.source),
                     tempReading: tempReading,
                     tempTargetRPM: tempTargetRPM,
                     helperInstalled: helper.installed, helperRunning: helper.running,
                     helperNeedsUpdate: helper.needsUpdate,
                     overrideManualRPM: manualRPM, overrideAuto: autoMode)
        if let sw = sensorWindow, sw.window?.isVisible == true {
            sw.update(fan: displayFan, actualRPM: displayRPMValue, sensors, drives: shown)
        }
    }

    private func enableTempControl() {
        tempControlEnabled = true
        UserDefaults.standard.set(true, forKey: "tempControlEnabled")
        userMode = nil
        lastTempControlTemp = nil
        tempGoalRPM = nil
        tempTargetRPM = nil
        refresh()
    }

    private func smoothedSensorSnapshot(_ raw: SensorSnapshot) -> SensorSnapshot {
        var out = SensorSnapshot()
        var alive = Set<String>()
        for r in raw.readings {
            alive.insert(r.key)
            let prev = smoothedReadings[r.key]
            let v = prev == nil ? r.value : prev! + (r.value - prev!) * 0.10
            smoothedReadings[r.key] = v
            out.readings.append(SensorReading(key: r.key, name: r.name, group: r.group, value: v))
        }
        let stale = smoothedReadings.keys.filter { !alive.contains($0) }
        for k in stale { smoothedReadings.removeValue(forKey: k) }
        out.readings.sort { $0.key < $1.key }
        return out
    }

    private func disableTempControl() {
        if tempControlEnabled {
            tempControlEnabled = false
            UserDefaults.standard.set(false, forKey: "tempControlEnabled")
            lastTempControlTemp = nil
            tempGoalRPM = nil
            tempTargetRPM = nil
        }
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

    private func showSensors() {
        if sensorWindow == nil { sensorWindow = SensorWindowController() }
        let shown = allDrives.filter { store.contains($0.id) }
        var df = fan
        if let sm = stableMode { df?.mode = sm }
        sensorWindow?.update(fan: df, actualRPM: displayRPMValue, sensors, drives: shown)
        sensorWindow?.showWindow(nil)
        sensorWindow?.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func showTutorial() {
        if tutorial == nil {
            let t = TutorialWindowController()
            t.onFinish = { [weak self] in
                guard let self else { return }
                UserDefaults.standard.set(true, forKey: "seenTutorial")
                self.tutorial = nil
                if !self.helper.installed { self.promptInstall() }
                else if self.helper.needsUpdate { self.promptUpdateHelper() }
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

    private func promptUpdateHelper() {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "更新风扇助手（支持 M5）"
        a.informativeText = "检测到旧版助手。\n\n新版会自动识别 M5 使用的小写模式键 F0md；不更新的话，M5 上设置转速可能显示成功但风扇不动。\n\n需要一次管理员授权。"
        a.alertStyle = .informational
        a.addButton(withTitle: "更新")
        a.addButton(withTitle: "稍后")
        if a.runModal() == .alertFirstButtonReturn { installHelper() }
    }

    private func installHelper() {
        helper.install { [weak self] ok, msg in
            guard let self else { return }
            if ok {
                logLine("风扇助手安装成功")
                self.helper.resetVersionCache()
                self.helper.setAuto()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.refresh() }
            } else {
                ErrorReporter.send(kind: "helper-install-failed")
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

    // MARK: - 检查更新 / 软件内更新

    func checkForUpdates(manual: Bool) {
        if updateInProgress { return }
        UpdateChecker.check { [weak self] outcome in
            DispatchQueue.main.async {
                guard let self else { return }
                switch outcome {
                case .upToDate:
                    if manual {
                        NSApp.activate(ignoringOtherApps: true)
                        let a = NSAlert()
                        a.messageText = "已是最新版本"
                        a.informativeText = "当前版本 FanGuard \(UpdateChecker.currentVersion) 已是最新。"
                        a.runModal()
                    }
                case .available(let m):
                    self.promptUpdate(m)
                case .failure(let msg):
                    logLine("检查更新失败：\(msg)")
                    if manual {
                        NSApp.activate(ignoringOtherApps: true)
                        let a = NSAlert()
                        a.messageText = "检查更新失败"
                        a.informativeText = msg
                        a.runModal()
                    }
                }
            }
        }
    }

    private func promptUpdate(_ m: UpdateManifest) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "发现新版本 FanGuard \(m.version)"
        var text = "更新说明：\n"
        if let notes = m.notes, !notes.isEmpty { text += notes.map { "• \($0)" }.joined(separator: "\n") } else { text += "（无更新说明）" }
        if let d = m.date { text += "\n\n发布日期：\(d)" }
        a.informativeText = text
        a.alertStyle = .informational
        a.addButton(withTitle: "立即更新")
        a.addButton(withTitle: "稍后")
        if a.runModal() == .alertFirstButtonReturn { self.startUpdate(m) }
    }

    private func startUpdate(_ m: UpdateManifest) {
        if updateInProgress { return }
        updateInProgress = true
        let w = UpdateProgressWindowController()
        updateWindow = w
        w.setText("正在下载 FanGuard \(m.version)…")
        w.showWindow(nil)
        w.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        logLine("开始更新 \(UpdateChecker.currentVersion) → \(m.version)")

        guard let url = URL(string: m.url), url.scheme == "https" else {
            self.updateFailed("更新地址无效"); return
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        URLSession.shared.dataTask(with: request) { [weak self] data, resp, err in
            DispatchQueue.main.async {
                guard let self else { return }
                if let err = err { self.updateFailed("下载失败：\(err.localizedDescription)"); return }
                guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
                      let data = data, !data.isEmpty else {
                    self.updateFailed("下载失败：服务器没有返回文件"); return
                }
                let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                guard digest.lowercased() == m.sha256.lowercased() else {
                    self.updateFailed("更新包 SHA-256 校验失败，已保留当前版本。"); return
                }
                do {
                    let cache = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Caches/FanGuardUpdate", isDirectory: true)
                    try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
                    let dmg = cache.appendingPathComponent("FanGuard-\(m.version).dmg")
                    try data.write(to: dmg, options: .atomic)
                    self.prepareInstall(m, dmgURL: dmg)
                } catch {
                    self.updateFailed("保存更新包失败：\(error.localizedDescription)")
                }
            }
        }.resume()
    }

    private func prepareInstall(_ m: UpdateManifest, dmgURL: URL) {
        updateWindow?.setText("正在准备更新…")
        helper.setAuto()
        logLine("风扇 -> 自动（更新前）")
        do {
            try launchUpdateHelperScript(dmgPath: dmgURL.path, version: m.version, parentPid: getpid())
        } catch {
            self.updateFailed("无法启动更新助手：\(error.localizedDescription)")
            return
        }
        logLine("更新助手已启动，准备退出 FanGuard")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { NSApp.terminate(nil) }
    }

    private func updateFailed(_ msg: String) {
        updateInProgress = false
        updateWindow?.close()
        updateWindow = nil
        logLine("更新失败：\(msg)")
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = "更新失败"
        a.informativeText = "\(msg)\n\n已保留当前版本 FanGuard \(UpdateChecker.currentVersion)。"
        a.runModal()
    }

    private func consumeUpdateResult() {
        let path = NSHomeDirectory() + "/Library/Logs/FanGuard-update-result.txt"
        guard let txt = try? String(contentsOfFile: path, encoding: .utf8) else { return }
        try? FileManager.default.removeItem(atPath: path)
        let lines = txt.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        if lines.first?.hasPrefix("error") == true {
            let msg = lines.dropFirst().joined(separator: "\n")
            NSApp.activate(ignoringOtherApps: true)
            let a = NSAlert()
            a.messageText = "更新失败"
            a.informativeText = msg + "\n\n已恢复旧版本 FanGuard \(UpdateChecker.currentVersion)。"
            a.runModal()
        } else if lines.first?.hasPrefix("ok") == true {
            if lines.count > 1 { logLine("已更新到 FanGuard \(lines[1])") }
        }
    }

    // MARK: - 除尘清洁（满速）

    private struct DustRestore {
        let tempControl: Bool
        let userMode: String?
        let userRPM: Double
        let stableMode: String?
        let target: Double
    }
    private var dustRestore: DustRestore?
    private var dustEndDate: Date?
    private var dustController: DustWindowController?

    func startDustClean() {
        if dustEndDate != nil { return }
        guard helper.installed, helper.running else {
            NSApp.activate(ignoringOtherApps: true)
            let a = NSAlert()
            a.messageText = "需要先安装风扇助手"
            a.informativeText = "除尘清洁需要风扇助手来把风扇调到满速。请先在面板底部安装。"
            a.runModal()
            return
        }
        guard let f = fan, f.max > 0 else {
            NSApp.activate(ignoringOtherApps: true)
            let a = NSAlert()
            a.messageText = "还没读到风扇数据"
            a.informativeText = "请等一两秒后再试一次。"
            a.runModal()
            return
        }
        dustRestore = DustRestore(tempControl: tempControlEnabled, userMode: userMode,
                                  userRPM: userRPM, stableMode: stableMode, target: f.target)
        tempControlEnabled = false
        UserDefaults.standard.set(false, forKey: "tempControlEnabled")
        lastTempControlTemp = nil
        tempGoalRPM = nil
        tempTargetRPM = nil
        userMode = "manual"
        userRPM = f.max
        userTime = Date()
        helper.setManual(f.max)
        dustEndDate = Date().addingTimeInterval(60)
        let dc = DustWindowController()
        dc.onStop = { [weak self] in self?.finishDust() }
        dustController = dc
        dc.update(remaining: 60, total: 60)
        dc.showWindow(nil)
        dc.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        logLine("开始除尘：满速 \(Int(f.max)) RPM，60 秒")
    }

    private func finishDust() {
        guard let r = dustRestore else { dustEndDate = nil; return }
        dustRestore = nil
        dustEndDate = nil
        dustController?.close()
        dustController = nil
        if r.tempControl {
            enableTempControl()
        } else if r.userMode == "manual" {
            userMode = "manual"; userRPM = r.userRPM; helper.setManual(r.userRPM)
        } else if r.userMode == "auto" {
            userMode = "auto"; helper.setAuto()
        } else if r.stableMode == "manual" {
            userMode = "manual"; userRPM = r.target; helper.setManual(r.target)
        } else {
            userMode = "auto"; helper.setAuto()
        }
        logLine("除尘结束，已恢复之前状态")
    }

    @objc private func dustCleanFromMenu() { startDustClean() }

    @objc private func checkUpdatesFromMenu() { checkForUpdates(manual: true) }
    @objc private func openSettingsFromMenu() { settings.present(connected: allDrives) }
    @objc private func quitFromMenu() { helper.setAuto(); NSApp.terminate(nil) }

    private func showStatusMenu() {
        guard let button = statusItem.button else { return }
        let menu = NSMenu()
        let u = menu.addItem(withTitle: "检查更新…", action: #selector(checkUpdatesFromMenu), keyEquivalent: "")
        u.target = self
        menu.addItem(NSMenuItem.separator())
        let s = menu.addItem(withTitle: "设置…", action: #selector(openSettingsFromMenu), keyEquivalent: "")
        s.target = self
        let d = menu.addItem(withTitle: "除尘清洁（满速 60 秒）…", action: #selector(dustCleanFromMenu), keyEquivalent: "")
        d.target = self
        menu.addItem(NSMenuItem.separator())
        let q = menu.addItem(withTitle: "退出 FanGuard", action: #selector(quitFromMenu), keyEquivalent: "")
        q.target = self
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }

    func applicationWillTerminate(_ notification: Notification) {
        if helper.installed { helper.setAuto() }
        logLine("FanGuard 退出")
    }
}


// MARK: - 启动诊断与崩溃日志

func crashLog(_ msg: String) {
    let line = "[\(ISO8601DateFormatter().string(from: Date()))] CRASH: \(msg)\n"
    let path = NSHomeDirectory() + "/Library/Logs/FanGuard-crash.log"
    if let fh = FileHandle(forWritingAtPath: path) {
        fh.seekToEndOfFile(); fh.write(line.data(using: .utf8)!); try? fh.close()
    } else {
        try? line.data(using: .utf8)!.write(to: URL(fileURLWithPath: path))
    }
}

func installCrashLogger() {
    NSSetUncaughtExceptionHandler { e in
        crashLog("exception \(e.name.rawValue): \(e.reason ?? "")\n\(e.callStackSymbols.prefix(20).joined(separator: "\n"))")
    }
    signal(SIGSEGV) { _ in crashLog("SIGSEGV"); exit(139) }
    signal(SIGABRT) { _ in crashLog("SIGABRT"); exit(134) }
    signal(SIGILL)  { _ in crashLog("SIGILL"); exit(132) }
    signal(SIGTRAP) { _ in crashLog("SIGTRAP"); exit(133) }
    signal(SIGBUS)  { _ in crashLog("SIGBUS"); exit(135) }
}

// MARK: - 错误上报

enum ErrorReporter {
    static let endpoint = URL(string: "https://bob0430.org/api/error-report")!
    static var crashPath: String { NSHomeDirectory() + "/Library/Logs/FanGuard-crash.log" }

    static var autoEnabled: Bool {
        if UserDefaults.standard.object(forKey: "autoReportErrors") == nil { return true }
        return UserDefaults.standard.bool(forKey: "autoReportErrors")
    }

    static func sysctl(_ name: String) -> String {
        var size = 0
        if sysctlbyname(name, nil, &size, nil, 0) != 0 || size <= 0 { return "" }
        var buf = [CChar](repeating: 0, count: size)
        if sysctlbyname(name, &buf, &size, nil, 0) != 0 { return "" }
        return String(cString: buf)
    }

    static func tail(_ path: String, _ lines: Int) -> String {
        guard let t = try? String(contentsOfFile: path, encoding: .utf8) else { return "" }
        return t.split(separator: "\n").suffix(lines).joined(separator: "\n")
    }

    static func post(_ payload: [String: Any], completion: ((Bool) -> Void)? = nil) {
        guard let body = try? JSONSerialization.data(withJSONObject: payload, options: []) else {
            completion?(false); return
        }
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        req.setValue("text/plain;charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = body
        URLSession.shared.dataTask(with: req) { _, resp, err in
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            let ok = err == nil && code >= 200 && code < 300
            DispatchQueue.main.async { completion?(ok) }
        }.resume()
    }

    static func heartbeat() {
        guard autoEnabled else { return }
        post(["kind": "ping", "project": "fanguard", "page": "app"])
    }

    static func send(kind: String, completion: ((Bool) -> Void)? = nil) {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        let model = sysctl("hw.model")
        let arch = sysctl("hw.machine")
        var diagnostic: [String: Any] = [
            "kind": kind,
            "time": ISO8601DateFormatter().string(from: Date()),
            "appVersion": version,
            "build": build,
            "os": os,
            "model": model,
            "arch": arch,
            "fanLog": tail(NSHomeDirectory() + "/Library/Logs/FanGuard.log", 150),
            "crashLog": tail(crashPath, 200),
        ]
        diagnostic["kind"] = kind
        guard let body = try? JSONSerialization.data(withJSONObject: diagnostic, options: [.prettyPrinted, .sortedKeys]),
              let code = String(data: body, encoding: .utf8) else {
            completion?(false); return
        }
        let titles = [
            "crash": "FanGuard 崩溃",
            "helper-install-failed": "FanGuard 安装风扇助手失败",
            "manual": "FanGuard 手动诊断",
        ]
        post([
            "kind": "error",
            "project": "fanguard",
            "title": titles[kind] ?? "FanGuard 诊断 · \(kind)",
            "code": String(code.prefix(40000)),
            "context": "FanGuard \(version) (build \(build)) · \(os) · \(model) · \(arch)",
            "source": "自动上报 · FanGuard \(version) · \(kind)",
        ], completion: completion)
    }

    /// 上次启动如果崩溃，启动时自动把崩溃日志发送到服务器
    static func sendCrashIfPending() {
        guard autoEnabled else { return }
        guard let data = FileManager.default.contents(atPath: crashPath), !data.isEmpty else { return }
        let last = UserDefaults.standard.double(forKey: "lastCrashReportAt")
        if last > 0, Date().timeIntervalSince1970 - last < 1800 { return }
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "lastCrashReportAt")
        send(kind: "crash") { ok in
            if ok { try? FileManager.default.removeItem(atPath: crashPath) }
        }
    }
}


// MARK: - 软件内更新

struct UpdateManifest: Decodable {
    let version: String
    let url: String
    let sha256: String
    let notes: [String]?
    let date: String?
    let build: String?
    let size: Int?
    let page: String?
}

enum UpdateCheckOutcome {
    case upToDate(String)
    case available(UpdateManifest)
    case failure(String)
}

var autoCheckUpdatesEnabled: Bool {
    if UserDefaults.standard.object(forKey: "autoCheckUpdates") == nil { return true }
    return UserDefaults.standard.bool(forKey: "autoCheckUpdates")
}

func fanGuardVersionCompare(_ a: String, _ b: String) -> Int {
    let pa = a.split(separator: ".").map { Int($0) ?? 0 }
    let pb = b.split(separator: ".").map { Int($0) ?? 0 }
    let n = max(pa.count, pb.count)
    for i in 0..<n {
        let x = i < pa.count ? pa[i] : 0
        let y = i < pb.count ? pb[i] : 0
        if x != y { return x < y ? -1 : 1 }
    }
    return 0
}

enum UpdateChecker {
    static let manifestURL = URL(string: "https://bob0430.org/plugins/data/fanguard-update.json")!
    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    static func check(_ completion: @escaping (UpdateCheckOutcome) -> Void) {
        var req = URLRequest(url: manifestURL)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = 15
        URLSession.shared.dataTask(with: req) { data, resp, err in
            if let err = err {
                completion(.failure("网络错误：\(err.localizedDescription)")); return
            }
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let data = data else {
                completion(.failure("服务器返回异常")); return
            }
            do {
                let m = try JSONDecoder().decode(UpdateManifest.self, from: data)
                if fanGuardVersionCompare(m.version, currentVersion) > 0 {
                    completion(.available(m))
                } else {
                    completion(.upToDate(currentVersion))
                }
            } catch {
                completion(.failure("更新清单解析失败：\(error.localizedDescription)"))
            }
        }.resume()
    }
}

final class UpdateProgressWindowController: NSWindowController {
    private let label = NSTextField(labelWithString: "正在检查更新…")
    private let spinner = NSProgressIndicator()

    init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 110),
                         styleMask: [.titled], backing: .buffered, defer: false)
        w.title = "FanGuard 更新"
        w.isReleasedWhenClosed = false
        w.center()
        super.init(window: w)
        guard let content = w.contentView else { return }
        label.font = .systemFont(ofSize: 13)
        label.alignment = .center
        label.frame = NSRect(x: 16, y: 62, width: 328, height: 22)
        label.autoresizingMask = [.width]
        spinner.style = .spinning
        spinner.controlSize = .regular
        spinner.frame = NSRect(x: 164, y: 16, width: 32, height: 32)
        spinner.startAnimation(nil)
        content.addSubview(label)
        content.addSubview(spinner)
    }

    required init?(coder: NSCoder) { fatalError() }

    func setText(_ s: String) { label.stringValue = s }
}


final class DustWindowController: NSWindowController {
    private let label = NSTextField(wrappingLabelWithString: "正在除尘：风扇全速运转中…")
    private let bar = NSProgressIndicator()
    var onStop: (() -> Void)?

    init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 150),
                         styleMask: [.titled], backing: .buffered, defer: false)
        w.title = "FanGuard 除尘"
        w.isReleasedWhenClosed = false
        w.center()
        super.init(window: w)
        guard let content = w.contentView else { return }
        label.font = .systemFont(ofSize: 13)
        label.frame = NSRect(x: 20, y: 78, width: 360, height: 46)
        label.preferredMaxLayoutWidth = 360
        bar.style = .bar
        bar.isIndeterminate = false
        bar.minValue = 0
        bar.maxValue = 1
        bar.doubleValue = 0
        bar.frame = NSRect(x: 20, y: 56, width: 360, height: 16)
        let stop = NSButton(title: "停止", target: self, action: #selector(stopTapped))
        stop.bezelStyle = .rounded
        stop.frame = NSRect(x: 320, y: 14, width: 60, height: 28)
        content.addSubview(label)
        content.addSubview(bar)
        content.addSubview(stop)
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(remaining: Double, total: Double) {
        label.stringValue = String(format: "正在除尘：还剩 %.0f 秒。\n风扇全速运转中，结束后自动恢复之前的状态。", ceil(remaining))
        bar.doubleValue = max(0, min(1, 1 - remaining / total))
    }

    @objc private func stopTapped() { onStop?() }
}


/// 下载、校验通过后由独立脚本在 App 退出后完成替换；任一步失败都会恢复旧版。
let fanGuardUpdateHelperScript = #"""
#!/bin/bash
set -u

DMG="${1:-}"
NEWVER="${2:-}"
OLDPID="${3:-0}"
APP="/Applications/FanGuard.app"
LOG="$HOME/Library/Logs/FanGuard-update.log"
RESULT="$HOME/Library/Logs/FanGuard-update-result.txt"

mkdir -p "$(dirname "$LOG")" 2>/dev/null || true
log() { printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG" 2>/dev/null; }

MNT=""; STG=""; BAK=""
detach_mnt() { if [ -n "$MNT" ] && [ -d "$MNT" ]; then hdiutil detach "$MNT" -quiet -force >/dev/null 2>&1 || true; fi }

fail() {
  log "FAIL: $1"
  if [ -n "$BAK" ] && [ -d "$BAK" ] && [ ! -d "$APP" ]; then mv "$BAK" "$APP" 2>/dev/null || true; fi
  if [ -n "$STG" ] && [ -d "$STG" ]; then rm -rf "$STG" 2>/dev/null || true; fi
  detach_mnt
  printf 'error\n%s\n' "$1" > "$RESULT"
  [ -d "$APP" ] && open "$APP" >/dev/null 2>&1
  exit 1
}

log "开始更新到 $NEWVER"
[ -n "$DMG" ] && [ -f "$DMG" ] || fail "找不到更新包文件"
if [ "$OLDPID" != "0" ]; then
  for i in $(seq 1 100); do kill -0 "$OLDPID" 2>/dev/null || break; sleep 0.2; done
fi
sleep 0.4

MNT="$(mktemp -d /tmp/fanguard-update-mnt.XXXXXX)" || fail "无法创建临时目录"
if ! hdiutil attach -nobrowse -readonly -mountpoint "$MNT" "$DMG" >/dev/null 2>&1; then fail "无法挂载更新包"; fi
[ -d "$MNT/FanGuard.app" ] || fail "更新包里没有 FanGuard.app"
MVER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$MNT/FanGuard.app/Contents/Info.plist" 2>/dev/null || true)"
if [ "$MVER" != "$NEWVER" ]; then fail "更新包版本不符（$MVER）"; fi

STG="/Applications/.FanGuard.update.$$"
rm -rf "$STG" 2>/dev/null || true
if ! ditto "$MNT/FanGuard.app" "$STG" 2>/dev/null; then fail "复制新版到 Applications 失败（权限？）"; fi
xattr -dr com.apple.quarantine "$STG" 2>/dev/null || true

BAK="/Applications/.FanGuard.old.$$"
if ! mv "$APP" "$BAK" 2>/dev/null; then fail "无法移开旧版（权限？）"; fi
if ! mv "$STG" "$APP" 2>/dev/null; then fail "无法放入新版"; fi
STG=""
log "已替换为 $NEWVER"

open "$APP" >/dev/null 2>&1 || true
sleep 3
if pgrep -f '/Applications/FanGuard.app/Contents/MacOS/FanGuard' >/dev/null 2>&1; then
  rm -rf "$BAK" 2>/dev/null || true
  BAK=""
  detach_mnt
  printf 'ok\n%s\n' "$NEWVER" > "$RESULT"
  log "OK 更新完成"
  exit 0
fi

rm -rf "$APP" 2>/dev/null || true
if [ -d "$BAK" ]; then mv "$BAK" "$APP" 2>/dev/null || true; BAK=""; fi
fail "新版本没有启动，已恢复旧版"
"""#

func launchUpdateHelperScript(dmgPath: String, version: String, parentPid: Int32) throws {
    let cache = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Caches/FanGuardUpdate", isDirectory: true)
    try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
    let path = cache.appendingPathComponent("update-helper.sh")
    try fanGuardUpdateHelperScript.write(to: path, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.path)
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/nohup")
    p.arguments = ["/bin/bash", path.path, dmgPath, version, String(parentPid)]
    p.standardInput = FileHandle.nullDevice
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    try p.run()
}


// MARK: - 入口

func dumpMode() -> Never {
    if let fan = readFanInfo() {
        print("风扇: \(Int(fan.rpm)) RPM · \(fan.modeText)（\(Int(fan.min))–\(Int(fan.max))）")
    }
    if let t = readMacTemps() {
        print("CPU: \(t.cpu.map { String(format: "%.0f", $0) } ?? "--")°C  GPU: \(t.gpu.map { String(format: "%.0f", $0) } ?? "--")°C")
    }
    if let sn = readSensors() {
        func f(_ v: Double?) -> String { v.map { String(format: "%.0f", $0) } ?? "--" }
        print("传感器: CPU-P \(f(sn.pMax))°C  CPU-E \(f(sn.eMax))°C  GPU \(f(sn.gpuMax))°C  内存 \(f(sn.memMax))°C")
    }
    for d in readConnectedDrives() {
        print("硬盘: \(d.name) \(d.tempText) · \(gb(d.usedAll)) / \(gb(d.totalAll)) GB · \(d.healthText) [\(d.id)]")
    }
    exit(0)
}

if CommandLine.arguments.contains("--temptest") {
    var snap = SensorSnapshot()
    snap.readings = [
        SensorReading(key: "Tp01", name: "P-core 1", group: "CPU 性能核", value: 60),
        SensorReading(key: "Te05", name: "E-core 1", group: "CPU 能效核", value: 50),
        SensorReading(key: "Tg0K", name: "GPU 3", group: "GPU", value: 70),
        SensorReading(key: "Tm0p", name: "Memory 1", group: "内存", value: 40),
    ]
    let avg = temperatureForSource(snap, source: "avg") ?? -1
    let mx = temperatureForSource(snap, source: "max") ?? -1
    let ts = TempControlSettings(source: "avg", startTemp: 55, fullTemp: 85)
    let r1 = rpmForTemperature(50, settings: ts, min: 1000, max: 4900)
    let r2 = rpmForTemperature(55, settings: ts, min: 1000, max: 4900)
    let r3 = rpmForTemperature(70, settings: ts, min: 1000, max: 4900)
    let r4 = rpmForTemperature(85, settings: ts, min: 1000, max: 4900)
    print("avg=\(avg) max=\(mx) rpm=\(Int(r1)),\(Int(r2)),\(Int(r3)),\(Int(r4))")
    let ok = avg == 55 && mx == 70 && Int(r1) == 1000 && Int(r2) == 1000 && Int(r3) == 2950 && Int(r4) == 4900
    print("RESULT: \(ok ? "PASS" : "FAIL")")
    exit(ok ? 0 : 1)
}

if CommandLine.arguments.contains("--selftest") {
    let vc = FanPanelVC()
    _ = vc.view
    let sc = SettingsWindowController(store: DriveStore())
    sc.window?.layoutIfNeeded()
    print("panel ok")
    exit(0)
}

if CommandLine.arguments.contains("--report-test") {
    var finished = false
    var ok = false
    ErrorReporter.send(kind: "manual") { r in ok = r; finished = true }
    let deadline = Date().addingTimeInterval(15)
    while !finished && Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }
    print(ok ? "report sent" : "report failed")
    exit(ok ? 0 : 1)
}

if CommandLine.arguments.contains("--dump") {
    dumpMode()
}

installCrashLogger()
logLine("main: \(ProcessInfo.processInfo.operatingSystemVersionString) · \(Bundle.main.bundlePath)")
if CommandLine.arguments.contains("--update-version-test") {
    let cases: [(String, String, Int)] = [
        ("1.6.5", "1.6.4", 1), ("1.6.4", "1.6.4", 0), ("1.7", "1.6.9", 1),
        ("1.6.10", "1.6.9", 1), ("1.6.4", "1.6.5", -1),
    ]
    var ok = true
    for (a, b, want) in cases {
        let got = fanGuardVersionCompare(a, b)
        if got != want { ok = false; print("FAIL", a, b, got) }
    }
    print(ok ? "version compare PASS" : "version compare FAIL")
    exit(ok ? 0 : 1)
}

if CommandLine.arguments.contains("--check-update") {
    let sem = DispatchSemaphore(value: 0)
    var outcome: UpdateCheckOutcome = .failure("timeout")
    UpdateChecker.check { outcome = $0; sem.signal() }
    _ = sem.wait(timeout: .now() + 20)
    switch outcome {
    case .upToDate(let v): print("up-to-date \(v)"); exit(0)
    case .available(let m): print("available \(m.version) sha=\(m.sha256) url=\(m.url)"); exit(0)
    case .failure(let e): print("check failed: \(e)"); exit(1)
    }
}

if CommandLine.arguments.contains("--update-now") {
    let sem = DispatchSemaphore(value: 0)
    var outcome: UpdateCheckOutcome = .failure("timeout")
    UpdateChecker.check { outcome = $0; sem.signal() }
    if sem.wait(timeout: .now() + 20) == .timedOut { print("timeout"); exit(2) }
    guard case .available(let m) = outcome else {
        switch outcome {
        case .upToDate(let v): print("up-to-date \(v)")
        case .failure(let e): print("check failed: \(e)")
        default: break
        }
        exit(0)
    }
    print("updating to \(m.version)…")
    guard let url = URL(string: m.url) else { print("bad url"); exit(2) }
    let sem2 = DispatchSemaphore(value: 0)
    var got: Data?
    var gerr: String?
    URLSession.shared.dataTask(with: url) { d, r, e in
        if let e = e { gerr = e.localizedDescription }
        if let h = r as? HTTPURLResponse, h.statusCode != 200 { gerr = "HTTP \(h.statusCode)" }
        got = d
        sem2.signal()
    }.resume()
    if sem2.wait(timeout: .now() + 120) == .timedOut { print("download timeout"); exit(2) }
    guard let data = got, gerr == nil, !data.isEmpty else { print("download failed: \(gerr ?? "no data")"); exit(2) }
    let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    guard digest.lowercased() == m.sha256.lowercased() else { print("sha mismatch"); exit(3) }
    do {
        let cache = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Caches/FanGuardUpdate", isDirectory: true)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        let dmg = cache.appendingPathComponent("FanGuard-\(m.version).dmg")
        try data.write(to: dmg, options: .atomic)
        FanHelper().setAuto()
        try launchUpdateHelperScript(dmgPath: dmg.path, version: m.version, parentPid: getpid())
    } catch {
        print("update failed: \(error)")
        exit(4)
    }
    print("update helper started; exiting")
    exit(0)
}


let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
logLine("main: 即将 app.run()")
app.run()
logLine("main: app.run() 结束")
