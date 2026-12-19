import AVFoundation
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI

let prefs = UserDefaults.standard

enum Preferences {
    static let defaults: [String: Any] = [
        "delay": 3, "showLens": true, "guides": false, "autoSave": false, "autoFile": false,
        "imageType": "png", "quality": 0.9, "nameFormat": "yyyy-MM-dd HH.mm.ss.SSS",
        "ignoreApps": "", "clipIgnore": "", "shotLimit": 20, "days": 7, "clipLimit": 60,
        "clipOCR": false, "clipOutput": ClipOutput.single.rawValue, "recordCursor": true, "recordClicks": false,
        "mic": false, "fps": 30, "videoLimit": 2160,
        "animationType": "gif", "animationFPS": 10, "animationLimit": 960, "videoCodec": "h264",
        "pinBorder": true, "pinColor": "green", "pinWidth": 1, "pinRadius": 0, "pinWheel": "zoom", "doubleMini": false,
        "autoPinOCR": false, "pinOpacity": 1.0,
        "shelfHover": false, "rackAuto": false, "rackPin": false, "shelfCount": 20, "idle": false, "trayClick": "menu",
        "brush": "箭头", "boardBrush": "画笔", "rememberBrush": false, "strokeWidth": 4.0, "watermark": "SnowAir",
        "ocrLang": "auto", "hotkeyMap": [String: String](), "disabledTools": [String](), "autoCopy": false,
        "audio": false,
        "theme": 0, "keysOff": false, "targetLanguage": "zh-Hans", "toolbarSize": 28,
        "pasteAfterCopy": false, "clipboardPopup": true, "toolbarAlign": "center", "editorKeys": [String: String](),
        "order": [String](),
        "toolbarTheme": "auto", "captureMouse": false, "trailCount": 0, "trayTint": "auto",
        "leftAction": "无", "rightAction": "无", "scrollAction": "无", "gestureModifier": "⌥",
        "askCancel": false, "pinScale": 100, "lensSize": 10, "recordPanel": true, "micID": "", "recordHighlight": false,
    ]
    static func register() { prefs.register(defaults: defaults) }
    static func value(_ key: String) -> String { prefs.string(forKey: key) ?? "" }
    static func matches(_ key: String, app: NSRunningApplication?) -> Bool {
        guard let app else { return false }
        let parts = value(key).split(whereSeparator: { ",，\n".contains($0) }).map {
            $0.trimmingCharacters(in: .whitespaces).lowercased()
        }
        return [app.bundleIdentifier, app.localizedName].compactMap { $0?.lowercased() }.contains { parts.contains($0) }
    }
    static func snapshot() -> [String: Any] {
        Dictionary(uniqueKeysWithValues: defaults.map { ($0.key, prefs.object(forKey: $0.key) ?? $0.value) })
    }
    static func apply(_ object: [String: Any]) throws {
        let ranges: [String: ClosedRange<Double>] = [
            "quality": 0.1...1, "pinOpacity": 0.15...1, "strokeWidth": 1...16, "toolbarSize": 20...40, "delay": 1...60,
            "pinScale": 25...200, "lensSize": 4...24, "clipLimit": 10...300, "shotLimit": 0...100, "shelfCount": 5...60,
            "animationFPS": 1...30, "trailCount": 0...10,
        ]
        for (key, range) in ranges {
            if let value = object[key] as? NSNumber, !range.contains(value.doubleValue) {
                throw Failure("参数超出范围 " + key)
            }
        }
        if let map = object["editorKeys"] as? [String: String],
            map.values.contains(where: { !$0.isEmpty && !Tool.letters.prefix(26).contains($0) })
        {
            throw Failure("编辑器按键无效。")
        }
        for (key, value) in object {
            guard let def = defaults[key] else { continue }
            switch def {
            case is String: guard value is String else { throw Failure("无效的配置项 \(key)") }
            case is [String: String]: guard value is [String: String] else { throw Failure("快捷键配置无效") }
            case is [String]: guard value is [String] else { throw Failure("工具列表无效") }
            default:
                guard let n = value as? NSNumber, n.doubleValue >= 0, n.doubleValue <= 10000 else {
                    throw Failure("无效的数字 \(key)")
                }
            }
        }
        for (key, value) in object where defaults[key] != nil { prefs.set(value, forKey: key) }
    }
}

extension Tool {
    static let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ").map(String.init) + (1...12).map { "F\($0)" }
    static let codes = [
        0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16, 6, 122, 120, 99, 118,
        96, 97, 98, 100, 101, 109, 103, 111,
    ]
    static let combinations: [String: Int] = [
        "⌃⌥": controlKey | optionKey, "⌘⇧": cmdKey | shiftKey,
        "⌥⇧": optionKey | shiftKey, "⌘⌥": cmdKey | optionKey, "⌃⇧": controlKey | shiftKey, "⌘⌃": cmdKey | controlKey,
        "⌥": optionKey, "无": 0,
    ]
    var defaultMapping: (String, String) {
        switch self {
        case .area: return ("无", "F1")
        case .record: return ("无", "F2")
        case .board: return ("无", "F3")
        case .clipboard: return ("⌥", "V")
        case .translate: return ("⌥", "C")
        default: return ("⌃⌥", "关闭")
        }
    }
    var mapping: (String, String) { mapping(overrides: prefs.dictionary(forKey: "hotkeyMap") ?? [:]) }
    func mapping(overrides: [String: Any]) -> (String, String) {
        guard
            let binding = (overrides[info.entry] as? String)?.components(separatedBy: "/"),
            binding.count == 2, Self.combinations[binding[0]] != nil, (Self.letters + ["关闭"]).contains(binding[1])
        else {
            let (mod, key) = defaultMapping
            if key != "关闭",
                Self.allCases.contains(where: {
                    $0 != self && overrides[$0.info.entry] as? String == mod + "/" + key
                })
            {
                return ("⌃⌥", "关闭")
            }
            return (mod, key)
        }
        return (binding[0], binding[1])
    }
    var shortcut: String { (mapping.0 == "无" ? "" : mapping.0) + mapping.1 }
    var binding: (UInt32, UInt32)? { Self.binding(for: mapping) }
    static func binding(for mapping: (String, String)) -> (UInt32, UInt32)? {
        guard let idx = Self.letters.firstIndex(of: mapping.1), let modifiers = Self.combinations[mapping.0],
            modifiers != 0 || idx >= 26
        else { return nil }
        return (UInt32(Self.codes[idx]), UInt32(modifiers))
    }
    var primary: Bool { rawValue <= Tool.clipboard.rawValue }
}

struct KeySettings: View {
    @ObservedObject var app: SnowAir
    func update(_ tool: Tool, mod: String, key: String) {
        var bindings = prefs.dictionary(forKey: "hotkeyMap") as? [String: String] ?? [:]
        let combo = mod + "/" + key
        if key != "关闭", let conflict = Tool.allCases.first(where: { $0 != tool && $0.mapping == (mod, key) }) {
            showError("快捷键重复", "已分配给「\(conflict.info.title)」，请先关闭原快捷键。")
            return
        }
        bindings[tool.info.entry] = combo
        prefs.set(bindings, forKey: "hotkeyMap")
        app.refreshKeys()
    }
    var body: some View {
        Section {
            Toggle("启用全局快捷键", isOn: $app.shortcuts)
            Text("如果 F1–F3 控制亮度或调度中心，请按住 fn（🌐）再按功能键。").font(.caption).foregroundStyle(.secondary)
            ForEach(Tool.allCases) { tool in
                HStack {
                    Text(tool.info.title)
                    Spacer()
                    if app.shortcuts && tool.binding != nil && !app.active.contains(tool) {
                        Text("已被占用").foregroundStyle(.orange)
                    }
                    Picker(
                        "修饰键",
                        selection: Binding(
                            get: { tool.mapping.0 },
                            set: { mod in
                                update(
                                    tool, mod: mod, key: mod == "无" && tool.mapping.1.count == 1 ? "关闭" : tool.mapping.1
                                )
                            })
                    ) {
                        ForEach(Tool.combinations.keys.sorted(), id: \.self) { Text($0) }
                    }.labelsHidden().frame(width: 86)
                    Picker(
                        "按键",
                        selection: Binding(get: { tool.mapping.1 }, set: { update(tool, mod: tool.mapping.0, key: $0) })
                    ) {
                        Text("关闭").tag("关闭")
                        ForEach(Tool.letters.filter { tool.mapping.0 != "无" || $0.count > 1 }, id: \.self) { Text($0) }
                    }.labelsHidden().frame(width: 88)
                }
            }
            Button("恢复默认快捷键 · F1 / F2 / F3 / ⌥V / ⌥C") {
                prefs.removeObject(forKey: "hotkeyMap")
                app.refreshKeys()
            }
        } header: {
            Text("全局快捷键")
        }
        Section("编辑器按键") {
            Text("回车复制 · Esc 取消 · ⌘S 保存 · ⌘P 贴图 · ⌘Z 撤销 · ⇧⌘Z 重做")
        }
    }
}

struct OptionsView: View {
    @ObservedObject var app: SnowAir
    @AppStorage("showLens") var lens = true
    @AppStorage("guides") var guides = false
    @AppStorage("trailCount") var trailCount = 0
    @AppStorage("toolbarTheme") var toolbarTheme = "auto"
    @AppStorage("captureMouse") var mouse = false
    @AppStorage("delay") var delay = 3
    @AppStorage("ignoreApps") var ignore = ""
    @AppStorage("clipIgnore") var clipIgnore = ""
    @AppStorage("imageType") var imageType = "png"
    @AppStorage("autoSave") var autoSave = false
    @AppStorage("autoFile") var autoFile = false
    @AppStorage("nameFormat") var name = ""
    @AppStorage("quality") var quality = 0.9
    @AppStorage("micID") var micID = ""
    @AppStorage("mic") var mic = false
    @AppStorage("fps") var fps = 30
    @AppStorage("videoLimit") var resolution = 2160
    @AppStorage("recordCursor") var cursor = true
    @AppStorage("recordClicks") var clicks = false
    @AppStorage("animationType") var animated = "gif"
    @AppStorage("animationFPS") var rate = 10
    @AppStorage("animationLimit") var limit = 960
    @AppStorage("videoCodec") var codec = "h264"
    @AppStorage("doubleMini") var mini = false
    @AppStorage("shelfHover") var hoverShelf = false
    @AppStorage("pinColor") var pinColor = "green"
    @AppStorage("pinWidth") var pinWidth = 1
    @AppStorage("pinRadius") var pinRadius = 0
    @AppStorage("pinBorder") var border = true
    @AppStorage("autoPinOCR") var readPin = false
    @AppStorage("pinWheel") var wheel = "zoom"
    @AppStorage("pinOpacity") var opacity = 1.0
    @AppStorage("rackAuto") var rack = false
    @AppStorage("rackPin") var rackPin = false
    @AppStorage("shelfCount") var shelfCount = 20
    @AppStorage("strokeWidth") var width = 4.0
    @AppStorage("brush") var brush = "箭头"
    @AppStorage("boardBrush") var boardBrush = "画笔"
    @AppStorage("rememberBrush") var remember = false
    @AppStorage("watermark") var watermark = "SnowAir"
    @AppStorage("toolbarSize") var size = 28
    @AppStorage("askCancel") var askCancel = false
    @AppStorage("idle") var idle = false
    @AppStorage("trayClick") var click = "menu"
    @AppStorage("ocrLang") var lang = "auto"
    @AppStorage("clipOCR") var clipOCR = false
    @AppStorage("clipLimit") var clipLimit = 60
    @AppStorage("clipboardPopup") var popup = true
    @AppStorage("clipOutput") var clipOutput = ClipOutput.single.rawValue
    @AppStorage("pasteAfterCopy") var paste = false
    @AppStorage("days") var days = 7
    @AppStorage("shotLimit") var shotLimit = 20
    @AppStorage("recordPanel") var recordPanel = true
    @AppStorage("recordHighlight") var highlight = false
    @AppStorage("trayTint") var trayTint = "auto"
    @AppStorage("pinScale") var pinScale = 100
    @AppStorage("lensSize") var lensSize = 10
    @AppStorage("toolbarAlign") var align = "center"
    @State var order = Brush.ordered
    @State var brushKeys = prefs.dictionary(forKey: "editorKeys") as? [String: String] ?? [:]
    @State var login = SMAppService.mainApp.status == .enabled
    @State var disabled = prefs.stringArray(forKey: "disabledTools") ?? []
    @State var category = 0
    @State var reset = false
    @State var update = ""
    let version: String
    var body: some View {
        VStack {
            Picker("", selection: $category) {
                ForEach(Array(["通用", "截图", "录屏", "标注", "贴图", "数据", "快捷键", "关于"].enumerated()), id: \.offset) {
                    idx, text in Text(text).tag(idx)
                }
            }.labelsHidden().pickerStyle(.segmented)
            Form {
                switch category {
                case 0: general
                case 1: shots
                case 2: recording
                case 3: annotation
                case 4: pins
                case 5: history
                case 6: KeySettings(app: app)
                default: about
                }
            }.formStyle(.grouped).scrollContentBackground(.hidden).id(category)
        }.onAppear {
            if app.keySettings {
                category = 6
                app.keySettings = false
            }
        }
    }
    @ViewBuilder var general: some View {
        Section("应用") {
            Picker("外观", selection: $app.theme) {
                Text("跟随系统").tag(0)
                Text("浅色").tag(1)
                Text("深色").tag(2)
            }.pickerStyle(.segmented)
            Toggle(
                "登录时启动",
                isOn: Binding(
                    get: { login },
                    set: { value in
                        do {
                            if value {
                                try SMAppService.mainApp.register()
                            } else {
                                try SMAppService.mainApp.unregister()
                            }
                            login = SMAppService.mainApp.status == .enabled
                            if SMAppService.mainApp.status == .requiresApproval {
                                SMAppService.openSystemSettingsLoginItems()
                            }
                        } catch { showError("无法更改登录项", error.localizedDescription) }
                    }))
            Picker("菜单栏图标", selection: $trayTint) {
                Text("跟随系统").tag("auto")
                Text("轻雪绿").tag("green")
            }.onChange(of: trayTint) { app.refreshMenu() }
            Toggle("启动时仅驻留菜单栏", isOn: $idle)
            Picker("单击菜单栏图标", selection: $click) {
                Text("打开菜单").tag("menu")
                Text("区域截图").tag("area")
                Text("打开工具箱").tag("home")
            }
            Text("右键始终打开菜单。").font(.caption).foregroundStyle(.secondary)
            HStack {
                Text(app.folder.path).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("更改保存位置…") { app.chooseFolder() }
            }
        }
        Section("识别") {
            Picker("OCR 语言", selection: $lang) {
                Text("自动检测").tag("auto")
                Text("中英文").tag("zh-Hans")
                Text("英语").tag("en-US")
                Text("日语").tag("ja-JP")
                Text("韩语").tag("ko-KR")
            }
        }
        GestureOptions()
    }
    @ViewBuilder var shots: some View {
        Section("选区") {
            Toggle("放大镜与像素色值", isOn: $lens)
            Stepper("放大镜取样直径  \(lensSize*2) 点", value: $lensSize, in: 4...24).disabled(!lens)
            Picker("选区工具栏对齐", selection: $align) {
                Text("左侧").tag("left")
                Text("居中").tag("center")
                Text("右侧").tag("right")
            }
            Toggle("全屏参考线", isOn: $guides)
            Toggle("截图包含光标", isOn: $mouse)
            Picker("截图回溯", selection: $trailCount) {
                Text("关闭").tag(0)
                ForEach([3, 5, 10], id: \.self) { Text("最近 \($0) 次").tag($0) }
            }.disabled(shotLimit == 0)
            Text("开启后在内存保留选区外的整屏内容，截图时按 ↑ ↓ 重新框选。清空截图历史或关闭回溯会释放这些画面。").font(.caption).foregroundStyle(.secondary)
            Stepper("延时截图  \(delay) 秒", value: $delay, in: 1...60)
            TextField("排除应用", text: $ignore, prompt: Text("应用名或 Bundle ID，逗号分隔"))
        }
        .onChange(of: trailCount) { app.capture.trail = CaptureTrail() }
        .onChange(of: ignore) { app.capture.trail = CaptureTrail() }
        Section("输出") {
            Toggle("截图后直接复制，跳过标注", isOn: $app.autoCopy)
            Toggle("自动保存原始截图", isOn: $autoSave)
            Toggle("直接复制时以文件形式复制", isOn: $autoFile).disabled(!app.autoCopy)
            Picker("保存格式", selection: $imageType) {
                ForEach(PictureType.allCases, id: \.self) { Text($0.rawValue.uppercased()).tag($0.rawValue) }
            }
            Slider(value: $quality, in: 0.1...1) { Text("JPEG / HEIC 质量") }
            TextField("文件名模板", text: $name, prompt: Text("yyyy-MM-dd HH.mm.ss.SSS"))
            Text("预览 · \(fileStem(Date(),pattern:name)).\(imageType)").font(.caption)
        }
    }
    @ViewBuilder var recording: some View {
        Section("视频") {
            Toggle("系统声音", isOn: $app.audio)
            Toggle("麦克风", isOn: $mic)
            if mic {
                Picker("输入设备", selection: $micID) {
                    Text("系统默认").tag("")
                    ForEach(
                        AVCaptureDevice.DiscoverySession(
                            deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified
                        ).devices, id: \.uniqueID
                    ) { device in
                        Text(device.localizedName).tag(device.uniqueID)
                    }
                }
            }
            Toggle("录制控制浮窗", isOn: $recordPanel)
            Toggle("高亮鼠标位置", isOn: $highlight)
            Toggle("显示光标", isOn: $cursor)
            Toggle("显示点击效果", isOn: $clicks).disabled(!cursor)
            Picker("编码", selection: $codec) {
                Text("H.264").tag("h264")
                Text("HEVC").tag("hevc")
            }
            Picker("帧率", selection: $fps) { ForEach([15, 24, 30, 60], id: \.self) { Text("\($0) fps") } }
            Picker("最高分辨率", selection: $resolution) { ForEach([720, 1080, 1440, 2160], id: \.self) { Text("\($0)p") } }
        }
        Section("动图 · 无声音") {
            Picker("格式", selection: $animated) {
                Text("GIF").tag("gif")
                Text("APNG").tag("png")
                Text("WebP · 需 FFmpeg").tag("webp")
            }
            Stepper("帧率 \(rate) fps", value: $rate, in: 1...30)
            Picker("最长边", selection: $limit) { ForEach([480, 720, 960, 1280, 1920], id: \.self) { Text("\($0) px") } }
        }
    }
    @ViewBuilder var annotation: some View {
        Section("截图工具栏外观") {
            HStack {
                Text("拖动图标可排序，点按可关闭或恢复。").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("恢复工具栏") {
                    order = Brush.allCases
                    disabled = []
                    prefs.set([String](), forKey: "order")
                    prefs.set(disabled, forKey: "disabledTools")
                    size = 28
                    align = "center"
                    toolbarTheme = "auto"
                }
            }
            toolGrid(false)
            Divider()
            if !disabled.isEmpty { toolGrid(true) }
            Picker("工具栏主题", selection: $toolbarTheme) {
                Text("跟随应用").tag("auto")
                Text("亮色").tag("light")
                Text("深色").tag("dark")
            }.pickerStyle(.segmented)
            Picker("工具栏对齐", selection: $align) {
                Text("左侧").tag("left")
                Text("居中").tag("center")
                Text("右侧").tag("right")
            }
        }
        Section("初始属性") {
            Picker("标注工具", selection: $brush) {
                ForEach(Brush.allCases, id: \.self) { Text($0.rawValue).tag($0.rawValue) }
            }
            Picker("白板工具", selection: $boardBrush) {
                ForEach(Brush.allCases, id: \.self) { Text($0.rawValue).tag($0.rawValue) }
            }
            Toggle("记住上次使用的工具和粗细", isOn: $remember)
            Toggle("放弃标注前询问", isOn: $askCancel)
            Slider(value: $width, in: 1...16) { Text("线宽") }
            TextField("默认水印", text: $watermark)
        }
        Section("工具栏") {
            Picker("图标尺寸", selection: $size) {
                Text("小").tag(23)
                Text("中").tag(28)
                Text("大").tag(35)
            }
            Text("用上下箭头调整，编辑时按对应字母切换工具。").foregroundStyle(.secondary).font(.caption)
            ForEach(order, id: \.self) { tool in
                HStack {
                    Image(nsImage: tool.glyph.image).renderingMode(.template).resizable().frame(width: 20, height: 20)
                    Toggle(
                        tool.rawValue,
                        isOn: Binding(
                            get: { !disabled.contains(tool.rawValue) },
                            set: { yes in
                                if yes {
                                    disabled.removeAll { $0 == tool.rawValue }
                                } else {
                                    disabled.append(tool.rawValue)
                                }
                                prefs.set(disabled, forKey: "disabledTools")
                            })
                    ).toggleStyle(.checkbox)
                    Spacer()
                    Picker(
                        "按键",
                        selection: Binding(
                            get: { brushKeys[tool.rawValue] ?? tool.letter },
                            set: { key in
                                if !key.isEmpty && order.contains(where: { $0 != tool && ($0.letter == key) }) {
                                    showError("按键已使用", "请先解除冲突的按键。")
                                    return
                                }
                                brushKeys[tool.rawValue] = key
                                prefs.set(brushKeys, forKey: "editorKeys")
                            })
                    ) {
                        Text("无").tag("")
                        ForEach(Tool.letters.prefix(26), id: \.self) { Text($0) }
                    }.labelsHidden().frame(width: 74)
                    Button {
                        move(tool, -1)
                    } label: {
                        Image(systemName: "arrow.up")
                    }.disabled(tool == order.first)
                    Button {
                        move(tool, 1)
                    } label: {
                        Image(systemName: "arrow.down")
                    }.disabled(tool == order.last)
                }
            }
        }
    }
    private func toolGrid(_ hidden: Bool) -> some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: CGFloat(size + 7)), spacing: 6)], alignment: .leading, spacing: 6
        ) {
            ForEach(order.filter { disabled.contains($0.rawValue) == hidden }, id: \.self) { tool in
                Button {
                    if hidden { disabled.removeAll { $0 == tool.rawValue } } else { disabled.append(tool.rawValue) }
                    prefs.set(disabled, forKey: "disabledTools")
                } label: {
                    EditorIcon(tool.rawValue, tool.glyph, side: CGFloat(size + 5))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.primary.opacity(0.14)))
                        .opacity(hidden ? 0.5 : 1)
                }.buttonStyle(.plain).draggable(tool.rawValue)
                    .dropDestination(for: String.self) { values, _ in
                        guard let id = values.first, let item = Brush(rawValue: id), item != tool,
                            let from = order.firstIndex(of: item), let to = order.firstIndex(of: tool)
                        else { return false }
                        order.remove(at: from)
                        order.insert(item, at: to)
                        prefs.set(order.map(\.rawValue), forKey: "order")
                        return true
                    }
            }
        }.padding(9).background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: 10))
            .environment(\.colorScheme, toolbarTheme == "dark" ? .dark : toolbarTheme == "light" ? .light : scheme)
    }
    @Environment(\.colorScheme) private var scheme
    func move(_ brush: Brush, _ offset: Int) {
        guard let i = order.firstIndex(of: brush), order.indices.contains(i + offset) else { return }
        order.swapAt(i, i + offset)
        prefs.set(order.map(\.rawValue), forKey: "order")
    }
    @ViewBuilder var pins: some View {
        Section("贴图") {
            Stepper("贴图初始缩放  \(pinScale)%", value: $pinScale, in: 25...200, step: 5)
            Toggle("显示边框", isOn: $border)
            if border {
                Picker("边框颜色", selection: $pinColor) {
                    Text("轻雪绿").tag("green")
                    Text("蓝色").tag("blue")
                    Text("白色").tag("white")
                    Text("黑色").tag("black")
                }
                Stepper("边框宽度 \(pinWidth) 点", value: $pinWidth, in: 1...10)
            }
            Stepper("贴图圆角 \(pinRadius) 点", value: $pinRadius, in: 0...40)
            Toggle("双击切换缩略图", isOn: $mini)
            Toggle("自动识别文字", isOn: $readPin)
            Picker("滚轮操作", selection: $wheel) {
                Text("以光标为中心缩放").tag("zoom")
                Text("以中心缩放").tag("center")
                Text("调整透明度").tag("alpha")
            }
            Slider(value: $opacity, in: 0.15...1) { Text("不透明度") }
        }
        Section("轻雪晾衣架") {
            Toggle("指针移到屏幕顶部时展开", isOn: $hoverShelf).onChange(of: hoverShelf) { app.shelf.configureHover() }
            Toggle("自动收集截图", isOn: $rack)
            Toggle("自动收集快速贴屏内容", isOn: $rackPin)
            Stepper("最多 \(shelfCount) 张卡片", value: $shelfCount, in: 5...60)
        }
    }
    @ViewBuilder var history: some View {
        Section("本地记录") {
            Stepper("最近截图 \(shotLimit) 张", value: $shotLimit, in: 0...100)
                .onChange(of: shotLimit) { if shotLimit == 0 { app.capture.trail = CaptureTrail() } }
            Stepper("剪贴板上限 \(clipLimit) 条", value: $clipLimit, in: 10...300, step: 10)
            Picker("保留时间", selection: $days) {
                Text("永久").tag(0)
                ForEach([1, 3, 7, 30, 60], id: \.self) { Text("\($0) 天") }
            }
            StorageOptions(app: app)
        }
        Section("剪贴板") {
            Toggle("快捷键打开浮窗", isOn: $popup)
            Picker("剪贴板输出", selection: $clipOutput) {
                ForEach(ClipOutput.allCases, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) }
            }
            Text("双击模式下单击预览。自动粘贴时，连续模式按顺序粘贴图文，合并模式一次粘贴富文本。").font(.caption).foregroundStyle(.secondary)
            Toggle("点按复制后粘贴到前台应用（需辅助功能）", isOn: $paste)
            Toggle("自动识别图片中的文字", isOn: $clipOCR)
            TextField("排除应用", text: $clipIgnore, prompt: Text("应用名或 Bundle ID，逗号分隔"))
        }
    }
    @ViewBuilder var about: some View {
        Section("SnowAir 轻雪 · macOS \(version)") {
            Link("项目与反馈", destination: URL(string: "https://github.com/liuchuzhang/SnowAir-Mac")!)
            Link(
                "原项目 · CM-idea / SnowAir Lite · Apache 2.0",
                destination: URL(string: "https://github.com/CM-idea/SnowAir")!)
            HStack {
                Button("检查更新") { checkUpdate() }
                Text(update).foregroundStyle(.secondary)
                Spacer()
                Link("版本记录", destination: URL(string: "https://github.com/liuchuzhang/SnowAir-Mac/releases")!)
            }
        }
        Section("配置 · 不含历史记录、授权、路径和登录项") {
            HStack {
                Button("导出配置…") { transfer(false) }
                Button("导入配置…") { transfer(true) }
                Button("恢复默认") { reset = true }
            }.confirmationDialog("恢复工具和快捷键的默认设置？", isPresented: $reset) {
                Button("恢复默认", role: .destructive) { apply(Preferences.defaults) }
            }
        }
    }
    func apply(_ values: [String: Any]) {
        do {
            try Preferences.apply(values)
            app.capture.trail = CaptureTrail()
            app.theme = prefs.integer(forKey: "theme")
            app.autoCopy = prefs.bool(forKey: "autoCopy")
            app.audio = prefs.bool(forKey: "audio")
            app.shortcuts = !prefs.bool(forKey: "keysOff")
            order = Brush.ordered
            brushKeys = prefs.dictionary(forKey: "editorKeys") as? [String: String] ?? [:]
            app.gestures.start()
            app.shelf.configureHover()
            disabled = prefs.stringArray(forKey: "disabledTools") ?? []
        } catch { showError("设置失败", error.localizedDescription) }
    }
    func transfer(_ importing: Bool) {
        do {
            if importing {
                let panel = NSOpenPanel()
                panel.allowedContentTypes = [.json]
                guard panel.runModal() == .OK, let url = panel.url else { return }
                guard let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
                else { throw Failure("无效的配置文件。") }
                let confirmation = NSAlert()
                confirmation.messageText = "应用配置文件？"
                confirmation.informativeText = "将覆盖快捷键、截图自动保存、录制音频和鼠标动作等偏好。"
                confirmation.addButton(withTitle: "应用")
                confirmation.addButton(withTitle: "取消")
                if confirmation.runModal() == .alertFirstButtonReturn { apply(object) }
            } else {
                let panel = NSSavePanel()
                panel.nameFieldStringValue = "SnowAir.json"
                guard panel.runModal() == .OK, let url = panel.url else { return }
                try JSONSerialization.data(
                    withJSONObject: Preferences.snapshot(), options: [.prettyPrinted, .sortedKeys]
                ).write(to: url, options: .atomic)
            }
        } catch { showError("操作失败", error.localizedDescription) }
    }
    func checkUpdate() {
        update = "检查中…"
        Task {
            do {
                let (data, _) = try await URLSession.shared.data(
                    from: URL(string: "https://api.github.com/repos/liuchuzhang/SnowAir-Mac/releases/latest")!)
                guard let tag = (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["tag_name"] as? String
                else {
                    update = "未找到正式发布版本"
                    return
                }
                update = "最新正式版 \(tag)"
            } catch { update = "检查失败" }
        }
    }
}
