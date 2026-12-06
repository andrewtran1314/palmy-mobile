import SwiftUI
import UIKit

/// Tap on any non-interactive area dismisses the keyboard. Attached as a
/// `simultaneousGesture` so buttons, rows, chips and links keep their taps.
extension View {
    func dismissKeyboardOnTap() -> some View {
        simultaneousGesture(
            TapGesture().onEnded {
                UIApplication.shared.sendAction(
                    #selector(UIResponder.resignFirstResponder),
                    to: nil, from: nil, for: nil)
            }
        )
    }
}
