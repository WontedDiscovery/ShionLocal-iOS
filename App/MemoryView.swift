import SwiftUI

struct MemoryView: View {
    @Environment(AppStore.self) private var store
    @State private var newNote = ""
    @State private var editingNote: MemoryNote?
    @State private var editingText = ""
    @FocusState private var newNoteFocused: Bool

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 10) {
                        TextField("想讓汐音記得的小事…", text: $newNote, axis: .vertical)
                            .lineLimit(1...3)
                            .frame(minHeight: 44)
                            .focused($newNoteFocused)
                        Button {
                            store.addMemoryNote(newNote)
                            newNote = ""
                        } label: {
                            Image(systemName: "plus.circle.fill")
                                .font(.system(size: 28))
                                .foregroundStyle(newNote.trimmingCharacters(in: .whitespaces).isEmpty
                                                 ? Color.secondary.opacity(0.4) : Theme.accent)
                                .frame(width: 44, height: 44)
                        }
                        .disabled(newNote.trimmingCharacters(in: .whitespaces).isEmpty)
                        .accessibilityLabel("新增記憶")
                    }
                } footer: {
                    Text("記憶只存在這支手機裡。聊天時汐音只會挑幾條最相關的帶進對話，不會整包塞進去。")
                }

                Section("已記得的") {
                    if store.memoryNotes.isEmpty {
                        VStack(spacing: 8) {
                            RibbonMark(size: 40)
                            Text("還沒有記憶筆記。\n寫下你的喜好或日常小事，我會好好收著。")
                                .multilineTextAlignment(.center)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                    }
                    ForEach(store.memoryNotes.sorted { $0.updatedAt > $1.updatedAt }) { note in
                        Button {
                            editingNote = note
                            editingText = note.text
                        } label: {
                            HStack {
                                Text(note.text)
                                    .foregroundStyle(.primary)
                                    .multilineTextAlignment(.leading)
                                Spacer()
                                Image(systemName: "pencil")
                                    .foregroundStyle(.secondary)
                            }
                            .frame(minHeight: 44)
                        }
                    }
                    .onDelete { offsets in
                        let sorted = store.memoryNotes.sorted { $0.updatedAt > $1.updatedAt }
                        for index in offsets {
                            store.deleteMemoryNote(id: sorted[index].id)
                        }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button {
                        newNoteFocused = false
                    } label: {
                        Image(systemName: "chevron.down")
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("收起鍵盤")
                }
            }
            .navigationTitle("記憶")
            .alert("編輯記憶", isPresented: editingPresented) {
                TextField("記憶內容", text: $editingText)
                Button("儲存") {
                    if let note = editingNote {
                        store.updateMemoryNote(id: note.id, text: editingText)
                    }
                    editingNote = nil
                }
                Button("取消", role: .cancel) { editingNote = nil }
            }
        }
    }

    private var editingPresented: Binding<Bool> {
        Binding(
            get: { editingNote != nil },
            set: { if !$0 { editingNote = nil } }
        )
    }
}
