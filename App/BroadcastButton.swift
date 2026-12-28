import ReplayKit
import SwiftUI
import UIKit

/// Apple's own button is the only way to start a system-wide screen broadcast.
/// It is laid invisibly over a normal-looking button.
struct BroadcastButton: UIViewRepresentable {
    func makeUIView(context: Context) -> Container { Container() }
    func updateUIView(_ uiView: Container, context: Context) {}

    final class Container: UIView {
        private let picker = RPSystemBroadcastPickerView(frame: .zero)

        override init(frame: CGRect) {
            super.init(frame: frame)
            picker.showsMicrophoneButton = false
            picker.preferredExtension = Self.extensionID
            addSubview(picker)
            accessibilityLabel = "เริ่มหรือหยุดแชร์หน้าจอ"
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func layoutSubviews() {
            super.layoutSubviews()
            picker.frame = bounds
            for case let button as UIButton in picker.subviews {
                button.frame = picker.bounds
                button.setImage(nil, for: .normal)
                button.setImage(nil, for: .selected)
            }
        }

        /// Sideloading tools rewrite bundle identifiers, so read the real one at run time.
        private static var extensionID: String? {
            guard let folder = Bundle.main.builtInPlugInsURL,
                  let items = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            else { return nil }
            return items.first { $0.pathExtension == "appex" }.flatMap { Bundle(url: $0)?.bundleIdentifier }
        }
    }
}
