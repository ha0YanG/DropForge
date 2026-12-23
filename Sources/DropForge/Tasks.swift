import AppKit
import ForgeCore
import SwiftUI

@MainActor
final class WorkItem: ObservableObject, Identifiable {
    nonisolated let id: String
    let title: String
    let inputs: [URL]
    let action: Plugin.Action?
    let origin: Page
    let split: String
    let target: URL
    let timeout: Int
    let external: InstalledPlugin?
    let temporary: PreviewSession?
    let runner = PluginRunner()
    var request: Request?
    var timer: Task<Void,Never>?
    var started = false
    var longRunning = false
    @Published var stopping = false
    @Published var prompt: WorkerEvent?
    @Published var percent: Double?
    @Published var detail = "排队中"
    var name:String { inputs.count == 1 ? inputs[0].lastPathComponent : "\(inputs.count) 个文件" }

    init(_ job:Request, title:String, inputs:[URL], action:Plugin.Action?, origin:Page, target:URL,
         timeout:Int, external:InstalledPlugin?, temporary:PreviewSession?) {
        id = job.taskId
        request = job
        self.inputs = inputs
        self.title = title
        self.origin = origin
        self.target = target
        self.action = action
        self.external = external
        self.timeout = timeout
        self.temporary = temporary
        split = external == nil ? job.params["page_split"] ?? "" : ""
    }
}

extension Controller {
    var busy:Bool { !jobs.isEmpty }
    var canHide:Bool { jobs.contains { $0.longRunning } }
    var passwordMode:Bool { promptTask != nil }
    var passwordRetry:Bool { promptTask?.prompt?.retry == true }
    var externalSelection:InstalledPlugin? {
        guard let action = pendingAction else { return nil }
        return installed.first { $0.plugin.actions.contains { $0.id == action.id } }
    }

    func process(tar:Bool) {
        submit(id:tar ? "tar":"desktop",title:tar ? "打包为 TAR":"拷贝到桌面",
               folder:tar ? Files.folder(files,desktop:.desktopDirectory) : .desktopDirectory)
    }

    func execute(parameters:[String:String] = [:]) {
        if let item = promptTask {
            guard item.prompt != nil, let value = parameters["password"], !value.isEmpty else { return }
            item.prompt = nil
            item.detail = "正在验证"
            item.runner.answer(value)
            show(.working)
            return
        }
        guard let action = pendingAction, let folder = pendingFolder,
              let plugin = plugins.first(where:{ $0.actions.contains(where:{ $0.id == action.id }) }) else { return }
        var params = parameters
        if ["word_pdf","word_long"].contains(action.id) { params["useOffice"] = String(useOffice) }
        submit(id:action.id,title:action.title,folder:folder,params:params,action:action,
               timeout:plugin.timeoutSeconds ?? 300,external:externalSelection)
    }

    private func submit(id:String,title:String,folder:URL,params:[String:String] = [:],
                        action:Plugin.Action? = nil,timeout:Int = 600,external:InstalledPlugin? = nil) {
        do {
            try Files.validate(files)
            let temp = action?.outputBehavior == "temp_browser" ? try PreviewSession() : nil
            let destination = temp?.directory ?? (id == "extract" ? files[0].deletingLastPathComponent() : folder)
            let request = Request(action:id,inputs:files,directory:destination,params:params)
            let item = WorkItem(request,title:title,inputs:files,action:action,origin:page == .parameters ? .parameters : .actions,
                                target:folder,timeout:timeout,external:external,temporary:temp)
            if !busy { batchError = nil; batchOrigin = nil; batchHasResults = false }
            if !allowPluginRequests { item.runner.transfers.block() }
            jobs.append(item)
            show(.working)
            schedule()
        } catch { message(error.localizedDescription,error:true) }
    }

    private func schedule() {
        for item in jobs where !item.started {
            guard jobs.filter({$0.started}).count < 2, let job = item.request else { break }
            item.request = nil
            item.started = true
            item.detail = "正在处理"
            item.timer = Task { [weak self, weak item] in
                do { try await Task.sleep(for:.seconds(5)) } catch { return }
                guard let self, let item, self.jobs.contains(where:{$0 === item}) else { return }
                item.longRunning = true
                if self.page == .working { self.show(.working) }
                self.refreshStatus()
            }
            let runner = item.runner, timeout = item.timeout, plugin = item.external
            let behavior = item.action?.outputBehavior ?? "shelf_bubble"
            DispatchQueue.global(qos:.userInitiated).async { [self,item] in
                let reply = runner.run(job,external:plugin,timeout:timeout,behavior:behavior,approve:{ request, paths in
                    try DispatchQueue.main.sync {
                        try self.approveNetwork(item,request:request,paths:paths)
                    }
                }) { event in
                    DispatchQueue.main.async { self.update(item,event) }
                }
                // AppKit waits in a nested modal loop during asynchronous termination.
                RunLoop.main.perform(inModes:[.default,.modalPanel,.common]) {
                    MainActor.assumeIsolated { self.finish(item,reply) }
                }
            }
        }
        refreshStatus()
    }

    private func update(_ item:WorkItem,_ event:WorkerEvent) {
        guard !item.stopping, jobs.contains(where:{$0 === item}) else { return }
        if event.type == "request_input" {
            item.prompt = event
            item.detail = "等待密码"
            if page == .working || (page == nil && !hiddenProgress && !pickingFolder) { ask(item) }
        } else {
            item.percent = event.percent
            item.detail = String((event.message ?? "正在处理").prefix(200))
        }
    }

    func ask(_ item:WorkItem) {
        guard item.prompt != nil, !item.stopping else { return }
        promptTask = item
        show(.parameters)
    }

    func cancel(_ item:WorkItem) {
        guard item.runner.cancel() else { return }
        item.stopping = true
        item.detail = "正在取消"
        item.prompt = nil
        if promptTask === item { show(.working) }
        if !item.started { finish(item,Reply(item.id,urls:[],code:"CANCEL")) }
    }

    private func finish(_ item:WorkItem,_ reply:Reply) {
        item.timer?.cancel()
        let showingPrompt = promptTask === item
        jobs.removeAll { $0 === item }
        let cancelled = reply.errorCode == "CANCEL"
        let outputs = reply.outputs.map { URL(fileURLWithPath:$0.path,isDirectory:$0.isDirectory) }
        record(item.title,success:reply.status == "ok",inputs:item.inputs,cancelled:cancelled,
               outputs:outputs,temporary:item.temporary != nil)
        if terminating {
            item.temporary?.clear()
            if jobs.isEmpty { NSApp.reply(toApplicationShouldTerminate:true) }
            return
        }
        if let temp = item.temporary {
            if outputs.isEmpty { temp.clear() }
            else { present(ArchiveWindow(session:temp,outputs:outputs)) }
        } else if !outputs.isEmpty && item.action?.outputBehavior != "silent_toast" {
            let previous = selected
            addResults(outputs)
            if page == .results, previous != nil || recentPage != nil { selected = previous }
            resultNote = reply.note
            batchHasResults = true
            batchOrigin = item
        }
        if reply.status != "ok" && !cancelled {
            batchError = item.title+" · "+String((reply.errorMessage ?? "处理失败").prefix(180))
        }
        schedule()
        if page == .results && !exporting { show(.results) }
        if page == .home { show(.home) }
        if busy {
            if showingPrompt || page == .working {
                if showingPrompt, let waiting = jobs.first(where:{$0.prompt != nil}) { ask(waiting) }
                else { show(.working) }
            }
            return
        }
        hiddenProgress = false
        defer { batchOrigin = nil }
        guard !pickingFolder, page == .working || showingPrompt || page == nil else { return }
        if batchHasResults, let origin = batchOrigin {
            files = origin.inputs
            pendingFolder = origin.target
            pendingAction = origin.action
            splitInput = origin.split
            if let error = batchError { resultNote = error }
            showResults(from:origin.origin)
        } else if let error = batchError { message(error,error:true) }
        else if cancelled { message("已取消") }
        else if item.temporary != nil { close() }
        else { message(reply.note ?? "处理完成") }
    }

    func applicationShouldTerminate(_ sender:NSApplication) -> NSApplication.TerminateReply {
        guard busy else { return .terminateNow }
        terminating = true
        for item in jobs where item.started { cancel(item) }
        jobs.removeAll { !$0.started }
        return jobs.isEmpty ? .terminateNow : .terminateLater
    }
}
