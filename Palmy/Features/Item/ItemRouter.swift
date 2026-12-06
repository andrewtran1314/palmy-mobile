import PalmyCore
import SwiftUI

/// One routing rule for opening an item: meetings get the meeting detail
/// (summary styles, action items, transcript), everything else the generic
/// item detail. Centralized so no entry point can diverge again.
enum ItemRouter {
    @ViewBuilder
    static func destination(for item: Item, env: AppEnvironment,
                            onClose: @escaping () -> Void = {}) -> some View {
        if item.kind == .meeting {
            MeetingDetailView(itemId: item.id, onDeleted: onClose)
        } else {
            ItemDetailView(viewModel: ItemDetailViewModel(item: item, db: env.db,
                                                          repo: env.repo,
                                                          filesDir: env.filesDir,
                                                          now: env.now))
        }
    }
}
