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
    @Published var statusText: String = "Mencari AirStream PC di Wi-Fi/LAN..."
    @Published var foundHost: ILNKDiscoveredHost?
    @Published var isSearching: Bool = false

    private let discovery = ILNKDiscovery()

    func scan() {
        isSearching = true
        foundHost = nil
        statusText = "Mencari AirStream PC di Wi-Fi/LAN..."
        discovery.discoverFirst(timeout: 3.5) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isSearching = false
                if let host = result {
                    self.foundHost = host
                    let modeTag = host.supportsDualChannel ? "Dual-Channel Audio" : host.source
                    self.statusText = "AirStream PC Siap: \(host.displayAddress) (\(modeTag))"
                } else {
                    self.statusText = "AirStream PC belum terdeteksi — buka AirStream.bat di PC dalam Wi-Fi/LAN yang sama."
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
                colors: [Color(red: 0.03, green: 0.07, blue: 0.14), Color(red: 0.02, green: 0.03, blue: 0.07)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            ScrollView {
                VStack(spacing: 18) {
                    VStack(spacing: 10) {
                        Image("AppLogo")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 74, height: 74)
                            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .shadow(color: Color.cyan.opacity(0.32), radius: 14, y: 6)

                        Text("AirStream")
                            .font(.title2.bold())
                            .foregroundColor(.white)

                        Text("1080p 60fps OBS Fullscreen · Dual-Channel Audio · Open Mic Game Bebas")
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
                            Text("Status AirStream PC")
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
                                .background(Color.cyan.opacity(0.22))
                                .foregroundColor(.cyan)
                                .cornerRadius(8)
                            }
                            .disabled(vm.isSearching)
                        }

                        Text(vm.statusText)
                            .font(.footnote)
                            .foregroundColor(vm.foundHost != nil ? Color(red: 0.20, green: 0.85, blue: 0.62) : Color.white.opacity(0.82))
                    }
                    .padding(14)
                    .background(Color.white.opacity(0.06))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14)
                            .stroke(Color.white.opacity(0.13), lineWidth: 1)
                    )
                    .cornerRadius(14)

                    // Native 1-Tap ReplayKit Broadcast Picker (Microphone button disabled!)
                    VStack(spacing: 12) {
                        Text("Ketuk ikon di bawah untuk mulai stream")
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

                        Text("Audio game dikirim lewat jalur TCP terpisah (anti kresek) & mikrofon ReplayKit dimatikan agar Open Mic game tetap lancar.")
                            .font(.caption)
                            .foregroundColor(.white.opacity(0.70))
                            .multilineTextAlignment(.center)
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity)
                    .background(Color.white.opacity(0.06))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16)
                            .stroke(Color(red: 0.06, green: 0.72, blue: 0.51).opacity(0.40), lineWidth: 1)
                    )
                    .cornerRadius(16)

                    // Quick 3-Step Guide
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Cara Pakai Cepat")
                            .font(.subheadline.bold())
                            .foregroundColor(.white)
                        Text("1. Di PC, buka AirStream (AirStream.bat) — otomatis standby di port 19360.")
                        Text("2. Pastikan PC & iPhone di Wi-Fi/LAN yang sama lalu tap 'Scan PC'.")
                        Text("3. Tap tombol bulat di atas → 'Start Broadcast'. Di OBS tinggal tambah Browser Source http://127.0.0.1:8780/obs atau tekan F11 di AirStream PC.")
                    }
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.78))
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.white.opacity(0.05))
                    .cornerRadius(12)

                    Text("v1.1 · Extension: \(extensionId)")
                        .font(.caption2)
                        .foregroundColor(.white.opacity(0.38))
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
