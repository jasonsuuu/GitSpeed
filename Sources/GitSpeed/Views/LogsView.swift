import SwiftUI
import GitSpeedCore

struct LogsView: View {
    @ObservedObject var model: AppModel
    @State private var levelFilter: LevelFilter = .all
    @State private var searchText = ""
    @State private var autoScroll = true

    enum LevelFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case info = "信息"
        case warn = "警告"
        case error = "错误"

        var id: String { rawValue }

        func matches(_ level: LogLevel) -> Bool {
            switch self {
            case .all: return true
            case .info: return level >= .info
            case .warn: return level >= .warn
            case .error: return level == .error
            }
        }
    }

    private var filtered: [LogEntry] {
        let query = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        return model.logs.filter { entry in
            guard levelFilter.matches(entry.level) else { return false }
            if query.isEmpty { return true }
            return entry.message.lowercased().contains(query) || entry.category.lowercased().contains(query)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PageHeader(title: "日志", subtitle: "实时查看代理请求、规则命中与证书操作记录")

            Card {
                VStack(spacing: 12) {
                    HStack(spacing: 10) {
                        Picker("", selection: $levelFilter) {
                            ForEach(LevelFilter.allCases) { f in
                                Text(f.rawValue).tag(f)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 240)

                        TextField("搜索日志…", text: $searchText)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(Color.black.opacity(0.035))
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Theme.border, lineWidth: 1))
                            .frame(maxWidth: 240)

                        Toggle("自动滚动", isOn: $autoScroll)
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.textSecondary)

                        Spacer()

                        Button("打开日志文件") { model.openLogFile() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        Button("清空") { model.clearLogs() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }

                    Divider().opacity(0.5)

                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 5) {
                                if filtered.isEmpty {
                                    Text("暂无日志")
                                        .font(.system(size: 12))
                                        .foregroundStyle(Theme.textTertiary)
                                        .padding(.top, 20)
                                }
                                ForEach(filtered) { entry in
                                    LogRow(entry: entry)
                                        .id(entry.id)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 4)
                        }
                        .frame(maxHeight: .infinity)
                        .onChange(of: filtered.count) { _, _ in
                            if autoScroll, let last = filtered.last {
                                proxy.scrollTo(last.id, anchor: .bottom)
                            }
                        }
                    }
                }
                .frame(maxHeight: .infinity)
            }
            .frame(maxHeight: .infinity)
        }
        .frame(maxHeight: .infinity)
    }
}
