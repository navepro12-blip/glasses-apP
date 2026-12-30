import ReplayKit
import SwiftUI

@main
struct LiveSubsApp: App {
    @StateObject private var model = Model()
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            MainView().environmentObject(model)
                .environment(\.layoutDirection, .rightToLeft)
                .preferredColorScheme(.dark)
                .onAppear { model.boot() }
                .onChange(of: phase) { _, p in if p == .active { model.boot() } }
        }
    }
}

extension Color {
    static let ground = Color(red: 0.09, green: 0.15, blue: 0.31)
    static let copper = Color(red: 0.94, green: 0.65, blue: 0.49)
    static let onCopper = Color(red: 0.17, green: 0.07, blue: 0.02)
}

struct MainView: View {
    @EnvironmentObject var m: Model
    @State private var settings = false
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("גשר חי").font(.system(size: 34, weight: .heavy))
                Spacer()
                Button { settings = true } label: { Image(systemName: "gearshape.fill").font(.title2).frame(width: 44, height: 44) }
                    .accessibilityLabel("הגדרות")
            }
            Preview(window: m.window)
                .aspectRatio(FloatingWindow.size.width / FloatingWindow.size.height, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 14))
            Text(m.status).foregroundStyle(m.receiving ? Color.copper : .secondary)

            if m.key.isEmpty {
                Button { settings = true } label: { bar("הוסף מפתח של גוגל") }
            } else if m.receiving {
                HStack(spacing: 12) {
                    Button { m.stop() } label: { bar("עצור") }
                    if !m.floating { Button { m.window.open() } label: { bar("הצף כתוביות") } }
                }
                if m.floating { Text("אפשר לעבור עכשיו לטיקטוק. הכתוביות נשארות מעל.").foregroundStyle(.secondary) }
            } else {
                bar("התחל לתרגם").overlay(BroadcastButton())
                Text("אשר את שידור המסך ועבור ללייב. לתרגום נשלח רק הקול, לא התמונה.").font(.subheadline).foregroundStyle(.secondary)
            }

            HStack {
                Text("מה נאמר").font(.title3.bold())
                Spacer()
                if !m.transcript.isEmpty {
                    Button(copied ? "הועתק" : "העתק") {
                        UIPasteboard.general.string = m.transcript
                        copied = true
                        Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
                    }
                }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(m.engine.lines.enumerated().reversed()), id: \.offset) { Text($0.element).frame(maxWidth: .infinity, alignment: .leading) }
                    if m.transcript.isEmpty { Text("כאן יופיע כל מה שתורגם.").foregroundStyle(.secondary) }
                }
            }
        }
        .padding(18)
        .foregroundStyle(.white)
        .background(Color.ground.ignoresSafeArea())
        .tint(.copper)
        .sheet(isPresented: $settings) { SettingsView().environmentObject(m).environment(\.layoutDirection, .rightToLeft).preferredColorScheme(.dark) }
    }

    private func bar(_ t: String) -> some View {
        Text(t).font(.title3.bold()).foregroundStyle(Color.onCopper).frame(maxWidth: .infinity, minHeight: 56)
            .background(Color.copper, in: RoundedRectangle(cornerRadius: 14))
    }
}

struct SettingsView: View {
    @EnvironmentObject var m: Model
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var failed = false

    var body: some View {
        NavigationStack {
            Form {
                Section("מפתח של גוגל") {
                    SecureField(m.key.isEmpty ? "הדבק כאן את המפתח" : "המפתח שמור. הדבק חדש כדי להחליף", text: $key)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Link("יצירת מפתח חינם", destination: URL(string: "https://aistudio.google.com/api-keys")!)
                    Text(failed ? "השמירה נכשלה. נסה שוב." : "נשמר רק בטלפון הזה.").font(.footnote).foregroundStyle(.secondary)
                }
                Section("כתוביות") {
                    Picker("גודל", selection: $m.scale) { Text("קטן").tag(0.85); Text("רגיל").tag(1.0); Text("גדול").tag(1.2) }.pickerStyle(.segmented)
                    Toggle("הצג גם את המקור", isOn: $m.showOriginal)
                }
                Section("מי מדבר ועל מה") {
                    TextEditor(text: $m.context).frame(minHeight: 160).environment(\.layoutDirection, .leftToRight)
                    Button("החזר לברירת המחדל") { m.context = Model.defaultContext }
                }
            }
            .navigationTitle("הגדרות").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("שמור") {
                if !key.isEmpty, !m.saveKey(key) { failed = true; return }
                m.render(); dismiss()
            } } }
        }.tint(.copper)
    }
}

struct Preview: UIViewRepresentable {
    let window: FloatingWindow
    final class Host: UIView {
        var video: CALayer? { didSet { if let video { layer.addSublayer(video) } } }
        override func layoutSubviews() { super.layoutSubviews(); CATransaction.begin(); CATransaction.setDisableActions(true); video?.frame = bounds; CATransaction.commit() }
    }
    func makeUIView(context: Context) -> Host { let h = Host(); h.video = window.layer; return h }
    func updateUIView(_ v: Host, context: Context) {}
}

/// Apple's own broadcast button, invisible, laid over ours. It opens the system sheet with our extension chosen.
struct BroadcastButton: UIViewRepresentable {
    static var extensionID: String? {
        // Sideloading tools rewrite bundle ids, so read the real one from the installed extension.
        guard let dir = Bundle.main.builtInPlugInsURL,
              let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return nil }
        return items.filter { $0.pathExtension == "appex" }.compactMap { Bundle(url: $0)?.bundleIdentifier }.first
    }
    final class Host: UIView {
        let picker = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 300, height: 56))
        override func layoutSubviews() {
            super.layoutSubviews()
            picker.frame = bounds
            for case let b as UIButton in picker.subviews {
                b.frame = bounds
                b.setImage(nil, for: .normal)
                b.imageView?.isHidden = true
                b.accessibilityLabel = "התחל לתרגם"
            }
        }
    }
    func makeUIView(context: Context) -> Host {
        let h = Host()
        h.picker.preferredExtension = Self.extensionID
        h.picker.showsMicrophoneButton = false
        h.picker.backgroundColor = .clear
        h.addSubview(h.picker)
        return h
    }
    func updateUIView(_ v: Host, context: Context) {}
}
