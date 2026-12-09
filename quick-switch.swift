// Quick Switch：在打开/保存对话框里快速跳到想要的目录。
//
//   quick-switch recent   Ctrl+G：跳到最近激活的 Finder 窗口目录
//   quick-switch pick     Ctrl+Shift+G（search 同 pick，绑在 Ctrl+Option+G）：弹出目录面板（外观仿系统“前往文件夹”），
//                         不输入时列出 Finder 窗口目录，输入关键词时边输边搜，回车跳转
//
// 由 Karabiner-Elements 的 shell_command 直接调用。当前窗口不是文件对话框时，原样补发按下的快捷键。
// 权限沿用 Karabiner-Console-User-Server 的“辅助功能”和“自动化（Finder）”授权。
// 目录清单来自同目录下的 quick-switch-search.sh --list，扫描范围在 ~/.config/quick-switch/config.sh 里配置，
// 缓存在 ~/Library/Caches/quick-switch/ 目录下。
// 日志：~/Library/Logs/quick-switch.log
// 编译：make（即 xcrun swiftc -O quick-switch.swift -o quick-switch）

import AppKit
import ApplicationServices

// 本程序的绝对路径（Karabiner 用绝对路径调用；命令行用相对路径也能解析）
let selfPath = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]))
    .resolvingSymlinksInPath().path
let listScript = (selfPath as NSString).deletingLastPathComponent + "/quick-switch-search.sh"
let home = NSHomeDirectory()
let configPath = ProcessInfo.processInfo.environment["QS_CONFIG"] ?? home + "/.config/quick-switch/config.sh"
let cacheDir = home + "/Library/Caches/quick-switch"
let cacheURL = URL(fileURLWithPath: cacheDir + "/dirs.txt")
try? FileManager.default.createDirectory(atPath: cacheDir, withIntermediateDirectories: true)
let logURL = URL(fileURLWithPath: home + "/Library/Logs/quick-switch.log")
let startTime = Date()

func log(_ msg: String) {
    let ms = Int(Date().timeIntervalSince(startTime) * 1000)
    let df = DateFormatter()
    df.dateFormat = "MM-dd HH:mm:ss.SSS"
    let line = "\(df.string(from: Date())) +\(ms)ms \(msg)\n"
    if let h = try? FileHandle(forWritingTo: logURL) {
        h.seekToEndOfFile()
        h.write(line.data(using: .utf8)!)
        try? h.close()
    } else {
        try? line.write(to: logURL, atomically: true, encoding: .utf8)
    }
}

// MARK: - 辅助功能（AX）

func axAttr(_ e: AXUIElement, _ name: String) -> AnyObject? {
    var v: AnyObject?
    return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
}

func axChildren(_ e: AXUIElement) -> [AXUIElement] {
    (axAttr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? []
}

func axRole(_ e: AXUIElement) -> String {
    (axAttr(e, kAXRoleAttribute) as? String) ?? ""
}

func axWindow(pid: pid_t) -> AXUIElement? {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.5)
    if let w = axAttr(app, kAXFocusedWindowAttribute) {
        return (w as! AXUIElement)
    }
    return (axAttr(app, kAXWindowsAttribute) as? [AXUIElement])?.first
}

// 打开面板是独立窗口，保存面板是挂在窗口上的 sheet；两者顶层都是一个 split group，
// 里面直接放着“位置”弹出按钮和“取消/打开(保存)”按钮。按结构判断，不依赖界面语言。
func isFileDialog(pid: pid_t) -> Bool {
    guard var w = axWindow(pid: pid) else { return false }
    if let sheet = axChildren(w).first(where: { axRole($0) == "AXSheet" }) { w = sheet }
    guard let sg = axChildren(w).first(where: { axRole($0) == "AXSplitGroup" }) else { return false }
    let roles = axChildren(sg).map(axRole)
    return roles.contains("AXPopUpButton") && roles.filter({ $0 == "AXButton" }).count >= 2
}

// 当前窗口的位置和大小（左上角为原点的全局坐标）
func windowFrame(pid: pid_t) -> CGRect? {
    guard let w = axWindow(pid: pid),
          let pv = axAttr(w, kAXPositionAttribute), let sv = axAttr(w, kAXSizeAttribute) else { return nil }
    var p = CGPoint.zero, s = CGSize.zero
    AXValueGetValue(pv as! AXValue, .cgPoint, &p)
    AXValueGetValue(sv as! AXValue, .cgSize, &s)
    return CGRect(origin: p, size: s)
}

// MARK: - 键盘与剪贴板

enum Key: CGKeyCode { case a = 0, g = 5, v = 9, ret = 36 }

func press(_ key: Key, _ flags: CGEventFlags = []) {
    let src = CGEventSource(stateID: .hidSystemState)
    for down in [true, false] {
        let e = CGEvent(keyboardEventSource: src, virtualKey: key.rawValue, keyDown: down)!
        e.flags = flags
        e.post(tap: .cghidEventTap)
    }
}

// 等用户松开修饰键，否则会叠加到后续模拟的按键上（最多等 1 秒）
func waitModifiersReleased() {
    let mask: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand]
    for _ in 0..<100 {
        if CGEventSource.flagsState(.combinedSessionState).intersection(mask).isEmpty { return }
        usleep(10_000)
    }
}

func focusedElement(_ pid: pid_t) -> AXUIElement? {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.3)
    guard let f = axAttr(app, kAXFocusedUIElementAttribute) else { return nil }
    return (f as! AXUIElement)
}

// 打开“前往文件夹”，填入路径并回车。
// 优先用辅助功能接口直接写入输入框；写不进或回车没生效，再退回剪贴板粘贴（完整恢复原剪贴板）。
func goToFolder(_ path: String, pid: pid_t) {
    waitModifiersReleased()
    let before = focusedElement(pid)
    press(.g, [.maskCommand, .maskShift])

    // 等“前往文件夹”的输入框拿到焦点（最多 1 秒），不再固定等待
    var field: AXUIElement?
    for _ in 0..<100 {
        usleep(10_000)
        if let f = focusedElement(pid), ["AXTextField", "AXComboBox"].contains(axRole(f)),
           before.map({ !CFEqual($0, f) }) ?? true {
            field = f
            break
        }
    }

    if let field,
       AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, path as CFString) == .success,
       (axAttr(field, kAXValueAttribute) as? String) == path {
        press(.ret)
        usleep(150_000)
        // 回车后输入框会关闭；焦点还在它上面说明没生效
        if let f = focusedElement(pid), CFEqual(f, field) {
            log("AX value not accepted, fallback to paste")
        } else {
            log("go via AX value")
            return
        }
    } else {
        log("go-to field \(field == nil ? "not found" : "not writable"), fallback to paste")
    }
    pastePath(path)
}

// 用剪贴板粘贴路径（避免中文输入法吞字），结束后完整恢复原剪贴板
func pastePath(_ path: String) {
    let pb = NSPasteboard.general
    let saved: [NSPasteboardItem] = (pb.pasteboardItems ?? []).map { item in
        let copy = NSPasteboardItem()
        for t in item.types { if let d = item.data(forType: t) { copy.setData(d, forType: t) } }
        return copy
    }
    pb.clearContents()
    pb.setString(path, forType: .string)
    // 让剪贴板管理工具忽略这次临时写入
    pb.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))

    press(.a, .maskCommand)
    press(.v, .maskCommand)
    usleep(80_000)
    press(.ret)
    usleep(250_000)

    pb.clearContents()
    if !saved.isEmpty { pb.writeObjects(saved) }
}

// MARK: - Finder 窗口

// 所有有真实路径的 Finder 窗口目录，按最近激活排序、去重（跳过“最近使用”“搜索结果”等虚拟窗口）
func finderPaths() -> [String] {
    func run(_ src: String) -> NSAppleEventDescriptor? {
        var err: NSDictionary?
        let r = NSAppleScript(source: src)?.executeAndReturnError(&err)
        if let err { log("finder script error: \(err)") }
        return err == nil ? r : nil
    }
    var urls: [String] = []
    if let r = run("tell application \"Finder\" to get URL of target of every Finder window"), r.numberOfItems > 0 {
        for i in 1...r.numberOfItems { if let s = r.atIndex(i)?.stringValue { urls.append(s) } }
    } else if let r = run("""
        tell application "Finder"
            set out to {}
            repeat with w in (get every Finder window)
                try
                    set end of out to URL of (get target of w)
                end try
            end repeat
            return out
        end tell
        """), r.numberOfItems > 0 {
        for i in 1...r.numberOfItems { if let s = r.atIndex(i)?.stringValue { urls.append(s) } }
    }
    var seen = Set<String>()
    return urls.compactMap { URL(string: $0)?.path }.filter { seen.insert($0).inserted }
}

// MARK: - 搜索模型

struct Entry {
    let path: String
    let lower: String
    let base: String
    let fromFinder: Bool

    init(_ raw: String, fromFinder: Bool) {
        var p = raw
        if p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        path = p
        lower = p.lowercased()
        base = (lower as NSString).lastPathComponent
        self.fromFinder = fromFinder
    }

    var name: String { path == "/" ? "/" : (path as NSString).lastPathComponent }
    var parentDisplay: String {
        let parent = (path as NSString).deletingLastPathComponent
        if parent == home { return "~" }
        if parent.hasPrefix(home + "/") { return "~" + parent.dropFirst(home.count) }
        return parent
    }
}

final class Model {
    var finder: [Entry] = []
    var finderLoaded = false
    var all: [Entry] = []
    var indexLoaded = false

    // 每个关键词都要出现在路径里，最后一个关键词要出现在目录名里。
    // 排序：Finder 窗口整体优先；各自内部按 目录名完全等于 > 以它开头 > 包含，同档按路径长度。
    func results(for query: String) -> [Entry] {
        let kws = query.lowercased().split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard let last = kws.last else { return finder }
        var seen = Set<String>()
        var scored: [(rank: Int, len: Int, entry: Entry)] = []

        func consider(_ e: Entry, bonus: Int) {
            if seen.contains(e.path) { return }
            for k in kws where !e.lower.contains(k) { return }
            let tier: Int
            if e.base == last { tier = 0 }
            else if e.base.hasPrefix(last) { tier = 1 }
            else if e.base.contains(last) { tier = 2 }
            else { return }
            seen.insert(e.path)
            scored.append((bonus * 10 + tier, e.path.count, e))
        }
        finder.forEach { consider($0, bonus: 0) }
        all.forEach { consider($0, bonus: 1) }
        scored.sort { $0.rank != $1.rank ? $0.rank < $1.rank : $0.len < $1.len }
        return scored.prefix(60).map { $0.entry }
    }

    func setAll(_ paths: [String]) {
        all = paths.map { Entry($0, fromFinder: false) }
        indexLoaded = true
    }
}

// MARK: - 目录索引（缓存 + FSEvents 增量更新）
//
// 目录清单缓存在 dirs.txt，dirs.state 记录上次更新到的 FSEvents 编号。
// 每次打开面板：先用缓存，再向系统回放“上次编号以来”的目录变动，只重列有变动的目录。
// 以下情况退回全量扫描：没有缓存、改了 quick-switch-search.sh、距上次全量超过 24 小时、
// 系统表示变动记录不全、变动目录过多、按了 Cmd+R。

struct IndexState: Codable {
    var eventId: UInt64
    var scriptMtime: Double
    var fullScanAt: Double
}

final class Indexer {
    static let stateURL = URL(fileURLWithPath: cacheDir + "/dirs.state")
    var stateURL: URL { Indexer.stateURL }
    let fullScanInterval: TimeInterval = 24 * 3600
    let maxChangedDirs = 2000
    let maxReplayGap: UInt64 = 3_000_000
    let queue = DispatchQueue(label: "quick-switch.index")

    // 后台更新索引；publish 在主线程调用，可能调用两次（先缓存，后更新结果）
    func update(force: Bool, publish: @escaping ([String]) -> Void) {
        queue.async {
            let cached = (try? String(contentsOf: cacheURL, encoding: .utf8)).map(Indexer.lines)
            if let cached, !force { DispatchQueue.main.async { publish(cached) } }

            let state = (try? Data(contentsOf: self.stateURL)).flatMap { try? JSONDecoder().decode(IndexState.self, from: $0) }
            // 扫描脚本或配置文件任一改动都要全量重建（配置文件删除时取值也会变）
            let scriptMtime = max(Indexer.mtime(listScript), Indexer.mtime(configPath))
            var reason: String?
            if force { reason = "manual" }
            else if cached == nil { reason = "no cache" }
            else if state == nil { reason = "no state" }
            else if state!.scriptMtime != scriptMtime { reason = "search script or config changed" }
            else if Date().timeIntervalSince1970 - state!.fullScanAt > self.fullScanInterval { reason = "older than 24h" }

            if reason == nil, let cached, let state {
                switch self.incremental(cached, state: state, scriptMtime: scriptMtime) {
                case .unchanged: return
                case .updated(let dirs): DispatchQueue.main.async { publish(dirs) }; return
                case .needFull(let why): reason = why
                }
            }
            if let dirs = self.fullScan(reason: reason ?? "?", scriptMtime: scriptMtime) {
                DispatchQueue.main.async { publish(dirs) }
            }
        }
    }

    func fullScan(reason: String, scriptMtime: Double) -> [String]? {
        log("full scan: \(reason)")
        let id = FSEventsGetCurrentEventId() // 扫描前取编号，扫描期间的变动下次会回放到
        guard let dirs = Indexer.list(["--list"]), !dirs.isEmpty else { log("full scan failed"); return nil }
        save(dirs, IndexState(eventId: id, scriptMtime: scriptMtime, fullScanAt: Date().timeIntervalSince1970))
        log("full scan done: \(dirs.count) dirs")
        return dirs
    }

    enum Outcome { case unchanged, updated([String]), needFull(String) }

    func incremental(_ cached: [String], state: IndexState, scriptMtime: Double) -> Outcome {
        let newId = FSEventsGetCurrentEventId()
        // 很久没更新时回放量很大（约 1000 万编号要 2 秒多，再多可能几十秒），不如直接全量扫描（2～5 秒）
        if newId > state.eventId && newId - state.eventId > maxReplayGap {
            return .needFull("event gap \(newId - state.eventId) too large")
        }
        let roots = Indexer.list(["--roots"]) ?? []
        guard let events = Indexer.replay(since: state.eventId, paths: roots) else { return .needFull("fsevents replay timeout") }

        let fatal = UInt32(kFSEventStreamEventFlagRootChanged | kFSEventStreamEventFlagKernelDropped
            | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagEventIdsWrapped)
        var dirs = Set(cached)
        let rootSet = Set(roots)
        var changed = Set<String>(), deep = Set<String>()
        for (raw, flags) in events {
            if flags & fatal != 0 { return .needFull("fsevents flags \(String(flags, radix: 16))") }
            var p = raw
            if p.count > 1 && p.hasSuffix("/") { p.removeLast() }
            // 只关心已在索引里的目录（或根目录）；被排除目录里的变动直接忽略
            guard dirs.contains(p) || rootSet.contains(p) else { continue }
            if flags & UInt32(kFSEventStreamEventFlagMustScanSubDirs) != 0 { deep.insert(p) } else { changed.insert(p) }
        }
        changed.subtract(deep)
        log("fsevents: \(events.count) events, \(changed.count) changed dirs, \(deep.count) deep")
        if changed.count + deep.count > maxChangedDirs { return .needFull("too many changed dirs") }

        var state = state
        state.eventId = newId
        if changed.isEmpty && deep.isEmpty {
            saveState(state)
            return .unchanged
        }

        var removeRoots = Set<String>()   // 要连同子树一起删除的目录
        var addRoots = Set<String>()      // 要连同子树一起加入的目录
        let fm = FileManager.default

        // 不存在了的目录：整棵删掉
        for p in changed.union(deep) where !fm.fileExists(atPath: p) { removeRoots.insert(p) }
        changed.subtract(removeRoots)
        deep.subtract(removeRoots)

        // 子树需要整体重扫的目录：先删子树（保留自身），再整棵加回
        for p in deep {
            dirs = dirs.filter { !$0.hasPrefix(p + "/") }
            addRoots.insert(p)
        }

        // 内容有变动的目录：对比直接子目录，新增的整棵加入，消失的整棵删除
        if !changed.isEmpty {
            var oldChildren: [String: Set<String>] = [:]
            for d in dirs {
                let parent = (d as NSString).deletingLastPathComponent
                if changed.contains(parent) { oldChildren[parent, default: []].insert(d) }
            }
            guard let current = Indexer.list(["--list-children"] + Array(changed)) else { return .needFull("list children failed") }
            var newChildren: [String: Set<String>] = [:]
            for c in current { newChildren[(c as NSString).deletingLastPathComponent, default: []].insert(c) }
            for p in changed {
                let old = oldChildren[p] ?? [], now = newChildren[p] ?? []
                addRoots.formUnion(now.subtracting(old))
                removeRoots.formUnion(old.subtracting(now))
            }
        }

        if !removeRoots.isEmpty {
            dirs = dirs.filter { d in
                !removeRoots.contains(d) && !removeRoots.contains { d.hasPrefix($0 + "/") }
            }
        }
        if !addRoots.isEmpty {
            guard let added = Indexer.list(["--list-under"] + Array(addRoots)) else { return .needFull("list under failed") }
            dirs.formUnion(added)
        }
        log("incremental: +\(addRoots.count) -\(removeRoots.count) roots, \(dirs.count) dirs")
        let result = Array(dirs)
        save(result, state)
        return .updated(result)
    }

    // 先写目录清单再写编号：中途退出时最多重放一次变动，不会漏
    func save(_ dirs: [String], _ state: IndexState) {
        try? (dirs.joined(separator: "\n") + "\n").write(to: cacheURL, atomically: true, encoding: .utf8)
        saveState(state)
    }

    func saveState(_ state: IndexState) {
        if let d = try? JSONEncoder().encode(state) { try? d.write(to: stateURL, options: .atomic) }
    }

    static func lines(_ text: String) -> [String] {
        text.split(separator: "\n").map(String.init)
    }

    static func mtime(_ path: String) -> Double {
        ((try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
    }

    // 调用 quick-switch-search.sh，返回输出的各行；启动失败返回 nil
    static func list(_ args: [String]) -> [String]? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/bash")
        proc.arguments = [listScript] + args
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        guard (try? proc.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        return lines(String(decoding: data, as: UTF8.self))
    }

    // 向系统回放 since 之后这些目录下的文件变动；超时返回 nil
    final class ReplayBox {
        var events: [(String, UInt32)] = []
        let done = DispatchSemaphore(value: 0)
        var finished = false
    }

    static func replay(since: UInt64, paths: [String]) -> [(String, UInt32)]? {
        guard !paths.isEmpty else { return [] }
        let box = ReplayBox()
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(box).toOpaque(),
                                       retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, n, pathsPtr, flagsPtr, _ in
            let box = Unmanaged<ReplayBox>.fromOpaque(info!).takeUnretainedValue()
            let paths = unsafeBitCast(pathsPtr, to: NSArray.self) as? [String] ?? []
            for i in 0..<min(n, paths.count) {
                if flagsPtr[i] & UInt32(kFSEventStreamEventFlagHistoryDone) != 0 {
                    if !box.finished { box.finished = true; box.done.signal() }
                    continue
                }
                box.events.append((paths[i], flagsPtr[i]))
            }
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)
        guard let stream = FSEventStreamCreate(nil, callback, &ctx, paths as CFArray, since, 0, flags) else { return nil }
        let q = DispatchQueue(label: "quick-switch.fsevents")
        FSEventStreamSetDispatchQueue(stream, q)
        FSEventStreamStart(stream)
        let ok = box.done.wait(timeout: .now() + 3) == .success
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        return ok ? q.sync { box.events } : nil
    }
}

// MARK: - 面板视图

final class KeyPanel: NSPanel {
    var onRefresh: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    // Cmd+R 或 Ctrl+R：立即重扫目录（在 sendEvent 拦截，输入框拿不到这个键）
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown,
           [.command, .control].contains(event.modifierFlags.intersection([.command, .control, .option, .shift])),
           event.charactersIgnoringModifiers?.lowercased() == "r" {
            onRefresh?()
            return
        }
        super.sendEvent(event)
    }
}

final class RowView: NSTableRowView {
    override var isEmphasized: Bool { get { true } set {} }
    override func drawSelection(in dirtyRect: NSRect) {
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 8, dy: 1), xRadius: 6, yRadius: 6).fill()
    }
}

// 单行：上级路径灰色 + 目录名正常色，右侧标注来源（仿“前往文件夹”的紧凑列表）
final class Cell: NSTableCellView {
    let label = NSTextField(labelWithString: "")
    let badge = NSTextField(labelWithString: "")
    var entry: Entry?

    override init(frame: NSRect) {
        super.init(frame: frame)
        label.lineBreakMode = .byTruncatingHead
        label.cell?.usesSingleLineMode = true
        badge.font = .systemFont(ofSize: 11)
        badge.alignment = .right
        for v in [label, badge] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        badge.setContentHuggingPriority(.required, for: .horizontal)
        badge.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 22),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: badge.leadingAnchor, constant: -10),
            badge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -22),
            badge.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { render() }
    }

    func show(_ e: Entry) {
        entry = e
        badge.stringValue = e.fromFinder ? "Finder 窗口" : ""
        render()
    }

    private func render() {
        guard let e = entry else { return }
        let selected = backgroundStyle == .emphasized
        let dim = selected ? NSColor.white.withAlphaComponent(0.75) : NSColor.secondaryLabelColor
        let main = selected ? NSColor.white : NSColor.labelColor
        let font = NSFont.systemFont(ofSize: 13)
        var parent = e.parentDisplay
        if parent != "/" { parent += "/" }
        let text = NSMutableAttributedString(string: parent, attributes: [.font: font, .foregroundColor: dim])
        text.append(NSAttributedString(string: e.name, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: main]))
        label.attributedStringValue = text
        badge.textColor = dim
    }
}

// MARK: - 面板控制器

final class Picker: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, NSWindowDelegate {
    let model = Model()
    var indexStamp: Double = 0
    let targetPid: pid_t
    var items: [Entry] = []
    var finishing = false

    let width: CGFloat = 560
    let headerH: CGFloat = 46
    let rowH: CGFloat = 28
    let maxRows = 10
    let radius: CGFloat = 18

    let panel = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 640, height: 60),
                         styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    let effect = NSVisualEffectView()
    let tint = NSBox()
    let glyph = NSImageView()
    let field = NSTextField()
    let separator = NSBox()
    let scroll = NSScrollView()
    let table = NSTableView()
    let hint = NSTextField(labelWithString: "")
    var topLeft = NSPoint.zero

    init(targetPid: pid_t) {
        self.targetPid = targetPid
        super.init()
        buildUI()
        topLeft = Picker.placement(anchor: windowFrame(pid: targetPid), width: width)
        relayout()
    }

    // 面板放在当前窗口偏上的位置、水平居中；没有窗口信息时放在鼠标所在屏幕上方
    static func placement(anchor: CGRect?, width: CGFloat) -> NSPoint {
        let primaryH = NSScreen.screens.first?.frame.maxY ?? 0
        if let a = anchor, a.width > 100, a.height > 100 {
            let top = primaryH - a.minY - min(140, a.height * 0.2)
            return NSPoint(x: a.midX - width / 2, y: top)
        }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main!
        let vf = screen.visibleFrame
        return NSPoint(x: vf.midX - width / 2, y: vf.maxY - vf.height * 0.22)
    }

    func buildUI() {
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.animationBehavior = .none
        panel.delegate = self
        panel.onRefresh = { [weak self] in self?.rescanNow() }

        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        // behindWindow 模糊不受 layer 圆角裁剪，要用 maskImage 才能裁出圆角
        let r = radius
        let mask = NSImage(size: NSSize(width: r * 2 + 1, height: r * 2 + 1), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
            return true
        }
        mask.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r)
        mask.resizingMode = .stretch
        effect.maskImage = mask
        panel.contentView = effect

        // 系统“前往文件夹”面板接近不透明，在模糊层上再铺一层窗口底色
        tint.boxType = .custom
        tint.borderWidth = 0
        tint.fillColor = NSColor.windowBackgroundColor.withAlphaComponent(0.82)
        effect.addSubview(tint)

        glyph.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
        glyph.contentTintColor = .secondaryLabelColor
        effect.addSubview(glyph)

        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 17)
        field.placeholderString = Picker.placeholder
        field.cell?.usesSingleLineMode = true
        field.cell?.lineBreakMode = .byTruncatingTail
        field.delegate = self
        effect.addSubview(field)

        separator.boxType = .separator
        effect.addSubview(separator)

        table.addTableColumn(NSTableColumn(identifier: .init("c")))
        table.headerView = nil
        table.rowHeight = rowH
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.style = .plain
        table.selectionHighlightStyle = .regular
        table.focusRingType = .none
        table.refusesFirstResponder = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(choose)
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        effect.addSubview(scroll)

        hint.font = .systemFont(ofSize: 12)
        hint.textColor = .secondaryLabelColor
        effect.addSubview(hint)
    }

    func show() {
        // 必须激活本进程：输入法（中文等）只服务于前台应用，不激活就只能输入英文
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
        log("panel shown")
        // 兜底：不激活应用时没拿到键盘焦点，就主动激活（选完会切回原应用）
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [self] in
            if !panel.isKeyWindow && !finishing {
                log("panel not key, activating")
                NSApp.activate(ignoringOtherApps: true)
                panel.makeKeyAndOrderFront(nil)
                panel.makeFirstResponder(field)
            }
        }
        loadCachedIndex()
        spawnIndexer(full: false)
        watchIndex()
    }

    var query: String { field.stringValue.trimmingCharacters(in: .whitespaces) }

    func rescanNow() {
        log("rescan requested")
        field.placeholderString = "正在重新扫描目录…"
        spawnIndexer(full: true)
    }

    // 读缓存里的目录清单（后台线程解析）
    func loadCachedIndex() {
        DispatchQueue.global(qos: .userInitiated).async {
            guard let text = try? String(contentsOf: cacheURL, encoding: .utf8) else { return }
            let dirs = Indexer.lines(text)
            DispatchQueue.main.async { [self] in
                model.setAll(dirs)
                field.placeholderString = Picker.placeholder
                if !query.isEmpty { refresh() }
            }
        }
    }

    // 索引更新放在独立进程里跑：选完目录、面板退出后它也会跑完并保存进度
    func spawnIndexer(full: Bool) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "nohup '\(selfPath)' index\(full ? " --full" : "") >/dev/null 2>&1 &"]
        try? p.run()
    }

    // 面板开着时，后台索引更新完（state 文件更新）就重新读缓存
    func watchIndex() {
        indexStamp = Indexer.mtime(Indexer.stateURL.path)
        Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in
            guard let self else { return }
            let m = Indexer.mtime(Indexer.stateURL.path)
            if m != self.indexStamp {
                self.indexStamp = m
                log("index updated, reloading")
                self.loadCachedIndex()
            }
        }
    }

    static let placeholder = "搜索目录（空格分隔多个关键词，⌘R / ⌃R 重新扫描）"

    func setFinder(_ paths: [String]) {
        model.finder = paths.map { Entry($0, fromFinder: true) }
        model.finderLoaded = true
        log("finder paths: \(paths.count)")
        refresh()
    }

    // MARK: 刷新与布局

    func refresh() {
        let prev = table.selectedRow >= 0 && table.selectedRow < items.count ? items[table.selectedRow].path : nil
        items = model.results(for: field.stringValue)
        table.reloadData()
        // 只是结果追加（如索引加载完）时尽量保持原来的选中项
        let keep = prev.flatMap { p in items.firstIndex { $0.path == p } }
        if !items.isEmpty { select(query.isEmpty ? (keep ?? 0) : 0) }
        relayout()
    }

    func relayout() {
        var hintText = ""
        if items.isEmpty {
            if !query.isEmpty { hintText = model.indexLoaded ? "没有匹配的目录" : "正在建立目录索引…" }
            else if model.finderLoaded { hintText = "没有打开的 Finder 窗口，输入关键词搜索目录" }
        }
        hint.stringValue = hintText

        let rows = min(items.count, maxRows)
        let listH: CGFloat = rows > 0 ? CGFloat(rows) * rowH + 12 : (hintText.isEmpty ? 0 : 36)
        let total = headerH + listH

        panel.setFrame(NSRect(x: topLeft.x, y: topLeft.y - total, width: width, height: total), display: true)
        effect.frame = NSRect(x: 0, y: 0, width: width, height: total)
        tint.frame = effect.bounds

        let headerY = total - headerH
        glyph.frame = NSRect(x: 18, y: headerY + (headerH - 18) / 2, width: 18, height: 18)
        field.frame = NSRect(x: 44, y: headerY + (headerH - 22) / 2, width: width - 62, height: 22)

        separator.isHidden = listH == 0
        separator.frame = NSRect(x: 0, y: headerY - 1, width: width, height: 1)

        scroll.isHidden = rows == 0
        scroll.frame = NSRect(x: 0, y: 6, width: width, height: max(0, listH - 12))
        table.tableColumns.first?.width = width

        hint.isHidden = hintText.isEmpty
        hint.frame = NSRect(x: 22, y: 9, width: width - 44, height: 18)

        panel.invalidateShadow()
    }

    func select(_ row: Int) {
        guard !items.isEmpty else { return }
        let r = max(0, min(items.count - 1, row))
        table.selectRowIndexes(IndexSet(integer: r), byExtendingSelection: false)
        table.scrollRowToVisible(r)
    }

    // MARK: 动作

    @objc func choose() {
        let row = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
        guard row >= 0, row < items.count, !finishing else { return }
        finishing = true
        let path = items[row].path
        log("target=\(path)")
        // 先让面板从屏幕上消失（主线程要回到事件循环才会真正撤掉窗口），再在后台跳转
        panel.orderOut(nil)
        let pid = targetPid
        DispatchQueue.global(qos: .userInteractive).async {
            NSRunningApplication(processIdentifier: pid)?.activate()
            for _ in 0..<50 {
                if isFileDialog(pid: pid) { break }
                usleep(20_000)
            }
            goToFolder(path, pid: pid)
            log("done")
            exit(0)
        }
    }

    func cancel(_ why: String) {
        if finishing { return }
        log("cancelled: \(why)")
        // 主动取消时把焦点还给原应用；点到别处导致的失焦则不抢
        if why == "esc" { NSRunningApplication(processIdentifier: targetPid)?.activate() }
        exit(1)
    }

    func controlTextDidChange(_ obj: Notification) { refresh() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.moveDown(_:)): select(table.selectedRow + 1); return true
        case #selector(NSResponder.moveUp(_:)): select(table.selectedRow - 1); return true
        case #selector(NSResponder.insertNewline(_:)): choose(); return true
        case #selector(NSResponder.cancelOperation(_:)): cancel("esc"); return true
        default: return false
        }
    }

    func windowDidResignKey(_ notification: Notification) { cancel("resign key") }

    // MARK: 表格

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { RowView() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("cell")
        let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? Cell) ?? {
            let c = Cell(frame: .zero)
            c.identifier = id
            return c
        }()
        cell.show(items[row])
        return cell
    }
}

// MARK: - 入口

let mode = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "recent"

let usage = """
用法：
  quick-switch recent         跳到最近激活的 Finder 窗口目录（Ctrl+G）
  quick-switch pick           弹出目录面板（Ctrl+Shift+G）
  quick-switch search         同 pick；不在文件对话框时补发的是 Ctrl+Option+G
  quick-switch index [--full] 更新目录索引（默认增量）
  quick-switch paths          显示用到的文件路径
"""

switch mode {
case "recent", "pick", "search", "index": break
case "paths":
    print("""
    程序      \(selfPath)
    扫描脚本  \(listScript)
    配置文件  \(configPath)\(FileManager.default.fileExists(atPath: configPath) ? "" : "（不存在，使用默认值）")
    索引目录  \(cacheDir)
    日志      \(logURL.path)
    """)
    exit(0)
default:
    FileHandle.standardError.write((usage + "\n").data(using: .utf8)!)
    exit(2)
}

// quick-switch index [--full]：在命令行更新目录索引（默认增量，--full 为全量）
if mode == "index" {
    let full = CommandLine.arguments.contains("--full")
    // 同时只跑一个索引进程：增量更新遇到正在跑的就直接退出；全量（--full）排队等前一个跑完
    let lockFd = open(cacheDir + "/index.lock", O_CREAT | O_RDWR, 0o644)
    if flock(lockFd, full ? LOCK_EX : (LOCK_EX | LOCK_NB)) != 0 {
        print("index: another indexer is running")
        exit(0)
    }
    let indexer = Indexer()
    var count = 0
    indexer.update(force: full) { count = $0.count }
    indexer.queue.sync {}                                  // 等后台更新跑完（串行队列）
    RunLoop.main.run(until: Date().addingTimeInterval(0.05)) // 处理主线程上的结果回调
    print("index: \(count) dirs（详情见 ~/Library/Logs/quick-switch.log）")
    exit(0)
}

guard let front = NSWorkspace.shared.frontmostApplication else { exit(1) }
let pid = front.processIdentifier
let dialog = ProcessInfo.processInfo.environment["QS_FORCE_DIALOG"] != nil || isFileDialog(pid: pid) // QS_FORCE_DIALOG 仅用于测试
log("mode=\(mode) front=\(front.localizedName ?? "?") dialog=\(dialog) trusted=\(AXIsProcessTrusted())")

if !dialog {
    // 不是文件对话框：把快捷键还给当前应用（模拟的按键不经过 Karabiner，不会循环）
    switch mode {
    case "pick": press(.g, [.maskControl, .maskShift])
    case "search": press(.g, [.maskControl, .maskAlternate])
    default: press(.g, .maskControl)
    }
    exit(0)
}

if mode == "recent" {
    guard let path = finderPaths().first else {
        log("no Finder window with a real path")
        NSSound.beep()
        usleep(200_000)
        exit(1)
    }
    log("target=\(path)")
    goToFolder(path, pid: pid)
    log("done")
    exit(0)
}

// Finder 路径在后台取，和建界面同时进行；最多等 150ms，让面板一出来就带着列表
var earlyFinder: [String]?
let finderReady = DispatchSemaphore(value: 0)
DispatchQueue.global(qos: .userInteractive).async {
    earlyFinder = finderPaths()
    finderReady.signal()
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let picker = Picker(targetPid: pid)
if finderReady.wait(timeout: .now() + 0.15) == .success {
    picker.setFinder(earlyFinder ?? [])
} else {
    DispatchQueue.global().async {
        finderReady.wait()
        DispatchQueue.main.async { picker.setFinder(earlyFinder ?? []) }
    }
}
picker.show()
app.run()
