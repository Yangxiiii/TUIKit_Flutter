import AVFoundation
import UIKit

/// 原生相册在点击拍照时调用，摄像头授权成功后继续原拍摄回调。
final class AlbumCameraPermission {
    /// 同一次系统请求完成前忽略重复点击。
    private var requesting = false
    /// 从 Flutter 读取当前皮肤及语种下的设置引导。
    private let prompt: [String: String]

    init(prompt: [String: String]) {
        self.prompt = prompt
    }

    /// 系统表示不会再询问时才显示设置提示，首次拒绝留在原相册。
    func request(from host: UIViewController, onGranted: @escaping () -> Void) {
        guard host.presentedViewController == nil, !requesting else { return }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            onGranted()
        case .notDetermined:
            requesting = true
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.requesting = false
                    if granted { onGranted() }
                }
            }
        case .denied, .restricted:
            let dialog = AlbumCameraSettingsDialog(prompt: prompt)
            dialog.modalPresentationStyle = .overFullScreen
            host.present(dialog, animated: false)
        default:
            break
        }
    }

}

/// 使用应用设置弹窗的尺寸和主题覆盖当前相册，保留网格及已勾选的媒体。
private final class AlbumCameraSettingsDialog: UIViewController {
    /// 本次相册打开时传入的文案和十六进制 ARGB 主题色。
    private let prompt: [String: String]

    init(prompt: [String: String]) {
        self.prompt = prompt
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = color("scrim")
        let title = label("title", font: .systemFont(ofSize: 16, weight: .semibold))
        let message = label("message", font: .systemFont(ofSize: 14))
        let cancel = button("cancel", fill: "secondary", textColor: "secondaryText") { [weak self] in
            self?.dismiss(animated: false)
        }
        let confirm = button("confirm", fill: "primary", textColor: "primaryText") { [weak self] in
            self?.dismiss(animated: false) {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
        }
        let actions = UIStackView(arrangedSubviews: [cancel, confirm])
        actions.spacing = 10
        actions.distribution = .fillEqually
        actions.heightAnchor.constraint(equalToConstant: 42).isActive = true
        let card = UIStackView(arrangedSubviews: [title, message, actions])
        card.axis = .vertical
        card.spacing = 24
        card.setCustomSpacing(20, after: title)
        card.backgroundColor = color("surface")
        card.layer.cornerRadius = 32
        card.isLayoutMarginsRelativeArrangement = true
        card.layoutMargins = UIEdgeInsets(top: 24, left: 16, bottom: 16, right: 16)
        card.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(card)

        // 窄屏保留两侧边距，常规设备沿用 300 点的弹窗宽度。
        let preferredWidth = card.widthAnchor.constraint(equalToConstant: 300)
        preferredWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            preferredWidth,
            card.widthAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.widthAnchor, constant: -32),
            card.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            card.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
        ])
        view.accessibilityViewIsModal = true
    }

    private func label(_ key: String, font: UIFont) -> UILabel {
        let label = UILabel()
        label.text = prompt[key]
        label.textAlignment = .center
        label.numberOfLines = 0
        label.font = font
        label.textColor = color("foreground")
        return label
    }

    private func button(_ key: String, fill: String, textColor: String,
                        action: @escaping () -> Void) -> UIButton {
        let button = UIButton(type: .system)
        button.setTitle(prompt[key], for: .normal)
        button.setTitleColor(color(textColor), for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: 16)
        button.backgroundColor = color(fill)
        button.layer.cornerRadius = 21
        button.accessibilityIdentifier = "album_picker.permission." + key
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return button
    }

    private func color(_ key: String) -> UIColor {
        guard let value = prompt[key], let argb = UInt32(value.dropFirst(), radix: 16) else {
            return .clear
        }
        return UIColor(
            red: CGFloat((argb >> 16) & 255) / 255, green: CGFloat((argb >> 8) & 255) / 255,
            blue: CGFloat(argb & 255) / 255, alpha: CGFloat(argb >> 24) / 255
        )
    }
}
