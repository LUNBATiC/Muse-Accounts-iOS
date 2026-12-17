import SwiftUI

@MainActor
struct ProfileReorderDropDelegate: DropDelegate {
    let targetID: UUID
    let targetIsFavorite: Bool
    let store: ProfileStore
    @Binding var draggedProfileID: UUID?

    func dropEntered(info: DropInfo) {
        guard let draggedProfileID,
              draggedProfileID != targetID,
              let sourceIndex = store.profiles.firstIndex(where: { $0.id == draggedProfileID }),
              let targetIndex = store.profiles.firstIndex(where: { $0.id == targetID }),
              store.profiles[sourceIndex].isFavorite == targetIsFavorite else {
            return
        }

        _ = store.moveProfile(
            draggedProfileID,
            relativeTo: targetID,
            after: sourceIndex < targetIndex
        )
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard let draggedProfileID,
              let draggedProfile = store.profile(with: draggedProfileID),
              draggedProfile.isFavorite == targetIsFavorite else {
            return DropProposal(operation: .forbidden)
        }
        return DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggedProfileID = nil
        return true
    }
}
