import AppKit
import SwiftUI

struct HistoryCardRailRepresentable: NSViewControllerRepresentable {
    let input: HistoryCardRailSnapshotInput
    let interactionStore: HistoryCardInteractionStore
    let callbacks: HistoryCardRailCallbacks

    func makeNSViewController(context: Context) -> HistoryCardCollectionViewController {
        let controller = HistoryCardCollectionViewController(callbacks: callbacks)
        controller.apply(
            input: input,
            callbacks: callbacks,
            interactionStore: interactionStore
        )
        return controller
    }

    func updateNSViewController(
        _ nsViewController: HistoryCardCollectionViewController,
        context: Context
    ) {
        nsViewController.apply(
            input: input,
            callbacks: callbacks,
            interactionStore: interactionStore
        )
    }
}
