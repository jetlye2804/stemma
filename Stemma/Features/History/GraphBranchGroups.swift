import AppKit

/// Branch groups of the Graph: a named set of branches that the Graph shows together. Saved per repository
/// in UserDefaults as `[repo path: [group name: [branch names]]]`.
enum GraphGroups {
    private static let key = "Graph.branchGroups"

    static func load(_ repo: Repo) -> [String: [String]] {
        UserDefaults.standard.dictionary(forKey: key)?[repo.path] as? [String: [String]] ?? [:]
    }

    static func save(_ groups: [String: [String]], for repo: Repo) {
        var all = UserDefaults.standard.dictionary(forKey: key) ?? [:]
        all[repo.path] = groups.isEmpty ? nil : groups
        UserDefaults.standard.set(all, forKey: key)
    }
}

/// Sheet that makes or changes one branch group: a name and a checkbox for each branch.
@MainActor final class GraphGroupSheet: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private let isNew: Bool
    private let branches: [Branch]
    private var checked: Set<String>
    private let taken: Set<String>   // names of the other groups
    private let onSave: (String, [String]) -> Void
    private let nameField = NSTextField()
    private let table = NSTableView()
    private let primary = NSButton()

    /// `group` nil = new group. `taken`: names that the group must not use.
    init(group: (name: String, branches: [String])?, branches: [Branch], taken: Set<String>, onSave: @escaping (String, [String]) -> Void) {
        isNew = group == nil
        self.branches = branches
        checked = Set(group?.branches ?? []).intersection(branches.map(\.name))
        self.taken = taken
        self.onSave = onSave
        super.init(nibName: nil, bundle: nil)
        nameField.stringValue = group?.name ?? ""
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let title = NSTextField(labelWithString: isNew ? String(localized: "New Branch Group", comment: "Sheet title") : String(localized: "Edit Branch Group", comment: "Sheet title"))
        title.font = .systemFont(ofSize: 15, weight: .bold)
        let sub = NSTextField(labelWithString: String(localized: "The graph shows the selected branches together.", comment: "Branch group sheet subtitle"))
        sub.font = .systemFont(ofSize: 12)
        sub.textColor = .secondaryLabelColor
        let header = NSStackView(views: [title, sub])
        header.orientation = .vertical; header.alignment = .leading; header.spacing = 2

        nameField.placeholderString = String(localized: "Group name", comment: "Placeholder of the branch group name field")
        nameField.delegate = self
        table.addTableColumn(NSTableColumn(identifier: .init("b")))
        table.headerView = nil
        table.style = .inset
        table.rowHeight = 24
        table.dataSource = self; table.delegate = self
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.heightAnchor.constraint(equalToConstant: CGFloat(min(max(branches.count, 4), 10)) * 24 + 12).isActive = true
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: String(localized: "Name:", comment: "Form label")), nameField],
            [NSTextField(labelWithString: String(localized: "Branches:", comment: "Form label")), scroll],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowSpacing = 8; grid.columnSpacing = 8
        grid.row(at: 0).rowAlignment = .firstBaseline
        grid.row(at: 1).yPlacement = .top

        let cancel = NSButton(title: String(localized: "Cancel", comment: "Button title"), target: self, action: #selector(cancel))
        cancel.keyEquivalent = "\u{1b}"
        primary.title = String(localized: "Save", comment: "Button title")
        primary.bezelStyle = .push
        primary.target = self; primary.action = #selector(save)
        primary.keyEquivalent = "\r"
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = NSStackView(views: [spacer, cancel, primary])
        buttons.spacing = 10

        let stack = NSStackView(views: [header, grid, buttons])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 14
        stack.setCustomSpacing(20, after: grid)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let root = NSView()
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 20), stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -20),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20), stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            root.widthAnchor.constraint(equalToConstant: 440),
            grid.widthAnchor.constraint(equalTo: stack.widthAnchor), buttons.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        view = root
        revalidate()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(nameField)
    }

    private var name: String { nameField.stringValue.trimmingCharacters(in: .whitespaces) }

    private func revalidate() {
        primary.isEnabled = !name.isEmpty && !taken.contains(name) && !checked.isEmpty
        primary.toolTip = taken.contains(name) ? String(localized: "A group with this name already exists.", comment: "Tooltip of the disabled Save button in the branch group sheet") : nil
    }

    func controlTextDidChange(_ obj: Notification) { revalidate() }

    func numberOfRows(in tableView: NSTableView) -> Int { branches.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let b = branches[row]
        let box = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggled(_:)))
        box.tag = row
        box.state = checked.contains(b.name) ? .on : .off
        box.setAccessibilityLabel(b.name)
        let icon = NSImageView(image: NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = b.isRemote ? .systemPurple : .systemGreen
        icon.symbolConfiguration = .init(pointSize: 12, weight: .regular)
        let label = NSTextField(labelWithString: b.name)
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        let stack = NSStackView(views: [box, icon, label])
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        let cell = NSTableCellView()
        cell.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4), stack.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -4),
            stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        cell.toolTip = b.name
        return cell
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    @objc private func toggled(_ sender: NSButton) {
        guard branches.indices.contains(sender.tag) else { return }
        let n = branches[sender.tag].name
        if sender.state == .on { checked.insert(n) } else { checked.remove(n) }
        revalidate()
    }

    @objc private func cancel() { endSheet() }

    @objc private func save() {
        guard primary.isEnabled else { return }
        endSheet()
        onSave(name, branches.map(\.name).filter(checked.contains))
    }
}
