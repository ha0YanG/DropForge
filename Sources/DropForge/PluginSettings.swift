import SwiftUI
import AppKit
import ForgeCore

extension Controller {
    var pluginRoot:URL {
        return URL.applicationSupportDirectory.appendingPathComponent("DropForge/Plugins",isDirectory:true)
    }
    func openPluginFolder() {
        do {
            try FileManager.default.createDirectory(at:pluginRoot,withIntermediateDirectories:true)
            close()
            NSWorkspace.shared.open(pluginRoot)
        } catch { message(error.localizedDescription,error:true) }
    }
    func trusted(_ item:InstalledPlugin) -> Bool { grants[item.id] == item.fingerprint }
    func reloadPlugins() {
        (installed,issues) = InstalledPlugin.discover(in:pluginRoot,builtins:builtins)
        grants = grants.filter { key,value in installed.contains { $0.id == key && $0.fingerprint == value } }
        UserDefaults.standard.set(grants,forKey:"trustedPlugins")
    }
    func authorize(_ item:InstalledPlugin, allow:Bool) {
        grants[item.id] = allow ? item.fingerprint : nil
        UserDefaults.standard.set(grants,forKey:"trustedPlugins")
        if !allow {
            for job in jobs where job.external?.id == item.id { cancel(job) }
        }
        show(.extensions)
    }
    func confirmTrust(_ item:InstalledPlugin) {
        if trusted(item) { authorize(item,allow:false); return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "信任「"+item.plugin.name+"」？"
        alert.informativeText = item.folder.path+"\n\n仅允许格式转换和归档。插件不能直接联网。信任后，下载运行资源或发送文件仍需另行确认。请核实插件来源和代码。"
        alert.addButton(withTitle:"取消")
        alert.addButton(withTitle:"信任并启用")
        close()
        NSApp.activate()
        if alert.runModal() == .alertSecondButtonReturn { authorize(item,allow:true) }
        else { show(.extensions) }
    }
}

struct PluginSettings: View {
    @ObservedObject var owner:Controller
    var body:some View {
        HStack {
            Button("打开插件文件夹",action:owner.openPluginFolder)
            Spacer()
            Button("刷新") { owner.reloadPlugins(); owner.show(.extensions) }
        }
        Text("将 .dropplugin 文件夹放入后刷新。信任插件不会授予联网权限。")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        ScrollView {
            VStack(alignment:.leading,spacing:12) {
                if owner.installed.isEmpty && owner.issues.isEmpty {
                    Text("未发现外部插件").foregroundStyle(.secondary)
                }
                ForEach(owner.installed) { item in
                    HStack {
                        VStack(alignment:.leading) {
                            Text(item.plugin.name).font(.headline).lineLimit(1)
                            Text(item.id+" · "+item.plugin.version).lineLimit(1).font(.caption).foregroundStyle(.secondary)
                        }.help(item.folder.path)
                        Spacer()
                        Button(owner.trusted(item) ? "撤销信任" : "信任…") { owner.confirmTrust(item) }.controlSize(.small)
                    }
                }
                ForEach(owner.issues,id:\.self) { issue in
                    Text(issue).font(.caption).foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true)
                }
            }.frame(maxWidth:.infinity,alignment:.leading)
        }.frame(height:195)
    }
}

struct PluginForm: View {
    @ObservedObject var owner: Controller
    let action:Plugin.Action
    let plugin:InstalledPlugin
    @SwiftUI.State private var values = [String:String]()
    @SwiftUI.State private var order:[URL]
    @SwiftUI.State private var error = ""
    init(owner:Controller,action:Plugin.Action,plugin:InstalledPlugin) {
        self.owner = owner
        self.action = action
        self.plugin = plugin
        _order = SwiftUI.State(initialValue:owner.files)
    }
    private var fields:[Plugin.Field] { action.paramsUI ?? [] }
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Text(action.title).font(.headline).lineLimit(1)
            Text("外部插件 · "+plugin.plugin.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            ScrollView {
                VStack(alignment:.leading,spacing:12) {
                    ForEach(fields,id:\.key) { field in
                        Text(field.label + (field.required == true ? " *" : "")).lineLimit(2)
                        control(field)
                    }
                }.frame(maxWidth:.infinity,alignment:.leading).padding(3)
            }.frame(height:CGFloat(min(320,fields.count*76 + (fields.contains{$0.type == "reorder_list"} ? 120 : 0))))
            Text(error).lineLimit(1).foregroundStyle(.red).font(.caption).frame(height:16)
            HStack {
                Button("返回") { owner.show(.actions) }.buttonStyle(.glass)
                Spacer()
                Button("开始处理",action:submit).buttonStyle(.glassProminent)
            }
        }
    }
    @ViewBuilder private func control(_ field:Plugin.Field) -> some View {
        let value = Binding<String>(get:{values[field.key] ?? ""},set:{values[field.key] = $0})
        let hint = field.placeholder ?? field.label
        switch field.type {
        case "password": SecureField(hint,text:value)
        case "toggle":
            Toggle(field.label,isOn:Binding(get:{value.wrappedValue == "true"},set:{value.wrappedValue = String($0)}))
                .toggleStyle(.switch).labelsHidden()
        case "select":
            Picker(field.label,selection:value) {
                Text("请选择").tag("")
                ForEach(field.options ?? [],id:\.self) { Text($0).tag($0) }
            }.labelsHidden()
        case "directory_picker":
            HStack {
                Text(value.wrappedValue.isEmpty ? "尚未选择" : value.wrappedValue).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("选择…") {
                    owner.pickingFolder = true
                    defer { owner.pickingFolder = false }
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = false
                    panel.canChooseDirectories = true
                    panel.canCreateDirectories = true
                    owner.panel.orderOut(nil)
                    NSApp.activate()
                    if panel.runModal() == .OK { value.wrappedValue = panel.url?.path ?? "" }
                    owner.panel.makeKeyAndOrderFront(nil)
                }
            }
        case "reorder_list":
            ForEach(Array(order.enumerated()),id:\.offset) { i,url in
                HStack {
                    Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button { if i>0 { order.swapAt(i,i-1) } } label: { Image(systemName:"chevron.up") }.disabled(i==0)
                    Button { if i+1<order.count { order.swapAt(i,i+1) } } label: { Image(systemName:"chevron.down") }.disabled(i+1==order.count)
                }
            }
        default: TextField(hint,text:value)
        }
    }
    private func submit() {
        var params = values
        for field in fields {
            let value = params[field.key] ?? ""
            switch field.type {
            case "toggle": params[field.key] = value == "true" ? "true":"false"
            case "reorder_list": params[field.key] = Files.paths(order)
            case "number" where !value.isEmpty:
                guard Double(value)?.isFinite == true else { error = "请输入有效数字 · "+field.label; return }
            case "page_split" where !value.isEmpty:
                do { params[field.key] = try splitPoints(value).map(String.init).joined(separator:",") }
                catch { self.error = error.localizedDescription; return }
            default:
                if field.required == true && value.isEmpty { error = "请填写 · "+field.label; return }
            }
        }
        owner.files = order
        values = [:]
        owner.execute(parameters:params)
    }
}

extension Controller {
    func approveNetwork(_ item:WorkItem, request:NetworkRequest, paths:[String]) throws -> Bool {
        guard let plugin = item.external, trusted(plugin), !terminating,
              jobs.contains(where:{ $0 === item }), !item.stopping else { throw CancellationError() }
        guard allowPluginRequests else {
            throw OperationError.message("插件联网已关闭。可在偏好设置中允许插件申请联网。")
        }
        let alert = NSAlert()
        let download = request.purpose == .resource
        alert.alertStyle = .warning
        alert.messageText = download ? "允许下载插件运行资源？" : "允许将 \(paths.count) 个文件发送到外部服务？"
        let source = plugin.plugin.name.components(separatedBy:.controlCharacters).joined(separator:" ")
        let destination = download ? "下载地址" : "接收地址"
        let resource = download ? "运行资源" : "处理服务"
        let explanation = download
            ? "仅下载并校验此资源，不发送文件。缓存有效时会直接复用。"
            : "将发送下列文件的完整内容。发送后无法撤回，请确认接收方可信。"
        alert.informativeText = """
        插件　\(source)
        \(resource)　\(request.name)
        用途　\(request.reason)

        \(destination)
        \(request.url)

        \(explanation)
        """
        if !download {
            let scroll = NSScrollView(frame:NSRect(x:0,y:0,width:370,height:100))
            scroll.hasVerticalScroller = true
            scroll.borderType = .bezelBorder
            let list = NSTextView(frame:scroll.contentView.bounds)
            list.autoresizingMask = [.width]
            list.isVerticallyResizable = true
            list.textContainer?.widthTracksTextView = true
            list.isEditable = false
            list.font = .systemFont(ofSize:12)
            list.string = paths.enumerated().map { index,path in
                String(index+1)+". "+path.components(separatedBy:.controlCharacters).joined(separator:"�")
            }.joined(separator:"\n")
            scroll.documentView = list
            alert.accessoryView = scroll
        }
        alert.addButton(withTitle:"拒绝").keyEquivalent = "\r"
        alert.addButton(withTitle:download ? "允许本次下载" : "仅发送本次文件").keyEquivalent = ""
        let restore = page == .working
        if restore { close() }
        NSApp.activate()
        item.detail = "等待联网确认"
        let accepted = alert.runModal() == .alertSecondButtonReturn
        if restore && page == nil && !terminating { show(.working) }
        guard accepted, allowPluginRequests, !terminating, !item.stopping, trusted(plugin) else { return false }
        item.detail = download ? "正在下载运行资源" : "正在请求外部处理"
        return true
    }
}
