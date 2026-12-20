import Foundation
var fm: FileManager { .default }
let base = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.deletingLastPathComponent()
let resources = base.deletingLastPathComponent().appendingPathComponent("Resources")
