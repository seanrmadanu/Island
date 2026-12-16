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

/// The middle column of Home: a checklist. Click the circle (or the task) to tick it off: it gets a single line
/// through it. Type in "Add a task" and press Return to add one; × (on hover) deletes. The bell at the top right opens
/// the notifications.
struct TodoColumn: View {
    @ObservedObject var hub: IslandHub
    @ObservedObject var store: TodoStore
    @State private var draft = ""
    @FocusState private var typing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                ColumnHeader("To-do")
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
            .frame(height: 16)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(store.items) { item in
                        TodoRow(item: item, onToggle: { store.toggle(item.id) }, onDelete: { store.remove(item.id) })
                    }
                    addRow
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: store.items)
    }

    private var addRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "plus")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white.opacity(0.4))
                .frame(width: 16)
            TextField("Add a task", text: $draft)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(.white)
                .focused($typing)
                .onSubmit {
                    store.add(draft)
                    draft = ""
                    typing = true   // keep typing the next one
                }
        }
        .frame(height: 24)
        .contentShape(Rectangle())
        .onTapGesture { typing = true }
    }
}

private struct TodoRow: View {
    let item: TodoStore.Item
    let onToggle: () -> Void
    let onDelete: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onToggle) {
                ZStack {
                    Circle().strokeBorder(.white.opacity(item.done ? 0 : 0.45), lineWidth: 1.5)
                    if item.done {
                        Circle().fill(.white.opacity(0.85))
                        Image(systemName: "checkmark")
                            .font(.system(size: 8, weight: .heavy))
                            .foregroundStyle(.black)
                    }
                }
                .frame(width: 16, height: 16)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(item.done ? "Mark as not done" : "Mark as done")
            Text(item.text)
                .font(.system(size: 12))
                .strikethrough(item.done, pattern: .solid, color: .white.opacity(0.5))
                .foregroundStyle(.white.opacity(item.done ? 0.4 : 0.9))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture(perform: onToggle)
                .help(item.text)
            Button(action: onDelete) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white.opacity(0.45))
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(hovering ? 1 : 0)
            .help("Delete")
        }
        .frame(height: 24)
        .onHover { hovering = $0 }
    }
}
