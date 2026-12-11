import PassKit
import SwiftUI

struct AddPassSheet: UIViewControllerRepresentable {
    @Environment(\.dismiss) private var dismiss
    private let controller: PKAddPassesViewController

    init?(pass: PKPass) {
        guard let controller = PKAddPassesViewController(pass: pass) else { return nil }
        self.controller = controller
    }

    func makeUIViewController(context: Context) -> PKAddPassesViewController {
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: PKAddPassesViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(dismiss: dismiss) }

    final class Coordinator: NSObject, PKAddPassesViewControllerDelegate {
        let dismiss: DismissAction

        init(dismiss: DismissAction) { self.dismiss = dismiss }

        func addPassesViewControllerDidFinish(_ controller: PKAddPassesViewController) {
            dismiss()
        }
    }
}
