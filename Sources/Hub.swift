import SwiftUI

extension Color {
    static let pine = Color(red: 0.04, green: 0.59, blue: 0.36)
    static let muted = Color.primary.opacity(0.055)
}

struct Hub: View {
    @ObservedObject var app: SnowAir
    @Environment(\.colorScheme) var scheme
    private var dark: Bool { scheme == .dark }
    private static let version = Bundle.main.object(forInfoDictionaryKey: "SnowAirDisplayVersion") as? String
        ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        ?? "dev"

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 11) {
                    if let logo = snowLogo() { Image(nsImage: logo).resizable().frame(width: 33, height: 33) }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("SnowAir").font(.system(size: 19, weight: .bold, design: .rounded))
                        Text("轻雪").foregroundStyle(.secondary).font(.caption)
                    }
                }.padding(.leading, 10).padding(.bottom, 26)
                ForEach(Page.allCases, id: \.self) { page in
                    let on = page == app.page
                    Button {
                        app.page = page
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: page.icon).font(.system(size: 15)).frame(width: 20)
                            Text(page.rawValue).font(.system(size: 14, weight: on ? .semibold : .regular))
                            Spacer()
                            if page == .history && !app.history.isEmpty { Text("\(app.history.count)").font(.caption) }
                        }
                        .foregroundStyle(on ? (dark ? Color.mint : Color.pine) : Color.primary.opacity(0.76))
                        .padding(.horizontal, 12).frame(height: 39)
                        .background(on ? Color.pine.opacity(0.12) : .clear, in: .rect(cornerRadius: 9))
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                Spacer()
                Button {
                    app.checkPermission()
                } label: {
                    Label(
                        app.permission ? "屏幕权限已开启" : "设置屏幕权限",
                        systemImage: app.permission ? "checkmark.shield" : "lock.shield"
                    )
                    .foregroundStyle(app.permission ? Color.secondary : Color.orange)
                }.buttonStyle(.plain).font(.system(size: 12)).padding(.leading, 10)
                Divider().padding(.vertical, 10)
                HStack {
                    Text("v\(Self.version)").font(.caption.monospacedDigit()).lineLimit(1)
                    Spacer()
                    Button {
                        NSApp.terminate(nil)
                    } label: {
                        Image(systemName: "power")
                    }
                    .buttonStyle(.plain).help("退出轻雪")
                }.foregroundStyle(.secondary).padding(.horizontal, 10)
            }
            .padding(.horizontal, 16).padding(.top, 58).padding(.bottom, 23)
            .frame(width: 188).background(.regularMaterial)
            Divider()
            VStack(alignment: .leading, spacing: 22) {
                HStack {
                    Text(app.page.rawValue).font(.system(size: 23, weight: .bold))
                    Spacer()
                    if app.page == .home {
                        Button {
                            app.page = .settings
                        } label: {
                            Label("快捷键", systemImage: "keyboard").foregroundStyle(.secondary)
                        }.buttonStyle(.plain)
                    }
                    if app.page == .history && !app.history.isEmpty {
                        Button("清空历史", role: .destructive) { app.history.removeAll() }
                    }
                }
                switch app.page {
                case .home:
                    banner
                    Text("更多工具").font(.system(size: 15, weight: .semibold)).padding(.top, 3)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 13), count: 3), spacing: 13) {
                        ForEach(Tool.allCases.dropFirst().dropLast()) { tool in
                            ToolCard(tool: tool, app: app)
                        }
                    }
                case .history: history
                case .settings: settings
                case .clipboard: ClipList(store: app.clipboard)
                }
            }
            .padding(.horizontal, 33).padding(.top, 29).padding(.bottom, 17)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(dark ? Color(white: 0.115) : Color(red: 0.985, green: 0.988, blue: 0.99))
        }
        .frame(width: 890, height: 600).tint(.pine)
    }

    private var banner: some View {
        ZStack(alignment: .leading) {
            Landscape()
            VStack(alignment: .leading, spacing: 14) {
                Text("区域截图").font(.system(size: 23, weight: .semibold))
                Text("拖动选择区域，松开后\(app.autoCopy ? "自动复制" : "开始标注")")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
                Button {
                    app.run(.area)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "viewfinder").font(.system(size: 16, weight: .medium))
                        Text("开始截图").fontWeight(.semibold)
                        if app.active.contains(.area) { Text(Tool.area.shortcut).opacity(0.86) }
                    }.padding(.horizontal, 16).frame(height: 36)
                }.buttonStyle(.plain).foregroundStyle(.white).background(Color.pine, in: .rect(cornerRadius: 9))
                    .keyboardShortcut(.return, modifiers: []).padding(.top, 4)
            }.padding(.leading, 27)
        }.frame(height: 168).clipShape(.rect(cornerRadius: 17))
    }

    @ViewBuilder private var history: some View {
        if app.history.isEmpty {
            ContentUnavailableView(
                "还没有截图", systemImage: "photo.on.rectangle", description: Text("本次运行的截图会显示在这里，退出后自动清空。"))
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 12)], spacing: 12) {
                    ForEach(app.history) { shot in
                        VStack {
                            Button {
                                app.edit(shot.image)
                            } label: {
                                Image(decorative: shot.image, scale: 1).resizable().scaledToFit()
                                    .frame(maxWidth: .infinity).frame(height: 104).background(Color.muted)
                            }.buttonStyle(.plain).help("打开标注")
                            HStack {
                                Text(shot.date, style: .time).font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                Button {
                                    copyImage(shot.image)
                                } label: {
                                    Image(systemName: "doc.on.doc")
                                }.help("复制")
                                Button {
                                    app.pin(shot.image)
                                } label: {
                                    Image(systemName: "pin")
                                }.help("贴图")
                                Button {
                                    app.history.removeAll { $0.id == shot.id }
                                } label: {
                                    Image(systemName: "trash")
                                }.help("删除")
                            }.buttonStyle(.borderless).padding(6)
                        }.clipShape(.rect(cornerRadius: 8)).overlay(
                            RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
                    }
                }.padding(1)
            }
        }
    }

    private var settings: some View {
        Form {
            Section("通用") {
                Picker("外观", selection: $app.theme) {
                    Text("跟随系统").tag(0)
                    Text("浅色").tag(1)
                    Text("深色").tag(2)
                }.pickerStyle(.segmented).frame(maxWidth: 400)
                Toggle("截图后直接复制，跳过标注", isOn: $app.autoCopy)
                Toggle("录屏时包含系统声音", isOn: $app.audio)
                HStack {
                    Text("保存位置")
                    Spacer()
                    Text(app.folder.path).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    Button("更改…") { app.chooseFolder() }
                }
            }
            Section {
                Toggle("启用全局快捷键", isOn: $app.shortcuts)
                ForEach(Tool.allCases) { tool in
                    LabeledContent(tool.info.title) {
                        if app.shortcuts && !app.active.contains(tool) { Text("已被占用").foregroundStyle(.orange) }
                        Text(tool.shortcut).monospaced()
                    }
                }
            } header: {
                Text("快捷键")
            } footer: {
                Text("⌃ 表示 Control，⌥ 表示 Option。录屏和长截图可再次按对应快捷键结束。")
            }
            Section("关于") {
                Text("SnowAir 轻雪 · macOS \(Self.version)\n基于 CM-idea 的 SnowAir Lite 独立移植 · Apache 2.0")
                Link("原项目", destination: URL(string: "https://github.com/CM-idea/SnowAir")!)
            }
        }.formStyle(.grouped).scrollContentBackground(.hidden)
    }
}

private struct ToolCard: View {
    let tool: Tool
    @ObservedObject var app: SnowAir
    @State private var hover = false
    @Environment(\.colorScheme) var scheme
    var color: Color {
        switch tool {
        case .full, .translate: return .blue
        case .window, .board: return .purple
        case .record: return .red
        case .pin: return .orange
        case .edit: return .pink
        default: return .pine
        }
    }
    var body: some View {
        Button {
            app.run(tool)
        } label: {
            HStack(spacing: 13) {
                Image(systemName: tool.info.icon).font(.system(size: 20, weight: .medium))
                    .foregroundStyle(color).frame(width: 39, height: 39)
                    .background(color.opacity(0.11), in: .rect(cornerRadius: 11))
                VStack(alignment: .leading, spacing: 6) {
                    Text(
                        tool == .record && app.recording
                            ? "停止录制" : tool == .scroll && app.scrolling ? "完成长截图" : tool.info.title
                    )
                    .font(.system(size: 14, weight: .medium))
                    if app.active.contains(tool) {
                        Text(tool.shortcut).font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 17).frame(height: 80)
            .background(scheme == .dark ? Color(white: 0.155) : .white, in: .rect(cornerRadius: 13))
            .overlay(
                RoundedRectangle(cornerRadius: 13).stroke(hover ? color.opacity(0.8) : Color.primary.opacity(0.09))
            )
            .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hover = $0 }
    }
}

private struct Landscape: View {
    @Environment(\.colorScheme) var scheme
    var body: some View {
        Canvas { ctx, size in
            let dark = scheme == .dark
            let w = size.width
            let h = size.height
            let base = dark ? Color(red: 0.09, green: 0.22, blue: 0.19) : Color(red: 0.89, green: 0.98, blue: 0.94)
            let sky = dark ? Color(red: 0.10, green: 0.34, blue: 0.39) : Color(red: 0.66, green: 0.90, blue: 0.89)
            ctx.fill(
                Path(CGRect(origin: .zero, size: size)),
                with: .linearGradient(
                    Gradient(colors: [base, sky]), startPoint: CGPoint(x: w - 390, y: 0), endPoint: CGPoint(x: w, y: 0))
            )
            ctx.translateBy(x: w - 390, y: 0)
            ctx.fill(
                Path(ellipseIn: CGRect(x: 263, y: 26, width: 48, height: 48)),
                with: .color(Color(red: 1, green: 0.95, blue: 0.77)))
            func ridge(_ points: [(CGFloat, CGFloat)], _ color: Color) {
                var path = Path()
                for (i, p) in points.enumerated() {
                    let pt = CGPoint(x: p.0, y: p.1)
                    if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
                }
                path.closeSubpath()
                ctx.fill(path, with: .color(color))
            }
            ridge(
                [(28, h), (127, 81), (163, 105), (218, 67), (279, 108), (362, 49), (400, 84), (400, h)],
                .white.opacity(0.36))
            ridge(
                [(42, h), (135, 108), (154, 111), (222, 41), (250, 77), (262, 79), (310, 129), (390, 152), (390, h)],
                Color(red: 0.32, green: 0.74, blue: 0.65))
            ridge(
                [(222, 41), (250, 77), (262, 79), (310, 129), (256, 106), (241, 89), (234, 91)],
                Color(red: 0.20, green: 0.64, blue: 0.57))
            ridge(
                [(183, 81), (222, 41), (250, 77), (237, 71), (235, 80), (215, 62), (211, 72), (207, 68)],
                .white.opacity(0.94))
            ridge(
                [(0, h), (110, 135), (169, 122), (226, 131), (300, 98), (315, 100), (400, 68), (400, h)],
                Color(red: 0.14, green: 0.60, blue: 0.47))
            ridge(
                [(92, h), (180, 139), (242, 147), (308, 126), (342, 129), (390, 113), (390, h)],
                Color(red: 0.08, green: 0.48, blue: 0.40))
            ridge([(156, h), (288, 152), (321, 155), (390, 136), (390, h)], Color(red: 0.06, green: 0.38, blue: 0.32))
            ctx.fill(
                Path(CGRect(x: 0, y: 0, width: 190, height: h)),
                with: .linearGradient(
                    Gradient(colors: [base, base.opacity(0)]), startPoint: .zero, endPoint: CGPoint(x: 175, y: 0)))
            let crop = CGRect(x: 136, y: 24, width: 186, height: 116)
            ctx.stroke(
                Path(crop), with: .color(.white.opacity(0.92)), style: StrokeStyle(lineWidth: 1.3, dash: [4, 3]))
            for x in [crop.minX, crop.maxX] {
                for y in [crop.minY, crop.maxY] {
                    ctx.fill(
                        Path(roundedRect: CGRect(x: x - 4, y: y - 4, width: 8, height: 8), cornerRadius: 2),
                        with: .color(.white))
                }
            }
            var mouse = Path()
            mouse.move(to: CGPoint(x: 323, y: 140))
            for (x, y) in [(327, 159), (331, 154), (335, 161), (339, 159), (335, 152), (342, 152)] {
                mouse.addLine(to: CGPoint(x: x, y: y))
            }
            mouse.closeSubpath()
            ctx.fill(mouse, with: .color(Color(white: 0.12)))
            ctx.stroke(mouse, with: .color(.white), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
        }
    }
}
