import SwiftUI

/// Lists tab: index of named lists → detail with checkable items + add-by-voice.
struct ListsView: View {
    @EnvironmentObject var orch: Orchestrator
    @State private var lists: [TodoList] = []
    @State private var selected: TodoList?
    @State private var newListName = ""

    private var store: ListStore? { orch.listStore }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("My lists", systemImage: "list.bullet")
                            .font(Theme.sectionTitle)
                        Text("Say or type a list; dictate items and check them off.")
                            .font(.caption).foregroundStyle(.secondary)
                        HStack {
                            TextField("New list name (e.g. Grocery)", text: $newListName)
                                .frame(maxWidth: 240)
                            Button("Create") {
                                let name = newListName.trimmingCharacters(in: .whitespaces)
                                guard !name.isEmpty, let id = store?.createList(name: name), id > 0 else { return }
                                newListName = ""
                                reload()
                            }
                            .buttonStyle(LWFSecondaryButton())
                        }
                        if lists.isEmpty {
                            Text("No lists yet — create one above.")
                                .font(.caption).foregroundStyle(.tertiary)
                        }
                        ForEach(lists) { list in
                            Button { selected = list } label: {
                                HStack(spacing: 12) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(Theme.accent.opacity(0.14)).frame(width: 40, height: 40)
                                        Image(systemName: "checklist").foregroundStyle(Theme.accent)
                                    }
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(list.name).font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(Theme.text)
                                        Text("\(list.doneCount)/\(list.itemCount) done")
                                            .font(.caption).foregroundStyle(Theme.textMuted)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                                }
                                .padding(12)
                                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.card))
                                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.black.opacity(0.05)))
                                .shadow(color: .black.opacity(0.05), radius: 7, y: 2)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(6)
                }
            }
            .padding(24)
        }
        .background(Theme.canvas)
        .onAppear(perform: reload)
        .sheet(item: $selected, onDismiss: reload) { list in
            ListDetailSheet(list: list, store: store)
        }
    }

    private func reload() { lists = store?.lists() ?? [] }
}

/// One list: checkable items, add by text or by voice, delete.
struct ListDetailSheet: View {
    @Environment(\.dismiss) private var dismiss
    let list: TodoList
    let store: ListStore?

    @State private var items: [ListItem] = []
    @State private var newText = ""
    @State private var recorder = AudioRecorder()
    @State private var voiceState = ""  // "", "Recording…", "Adding…"

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(list.name, systemImage: "checklist").font(.title3.weight(.semibold))
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if items.isEmpty {
                        Text("No items yet — add by typing or voice below.")
                            .font(.caption).foregroundStyle(.tertiary)
                    }
                    ForEach(items) { item in
                        HStack(spacing: 10) {
                            Button { store?.toggleItem(id: item.id); reload() } label: {
                                Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(item.done ? .green : .secondary)
                            }.buttonStyle(.plain)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.text)
                                    .strikethrough(item.done).foregroundStyle(item.done ? .secondary : Theme.text)
                                if let note = item.note, !note.isEmpty {
                                    Text(note).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Button { store?.deleteItem(id: item.id); reload() } label: {
                                Image(systemName: "trash").font(.caption)
                            }.buttonStyle(.plain).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 3)
                    }
                }
            }
            HStack {
                TextField("Add an item", text: $newText)
                Button("Add") {
                    let t = newText.trimmingCharacters(in: .whitespaces)
                    guard !t.isEmpty else { return }
                    store?.addItem(listID: list.id, text: t, note: nil); newText = ""; reload()
                }
                .buttonStyle(LWFSecondaryButton())
                Button {
                    if voiceState.isEmpty { startVoice() }
                } label: {
                    Label(voiceState.isEmpty ? "Add by voice" : voiceState,
                          systemImage: "mic.fill")
                }
                .buttonStyle(LWFPrimaryButton())
                .disabled(!voiceState.isEmpty)
            }
        }
        .padding(24).frame(width: 520, height: 460)
        .onAppear(perform: reload)
    }

    private func reload() { items = store?.items(listID: list.id) ?? [] }

    private func startVoice() {
        do { try recorder.start() } catch { return }
        voiceState = "Recording…"
        // Record a fixed 4s window, then transcribe + parse + append.
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            guard let (wav, _) = recorder.stop() else { voiceState = ""; return }
            voiceState = "Adding…"
            Task {
                defer { try? FileManager.default.removeItem(at: wav) }
                let text = (try? await WhisperClient().transcribe(wavFile: wav))?.text ?? ""
                if !text.isEmpty {
                    let parsed = await ListParser.parse(text)
                    store?.addItems(listID: list.id, parsed.items.map { ($0.text, $0.note) })
                }
                voiceState = ""
                reload()
            }
        }
    }
}
