//
//  ResultSetTabBar.swift
//  TablePro
//

import AppKit
import SwiftUI

// Two or more results: a tab per result for one-click switching, and the pull-down that lists them all and acts on the current one.
struct ResultSetTabBar: View {
    let model: ResultSetMenuModel
    let actions: ResultSetActions
    var outputSelection: Binding<Bool>?
    var showsResultMenu = true

    var body: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                if model.offersTabs || outputSelection != nil && model.total <= ResultSetMenuModel.maximumTabCount {
                    row(showsTabs: true, isSpelledOut: true)
                    row(showsTabs: true, isSpelledOut: false)
                }
                row(showsTabs: false, isSpelledOut: true)
                row(showsTabs: false, isSpelledOut: false)
            }
            .padding(.horizontal, StatusBarChrome.horizontalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: StatusBarChrome.height)
            .paneBarBackground()
            Divider()
        }
    }

    private func row(showsTabs: Bool, isSpelledOut: Bool) -> some View {
        HStack(spacing: StatusBarChrome.clusterSpacing) {
            if showsTabs || outputSelection != nil {
                // SwiftUI sets a hosted control's size from its environment, so it is set here and not in the control.
                ResultSetTabs(
                    model: showsTabs ? model : ResultSetMenuModel(entries: [], activeOrdinal: 0, total: 0),
                    onActivate: { id in
                        outputSelection?.wrappedValue = false
                        actions.activate(id)
                    },
                    outputSelection: outputSelection
                )
                    .controlSize(.small)
            }
            Spacer(minLength: 0)
            if showsResultMenu, !model.isEmpty {
                ResultSetMenu(
                    model: model,
                    isSpelledOut: isSpelledOut,
                    actions: ResultSetActions(
                        activate: { id in
                            outputSelection?.wrappedValue = false
                            actions.activate(id)
                        },
                        togglePin: actions.togglePin,
                        compare: actions.compare,
                        close: actions.close,
                        closeOthers: actions.closeOthers
                    ),
                    symbolOnly: showsTabs && outputSelection != nil
                )
            }
        }
    }
}

struct ResultSetTabs: NSViewRepresentable {
    let model: ResultSetMenuModel
    let onActivate: (UUID) -> Void
    var outputSelection: Binding<Bool>?

    func makeNSView(context: Context) -> ResultSetTabsControl {
        ResultSetTabsControl()
    }

    func updateNSView(_ control: ResultSetTabsControl, context: Context) {
        control.onActivate = onActivate
        control.onOutputSelection = outputSelection.map { selection in { selection.wrappedValue = $0 } }
        control.apply(model, isShowingOutput: outputSelection?.wrappedValue)
    }

    // Always the width every tab needs, so `ViewThatFits` gives up the tabs rather than squeezing them.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView control: ResultSetTabsControl, context: Context) -> CGSize? {
        control.intrinsicContentSize
    }
}

// AppKit on purpose: a SwiftUI segmented or `.tabs` picker drops a segment's image, and the pin is what a tab must show (measured on macOS 27).
@MainActor
final class ResultSetTabsControl: NSSegmentedControl {
    var onActivate: ((UUID) -> Void)?
    var onOutputSelection: ((Bool) -> Void)?
    private var resultIds: [UUID] = []
    private var activeIndex = -1
    private var includesOutput = false

    init() {
        super.init(frame: .zero)
        trackingMode = .selectOne
        adoptTabsRole()
        target = self
        action = #selector(segmentChosen(_:))
        setCellAccessibilityLabel(String(localized: "Results"))
        setAccessibilityIdentifier("result-set-tabs")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("ResultSetTabsControl does not support NSCoder init")
    }

    func apply(_ model: ResultSetMenuModel, isShowingOutput: Bool? = nil) {
        includesOutput = isShowingOutput != nil
        let offset = includesOutput ? 1 : 0
        let count = includesOutput ? offset + max(1, model.entries.count) : model.entries.count
        if segmentCount != count {
            segmentCount = count
        }
        if includesOutput {
            setLabel(String(localized: "Output"), forSegment: 0)
            setImage(Self.outputImage, forSegment: 0)
            setToolTip(String(localized: "Show query output"), forSegment: 0)
            if model.entries.isEmpty {
                setLabel(String(localized: "Results"), forSegment: 1)
                setImage(Self.resultImage, forSegment: 1)
                setToolTip(String(localized: "Show results"), forSegment: 1)
            }
        }
        for (index, entry) in model.entries.enumerated() {
            let segment = index + offset
            let title = model.tabTitle(of: entry)
            if label(forSegment: segment) != title {
                setLabel(title, forSegment: segment)
            }
            setImage(entry.isPinned ? Self.pinImage : (includesOutput ? Self.resultImage : nil), forSegment: segment)
            setToolTip(model.displayLabel(of: entry), forSegment: segment)
        }
        resultIds = model.entries.map(\.id)
        if isShowingOutput == true {
            activeIndex = 0
        } else if let index = model.entries.firstIndex(where: \.isActive) {
            activeIndex = index + offset
        } else {
            activeIndex = includesOutput ? 1 : -1
        }
        selectedSegment = activeIndex
    }

    @objc private func segmentChosen(_ sender: NSSegmentedControl) {
        let chosen = selectedSegment
        // The model decides which tab is lit, so a switch the discard prompt cancels leaves the current one selected.
        selectedSegment = activeIndex
        guard chosen >= 0, chosen != activeIndex else { return }
        if includesOutput, chosen == 0 {
            onOutputSelection?(true)
        } else if includesOutput, resultIds.isEmpty {
            onOutputSelection?(false)
        } else {
            let index = chosen - (includesOutput ? 1 : 0)
            guard resultIds.indices.contains(index) else { return }
            onActivate?(resultIds[index])
        }
    }

    private static let pinImage = NSImage(
        systemSymbolName: "pin.fill",
        accessibilityDescription: String(localized: "Pinned")
    )?.withSymbolConfiguration(NSImage.SymbolConfiguration(scale: .small))

    private static let outputImage = NSImage(
        systemSymbolName: "terminal", accessibilityDescription: nil
    )?.withSymbolConfiguration(NSImage.SymbolConfiguration(scale: .small))

    private static let resultImage = NSImage(
        systemSymbolName: "tablecells", accessibilityDescription: nil
    )?.withSymbolConfiguration(NSImage.SymbolConfiguration(scale: .small))
}
