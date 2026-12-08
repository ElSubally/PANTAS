# 🌱 PANTAS — Penyiraman Tanaman Otomatis (ESP32 & Flutter)

Sistem kendali dan penjadwalan penyiraman tanaman berbasis Internet of Things (IoT) yang memadukan mikrokontroler **ESP32** (PlatformIO / C++) dengan aplikasi seluler **Flutter** (Dart) menggunakan protokol komunikasi aman **MQTT over TLS (EMQX Cloud)**.

[![Release](https://img.shields.io/github/v/release/ElSubally/PANTAS?label=Rilis%20Terbaru&color=2ea44f)](https://github.com/ElSubally/PANTAS/releases/latest)
[![Platform](https://img.shields.io/badge/Platform-ESP32%20%7C%20Android-blue)](#)

---

## ✨ Fitur Utama
- **Kontrol Pompa Real-Time & Timer Manual:** Menyalakan dan mematikan pompa jarak jauh dilengkapi hitung mundur durasi penyiraman, pemantauan kekuatan sinyal WiFi (`RSSI`), serta sinkronisasi waktu RTC ESP32.
- **Multi-Jadwal Penyiraman Otomatis (Hingga 10 Alarm):** Pengaturan jadwal berdasarkan jam, menit, pengulangan hari (*bitmask*), dan durasi yang tersimpan permanen di memori NVS ESP32—tetap berjalan otomatis meskipun koneksi internet terputus.
- **Dukungan WiFi Voucher & Multi-WiFi Failover:** Dilengkapi *MAC Address Cloning*, deteksi otomatis *captive portal* (`generate_204`), serta perpindahan otomatis antara WiFi Utama dan WiFi Cadangan.
- **In-App Developer Mode & OTA Lokal:** Aktivasi hotspot konfigurasi lokal (`ESP32_Dev_Mode`) melalui pemicu **Bluetooth Low Energy (BLE)** langsung dari aplikasi untuk mengatur kredensial WiFi, memantau *Serial Monitor* nirkabel, dan memperbarui firmware `.bin` secara *Over-The-Air* (OTA).

---

## 📁 Struktur Repositori
- `Penyiraman Oto/Penyiraman Oto IO/` — Firmware ESP32 (PlatformIO C++)
- `aplikasipenyiraman/` — Aplikasi Android pendamping (Flutter / Dart)
- `.gitignore` — Filter file build dan cache kompilasi

---

## ⚙️ Konfigurasi Perangkat Keras (ESP32)
| Komponen | Pin GPIO ESP32 | Keterangan |
| :--- | :--- | :--- |
| Modul Relay Pompa | `GPIO 26` | *Active-LOW* (`LOW` = Pompa Menyala) |
| Tombol Fisik `BOOT` | `GPIO 0` | Klik singkat 1x: Toggle AP Dev \| Tahan 3 detik: Reset WiFi NVS |
| LED Indikator | `GPIO 2` | Built-in LED (1x kedip/3 dtk: Online \| 2x kedip: WiFi OK \| 3x kedip: AP Dev) |

---

## 🛠️ Teknologi yang Digunakan
- **Firmware ESP32:** Arduino Framework, `PubSubClient`, `WiFiClientSecure`, `ArduinoJson`, `BLEDevice`, `Preferences` (NVS), `Update` (OTA).
- **Aplikasi Mobile:** Flutter SDK, `mqtt_client`, `flutter_blue_plus`, `shared_preferences`, `http`, `file_picker`.
- **Cloud Broker:** EMQX Cloud Serverless (`MQTTS` Port `8883`).

---

## 📥 Unduh & Instalasi Cepat
File instalasi siap pakai (**`PANTAS-v1.0.0.apk`** untuk Android dan **`PANTAS-Firmware-v1.0.0.bin`** untuk ESP32) dapat diunduh langsung melalui halaman [**Releases**](https://github.com/ElSubally/PANTAS/releases).

### Langkah Awal Penggunaan
1. **Flashing Firmware ke ESP32 (ESP Web Uploader):**
   - Unduh file **`PANTAS-Firmware-v1.0.0.bin`** dari halaman Releases.
   - Hubungkan board ESP32 ke komputer melalui kabel data USB, lalu buka **ESP Web Uploader** ([ESPConnect](https://thelastoutpostworkshop.github.io/microcontroller_devkit/espconnect/) atau ESP Tool berbasis web) menggunakan browser Chrome/Edge.
   - Pilih port serial ESP32, unggah file **`PANTAS-Firmware-v1.0.0.bin`** pada alamat offset **`0x10000`** (atau pilih opsi *Application Firmware*), lalu klik **Flash / Program** hingga selesai.
2. **Instalasi & Konfigurasi Awal via Aplikasi Android:**
   - Unduh dan pasang **`PANTAS-v1.0.0.apk`** pada perangkat Android.
   - Buka aplikasi, masuk ke tab **Developer**, dan hubungkan BLE (`ESP32_Siram_BLE`) untuk menyalakan hotspot lokal ESP32.
   - Sambungkan WiFi HP ke **`ESP32_Dev_Mode`** (kata sandi: `12345678`), lalu masukkan SSID dan kata sandi WiFi lokasi melalui panel konfigurasi di dalam aplikasi.
   - Simpan konfigurasi dan matikan hotspot lokal agar ESP32 terhubung otomatis ke broker EMQX Cloud.

---

## 👤 Pengembang
**El Subally**
