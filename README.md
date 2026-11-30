# iPhone Link Broadcaster (iOS IPA · ESign Ready)

Aplikasi iOS ReplayKit khusus untuk **iPhone Link PC** (tanpa Bluetooth, tanpa CoreDevice `9022`, **headset HP tetap 0 ms**, dan **Open Mic in-game tetap aktif**).

## Keunggulan vs Aplikasi RTMP Umum
- **Auto-Discover PC di Wi-Fi/LAN** (Bonjour `_iphonelink._tcp` + UDP LAN broadcast port `19360`) — tidak perlu App Groups (aman untuk sertifikat **ESign**).
- **Zero-Mic Interference:** Tidak meminta izin mikrofon (`NSMicrophoneUsageDescription` dihapus), `showsMicrophoneButton = false`, dan `.audioMic` diabaikan — hanya mengirim layar (`.video` VideoToolbox H.264 real-time tanpa B-frame) + suara game (`.audioApp` PCM langsung ke PC 48 kHz WASAPI/OBS).
- **Dynamic Extension ID:** Tetap mendeteksi `BroadcastExtension.appex` walaupun **ESign** mengubah Bundle ID saat proses signing.

---

## Cara Build `.ipa` Gratis lewat GitHub Actions (Tanpa Mac)

1. Buat **1 repository baru (kosong, disarankan Public agar gratis penuh)** di akun GitHub kamu sendiri, misal: `iphone-link-broadcaster`.
2. Buka PowerShell di folder `ios-broadcaster` ini lalu jalankan:
   ```powershell
   git init
   git add .
   git commit -m "Initial iPhone Link Broadcaster iOS"
   git branch -M main
   git remote add origin https://github.com/<USERNAME_KAMU>/iphone-link-broadcaster.git
   git push -u origin main
   ```
3. Buka repo GitHub kamu → tab **Actions** → tunggu ~2–3 menit sampai **Build Unsigned iOS IPA (ESign Ready)** selesai (centang hijau).
4. Scroll ke bawah ke bagian **Artifacts** → download **`iPhoneLinkBroadcaster-unsigned-ipa`** → ekstrak file **`iPhoneLinkBroadcaster-unsigned.ipa`**.

---

## Cara Sign & Install di ESign

1. Kirim file `iPhoneLinkBroadcaster-unsigned.ipa` ke iPhone lalu import ke **ESign**.
2. Pilih **Signature** → pastikan opsi **Jangan hapus PlugIns / Extension** (biarkan `BroadcastExtension.appex` ikut ter-sign dengan prefix Bundle ID yang sama).
3. Install aplikasinya ke iPhone.
4. **Cara pakai harian:**
   - Di PC: buka `iPhone Link` → pilih tab **`Broadcast (Mic)`** → klik **`Mulai Receiver Broadcast`**.
   - Di iPhone: buka app **`iPhone Link`**, izinkan **Local Network** jika muncul pop-up, pastikan muncul status hijau **`PC Siap: 192.168.1.xx:19360`**, lalu ketuk tombol bulat **Start Broadcast**.
   - Colok headset di iPhone (0 ms delay) → masuk game → nyalakan **Open Mic**!
