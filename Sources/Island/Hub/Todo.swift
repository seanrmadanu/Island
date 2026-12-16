import SwiftUI

/// The To-do list on Home: plain tasks you tick off. Kept between launches (in Island's preferences).
@MainActor
final class TodoStore: ObservableObject {
    struct Item: Identifiable, Codable, Equatable {
        var id = UUID()
        var text: String
        var done = false
    }

    private static let key = "todo.items"
    @Published private(set) var items: [Item]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        items = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([Item].self, from: $0) } ?? []
    }

    private let defaults: UserDefaults

    func add(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        items.append(Item(text: t))
        save()
    }

    func rename(_ id: UUID, to text: String) {
        let title = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, let index = items.firstIndex(where: { $0.id == id }),
              items[index].text != title else { return }
        items[index].text = title
        save()
    }

    func toggle(_ id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].done.toggle()
        save()
    }

    func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
        save()
    }

    private func save() { defaults.set(try? JSONEncoder().encode(items), forKey: Self.key) }
}

struct TodoColumn: View {
    @ObservedObject var hub: IslandHub
    @ObservedObject var store: TodoStore
    @Binding var active: Bool
    @Binding var draft: String
    @State private var editing: UUID?
    @State private var title = ""
    @State private var addFocus = 0
    @State private var hovered: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                MiddleTabs(active: $active)
                Spacer()
                if !hub.events.isEmpty {
                    Button { hub.open(.notifications) } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "bell.fill").font(.system(size: 9, weight: .semibold))
                            Text("\(hub.events.count)").font(.system(size: 10, weight: .semibold).monospacedDigit())
                        }
                        .foregroundStyle(.white.opacity(0.5))
                        .padding(.horizontal, 6)
                        .frame(height: 16)
                        .background(Capsule().fill(.white.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                    .help("Notifications")
                }
            }
            .frame(height: 20)
            ScrollViewReader { reader in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(store.items) { item in
                            row(item).id(item.id)
                        }
                        HStack(spacing: 8) {
                            Image(systemName: "plus").frame(width: 16)
                                .foregroundStyle(.secondary)
                            TaskField(text: $draft, request: addFocus, placeholder: "Add a task",
                                      submit: {
                                store.add(draft)
                                draft = ""
                                addFocus += 1
                            }, back: { moveUp(from: nil) }, end: {})
                        }
                        .frame(height: 24)
                        .id("add")
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: addFocus) { _, _ in reader.scrollTo("add", anchor: .bottom) }
                .onChange(of: editing) { _, id in
                    if let id { reader.scrollTo(id) }
                }
            }
        }
        .onDisappear { finish() }
    }

    private func finish() {
        if let editing { store.rename(editing, to: title) }
        editing = nil
    }

    private func edit(_ item: TodoStore.Item) {
        finish()
        title = item.text
        editing = item.id
    }

    private func moveUp(from id: UUID?) {
        let index = store.items.firstIndex { $0.id == id } ?? store.items.count
        guard index > 0 else { return }
        let previous = store.items[index - 1]
        if let id { store.remove(id) }
        edit(previous)
    }

    private func row(_ item: TodoStore.Item) -> some View {
        HStack(spacing: 8) {
            Button { store.toggle(item.id) } label: {
                Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16))
                    .foregroundStyle(.white.opacity(item.done ? 0.85 : 0.5))
            }
            .buttonStyle(.plain)
            .help(item.done ? "Mark as not done" : "Mark as done")
            if editing == item.id {
                TaskField(text: $title, request: 1, placeholder: "Task", submit: {
                    finish()
                    addFocus += 1
                }, back: { moveUp(from: item.id) }, end: {
                    if editing == item.id { finish() }
                })
                .id(item.id)
            } else {
                Text(item.text)
                    .font(.system(size: 12))
                    .strikethrough(item.done)
                    .foregroundStyle(.white.opacity(item.done ? 0.45 : 0.9))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { edit(item) }
                    .help(item.text)
            }
            Button {
                if editing == item.id { editing = nil }
                store.remove(item.id)
            } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                    .frame(width: 16, height: 16)
            }
            .buttonStyle(.plain)
            .opacity(hovered == item.id ? 0.5 : 0)
            .help("Delete")
        }
        .frame(height: 24)
        .onHover { hovered = $0 ? item.id : nil }
    }
}

/// Let the Mac field editor handle normal text deletion, selection and input methods.
private struct TaskField: NSViewRepresentable {
    @Binding var text: String
    let request: Int
    let placeholder: String
    let submit: () -> Void
    let back: () -> Void
    let end: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 12)
        field.textColor = .white
        field.placeholderString = placeholder
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        let coordinator = context.coordinator
        coordinator.owner = self
        if field.stringValue != text { field.stringValue = text }
        guard request != coordinator.lastRequest else { return }
        coordinator.lastRequest = request
        DispatchQueue.main.async { [weak field] in
            guard let field, let window = field.window else { return }
            window.makeKey()
            window.makeFirstResponder(field)
            field.currentEditor()?.selectedRange = NSRange(location: field.stringValue.utf16.count, length: 0)
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        var owner: TaskField
        var lastRequest = 0
        init(_ owner: TaskField) { self.owner = owner }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSTextField { owner.text = field.stringValue }
        }

        func controlTextDidEndEditing(_ notification: Notification) { owner.end() }

        func control(_ control: NSControl, textView: NSTextView,
                     doCommandBy command: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            if command == #selector(NSResponder.deleteBackward(_:)), textView.string.isEmpty {
                owner.back()
                return true
            }
            if command == #selector(NSResponder.insertNewline(_:)) {
                owner.submit()
                return true
            }
            return false
        }
    }
}
