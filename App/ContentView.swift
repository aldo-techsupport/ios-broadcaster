import SwiftUI
import ReplayKit
import UIKit

/// Native ReplayKit System Broadcast Picker with `showsMicrophoneButton = false`
/// so the iPhone microphone stays 100% free for in-game Open Mic.
/// Dynamically resolves the embedded `.appex` bundle identifier even after ESign re-signing!
struct BroadcastPickerRepresentable: UIViewRepresentable {
    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let picker = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 64, height: 64))
        picker.showsMicrophoneButton = false
        picker.preferredExtension = Self.resolveEmbeddedExtensionBundleId()
        for subview in picker.subviews {
            if let button = subview as? UIButton {
                button.imageView?.tintColor = .white
            }
        }
        return picker
    }

    func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) {
        uiView.showsMicrophoneButton = false
    }

    static func resolveEmbeddedExtensionBundleId() -> String? {
        // Inspect actual PlugIns/*.appex Info.plist so ESign bundle-ID renaming still matches!
        if let plugInsURL = Bundle.main.builtInPlugInsURL,
           let items = try? FileManager.default.contentsOfDirectory(at: plugInsURL, includingPropertiesForKeys: nil) {
            for item in items where item.pathExtension.lowercased() == "appex" {
                let plistURL = item.appendingPathComponent("Info.plist")
                if let dict = NSDictionary(contentsOf: plistURL),
                   let bid = dict["CFBundleIdentifier"] as? String, !bid.isEmpty {
                    return bid
                }
            }
        }
        if let mainBid = Bundle.main.bundleIdentifier, !mainBid.isEmpty {
            return "\(mainBid).broadcast"
        }
        return "com.iphonelink.broadcaster.broadcast"
    }
}

final class DiscoveryViewModel: ObservableObject {
    @Published var statusText: String = "Mencari PC iPhone Link di Wi-Fi/LAN..."
    @Published var foundHost: ILNKDiscoveredHost?
    @Published var isSearching: Bool = false

    private let discovery = ILNKDiscovery()

    func scan() {
        isSearching = true
        foundHost = nil
        statusText = "Mencari PC iPhone Link di Wi-Fi/LAN..."
        discovery.discoverFirst(timeout: 3.5) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isSearching = false
                if let host = result {
                    self.foundHost = host
                    self.statusText = "PC Siap: \(host.displayAddress) (\(host.source))"
                } else {
                    self.statusText = "PC belum terdeteksi — pastikan tab 'Broadcast (Mic)' di PC sudah di-klik Mulai."
                }
            }
        }
    }
}

struct ContentView: View {
    @StateObject private var vm = DiscoveryViewModel()
    @State private var extensionId: String = BroadcastPickerRepresentable.resolveEmbeddedExtensionBundleId() ?? "-"

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.04, green: 0.09, blue: 0.16), Color(red: 0.02, green: 0.04, blue: 0.09)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            ScrollView {
                VStack(spacing: 20) {
                    VStack(spacing: 8) {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.system(size: 44, weight: .semibold))
                            .foregroundColor(Color(red: 0.20, green: 0.83, blue: 0.60))
                        Text("iPhone Link Broadcaster")
                            .font(.title2.bold())
                            .foregroundColor(.white)
                        Text("Layar + Audio Game via Wi-Fi LAN · Headset HP 0 ms · Open Mic Game Aktif")
                            .font(.footnote)
                            .foregroundColor(.white.opacity(0.72))
                            .multilineTextAlignment(.center)
                    }
                    .padding(.top, 18)

                    // PC LAN Auto-Discovery Status Card
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Circle()
                                .fill(vm.foundHost != nil ? Color.green : (vm.isSearching ? Color.yellow : Color.orange))
                                .frame(width: 10, height: 10)
                            Text("Status PC di LAN")
                                .font(.subheadline.bold())
                                .foregroundColor(.white)
                            Spacer()
                            Button(action: { vm.scan() }) {
                                HStack(spacing: 4) {
                                    Image(systemName: "arrow.clockwise")
                                    Text(vm.isSearching ? "Mencari..." : "Scan PC")
                                }
                                .font(.caption.bold())
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color.blue.opacity(0.28))
                                .foregroundColor(.cyan)
                                .cornerRadius(8)
                            }
                            .disabled(vm.isSearching)
                        }

                        Text(vm.statusText)
                            .font(.footnote)
                            .foregroundColor(vm.foundHost != nil ? Color.green : Color.white.opacity(0.82))
                    }
                    .padding(14)
                    .background(Color.white.opacity(0.07))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14)
                            .stroke(Color.white.opacity(0.14), lineWidth: 1)
                    )
                    .cornerRadius(14)

                    // Native 1-Tap ReplayKit Broadcast Picker (Microphone button disabled!)
                    VStack(spacing: 12) {
                        Text("Ketuk ikon di bawah untuk mulai siaran")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)

                        ZStack {
                            Circle()
                                .fill(
                                    LinearGradient(
                                        colors: [Color(red: 0.06, green: 0.72, blue: 0.51), Color(red: 0.02, green: 0.52, blue: 0.78)],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                                .frame(width: 82, height: 82)
                                .shadow(color: Color.cyan.opacity(0.35), radius: 14, y: 6)

                            BroadcastPickerRepresentable()
                                .frame(width: 64, height: 64)
                        }

                        Text("Mikrofon ReplayKit dinonaktifkan otomatis agar Open Mic di dalam game tetap berjalan normal tanpa bentrok.")
                            .font(.caption)
                            .foregroundColor(.white.opacity(0.70))
                            .multilineTextAlignment(.center)
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity)
                    .background(Color.white.opacity(0.07))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16)
                            .stroke(Color.green.opacity(0.35), lineWidth: 1)
                    )
                    .cornerRadius(16)

                    // Quick 3-Step Guide
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Cara Pakai")
                            .font(.subheadline.bold())
                            .foregroundColor(.white)
                        Text("1. Di PC, buka iPhone Link → pilih tab 'Broadcast (Mic)' → klik 'Mulai Receiver Broadcast'.")
                        Text("2. Pastikan PC & iPhone di Wi-Fi/LAN yang sama lalu tap 'Scan PC' (izinkan Akses Jaringan Lokal jika muncul pop-up).")
                        Text("3. Tap tombol bulat di atas → 'Start Broadcast'. Pasang headset di HP (0 ms) lalu buka game & nyalakan Open Mic.")
                    }
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.78))
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.white.opacity(0.05))
                    .cornerRadius(12)

                    Text("Extension ID: \(extensionId)")
                        .font(.caption2)
                        .foregroundColor(.white.opacity(0.4))
                        .padding(.bottom, 12)
                }
                .padding(.horizontal, 18)
            }
        }
        .onAppear {
            vm.scan()
        }
    }
}
