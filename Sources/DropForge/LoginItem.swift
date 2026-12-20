import AppKit
import ServiceManagement
import SwiftUI

// macOS owns the login item. Reading the setting must never register the app.
@MainActor
protocol LoginItemService {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: LoginItemService {}

@MainActor
struct LoginItemSetting {
    private let service: any LoginItemService
    private(set) var status: SMAppService.Status
    private(set) var error: String?

    init(service: any LoginItemService = SMAppService.mainApp) {
        self.service = service
        status = service.status
    }

    var enabled: Bool { status == .enabled }

    mutating func refresh() {
        status = service.status
        error = nil
    }

    mutating func setEnabled(_ value: Bool) {
        refresh()
        guard enabled != value, status != .requiresApproval else { return }
        do {
            if value { try service.register() }
            else { try service.unregister() }
        } catch {
            self.error = error.localizedDescription
        }
        status = service.status
        if enabled == value || status == .requiresApproval {
            error = nil
        } else if error == nil {
            error = "请在系统设置中检查 DropForge 的登录项。"
        }
    }
}

struct LoginItemToggle: View {
    let closePanel: () -> Void
    @SwiftUI.State private var setting = LoginItemSetting()

    var body: some View {
        HStack {
            Text("登录时启动")
            Spacer()
            if setting.status == .requiresApproval {
                Button("前往系统设置允许…", action: openSettings)
                    .controlSize(.small)
            } else if let error = setting.error {
                Button("设置失败，查看登录项…", action: openSettings)
                    .controlSize(.small).help(error)
            }
            Toggle("登录时启动", isOn: Binding(
                get: { setting.enabled },
                set: { value in
                    if setting.status == .requiresApproval { openSettings() }
                    else { setting.setEnabled(value) }
                }
            ))
            .labelsHidden().toggleStyle(.switch).controlSize(.small)
            .help("登录此 Mac 时自动在菜单栏运行 DropForge")
        }
        .frame(height: 20)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            setting.refresh()
        }
    }

    private func openSettings() {
        closePanel()
        SMAppService.openSystemSettingsLoginItems()
    }
}
