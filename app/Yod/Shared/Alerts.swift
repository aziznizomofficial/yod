import UIKit

extension UIAlertController {
    /// Show this over whatever is on the screen, once the app is in front and nothing is moving. SwiftUI drops an
    /// alert that comes while a sheet is still closing, and a question must not get lost.
    func showWhenPossible() {
        Task {
            while true {
                if let top = Browser.topController, !top.isBeingPresented, !top.isBeingDismissed, !(top is UIAlertController) {
                    return top.present(self, animated: true)
                }
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
    }

    convenience init(_ title: String, _ message: String, cancel: String = "Cancel", actions: [(title: String, action: () -> Void)]) {
        self.init(title: title, message: message, preferredStyle: .alert)
        for item in actions { addAction(UIAlertAction(title: item.title, style: .default) { _ in item.action() }) }
        addAction(UIAlertAction(title: cancel, style: .cancel))
    }
}
