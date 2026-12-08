import UIKit

/// The debug panel: opened with a swipe from the right edge of the screen while an APK runs (or the ladybug in
/// the launcher). It shows a summary of the run (APK, Activities, view tree, Java stacks, failures, console tail)
/// and the whole console, and copies or shares them as text.
final class DebugPanel: UIViewController {
    private weak var host: AndroidHost?
    private var summary = ""
    private let tabs = UISegmentedControl(items: ["Resumo", "Console", "Anterior"])
    private let textView = UITextView()

    init(host: AndroidHost?) {
        self.host = host
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .pageSheet
        if let sheet = sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
            sheet.prefersScrollingExpandsWhenScrolledToEdge = false
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        let title = UILabel()
        title.text = "Debug"
        title.font = .systemFont(ofSize: 17, weight: .semibold)

        func button(_ title: String, _ image: String, _ action: @escaping () -> Void) -> UIButton {
            var c = UIButton.Configuration.tinted()
            c.title = title; c.image = UIImage(systemName: image); c.imagePadding = 4; c.imagePlacement = .top
            c.buttonSize = .mini; c.cornerStyle = .medium
            c.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer {
                var a = $0; a.font = .systemFont(ofSize: 12, weight: .medium); return a
            }
            return UIButton(configuration: c, primaryAction: UIAction { _ in action() })
        }
        let copy = button("Copiar", "doc.on.doc") { [weak self] in self?.copyText() }
        let share = button("Enviar", "square.and.arrow.up") { [weak self] in self?.shareText() }
        let reload = button("Atualizar", "arrow.clockwise") { [weak self] in self?.refresh() }
        var buttons: [UIView] = [copy, share, reload]
        if host != nil {
            let close = button("Fechar app", "xmark.circle") { [weak self] in
                guard let host = self?.host else { return }
                self?.dismiss(animated: true) { host.exit() }
            }
            close.tintColor = .systemRed
            buttons.append(close)
        }
        let row = UIStackView(arrangedSubviews: buttons)
        row.spacing = 8
        row.distribution = .fillEqually

        let boundsLabel = UILabel()
        boundsLabel.text = "Mostrar limites do layout"
        boundsLabel.font = .systemFont(ofSize: 14)
        let boundsSwitch = UISwitch()
        boundsSwitch.isOn = AndroidHost.showLayoutBounds
        boundsSwitch.addAction(UIAction { [weak self] a in
            AndroidHost.showLayoutBounds = (a.sender as? UISwitch)?.isOn ?? false
            self?.host?.refreshLayoutBounds()
        }, for: .valueChanged)
        let boundsRow = UIStackView(arrangedSubviews: [boundsLabel, boundsSwitch])
        boundsRow.alignment = .center

        tabs.selectedSegmentIndex = 0
        tabs.addAction(UIAction { [weak self] _ in self?.show() }, for: .valueChanged)

        textView.isEditable = false
        textView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        textView.backgroundColor = .secondarySystemBackground
        textView.layer.cornerRadius = 8
        textView.textContainerInset = UIEdgeInsets(top: 10, left: 8, bottom: 10, right: 8)

        let stack = UIStackView(arrangedSubviews: [title, row, boundsRow, tabs, textView])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        let g = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: g.topAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: g.bottomAnchor, constant: -8),
        ])
        if host == nil { tabs.selectedSegmentIndex = DebugLog.shared.previousRun == nil ? 1 : 2 }
        refresh()
    }

    private func refresh() {
        summary = DebugPanel.summary(host: host)
        show()
    }

    private var currentText: String {
        switch tabs.selectedSegmentIndex {
        case 0: return summary
        case 1: return DebugLog.shared.text
        default: return DebugLog.shared.previousRun ?? "(nenhum log de execução anterior)"
        }
    }

    private func show() {
        textView.text = currentText
        if tabs.selectedSegmentIndex == 0 {
            textView.setContentOffset(.zero, animated: false)
        } else {   // the console reads from the end
            DispatchQueue.main.async { [textView] in
                let end = NSRange(location: max(0, (textView.text as NSString).length - 1), length: 1)
                textView.scrollRangeToVisible(end)
            }
        }
    }

    private func copyText() {
        UIPasteboard.general.string = currentText
        let note = UIAlertController(title: "Copiado", message: nil, preferredStyle: .alert)
        present(note, animated: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { note.dismiss(animated: true) }
    }

    private func shareText() {
        let names = ["resumo", "console", "console-anterior"]
        let stamp = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate, .withTime])
        let app = host?.apk.packageName ?? "apknative"
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(app)-\(names[tabs.selectedSegmentIndex])-\(stamp).txt")
        try? currentText.write(to: url, atomically: true, encoding: .utf8)
        let vc = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        vc.popoverPresentationController?.sourceView = textView
        present(vc, animated: true)
    }

    // MARK: summary

    static func summary(host: AndroidHost?) -> String {
        let info = Bundle.main.infoDictionary ?? [:]
        let device = UIDevice.current
        var s = "APK Native \(info["CFBundleShortVersionString"] ?? "?") (build \(info["CFBundleVersion"] ?? "?"))"
        s += " · \(device.model) · \(device.systemName) \(device.systemVersion)"
        #if targetEnvironment(simulator)
        s += " · Simulator"
        #endif
        s += String(format: "\naberto há %.0f s · %@\n", DebugLog.shared.uptime, Date().formatted(date: .numeric, time: .standard))

        let console = DebugLog.shared.text
        let lines = console.split(separator: "\n", omittingEmptySubsequences: true)

        if let host {
            let apk = host.apk
            s += "\n== APK ==\n\(apk.label) · \(apk.packageName)"
            s += "\nApplication: \(apk.applicationClass ?? "android.app.Application")"
            s += "\nLauncher: \(apk.launcherActivity ?? "(nenhuma)")"
            s += "\n\n== Estado ==\n" + host.debugState()
        }

        let failures = lines.filter { $0.contains("FALHA") || $0.contains("Exception") || $0.contains("[watchdog]") }
        s += "\n\n== Falhas e exceções (\(failures.count)) ==\n"
        s += failures.isEmpty ? "(nenhuma)" : failures.suffix(30).joined(separator: "\n")

        let missing = lines.filter { $0.contains("sem ponte") || $0.contains("biblioteca nativa") || $0.contains("não existe") }
        if !missing.isEmpty {
            s += "\n\n== Partes que faltam (\(missing.count)) ==\n" + Array(Set(missing.suffix(60).map(String.init))).sorted().joined(separator: "\n")
        }

        s += "\n\n== Últimas linhas do console ==\n" + lines.suffix(80).joined(separator: "\n")
        return s
    }
}
