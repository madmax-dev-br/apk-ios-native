import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let apk = UTType(importedAs: "com.android.package-archive", conformingTo: .zip)
}

@main
struct APKNativeApp: App {
    @StateObject private var library = Library()
    init() {
        DebugLog.shared.start()
        DebugLog.shared.startWatchdog { AndroidHost.current?.vm?.threads.holderName }
    }
    var body: some Scene {
        WindowGroup {
            LauncherView()
                .environmentObject(library)
                .onOpenURL { library.run(url: $0) }   // Files › Share › APK Native
                .task { library.autorunFromArguments() }
        }
    }
}

/// The APKs on this iPhone: the bundled examples and the ones the user opened.
@MainActor
final class Library: ObservableObject {
    struct Item: Identifiable, Hashable { let url: URL; var id: URL { url }; var name: String { url.deletingPathExtension().lastPathComponent } }
    @Published var items: [Item] = []
    @Published var error: String?

    init() { reload() }

    var importsDir: URL {
        let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("APKs")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    func reload() {
        let bundled = (Bundle.main.urls(forResourcesWithExtension: "apk", subdirectory: nil) ?? [])
        let imported = (try? FileManager.default.contentsOfDirectory(at: importsDir, includingPropertiesForKeys: nil)) ?? []
        items = (imported + bundled).filter { ["apk"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }.map(Item.init)
    }

    func importAPK(_ source: URL) -> URL? {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let dest = importsDir.appendingPathComponent(source.lastPathComponent)
        try? FileManager.default.removeItem(at: dest)
        do { try FileManager.default.copyItem(at: source, to: dest) } catch { self.error = error.localizedDescription; return nil }
        reload()
        return dest
    }

    func run(url: URL, copy: Bool = true) {
        let local = !copy || url.path.hasPrefix(Bundle.main.bundlePath) || url.path.hasPrefix(importsDir.path) ? url : importAPK(url)
        guard let local else { return }
        do {
            let apk = try APK(data: Data(contentsOf: local, options: .alwaysMapped))
            Posix.apkFile = local.path
            let host = AndroidHost(apk: apk)
            host.onExit = { [weak host] in host?.dismiss(animated: true) }
            guard let root = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first?.rootViewController else { return }
            var top = root
            while let p = top.presentedViewController { top = p }
            top.present(host, animated: true)
        } catch {
            self.error = "Não foi possível abrir \(local.lastPathComponent): \(error)"
        }
    }

    /// `-autorun counter.apk` (Xcode scheme or simctl launch): opens that APK at startup.
    func autorunFromArguments() {
        let args = ProcessInfo.processInfo.arguments
        // `-open /abs/path/base.apk` (Simulator only: reads the Mac's file system in place, no copy)
        if let i = args.firstIndex(of: "-open"), i + 1 < args.count {
            let url = URL(fileURLWithPath: args[i + 1])
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.run(url: url, copy: false) }
            return
        }
        guard let i = args.firstIndex(of: "-autorun"), i + 1 < args.count else { return }
        if let item = items.first(where: { $0.url.lastPathComponent == args[i + 1] }) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.run(url: item.url) }
        }
    }
}

struct LauncherView: View {
    @EnvironmentObject var library: Library
    @State private var picking = false
    let columns = [GridItem(.adaptive(minimum: 84), spacing: 18)]

    private func openDebug() {
        guard var top = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first?.rootViewController else { return }
        while let p = top.presentedViewController { top = p }
        top.present(DebugPanel(host: nil), animated: true)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Dalvik nativo em arm64 · sem WebView · sem emulador")
                        .font(.footnote).foregroundStyle(.secondary)
                    LazyVGrid(columns: columns, spacing: 22) {
                        ForEach(library.items) { item in
                            Button { library.run(url: item.url) } label: {
                                VStack(spacing: 8) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 16).fill(Color(red: 0.24, green: 0.86, blue: 0.52).gradient)
                                        Image(systemName: "shippingbox.fill").font(.system(size: 26)).foregroundStyle(.white)
                                    }
                                    .frame(width: 62, height: 62)
                                    Text(item.name).font(.caption).lineLimit(2).multilineTextAlignment(.center).foregroundStyle(.primary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.top, 16)
                }
                .padding()
            }
            .navigationTitle("APK Native")
            .toolbar {
                Button { openDebug() } label: { Label("Debug", systemImage: "ladybug") }
                Button { picking = true } label: { Label("Abrir APK", systemImage: "plus") }
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.apk, .zip, .data]) { result in
                if case .success(let url) = result { library.run(url: url) }
            }
            .alert("Erro", isPresented: Binding(get: { library.error != nil }, set: { if !$0 { library.error = nil } })) {
                Button("OK") { library.error = nil }
            } message: { Text(library.error ?? "") }
        }
    }
}
