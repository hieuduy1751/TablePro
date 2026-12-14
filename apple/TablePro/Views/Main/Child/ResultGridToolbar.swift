import SwiftUI
import TableProPluginKit

struct ResultGridToolbar: View {
    let coordinator: MainContentCoordinator
    let actions: MainContentCommandActions
    let tab: QueryTab
    let showsGrid: Bool
    let hasSelectedRows: Bool
    let hasPendingRows: Bool
    let onDDL: (() -> Void)?
    @State private var copyState: CopyState = .idle

    private var isLive: Bool {
        MainWindowToolbar.hasLiveSession(coordinator.toolbarState.connectionState)
    }

    private var isExecuting: Bool { coordinator.tabExecution.isExecuting(tab.id) }
    private var isDataMode: Bool { tab.display.resultsViewMode == .data }
    private var canWrite: Bool { isLive && isDataMode && !isExecuting && !actions.isReadOnly }
    private var resultId: UUID? { tab.display.activeResultSetId }

    var body: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    if !modes.isEmpty {
                        primaryModes
                        separator
                    }
                    ForEach(executionCommands) { toolbarButton($0) }
                    if isDataMode {
                        separator
                        ForEach(editCommands) { toolbarButton($0) }
                    }
                    if !resultCommands.isEmpty {
                        separator
                        ForEach(resultCommands) { toolbarButton($0) }
                    }
                    Spacer(minLength: 8)
                    if showsGrid, hasSelectedRows {
                        copyJSONButton
                    }
                    toolbarButton(exportCommand)
                    moreMenu(compact: false)
                }

                HStack(spacing: 4) {
                    ForEach(executionCommands) { toolbarButton($0) }
                    Spacer(minLength: 0)
                    if showsGrid, hasSelectedRows {
                        copyJSONButton
                    }
                    moreMenu(compact: true)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .controlSize(.small)
            .paneBarBackground()
            Divider()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Result Toolbar"))
        .accessibilityIdentifier("result-grid-toolbar")
        .task(id: copyState) {
            guard copyState == .copied || copyState == .failed else { return }
            do {
                try await Task.sleep(for: .seconds(2))
                copyState = .idle
            } catch {}
        }
    }

    private var separator: some View {
        Divider().frame(height: 16).padding(.horizontal, 3)
    }

    private var modes: [ResultsViewMode] { actions.availableResultsViewModes }

    private var primaryModes: some View {
        Picker(selection: Binding(
            get: { tab.display.resultsViewMode },
            set: { mode in perform { actions.setResultsViewMode(mode) } }
        )) {
            ForEach(modes, id: \.self) { mode in
                Image(systemName: mode.symbolName)
                    .accessibilityLabel(mode.displayName)
                    .help(mode.helpTag)
                    .tag(mode)
            }
        } label: {
            Text("Result View")
        }
        .labelsHidden()
        .viewSwitcherStyle()
        .fixedSize()
    }

    private var executionCommands: [Command] {
        if isExecuting {
            return [Command("Stop Query", "stop.fill", enabled: coordinator.tabExecution.isStoppable(tab.id)) {
                coordinator.stopExecution(for: tab.id)
            }]
        }
        return [Command(
            "Refresh Result", "arrow.clockwise",
            enabled: isLive && !coordinator.isSavingSelectedTab
                && (tab.tabType == .table || canRefreshQueryResult)
        ) {
            if tab.tabType == .table {
                actions.refresh()
            } else if let resultId {
                coordinator.refreshQueryResult(tabId: tab.id, resultId: resultId)
            }
        }]
    }

    private var canRefreshQueryResult: Bool {
        guard let result = tab.display.activeResultSet, tab.sortRerun != nil else { return false }
        return !coordinator.wasReadElsewhere(result, in: tab)
    }

    private var editCommands: [Command] {
        [
            Command("Add Row", "plus", enabled: canWrite && actions.currentTabAllows(.insert)
                && actions.isCurrentTabSchemaResolved) { actions.addNewRow() },
            Command("Delete Rows", "minus", enabled: canWrite && hasSelectedRows
                && actions.currentTabAllows(.delete)) { actions.deleteSelectedDataGridRows() },
            Command("Save Changes", "arrow.up", enabled: canWrite && hasPendingRows
                && !coordinator.isSavingSelectedTab) { actions.saveChanges() }
        ]
    }

    private var resultCommands: [Command] {
        var commands: [Command] = []
        if let onDDL {
            commands.append(Command("Show DDL", "doc.text", enabled: isLive, run: onDDL))
        }
        if actions.canPinResultTab {
            let pinned = actions.isResultTabPinned
            commands.append(Command(pinned ? "Unpin Result" : "Pin Result", pinned ? "pin.fill" : "pin") {
                actions.pinResultTab()
            })
        }
        if showsGrid {
            commands.append(Command("Find in Results", "magnifyingglass") { actions.showFindBar() })
        }
        if actions.canUseTableResultCommands {
            commands.append(Command("Toggle Filters", "line.3.horizontal.decrease",
                                    selected: actions.isFilterBarVisible) { actions.toggleFilterPanel() })
        }
        return commands
    }

    private var exportCommand: Command {
        Command("Export Results…", "square.and.arrow.up", enabled: actions.hasResultRows) {
            actions.exportQueryResults()
        }
    }

    private var copyJSONButton: some View {
        Button {
            guard let selected = coordinator.tabManager.selectedTab, selected.id == tab.id,
                  !selected.display.showsQueryOutput, selected.display.resultsViewMode == .data else { return }
            copyState = .copying
            actions.copySelectedRowsAsJson { count in
                copyState = count > 0 ? .copied : .failed
            }
        } label: {
            Label(copyState.title, systemImage: copyState == .copied ? "checkmark" : "doc.on.doc")
        }
        .buttonStyle(.bordered)
        .disabled(copyState == .copying)
        .help(Text("Copy only the selected rows as JSON"))
        .accessibilityIdentifier("result-toolbar-copy-json")
    }

    private enum CopyState: Equatable {
        case idle, copying, copied, failed

        var title: String {
            switch self {
            case .idle: String(localized: "Copy JSON")
            case .copying: String(localized: "Copying…")
            case .copied: String(localized: "Copied")
            case .failed: String(localized: "Couldn't Copy")
            }
        }
    }

    private func moreMenu(compact: Bool) -> some View {
        Menu {
            if compact {
                Menu("Result View") {
                    ForEach(modes, id: \.self) { mode in
                        Button {
                            perform { actions.setResultsViewMode(mode) }
                        } label: {
                            Label(mode.displayName, systemImage: tab.display.resultsViewMode == mode ? "checkmark" : mode.symbolName)
                        }
                    }
                }
                if isDataMode {
                    ForEach(editCommands) { menuButton($0) }
                }
                ForEach(resultCommands) { menuButton($0) }
                menuButton(exportCommand)
                Divider()
            }
            if let columns = actions.resultColumnMenuState {
                Menu("Columns") {
                    Button("Show All Columns") { perform { actions.showAllResultColumns() } }
                        .disabled(!columns.hasHiddenColumns)
                    Button("Reset Columns") { perform { actions.resetResultColumns() } }
                    Divider()
                    ForEach(columns.columns, id: \.self) { column in
                        Button {
                            perform { actions.toggleResultColumn(column) }
                        } label: {
                            Label(column, systemImage: columns.hidden.contains(column) ? "circle" : "checkmark")
                        }
                    }
                }
            }
            if actions.canToggleWrapText {
                menuButton(Command(actions.wrapsGridText ? "Stop Wrapping Text" : "Wrap Text", "text.alignleft") {
                    actions.toggleWrapText()
                })
            }
            if tab.tabType == .table, isLive, !actions.isReadOnly, !actions.availableImportFormats.isEmpty {
                menuButton(Command("Import Data…", "square.and.arrow.down") { actions.importData() })
            }
            menuButton(Command("Toggle Inspector", "sidebar.right", enabled: coordinator.trailingPaneProxy != nil) {
                coordinator.trailingPaneProxy?.toggleInspector()
            })
        } label: {
            Label("More Result Actions", systemImage: "ellipsis.circle")
                .labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(Text("More Result Actions"))
    }

    private func toolbarButton(_ command: Command) -> some View {
        Button {
            perform(command.run)
        } label: {
            Label(command.title, systemImage: command.symbol)
                .labelStyle(.iconOnly)
                .frame(minWidth: 22, minHeight: 21)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(command.selected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
        .help(command.title)
        .disabled(!command.enabled)
    }

    private func menuButton(_ command: Command) -> some View {
        Button {
            perform(command.run)
        } label: {
            Label(command.title, systemImage: command.selected ? "checkmark" : command.symbol)
        }
        .disabled(!command.enabled)
    }

    private func perform(_ action: () -> Void) {
        guard let selected = coordinator.tabManager.selectedTab, selected.id == tab.id,
              selected.display.activeResultSetId == resultId else { return }
        action()
    }

    private struct Command: Identifiable {
        let title: String
        let symbol: String
        let enabled: Bool
        let selected: Bool
        let run: () -> Void
        var id: String { symbol }

        init(_ title: String.LocalizationValue, _ symbol: String, enabled: Bool = true,
             selected: Bool = false, run: @escaping () -> Void) {
            self.title = String(localized: title)
            self.symbol = symbol
            self.enabled = enabled
            self.selected = selected
            self.run = run
        }
    }
}
