import Foundation
import Testing
@testable import ForgeCore

@Test func recentTimeBoundaries() {
    let now = Date(timeIntervalSince1970: 123456)
    let task = RecentTask(title:"测试", inputs:[], outputs:[], date:now)
    for (seconds, label) in [(-2,"刚刚"),(0,"刚刚"),(299,"刚刚"),(300,"5分钟前"),
                             (3599,"59分钟前"),(3600,"1小时"),(86399,"23小时"),
                             (86400,"1天前"),(604799,"6天前"),(604800,"很久以前")] {
        #expect(task.elapsed(at:now.addingTimeInterval(Double(seconds))) == label)
    }
}

@Test func recentLegacyAndEmptyRecords() throws {
    let old = #"[{"name":"压缩为 7z · 样本.pdf","success":true,"date":0}]"#
    let record = try JSONDecoder().decode([RecentTask].self,from:Data(old.utf8))[0]
    #expect(record.outputs == nil)
    #expect(record.emptyMessage.contains("旧版"))
    let task = RecentTask(title:"取消",inputs:[],outputs:[],success:false,cancelled:true)
    #expect(task.outputs == [])
    #expect(task.emptyMessage.contains("已取消"))
}

@Test func recentFileIdentityAfterReload() throws {
    let fm = FileManager.default
    let root = URL(fileURLWithPath:#filePath).deletingLastPathComponent().appendingPathComponent(".test-"+UUID().uuidString)
    try fm.createDirectory(at:root,withIntermediateDirectories:false)
    defer { try? fm.removeItem(at:root) }
    let input = root.appendingPathComponent("输入.txt")
    let a = root.appendingPathComponent("转换 1.wav")
    let b = root.appendingPathComponent("解压结果",isDirectory:true)
    try Data().write(to:input)
    try Data("A".utf8).write(to:a)
    try fm.createDirectory(at:b,withIntermediateDirectories:false)
    let original = RecentTask(title:"批量转换",inputs:[input],outputs:[a,b])
    let data = try JSONEncoder().encode(original)
    let files = try #require(JSONDecoder().decode(RecentTask.self,from:data).outputs)
    #expect(files.map(\.url) == [a,b])
    try fm.removeItem(at:input)
    #expect(files.allSatisfy { $0.available })
    let moved = root.appendingPathComponent("移动.wav")
    try fm.moveItem(at:a,to:moved)
    #expect(!files[0].available && files[1].available)
    try Data("replacement".utf8).write(to:a)
    #expect(!files[0].available)
    #expect(RecentFile(a).available)
    try fm.removeItem(at:b)
    #expect(!files[1].available)
    try fm.removeItem(at:a)
    try fm.moveItem(at:moved,to:a)
    #expect(files[0].available)
}
