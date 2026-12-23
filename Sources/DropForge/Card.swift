import SwiftUI
import AppKit
import ForgeCore
private typealias ViewState<T> = SwiftUI.State<T>

private struct Tile: View {
    let title: String
    let symbol: String
    let tint: Color
    let action: () -> Void
    @ViewState private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: symbol).font(.system(size: 16, weight: .medium))
                    .foregroundStyle(tint).frame(width: 20)
                Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).frame(height: 46)
            .background(.primary.opacity(hover ? 0.12 : 0.05), in: .rect(cornerRadius: 12))
            .contentShape(.rect)
        }.buttonStyle(.plain).onHover { hover = $0 }
    }
}

struct ForgeCard: View {
    @ObservedObject var owner: Controller
    let page: Page
    @ViewState private var landed = false
    @ViewState private var targetAction: Int? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let outline = RoundedRectangle(cornerRadius: 22, style: .continuous)
        VStack(alignment: .leading, spacing: 14) {
            switch page {
            case .drop: drop
            case .home: home
            case .actions: actions
            case .results: results
            case .parameters:
                if !owner.passwordMode, let plugin = owner.externalSelection, let action = owner.pendingAction {
                    PluginForm(owner:owner,action:action,plugin:plugin)
                } else { Parameters(owner:owner) }
            case .extensions:
                pageHeader("外部插件") { owner.show(.preferences) }
                PluginSettings(owner:owner)
            case .working: progress
            case .preferences: preferences
            case .message:
                HStack(spacing: 10) {
                    Group {
                        Image(systemName: owner.failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(owner.failed ? Color.orange : Color.green)
                    }
                    Text(owner.notice).lineLimit(6).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if page == .message { closeButton }
                }
            }
        }
        .padding(16).frame(width: 352, alignment: .leading)
        .fixedSize()
        .frame(maxHeight: .infinity, alignment: .top)
        // Keep the glass and the window shadow on one contour.
        .glassEffect(.regular, in: outline)
        .clipShape(outline)
    }

    var closeButton: some View {
        Button(action: owner.close) {
            Image(systemName: "xmark.circle.fill").font(.system(size: 17)).foregroundStyle(.secondary)
        }.buttonStyle(.plain).help("关闭").accessibilityLabel("关闭")
    }

    @ViewBuilder var progress: some View {
        HStack {
            Button { owner.show(.home) } label: { Image(systemName:"chevron.left") }.buttonStyle(.plain).help("主菜单")
            Text("处理进度 · \(owner.jobs.count)").font(.headline)
            Spacer()
            Button("添加文件…",action:owner.choose).buttonStyle(.glass).controlSize(.small)
        }
        ScrollView {
            LazyVStack(spacing:6) {
                ForEach(owner.jobs) { item in TaskRow(item:item,owner:owner) }
            }
        }.frame(height:CGFloat(max(1,min(4,owner.jobs.count)*82-6)))
        if let error = owner.batchError { Text(error).font(.caption).foregroundStyle(.orange).lineLimit(2) }
        HStack {
            Button("查看处理结果（\(owner.results.count)）") { owner.showResults(from:.working) }
                .buttonStyle(.plain).foregroundStyle(.blue).disabled(owner.results.isEmpty)
            Spacer()
            if owner.canHide {
                Button("隐藏进度框") { owner.hiddenProgress = true; owner.close() }.buttonStyle(.glass).controlSize(.small)
            }
        }.frame(height:26)
    }

    var drop: some View {
        VStack(spacing: 8) {
            Image(systemName: "tray.and.arrow.down.fill").font(.system(size: 29)).foregroundStyle(.blue)
            Text("松开鼠标以添加文件").font(.headline)
        }.frame(maxWidth: .infinity).padding(.vertical, 19)
            .background(.blue.opacity(0.08), in: .rect(cornerRadius: 15))
            .overlay(RoundedRectangle(cornerRadius: 15).stroke(.blue.opacity(0.65), style: .init(lineWidth: 1.5, dash: [6,4])))
    }

    @ViewBuilder var home: some View {
        HStack(spacing: 9) {
            Image(systemName: "tray.and.arrow.down.fill").font(.title2).foregroundStyle(.blue)
            Text("DropForge").font(.system(size: 17, weight: .bold, design: .rounded))
            Spacer()
            Button("选择文件…", action: owner.choose).buttonStyle(.glass)
        }
        if owner.busy {
            Button("查看处理进度（\(owner.jobs.count)）") { owner.show(.working) }.buttonStyle(.plain).foregroundStyle(.blue)
        }
        if !owner.results.isEmpty {
            Button { owner.showResults(from: .home) } label: {
                HStack {
                    Label("查看处理结果", systemImage: "square.stack")
                    Spacer()
                    Text("\(owner.results.count)").monospacedDigit()
                    Image(systemName: "chevron.right").font(.caption)
                }.foregroundStyle(.blue).contentShape(.rect)
            }.buttonStyle(.plain)
        }
        Divider()
        if owner.recent.isEmpty {
            Text("从访达拖动文件到屏幕顶部，再放入接收区。")
                .foregroundStyle(.secondary).font(.callout)
        } else {
            Text("最近任务").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            VStack(spacing: 1) {
                ForEach(Array(owner.recent.enumerated()), id: \.offset) { _,item in
                    RecentRow(item:item, unavailable:owner.unavailable) { owner.openRecent(item) }
                }
            }.padding(.vertical,-5)
        }
        Divider()
        HStack {
            Button { owner.show(.preferences) } label: {
                Label("偏好设置", systemImage:"gearshape")
            }.buttonStyle(.plain).foregroundStyle(.secondary)
            Spacer()
            Button("退出 DropForge",action:owner.quit).buttonStyle(.plain).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder var actions: some View {
        let first = owner.files.first
        HStack(spacing: 10) {
            if let first {
                Image(nsImage: NSWorkspace.shared.icon(forFile: first.path)).resizable().frame(width: 34, height: 34)
                    .offset(y: landed || reduceMotion ? 0 : 42)
                    .scaleEffect(landed || reduceMotion ? 1 : 0.6)
                    .onAppear { withAnimation(.spring(duration: 0.36, bounce: 0.28)) { landed = true } }
            }
            Text(first?.lastPathComponent ?? "文件").font(.headline).lineLimit(1).truncationMode(.middle)
            if owner.files.count > 1 {
                Text("等 \(owner.files.count) 个文件").foregroundStyle(.secondary).fixedSize()
            }
            Spacer(minLength: 0)
            closeButton
        }
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Tile(title: "十六进制查看",symbol:"number.square",tint:.purple,action:owner.openHex)
                    .disabled(owner.files.count != 1).opacity(owner.files.count == 1 ? 1 : 0.4)
                    .help("仅可查看单个文件，内容只读")
                Tile(title: "隔空投送",symbol:"antenna.radiowaves.left.and.right",tint:.indigo,action:owner.airDrop)
            }
            HStack(spacing: 8) {
                Tile(title: "拷贝路径", symbol: "link", tint: .blue, action: owner.copyPaths)
                Tile(title: "拷贝到桌面", symbol: "desktopcomputer", tint: .teal) { owner.process(tar: false) }
            }
            HStack(spacing: 8) {
                Tile(title: "压缩为 7z", symbol: "archivebox.fill", tint: .orange, action: owner.pack7)
                Tile(title: "打包为 TAR", symbol: "archivebox", tint: .orange) { owner.process(tar: true) }
            }
        }
        let matching = owner.matches
        if !matching.isEmpty {
            Divider()
            ScrollView {
              VStack(spacing:3) {
                ForEach(matching) { action in
                    CommandRow(action:action) { owner.selectAction(action) }
                }
              }
            }.frame(height:CGFloat(min(7,matching.count)*37-3))
        }
    }

    private func pageHeader(_ title: String, count: Int? = nil, back: @escaping () -> Void) -> some View {
        HStack {
            Button(action: back) { Image(systemName: "chevron.left") }
                .buttonStyle(.plain).help("返回").accessibilityLabel("返回")
            Text(title).font(.headline)
            if let count {
                Text("\(count)").font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            closeButton
        }
    }

    @ViewBuilder var preferences: some View {
        pageHeader("偏好设置") { owner.show(.home) }
        LoginItemToggle(closePanel: owner.close)
        HStack {
            Text("允许插件申请联网")
            Spacer()
            Text(owner.allowPluginRequests ? "每次询问" : "仅离线").font(.caption).foregroundStyle(.secondary)
            Toggle("允许插件申请联网", isOn:$owner.allowPluginRequests)
                .labelsHidden().toggleStyle(.switch).controlSize(.small)
                .help("下载资源或发送文件前均需确认。关闭后停止插件联网，已缓存资源仍可用。")
        }.frame(height:20)
        HStack {
            Text("基础插件").foregroundStyle(.secondary)
            Spacer()
            Text("v" + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–")).monospacedDigit()
        }
        HStack {
            Text("功能插件").foregroundStyle(.secondary)
            Spacer()
            Text("已加载 \(owner.plugins.filter { $0.actions.first?.category == "specialized" }.count) 个")
            Button("打开插件文件夹",action:owner.openPluginFolder).controlSize(.small)
        }
        HStack {
            Button("管理外部插件…") { owner.reloadPlugins(); owner.show(.extensions) }
            Spacer()
            Button("自动化权限…") {
                owner.close()
                if let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
                    NSWorkspace.shared.open(url)
                }
            }
        }
        Divider()
        Toggle("优先用 Word 或 Pages 导出 PDF 和长图",isOn:$owner.useOffice)
            .toggleStyle(.switch).controlSize(.small)
            .help("首次使用可能需要系统自动化授权。关闭后使用系统排版。")
        Text("拖动调整顺序，关闭开关可隐藏操作。").font(.caption).foregroundStyle(.secondary)
        ScrollView {
            VStack(spacing:0) {
                ForEach(Array(owner.commands.enumerated()),id:\.element.id) { index, action in
                    HStack(spacing:8) {
                        HStack(spacing:8) {
                            Image(systemName:"line.3.horizontal").foregroundStyle(.secondary)
                            Text(action.title).lineLimit(1).truncationMode(.tail)
                            Spacer(minLength:1)
                        }.frame(height:33).overlay {
                            RowGrip { distance, finished in
                                let target = min(owner.commands.count-1,max(0,index+Int((distance/34).rounded())))
                                if finished {
                                    targetAction = nil
                                    if target != index {
                                        owner.moveAction([index],to:target>index ? target+1 : target)
                                    }
                                } else { targetAction = target }
                            }
                        }
                        Toggle(action.title,isOn: Binding(
                            get:{ !owner.hiddenActions.contains(action.id) },
                            set:{ owner.changeVisibility(action.id,enabled:$0) }))
                            .labelsHidden().toggleStyle(.switch).controlSize(.small)
                    }.padding(.horizontal,6).frame(height:34)
                        .background(.blue.opacity(targetAction == index ? 0.2 : 0),in:.rect(cornerRadius:8))
                }
            }
        }.frame(height:208)
    }

    @ViewBuilder var results: some View {
        let entries = owner.displayedResults
        pageHeader("处理结果", count: entries.count, back: owner.backFromResults)
        if entries.isEmpty, let task = owner.recentPage {
            Text(task.name).lineLimit(1).truncationMode(.middle)
            Label(task.emptyMessage,systemImage:"info.circle")
                .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        } else {
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(entries, id: \.self) { file in
                        let gone = owner.isUnavailable(file)
                        HStack(spacing: 8) {
                            HStack(spacing: 7) {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: file.path))
                                    .resizable().frame(width: 27, height: 27)
                                Text(file.lastPathComponent).strikethrough(gone).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 0)
                            }.frame(maxHeight: .infinity)
                                .overlay { if !gone { DragHandle(file: file, owner: owner) } }
                                .help(file.path)
                            if gone {
                                Text(owner.recentPage?.temporary == true ? "已清理" : "已移动或删除")
                                    .font(.caption).fixedSize()
                            }
                            else {
                                Button("预览") { owner.preview(file) }.buttonStyle(.plain).foregroundStyle(.blue)
                                Button { owner.reveal(file) } label: {
                                    Image(systemName: "magnifyingglass")
                                }.buttonStyle(.plain).help("在访达中显示")
                            }
                            Button { owner.remove(file) } label: {
                                Image(systemName: "xmark").font(.caption.weight(.semibold))
                            }.buttonStyle(.plain).help("从列表移除，保留磁盘文件")
                        }.padding(.horizontal, 9).frame(height: 43).opacity(gone ? 0.5 : 1)
                            .background(owner.selected == file ? Color.blue.opacity(0.12) : Color.primary.opacity(0.045),
                                        in: .rect(cornerRadius: 10))
                    }
                }
            }.frame(height: CGFloat(max(1,min(5, entries.count)) * 47 - 4))
            if owner.recentPage == nil, let note = owner.resultNote {
                Label(note,systemImage:"info.circle").font(.caption).foregroundStyle(.secondary)
            }
            Text(owner.selected == nil ? "原位置已找不到结果" : "按空格键快速预览")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct RecentRow: View {
    let item: RecentTask
    let unavailable: Set<RecentFile>
    let open: () -> Void
    @ViewState private var hover = false

    var body: some View {
        let files = item.outputs ?? []
        let missingCount = files.lazy.filter { unavailable.contains($0) }.count
        let gone = !files.isEmpty && missingCount == files.count
        let partial = missingCount > 0 && !gone
        Button(action:open) {
            HStack(spacing:6) {
                Image(systemName: item.cancelled == true ? "minus.circle" : item.success ? "checkmark.circle" : "exclamationmark.circle")
                    .foregroundStyle(item.cancelled == true ? Color.secondary : item.success ? Color.green : Color.orange)
                if let split = item.name.range(of:" · ") {
                    HStack(spacing:0) {
                        Text(String(item.name[..<split.upperBound])).layoutPriority(1)
                        Text(String(item.name[split.upperBound...])).strikethrough(gone)
                            .foregroundStyle(gone ? Color.secondary : Color.primary).truncationMode(.middle)
                    }.lineLimit(1)
                } else {
                    Text(item.name).strikethrough(gone).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength:0)
                if partial { Text("缺 \(missingCount) 项").font(.caption).foregroundStyle(.secondary).fixedSize() }
                TimelineView(.periodic(from:item.date,by:60)) { context in
                    Text(item.elapsed(at:context.date)).font(.caption).monospacedDigit()
                        .foregroundStyle(.secondary).fixedSize()
                }.layoutPriority(2)
            }
            .frame(height:27)
            .background(.primary.opacity(hover ? 0.08 : 0),in:.rect(cornerRadius:7))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(item.name + (gone ? "（结果已移动或删除）" : ""))
        .accessibilityHint(gone ? "查看已失效的处理结果" : "查看本次处理结果")
    }
}

private struct CommandRow: View {
    let action: Plugin.Action
    let run: () -> Void
    @ViewState private var hover = false
    var body: some View {
        Button(action:run) {
            HStack(spacing:10) {
                Image(systemName:action.icon ?? "puzzlepiece.extension").frame(width:21).foregroundStyle(.blue)
                Text(action.title).lineLimit(1)
                Spacer()
                if action.paramsUI != nil {
                    Image(systemName:"chevron.right").font(.caption).foregroundStyle(.secondary)
                }
            }.padding(.horizontal,11).frame(height:34)
                .background(.primary.opacity(hover ? 0.09 : 0),in:.rect(cornerRadius:9))
                .contentShape(.rect)
        }.buttonStyle(.plain).onHover { hover = $0 }
    }
}

private struct Parameters: View {
    @ObservedObject var owner: Controller
    @ViewState private var value: String
    @ViewState private var error = ""
    @ViewState private var dragging: Int? = nil
    @ViewState private var hovering: Int? = nil
    @ViewState private var order: [URL]
    init(owner: Controller) {
        self.owner = owner
        _order = ViewState(initialValue:owner.files)
        _value = ViewState(initialValue:owner.passwordMode ? "" : owner.splitInput)
    }
    @ViewState private var offset: CGFloat = 0
    private var sorting: Bool { !owner.passwordMode && owner.pendingAction?.paramsUI?.first?.type == "reorder_list" }

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Image(systemName: owner.passwordMode ? "lock.fill" : (sorting ? "doc.on.doc" : "scissors")).foregroundStyle(.blue)
                Text(owner.passwordMode ? (owner.promptTask?.external?.plugin.name ?? "压缩包密码") : (owner.pendingAction?.title ?? "处理文件")).font(.headline)
                Spacer()
                if sorting { Text("\(order.count) 份").foregroundStyle(.secondary) }
            }
            if sorting {
                Text("从上到下合并，拖动文件行可调整顺序。").font(.callout).foregroundStyle(.secondary)
                ScrollView {
                    VStack(spacing:0) {
                        ForEach(Array(order.enumerated()),id:\.element) { index, url in
                            HStack(spacing:8) {
                                HStack(spacing:8) {
                                    Image(systemName:"line.3.horizontal").foregroundStyle(.secondary)
                                    Text("\(index+1)").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                                    Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                                    Spacer(minLength:1)
                                }.frame(height:38)
                                    .overlay {
                                        RowGrip { distance, finished in
                                            let target = min(order.count-1,max(0,index+Int((distance/39).rounded())))
                                            if finished {
                                                hovering = nil
                                                dragging = nil
                                                guard target != index else { return }
                                                withAnimation(.easeOut(duration:0.15)) {
                                                    order.move(fromOffsets:[index],toOffset:target > index ? target+1 : target)
                                                }
                                            } else {
                                                dragging = index
                                                hovering = target
                                            }
                                        }
                                    }.help(url.path)
                                Button { if index>0 { order.swapAt(index,index-1) } } label: { Image(systemName:"chevron.up") }
                                    .buttonStyle(.borderless).disabled(index==0).help("上移")
                                Button { if index+1<order.count { order.swapAt(index,index+1) } } label: { Image(systemName:"chevron.down") }
                                    .buttonStyle(.borderless).disabled(index+1==order.count).help("下移")
                            }.padding(.horizontal,11).frame(height:39)
                                .background(.blue.opacity(hovering == index ? 0.2 : 0),in:.rect(cornerRadius:8))
                                .opacity(dragging == index ? 0.6 : 1)
                        }
                    }
                }.frame(height:CGFloat(min(owner.files.count,7))*39)
                    .background(.primary.opacity(0.05),in:.rect(cornerRadius:10))
            } else {
                Text(owner.promptTask?.prompt?.message ?? owner.files.first?.lastPathComponent ?? "").font(.callout).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                if owner.passwordMode {
                    SecureField(owner.promptTask?.external == nil ? "输入解压密码" : "向外部插件提供密码",text:$value).textFieldStyle(.roundedBorder).onSubmit(submit)
                        .offset(x:offset).onAppear {
                            if owner.passwordRetry {
                                offset = -6
                                withAnimation(.spring(duration:0.42,bounce:0.75)) { offset = 0 }
                            }
                        }
                    if owner.passwordRetry { Text("密码不正确，请重试。").font(.caption).foregroundStyle(.red) }
                } else {
                    TextField("例如 3 或 3,7",text:$value).textFieldStyle(.roundedBorder).onSubmit(submit)
                    Text(error.isEmpty ? "在指定页之后拆分，多个页码用逗号分隔。" : error)
                        .font(.caption).foregroundStyle(error.isEmpty ? Color.secondary : Color.red)
                }
            }
            HStack {
                Button("返回") { value = ""; owner.show(owner.passwordMode ? .working : .actions) }.buttonStyle(.glass)
                Spacer()
                Button(owner.passwordMode ? "继续" : (sorting ? "开始合并" : "拆分"),action:submit)
                    .buttonStyle(.glassProminent).disabled(sorting ? order.isEmpty : value.isEmpty)
            }
        }
    }

    func submit() {
        if sorting {
            guard !order.isEmpty else { return }
            owner.files = order
            owner.execute()
        } else if owner.passwordMode {
            guard !value.isEmpty else { return }
            let password = value
            value = ""
            owner.execute(parameters:["password":password])
        } else {
            do {
                let cuts = try splitPoints(value)
                owner.execute(parameters:["page_split":cuts.map(String.init).joined(separator:",")])
            } catch { self.error = error.localizedDescription }
        }
    }
}
