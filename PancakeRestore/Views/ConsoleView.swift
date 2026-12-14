import SwiftUI

@MainActor
struct ConsoleView: View {
    @ObservedObject private var log = ConsoleLog.shared
    @State private var followTail = true
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        if log.entries.isEmpty {
                            Text("Nothing yet. Sign in or download something and each step appears here.")
                                .foregroundStyle(.secondary)
                                .padding(.top, 40)
                        }
                        ForEach(log.entries) { entry in
                            line(entry).id(entry.id)
                        }
                        MadeByFooter()
                            .padding(.top, 16)
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: log.entries.last?.id) { last in
                    guard followTail, let last else { return }
                    withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(last, anchor: .bottom) }
                }
                .onAppear {
                    if let last = log.entries.last?.id { proxy.scrollTo(last, anchor: .bottom) }
                }
            }
            .navigationTitle("Console")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Toggle(isOn: $followTail) {
                        Label("Follow", systemImage: "arrow.down.to.line")
                    }
                    .toggleStyle(.button)
                }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button {
                        UIPasteboard.general.string = log.text
                        copied = true
                    } label: {
                        Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                    .disabled(log.entries.isEmpty)
                    ShareLink(item: log.text) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                    .disabled(log.entries.isEmpty)
                    Button(role: .destructive) {
                        log.clear()
                    } label: {
                        Label("Clear", systemImage: "trash")
                    }
                    .disabled(log.entries.isEmpty)
                }
            }
            .task(id: copied) {
                guard copied else { return }
                try? await Task.sleep(for: .seconds(1.5))
                copied = false
            }
        }
    }

    private func line(_ entry: ConsoleLog.Entry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(entry.date, formatter: ConsoleLog.timeFormatter)
                .foregroundStyle(.secondary)
            Text(entry.message)
                .foregroundStyle(color(for: entry.level))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(.caption, design: .monospaced))
    }

    private func color(for level: ConsoleLog.Entry.Level) -> Color {
        switch level {
        case .info: .primary
        case .warn: .orange
        case .error: .red
        }
    }
}
