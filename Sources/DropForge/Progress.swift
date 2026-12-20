import SwiftUI
import ForgeCore

struct TaskRow: View {
    @ObservedObject var item: WorkItem
    let owner: Controller
    var body: some View {
        VStack(spacing:6) {
            HStack {
                Text(item.title).font(.headline).lineLimit(1)
                Text(item.name).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer(minLength:0)
                if item.prompt != nil {
                    Button("输入密码") { owner.ask(item) }.controlSize(.small)
                }
                Button { owner.cancel(item) } label: { Image(systemName:"xmark.circle").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).disabled(item.stopping).help("取消任务").accessibilityLabel("取消任务")
            }
            ProgressView(value:item.percent,total:100).progressViewStyle(.linear).controlSize(.small)
                .opacity(item.started && item.prompt == nil ? 1 : 0.25)
            HStack {
                Text(item.detail).lineLimit(1).truncationMode(.middle)
                Spacer()
                if let percent = item.percent { Text("\(Int(percent))%").monospacedDigit() }
            }.font(.caption).foregroundStyle(.secondary)
        }.padding(.horizontal,10).frame(height:76)
            .background(.primary.opacity(0.05),in:.rect(cornerRadius:12))
    }
}
