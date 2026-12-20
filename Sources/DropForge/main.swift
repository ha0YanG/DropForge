import AppKit
import SwiftUI
import QuickLookUI
import ForgeCore

let app = NSApplication.shared
let controller = Controller()
app.delegate = controller
app.setActivationPolicy(.accessory)
app.run()
