#include <WiFi.h>
#include <esp_wifi.h>
#include <esp_bt.h>
#include <esp_timer.h>
#include <WiFiClientSecure.h>
#include <WebServer.h>
#include <HTTPClient.h>
#include <Update.h>
#include <PubSubClient.h>
#include <ArduinoJson.h>
#include <Preferences.h>
#include <NimBLEDevice.h> // NimBLE-Arduino 2.x (pengganti BLE bawaan, jauh lebih hemat RAM/flash)
#include <time.h>
#include <stdarg.h>

// Kredensial TIDAK ditulis di sini. Salin secrets.example.h -> secrets.h lalu isi.
// secrets.h sudah masuk .gitignore sehingga tidak ikut ter-upload ke GitHub.
#include "secrets.h"

/*
  RINGKASAN OPTIMASI (dibanding versi sebelumnya)
  1. Auto-stop pompa pakai esp_timer -> tetap mati tepat waktu walau loop() sedang
     terblok (cek internet / TLS handshake bisa makan puluhan detik).
  2. Ring buffer log pakai char[] statis + spinlock (tanpa String, aman dari task BLE/WiFi).
  3. Tanpa String di jalur panas: callback MQTT, status publish, hitung alarm berikutnya.
  4. getLocalTime() (blok 10 ms tiap loop saat belum sync) diganti time()+localtime_r().
  5. delay(10) di akhir loop -> CPU idle, hemat daya, modem sleep efektif.
  6. Buffer MQTT 1536 byte (10 jadwal bisa melebihi 1024 -> publish gagal diam-diam).
  7. Parse JSON langsung dari payload (tanpa salin ke String), validasi sebelum menimpa jadwal.
  8. /wifi: balas HTTP dulu baru ganti WiFi (respons tidak hilang). OTA: pompa dimatikan.
  9. Debounce tombol, fallback NTP server, socket timeout MQTT 5 dtk, clientId tetap.
  10. Kredensial dipindah ke secrets.h; custom MAC bisa diubah dari app via POST /mac.
*/

// --- 1. KONFIGURASI DEFAULT & PIN ---
const char* DEV_AP_SSID  = "ESP32_Dev_Mode";
const char* DEV_AP_PASS  = SECRET_AP_PASS; // minimal 8 karakter (syarat WPA2)
const char* BLE_DEV_NAME = "ESP32_Siram_BLE";

// UUID BLE Service & Characteristic untuk Trigger Mode AP
#define SERVICE_UUID        "4fafc201-1fb5-459e-8fcc-c5c9c331914b"
#define CHARACTERISTIC_UUID "beb5483e-36e1-4688-b7f5-ea07361b26a8"

const int PIN_RELAY         = 26;
const int PIN_RESET_WIFI    = 0;  // Tombol BOOT (klik singkat = AP Dev, tahan 3 dtk = reset WiFi)
const int PIN_LED_BUILTIN   = 2;
const bool RELAY_ACTIVE_LOW = true;

const char* ntpServer1         = "pool.ntp.org";
const char* ntpServer2         = "time.google.com";
const char* ntpServer3         = "time.cloudflare.com";
const long  gmtOffset_sec      = 7 * 3600; // WIB (GMT+7)
const int   daylightOffset_sec = 0;

// Waktu tunggu (ms)
const unsigned long WIFI_CONNECT_TIMEOUT_MS = 25000;
const unsigned long NO_INTERNET_SWITCH_MS   = 60000;
const int           MQTT_GAGAL_PINDAH_WIFI  = 3;     // gagal konek MQTT/TLS berturut-turut -> pindah WiFi
const unsigned long MQTT_RETRY_MS           = 10000;
const unsigned long STATUS_LOG_MS           = 10000;
const unsigned long STATUS_PUBLISH_MS       = 3000;
const unsigned long DEV_AP_TIMEOUT_MS       = 900000; // AP mati otomatis setelah 15 menit idle

// --- 2. RING BUFFER SERIAL MONITOR IN-APP (statis, tanpa heap) ---
#define LOG_MAX_LINES 50
#define LOG_LINE_LEN  112
static char    logRing[LOG_MAX_LINES][LOG_LINE_LEN];
static uint8_t logHead  = 0;
static uint8_t logCount = 0;
static portMUX_TYPE logMux = portMUX_INITIALIZER_UNLOCKED;

void logMsg(const char* format, ...) __attribute__((format(printf, 1, 2)));
void logMsg(const char* format, ...) {
  char buf[200];
  va_list args;
  va_start(args, format);
  vsnprintf(buf, sizeof(buf), format, args);
  va_end(args);

  Serial.print(buf);

  size_t n = strlen(buf);
  while (n > 0 && (buf[n - 1] == '\n' || buf[n - 1] == '\r' || buf[n - 1] == ' ')) buf[--n] = 0;
  if (n == 0) return;

  char line[LOG_LINE_LEN];
  snprintf(line, sizeof(line), "[%lus] %s", (unsigned long)(millis() / 1000), buf);

  // logMsg bisa dipanggil dari task BLE / WiFi event -> lindungi buffer
  portENTER_CRITICAL(&logMux);
  memcpy(logRing[logHead], line, sizeof(line));
  logHead = (logHead + 1) % LOG_MAX_LINES;
  if (logCount < LOG_MAX_LINES) logCount++;
  portEXIT_CRITICAL(&logMux);
}

// --- 3. VARIABEL KONFIGURASI (DISIMPAN DI NVS, DEFAULT DARI secrets.h) ---
// custom_mac_str kosong = pakai MAC bawaan pabrik (tidak ada clone).
char custom_mac_str[20] = "";
char mqtt_server[64]    = SECRET_MQTT_HOST;
char mqtt_port_str[8]   = SECRET_MQTT_PORT;
char mqtt_user[32]      = SECRET_MQTT_USER;
char mqtt_pass[32]      = SECRET_MQTT_PASS;
char topic_prefix[32]   = SECRET_MQTT_PREFIX;

// Multi-WiFi (Utama & Cadangan)
String wifi1_ssid = "";
String wifi1_pass = "";
String wifi2_ssid = "";
String wifi2_pass = "";
int indeksWifiAktif = 1;
unsigned long lastWifiCheck = 0;

String topic_kontrol;
String topic_jadwal_durasi;
String topic_jadwal_daftar;
String topic_jadwal_set;
String topic_status;

// --- 4. STRUKTUR MULTI-JADWAL (MAKSIMAL 10 ALARM) ---
#define MAX_JADWAL 10

struct ScheduleItem {
  int  id;
  bool on;
  int  jam;
  int  menit;
  int  hari;   // bitmask: bit0=Minggu .. bit6=Sabtu, 127=Setiap hari, 0=Sekali
  int  durasi; // detik
  char nama[24];
};

ScheduleItem jadwalList[MAX_JADWAL];
int jumlahJadwal = 0;

// --- 5. OBJEK & VARIABEL SISTEM ---
WebServer devServer(80);
WiFiClientSecure espClient;
PubSubClient client(espClient);
Preferences preferences;

// State Mode AP Developer On-Demand
bool devApAktif                     = false;
bool webRoutesConfigured            = false;
volatile unsigned long devApStartMs = 0;
volatile bool triggerNyalaApBle     = false;
volatile bool triggerMatikanApBle   = false;

// Variabel Kontrol Pompa
int manualDurasiDetik            = 30;
int durasiBerjalanDetik          = 30;
volatile bool pompaMenyala       = false;
volatile bool autoStopFlag       = false;
unsigned long waktuMulaiSiram    = 0;
unsigned long durasiAktifMs      = 0;
int kunciMenitEksekusi           = -1;
esp_timer_handle_t pumpTimer     = nullptr;

// Waktu
struct tm timeinfo;
bool waktuTersinkron = false;

// Timer Non-Blocking & Status LED
unsigned long lastMqttReconnect  = 0;
unsigned long lastStatusPublish  = 0;
unsigned long lastStatusLog      = 0;
unsigned long waktuTombolDitekan = 0;
unsigned long lastLedMillis      = 0;
bool ledState = false;

// Status internet (untuk WiFi desa / captive portal)
bool internetBebas = false;
unsigned long tanpaInternetSejak = 0;
int mqttGagalBeruntun = 0;

// --- CALLBACK SERVER & CHARACTERISTIC BLE TRIGGER (NimBLE-Arduino 2.x) ---
class DevServerCallbacks : public NimBLEServerCallbacks {
  void onConnect(NimBLEServer* pServer, NimBLEConnInfo& connInfo) override {
    logMsg("[BLE] Client HP terhubung\n");
  }
  void onDisconnect(NimBLEServer* pServer, NimBLEConnInfo& connInfo, int reason) override {
    logMsg("[BLE] Client HP terputus -> restart advertising\n");
    NimBLEDevice::startAdvertising();
  }
};

class DevBleCallbacks : public NimBLECharacteristicCallbacks {
  void onWrite(NimBLECharacteristic* pCharacteristic, NimBLEConnInfo& connInfo) override {
    NimBLEAttValue raw = pCharacteristic->getValue();
    String val;
    val.concat(raw.c_str(), raw.length());
    val.trim();
    logMsg("[BLE Write] Diterima: '%s'\n", val.c_str());
    if (val == "AP_ON" || val == "1") {
      triggerNyalaApBle = true;
    } else if (val == "AP_OFF" || val == "0") {
      triggerMatikanApBle = true;
    }
  }
};

void setupBLETrigger() {
  // Bebaskan memori Bluetooth Classic (~30 KB) agar heap lega untuk TLS MQTT
  esp_bt_controller_mem_release(ESP_BT_MODE_CLASSIC_BT);

  NimBLEDevice::init(BLE_DEV_NAME);
  NimBLEDevice::setPower(0); // 0 dBm (setara ESP_PWR_LVL_N0)

  NimBLEServer* pServer = NimBLEDevice::createServer();
  pServer->setCallbacks(new DevServerCallbacks());

  NimBLEService* pService = pServer->createService(SERVICE_UUID);
  NimBLECharacteristic* pCharacteristic = pService->createCharacteristic(
    CHARACTERISTIC_UUID,
    NIMBLE_PROPERTY::READ | NIMBLE_PROPERTY::WRITE | NIMBLE_PROPERTY::WRITE_NR
  );
  pCharacteristic->setValue("READY");
  pCharacteristic->setCallbacks(new DevBleCallbacks());
  pServer->start(); // NimBLE 2.x: server (bukan service) yang di-start setelah semua service dibuat

  // UUID 128-bit (18 byte) + nama tidak muat di 31 byte -> UUID di advertising, nama di scan response
  NimBLEAdvertising* pAdvertising = NimBLEDevice::getAdvertising();
  NimBLEAdvertisementData advData;
  advData.setFlags(0x06); // general discoverable + BR/EDR not supported
  advData.addServiceUUID(SERVICE_UUID);
  NimBLEAdvertisementData scanData;
  scanData.setName(BLE_DEV_NAME);
  pAdvertising->setAdvertisementData(advData);
  pAdvertising->setScanResponseData(scanData);
  NimBLEDevice::startAdvertising();
  logMsg("[BLE] Trigger aktif (%s) | MaxAlloc=%u\n", BLE_DEV_NAME, (unsigned)ESP.getMaxAllocHeap());
}

// --- CUSTOM MAC ---
// Parse "AA:BB:CC:DD:EE:FF" (atau pakai '-') -> 6 byte.
// Ditolak: format salah, 00:00:00:00:00:00, dan MAC multicast (byte pertama ganjil).
bool parseMacStr(const char* in, uint8_t out[6]) {
  if (!in) return false;
  char tmp[20];
  strlcpy(tmp, in, sizeof(tmp));
  for (char* p = tmp; *p; p++) if (*p == '-') *p = ':';
  if (strlen(tmp) != 17) return false;

  unsigned int b[6];
  if (sscanf(tmp, "%2x:%2x:%2x:%2x:%2x:%2x",
             &b[0], &b[1], &b[2], &b[3], &b[4], &b[5]) != 6) return false;

  bool zero = true;
  for (int i = 0; i < 6; i++) {
    out[i] = (uint8_t)b[i];
    if (out[i] != 0) zero = false;
  }
  if (zero) return false;
  if (out[0] & 0x01) return false; // multicast
  return true;
}

// Harus dipanggil SETELAH WiFi.mode(...) dan SEBELUM WiFi.begin(...)
void applyCloneMac(const char* macStr) {
  if (!macStr || !macStr[0]) return; // kosong = MAC bawaan pabrik
  uint8_t m[6];
  if (!parseMacStr(macStr, m)) {
    logMsg("[MAC CLONE] Format tidak valid di NVS: '%s' -> diabaikan\n", macStr);
    return;
  }
  if (esp_wifi_set_mac(WIFI_IF_STA, m) == ESP_OK) {
    logMsg("[MAC CLONE] Diterapkan: %s\n", macStr);
  } else {
    logMsg("[MAC CLONE] Gagal menerapkan %s\n", macStr);
  }
}

void updateTopics() {
  String prefix = String(topic_prefix);
  topic_kontrol       = prefix + "/pompa/kontrol";
  topic_jadwal_durasi = prefix + "/pompa/jadwal/durasi";
  topic_jadwal_daftar = prefix + "/pompa/jadwal/daftar";
  topic_jadwal_set    = prefix + "/pompa/jadwal/set";
  topic_status        = prefix + "/pompa/status";
}

// --- MULTI-JADWAL (NVS + MQTT) ---
String buildDaftarJadwalJson() {
  JsonDocument doc;
  JsonArray arr = doc["jadwal"].to<JsonArray>();
  for (int i = 0; i < jumlahJadwal; i++) {
    JsonObject obj = arr.add<JsonObject>();
    obj["id"] = jadwalList[i].id;
    obj["on"] = jadwalList[i].on;
    char jamBuf[8];
    snprintf(jamBuf, sizeof(jamBuf), "%02d:%02d", jadwalList[i].jam, jadwalList[i].menit);
    obj["jam"]    = String(jamBuf);
    obj["hari"]   = jadwalList[i].hari;
    obj["durasi"] = jadwalList[i].durasi;
    obj["nama"]   = String(jadwalList[i].nama);
  }
  String out;
  out.reserve(1024);
  serializeJson(doc, out);
  return out;
}

void simpanDaftarJadwalKeNVS() {
  String jsonStr = buildDaftarJadwalJson();
  preferences.begin("siram_cfg", false);
  preferences.putString("jadwal_json", jsonStr);
  preferences.putInt("man_dur", manualDurasiDetik);
  preferences.end();
  logMsg("[JADWAL NVS] Tersimpan (%d jadwal)\n", jumlahJadwal);
}

void publishDaftarJadwal() {
  if (client.connected()) {
    String jsonStr = buildDaftarJadwalJson();
    client.publish(topic_jadwal_daftar.c_str(), jsonStr.c_str(), true);
  }
}

// Parse langsung dari buffer (tanpa salin ke String). Jadwal lama tidak disentuh bila JSON tidak valid.
bool parseDaftarJadwalJson(const char* json, size_t len) {
  JsonDocument doc;
  if (deserializeJson(doc, json, len)) return false;

  JsonArray arr = doc["jadwal"].as<JsonArray>();
  if (arr.isNull()) return false;

  int count = 0;
  for (JsonObject obj : arr) {
    if (count >= MAX_JADWAL) break;
    ScheduleItem& s = jadwalList[count];
    s.id = obj["id"] | (count + 1);
    s.on = obj["on"] | false;

    const char* jamStr = obj["jam"] | "07:00";
    int h = 7, m = 0;
    sscanf(jamStr, "%d:%d", &h, &m);
    s.jam    = constrain(h, 0, 23);
    s.menit  = constrain(m, 0, 59);
    s.hari   = (obj["hari"] | 127) & 127;
    s.durasi = constrain((int)(obj["durasi"] | 30), 1, 3600);

    const char* nm = obj["nama"] | "";
    strlcpy(s.nama, nm, sizeof(s.nama));
    count++;
  }
  jumlahJadwal = count;
  return true;
}

// Tulis jadwal berikutnya ke buffer 'out' (tanpa String)
void hitungJadwalBerikutnya(const struct tm* t, bool validTime, char* out, size_t outLen) {
  strlcpy(out, "-", outLen);
  if (jumlahJadwal == 0) return;

  int bestSelisih = 999999;
  int bestIdx = -1;

  for (int i = 0; i < jumlahJadwal; i++) {
    if (!jadwalList[i].on) continue;
    if (!validTime) {
      if (bestIdx == -1) bestIdx = i;
      continue;
    }
    int nowWday = t->tm_wday;
    int nowMins = t->tm_hour * 60 + t->tm_min;
    int schMins = jadwalList[i].jam * 60 + jadwalList[i].menit;

    if (jadwalList[i].hari == 0) {
      int diff = schMins - nowMins;
      if (diff <= 0) diff += 1440;
      if (diff < bestSelisih) { bestSelisih = diff; bestIdx = i; }
    } else {
      for (int offset = 0; offset < 7; offset++) {
        int checkDay = (nowWday + offset) % 7;
        if ((jadwalList[i].hari & (1 << checkDay)) != 0) {
          int diff = offset * 1440 + (schMins - nowMins);
          if (diff <= 0) continue;
          if (diff < bestSelisih) { bestSelisih = diff; bestIdx = i; }
          break;
        }
      }
    }
  }
  if (bestIdx == -1) return;

  static const char* const namaHari[] = {"Min", "Sen", "Sel", "Rab", "Kam", "Jum", "Sab"};
  if (validTime && bestSelisih >= 1440) {
    int targetDay = (t->tm_wday + (bestSelisih / 1440)) % 7;
    snprintf(out, outLen, "%s %02d:%02d", namaHari[targetDay], jadwalList[bestIdx].jam, jadwalList[bestIdx].menit);
  } else {
    snprintf(out, outLen, "%02d:%02d", jadwalList[bestIdx].jam, jadwalList[bestIdx].menit);
  }
}

void simpanWifiKeNVS() {
  preferences.begin("siram_cfg", false);
  preferences.putString("w1_ssid", wifi1_ssid);
  preferences.putString("w1_pass", wifi1_pass);
  preferences.putString("w2_ssid", wifi2_ssid);
  preferences.putString("w2_pass", wifi2_pass);
  preferences.end();
  logMsg("[WIFI NVS] Tersimpan -> WiFi1: '%s' | WiFi2: '%s'\n",
         wifi1_ssid.c_str(), wifi2_ssid.c_str());
}

void sambungkanKeWifiTerpilih(int nomor) {
  const String* ssid = nullptr;
  const String* pass = nullptr;
  const char* label = "";

  if (nomor == 1 && wifi1_ssid.length() > 0) {
    ssid = &wifi1_ssid; pass = &wifi1_pass; label = "Utama";
  } else if (nomor == 2 && wifi2_ssid.length() > 0) {
    ssid = &wifi2_ssid; pass = &wifi2_pass; label = "Cadangan";
  } else {
    return;
  }

  lastWifiCheck = millis();
  tanpaInternetSejak = 0;
  mqttGagalBeruntun = 0;
  internetBebas = false;

  esp_wifi_set_ps(WIFI_PS_NONE);

  logMsg("[WIFI] Menyambung ke WiFi %s: %s\n", label, ssid->c_str());
  WiFi.disconnect(false, false);
  delay(200);

  // DNS publik diset sebelum WiFi.begin() agar tidak memicu loop GOT_IP
  WiFi.config(INADDR_NONE, INADDR_NONE, INADDR_NONE, IPAddress(8, 8, 8, 8), IPAddress(1, 1, 1, 1));

  if (pass->length() > 0) {
    WiFi.begin(ssid->c_str(), pass->c_str());
  } else {
    WiFi.begin(ssid->c_str());
  }
}

// Dipanggil tiap kali konek MQTT/TLS gagal padahal WiFi & internet OK.
// Setelah MQTT_GAGAL_PINDAH_WIFI kali berturut-turut -> coba WiFi satunya (jika ada 2 WiFi).
void catatGagalMqtt() {
  mqttGagalBeruntun++;
  const bool dua = (wifi1_ssid.length() > 0 && wifi2_ssid.length() > 0);
  logMsg("[MQTT] Gagal berturut-turut: %d/%d\n", mqttGagalBeruntun, MQTT_GAGAL_PINDAH_WIFI);
  if (dua && mqttGagalBeruntun >= MQTT_GAGAL_PINDAH_WIFI) {
    logMsg("[WIFI] MQTT tidak bisa konek lewat WiFi ini -> pindah WiFi\n");
    indeksWifiAktif = (indeksWifiAktif == 1) ? 2 : 1;
    sambungkanKeWifiTerpilih(indeksWifiAktif); // juga mereset mqttGagalBeruntun
  }
}

// --- KONTROL POMPA ---
void setRelay(bool nyala) {
  pompaMenyala = nyala;
  digitalWrite(PIN_RELAY, (nyala != RELAY_ACTIVE_LOW) ? HIGH : LOW);
  logMsg("%s", nyala ? "[POMPA] MENYALA\n" : "[POMPA] MATI\n");
}

// Dipanggil oleh esp_timer (task terpisah) -> pompa tetap mati walau loop() sedang terblok
static void pumpTimerCb(void*) {
  digitalWrite(PIN_RELAY, RELAY_ACTIVE_LOW ? HIGH : LOW);
  pompaMenyala = false;
  autoStopFlag = true;
}

void mulaiPenyiraman(int detik) {
  if (detik <= 0) return;
  durasiBerjalanDetik = detik;
  durasiAktifMs = (unsigned long)detik * 1000UL;
  waktuMulaiSiram = millis();
  setRelay(true);
  if (pumpTimer) {
    esp_timer_stop(pumpTimer); // abaikan error bila belum berjalan
    esp_timer_start_once(pumpTimer, (uint64_t)detik * 1000000ULL);
  }
}

void hentikanPenyiraman() {
  if (pumpTimer) esp_timer_stop(pumpTimer);
  setRelay(false);
  durasiAktifMs = 0;
}

bool cekInternet() {
  HTTPClient http;
  http.setConnectTimeout(3000);
  http.setTimeout(3000);
  http.setReuse(false);
  if (!http.begin("http://connectivitycheck.gstatic.com/generate_204")) {
    return false;
  }
  int code = http.GET();
  http.end();

  if (code == 204) {
    logMsg("[NET] Internet BEBAS (204)\n");
  } else if (code > 0) {
    logMsg("[NET] HTTP %d -> tertahan captive portal\n", code);
  } else {
    logMsg("[NET] Gagal cek internet (kode %d)\n", code);
  }
  return code == 204;
}

// --- API HTTP LOKAL UNTUK IN-APP DEVELOPER MODE (192.168.4.1) ---
void setupDevEndpoints() {
  if (!webRoutesConfigured) {
    devServer.on("/info", HTTP_GET, []() {
      devApStartMs = millis();
      JsonDocument doc;
      doc["wifi_status"] = (WiFi.status() == WL_CONNECTED) ? "CONNECTED" : "DISCONNECTED";
      doc["connected_ssid"] = WiFi.SSID();
      doc["ip"] = WiFi.localIP().toString();
      doc["rssi"] = WiFi.RSSI();
      doc["internet"] = internetBebas;
      doc["mqtt"] = client.connected();
      doc["mac"] = WiFi.macAddress();          // MAC STA yang sedang aktif
      doc["mac_custom"] = custom_mac_str;      // kosong = MAC bawaan pabrik
      doc["w1_ssid"] = wifi1_ssid;
      doc["w2_ssid"] = wifi2_ssid;
      doc["free_heap"] = ESP.getFreeHeap();
      doc["max_alloc"] = ESP.getMaxAllocHeap();
      doc["uptime_sec"] = millis() / 1000;
      String out;
      serializeJson(doc, out);
      devServer.send(200, "application/json", out);
    });

    // Dibangun manual (tanpa JsonDocument) agar tidak menggandakan memori ~5 KB
    devServer.on("/logs", HTTP_GET, []() {
      devApStartMs = millis();
      uint8_t head, count;
      portENTER_CRITICAL(&logMux);
      head = logHead;
      count = logCount;
      portEXIT_CRITICAL(&logMux);

      String out;
      out.reserve(4096);
      out = "{\"logs\":[";
      int startIdx = (count < LOG_MAX_LINES) ? 0 : head;
      for (int i = 0; i < count; i++) {
        int idx = (startIdx + i) % LOG_MAX_LINES;
        if (i) out += ',';
        out += '"';
        for (const char* p = logRing[idx]; *p; p++) {
          char c = *p;
          if (c == '"' || c == '\\') { out += '\\'; out += c; }
          else if ((uint8_t)c < 0x20) out += ' ';
          else out += c;
        }
        out += '"';
      }
      out += "]}";
      devServer.send(200, "application/json", out);
    });

    devServer.on("/wifi", HTTP_POST, []() {
      devApStartMs = millis();
      JsonDocument doc;
      if (deserializeJson(doc, devServer.arg("plain"))) {
        devServer.send(400, "application/json", "{\"ok\":false,\"msg\":\"JSON tidak valid\"}");
        return;
      }

      auto terapkan = [&](const char* kSsid, const char* kPass, const char* kOpen,
                          String& ssid, String& pass) {
        if (!doc[kSsid].isNull()) {
          ssid = doc[kSsid].as<String>();
          ssid.trim();
        }
        if (doc[kOpen] == true) {
          pass = "";
        } else {
          const char* p = doc[kPass] | "";
          if (*p) pass = p;
        }
      };
      terapkan("w1_ssid", "w1_pass", "w1_open", wifi1_ssid, wifi1_pass);
      terapkan("w2_ssid", "w2_pass", "w2_open", wifi2_ssid, wifi2_pass);

      simpanWifiKeNVS();
      indeksWifiAktif = (wifi1_ssid.length() > 0) ? 1 : 2;

      // Balas dulu, baru ganti WiFi -> respons tidak hilang saat radio STA di-restart
      devServer.send(200, "application/json", "{\"ok\":true,\"msg\":\"WiFi tersimpan & menyambung\"}");
      sambungkanKeWifiTerpilih(indeksWifiAktif);
    });

    // Ubah / reset custom MAC.
    //   {"mac":"02:AB:CD:12:34:56"} -> simpan ke NVS lalu restart
    //   {"reset":true}              -> hapus custom MAC (pakai MAC pabrik) lalu restart
    devServer.on("/mac", HTTP_POST, []() {
      devApStartMs = millis();
      JsonDocument doc;
      if (deserializeJson(doc, devServer.arg("plain"))) {
        devServer.send(400, "application/json", "{\"ok\":false,\"msg\":\"JSON tidak valid\"}");
        return;
      }

      if (doc["reset"] == true) {
        preferences.begin("siram_cfg", false);
        preferences.remove("clone_mac");
        preferences.end();
        logMsg("[MAC CLONE] Dihapus -> MAC bawaan, restart\n");
        devServer.send(200, "application/json", "{\"ok\":true,\"msg\":\"MAC bawaan dipulihkan, restart\"}");
        hentikanPenyiraman();
        delay(600);
        ESP.restart();
        return;
      }

      const char* in = doc["mac"] | "";
      uint8_t m[6];
      if (!parseMacStr(in, m)) {
        devServer.send(400, "application/json",
                       "{\"ok\":false,\"msg\":\"MAC tidak valid (byte pertama harus genap, bukan 00:00:..)\"}");
        return;
      }

      char norm[20];
      snprintf(norm, sizeof(norm), "%02X:%02X:%02X:%02X:%02X:%02X",
               m[0], m[1], m[2], m[3], m[4], m[5]);

      preferences.begin("siram_cfg", false);
      preferences.putString("clone_mac", norm);
      preferences.end();
      logMsg("[MAC CLONE] Disimpan: %s -> restart\n", norm);

      devServer.send(200, "application/json", "{\"ok\":true,\"msg\":\"MAC tersimpan, restart\"}");
      hentikanPenyiraman();
      delay(600);
      ESP.restart();
    });

    devServer.on("/update", HTTP_POST, []() {
      devServer.sendHeader("Connection", "close");
      if (Update.hasError()) {
        devServer.send(500, "application/json", "{\"ok\":false,\"msg\":\"OTA Gagal\"}");
      } else {
        devServer.send(200, "application/json", "{\"ok\":true,\"msg\":\"OTA Sukses, Restarting...\"}");
        delay(800);
        ESP.restart();
      }
    }, []() {
      HTTPUpload& upload = devServer.upload();
      if (upload.status == UPLOAD_FILE_START) {
        devApStartMs = millis();
        hentikanPenyiraman(); // pastikan pompa mati selama update
        logMsg("[OTA] Mulai menerima firmware: %s\n", upload.filename.c_str());
        if (!Update.begin(UPDATE_SIZE_UNKNOWN)) {
          Update.printError(Serial);
        }
      } else if (upload.status == UPLOAD_FILE_WRITE) {
        devApStartMs = millis(); // upload besar jangan kena timeout AP
        if (Update.write(upload.buf, upload.currentSize) != upload.currentSize) {
          Update.printError(Serial);
        }
      } else if (upload.status == UPLOAD_FILE_END) {
        if (Update.end(true)) {
          logMsg("[OTA] Selesai (%u bytes). Restarting...\n", (unsigned)upload.totalSize);
        } else {
          Update.printError(Serial);
        }
      }
    });

    devServer.on("/ap/off", HTTP_POST, []() {
      devServer.send(200, "application/json", "{\"ok\":true}");
      triggerMatikanApBle = true;
    });

    webRoutesConfigured = true;
  }
  devServer.begin();
}

void aktifkanDevAP() {
  if (devApAktif) {
    devApStartMs = millis();
    return;
  }
  WiFi.mode(WIFI_AP_STA);
  esp_wifi_set_ps(WIFI_PS_NONE);
  WiFi.softAP(DEV_AP_SSID, DEV_AP_PASS, 1, 0, 2); // maks 2 klien -> hemat RAM
  delay(100);
  setupDevEndpoints();
  devApStartMs = millis();
  devApAktif = true;
  logMsg("[DEV AP] Hotspot ON: %s (IP: %s) | FreeHeap=%u\n",
         DEV_AP_SSID, WiFi.softAPIP().toString().c_str(), (unsigned)ESP.getFreeHeap());
}

void matikanDevAP() {
  if (!devApAktif) return;
  devServer.close(); // Tutup soket server lokal untuk membebaskan RAM
  WiFi.softAPdisconnect(true);
  WiFi.mode(WIFI_STA);
  esp_wifi_set_ps(WiFi.status() == WL_CONNECTED ? WIFI_PS_MIN_MODEM : WIFI_PS_NONE);
  devApAktif = false;
  logMsg("[DEV AP] Hotspot OFF -> Kembali ke WIFI_STA | FreeHeap=%u\n", (unsigned)ESP.getFreeHeap());
}

// --- FUNGSI INDIKATOR BUILT-IN LED ---
void updateStatusLED(unsigned long sekarangMs) {
  if (waktuTombolDitekan > 0) {
    if (sekarangMs - lastLedMillis >= 50) {
      lastLedMillis = sekarangMs;
      ledState = !ledState;
      digitalWrite(PIN_LED_BUILTIN, ledState);
    }
    return;
  }

  if (pompaMenyala) {
    digitalWrite(PIN_LED_BUILTIN, HIGH);
    return;
  }

  // Mode AP Developer aktif: kedip 3x cepat lalu jeda
  if (devApAktif) {
    unsigned long s = sekarangMs % 1500;
    bool nyala = (s < 80) || (s >= 180 && s < 260) || (s >= 360 && s < 440);
    digitalWrite(PIN_LED_BUILTIN, nyala ? HIGH : LOW);
    return;
  }

  if (WiFi.status() != WL_CONNECTED) {
    if (sekarangMs - lastLedMillis >= 150) {
      lastLedMillis = sekarangMs;
      ledState = !ledState;
      digitalWrite(PIN_LED_BUILTIN, ledState);
    }
    return;
  }

  if (!client.connected()) {
    unsigned long siklus = sekarangMs % 1500;
    bool nyala = (siklus < 100) || (siklus >= 250 && siklus < 350);
    digitalWrite(PIN_LED_BUILTIN, nyala ? HIGH : LOW);
    return;
  }

  unsigned long siklusNormal = sekarangMs % 3000;
  digitalWrite(PIN_LED_BUILTIN, (siklusNormal < 100) ? HIGH : LOW);
}

// --- CALLBACK MQTT (tanpa String, tanpa salinan payload besar) ---
void mqttCallback(char* topic, byte* payload, unsigned int length) {
  logMsg("[MQTT] %s : %.*s\n", topic, (int)(length < 80 ? length : 80), (const char*)payload);

  if (topic_jadwal_set.equals(topic)) {
    // Parse selesai SEBELUM publish (publish memakai buffer yang sama dengan payload)
    if (parseDaftarJadwalJson((const char*)payload, length)) {
      simpanDaftarJadwalKeNVS();
      publishDaftarJadwal();
    } else {
      logMsg("[JADWAL] JSON tidak valid -> diabaikan\n");
    }
    return;
  }

  // Perintah pendek: salin ke buffer kecil + trim
  char msg[16];
  size_t n = (length < sizeof(msg) - 1) ? length : sizeof(msg) - 1;
  memcpy(msg, payload, n);
  msg[n] = 0;
  char* s = msg;
  while (*s == ' ' || *s == '\r' || *s == '\n') s++;
  size_t l = strlen(s);
  while (l > 0 && (s[l - 1] == ' ' || s[l - 1] == '\r' || s[l - 1] == '\n')) s[--l] = 0;

  if (topic_kontrol.equals(topic)) {
    if (strcmp(s, "ON") == 0) mulaiPenyiraman(manualDurasiDetik);
    else if (strcmp(s, "OFF") == 0) hentikanPenyiraman();
  } else if (topic_jadwal_durasi.equals(topic)) {
    manualDurasiDetik = constrain(atoi(s), 1, 3600);
    if (!pompaMenyala) durasiBerjalanDetik = manualDurasiDetik;
    simpanDaftarJadwalKeNVS();
  }
}

void setup() {
  Serial.begin(115200);
  setCpuFrequencyMhz(80); // Hemat daya & suhu dingin saat standby

  // Level diset dulu sebelum pinMode agar relay tidak sempat menyala (glitch saat boot)
  digitalWrite(PIN_RELAY, RELAY_ACTIVE_LOW ? HIGH : LOW);
  pinMode(PIN_RELAY, OUTPUT);
  pinMode(PIN_RESET_WIFI, INPUT_PULLUP);
  pinMode(PIN_LED_BUILTIN, OUTPUT);

  // Timer auto-stop pompa (harus dibuat sebelum hentikanPenyiraman/mulaiPenyiraman)
  esp_timer_create_args_t targs = {};
  targs.callback = pumpTimerCb;
  targs.name = "pump_stop";
  esp_timer_create(&targs, &pumpTimer);
  hentikanPenyiraman();

  for (int i = 0; i < 3; i++) {
    digitalWrite(PIN_LED_BUILTIN, HIGH); delay(100);
    digitalWrite(PIN_LED_BUILTIN, LOW);  delay(100);
  }

  // Event diagnostic WiFi (tanpa memanggil WiFi.config di dalam event agar tidak looping)
  WiFi.onEvent([](WiFiEvent_t event, WiFiEventInfo_t info) {
    if (event == ARDUINO_EVENT_WIFI_STA_DISCONNECTED) {
      logMsg("[WIFI ERR] Gagal/Putus, kode alasan: %d\n", (int)info.wifi_sta_disconnected.reason);
    } else if (event == ARDUINO_EVENT_WIFI_STA_GOT_IP) {
      logMsg("[WIFI OK] Dapat IP: %s\n", WiFi.localIP().toString().c_str());
      if (!devApAktif) {
        esp_wifi_set_ps(WIFI_PS_MIN_MODEM);
      }
    }
  });

  // 1. Muat konfigurasi dari NVS (default dari secrets.h bila belum ada di NVS)
  preferences.begin("siram_cfg", true);
  manualDurasiDetik   = preferences.getInt("man_dur", 30);
  durasiBerjalanDetik = manualDurasiDetik;
  String savedJadwal  = preferences.getString("jadwal_json", "");

  wifi1_ssid = preferences.getString("w1_ssid", "");
  wifi1_pass = preferences.getString("w1_pass", "");
  wifi2_ssid = preferences.getString("w2_ssid", "");
  wifi2_pass = preferences.getString("w2_pass", "");

  String savedMac    = preferences.getString("clone_mac", "");
  String savedServer = preferences.getString("mqtt_srv", SECRET_MQTT_HOST);
  String savedPort   = preferences.getString("mqtt_prt", SECRET_MQTT_PORT);
  String savedUser   = preferences.getString("mqtt_usr", SECRET_MQTT_USER);
  String savedPass   = preferences.getString("mqtt_pwd", SECRET_MQTT_PASS);
  String savedPrefix = preferences.getString("mqtt_pfx", SECRET_MQTT_PREFIX);
  preferences.end();

  if (savedJadwal.length() > 0) parseDaftarJadwalJson(savedJadwal.c_str(), savedJadwal.length());

  savedMac.toCharArray(custom_mac_str, sizeof(custom_mac_str));
  savedServer.toCharArray(mqtt_server, sizeof(mqtt_server));
  savedPort.toCharArray(mqtt_port_str, sizeof(mqtt_port_str));
  savedUser.toCharArray(mqtt_user, sizeof(mqtt_user));
  savedPass.toCharArray(mqtt_pass, sizeof(mqtt_pass));
  savedPrefix.toCharArray(topic_prefix, sizeof(topic_prefix));
  updateTopics();

  if (mqtt_server[0] == 0 || topic_prefix[0] == 0) {
    logMsg("[INIT] MQTT belum dikonfigurasi (isi secrets.h) -> MQTT dilewati\n");
  }

  // 2. Mode WIFI_STA secara default
  WiFi.mode(WIFI_STA);
  WiFi.setAutoReconnect(false);
  esp_wifi_set_ps(WIFI_PS_NONE);
  applyCloneMac(custom_mac_str); // kosong = MAC bawaan

  // 3. Aktifkan BLE Trigger
  setupBLETrigger();

  // 4. Sambungkan ke WiFi jika tersimpan, atau nyalakan AP Dev sementara
  if (wifi1_ssid.length() > 0 || wifi2_ssid.length() > 0) {
    indeksWifiAktif = (wifi1_ssid.length() > 0) ? 1 : 2;
    sambungkanKeWifiTerpilih(indeksWifiAktif);
  } else {
    logMsg("[INIT] Belum ada WiFi tersimpan -> menyalakan AP Dev sementara\n");
    aktifkanDevAP();
  }

  // 5. Konfigurasi NTP (3 server cadangan) & TLS MQTT
  configTime(gmtOffset_sec, daylightOffset_sec, ntpServer1, ntpServer2, ntpServer3);
  espClient.setInsecure();
  espClient.setHandshakeTimeout(15);
  client.setBufferSize(1536);   // 10 jadwal bisa > 1024 byte
  client.setKeepAlive(60);
  client.setSocketTimeout(5);   // default 15 dtk -> loop tidak terblok lama saat broker diam
  client.setServer(mqtt_server, atoi(mqtt_port_str));
  client.setCallback(mqttCallback);
}

void loop() {
  const unsigned long sekarangMs = millis();
  updateStatusLED(sekarangMs);

  // --- A. PROSES TRIGGER BLE & MODE AP DEVELOPER ---
  if (triggerNyalaApBle) {
    triggerNyalaApBle = false;
    aktifkanDevAP();
  }
  if (triggerMatikanApBle) {
    triggerMatikanApBle = false;
    matikanDevAP();
  }

  if (devApAktif) {
    devServer.handleClient();
    unsigned long now = millis();
    if (now >= devApStartMs && (now - devApStartMs > DEV_AP_TIMEOUT_MS)) {
      logMsg("[DEV AP] Timeout 15 menit -> mematikan hotspot otomatis\n");
      matikanDevAP();
    }
  }

  // --- A2. AUTO-FAILOVER MULTI-WIFI ---
  const bool terhubung = (WiFi.status() == WL_CONNECTED);
  const bool dua = (wifi1_ssid.length() > 0 && wifi2_ssid.length() > 0);

  if (!terhubung) {
    internetBebas = false;
    if (sekarangMs - lastWifiCheck > WIFI_CONNECT_TIMEOUT_MS) {
      if (dua) {
        indeksWifiAktif = (indeksWifiAktif == 1) ? 2 : 1;
        sambungkanKeWifiTerpilih(indeksWifiAktif);
      } else if (wifi1_ssid.length() > 0) {
        sambungkanKeWifiTerpilih(1);
      } else if (wifi2_ssid.length() > 0) {
        sambungkanKeWifiTerpilih(2);
      }
    }
  } else if (dua && tanpaInternetSejak > 0 &&
             sekarangMs - tanpaInternetSejak > NO_INTERNET_SWITCH_MS) {
    logMsg("[WIFI] Tersambung tapi tanpa internet -> pindah WiFi\n");
    indeksWifiAktif = (indeksWifiAktif == 1) ? 2 : 1;
    sambungkanKeWifiTerpilih(indeksWifiAktif);
  }

  // --- B. TOMBOL BOOT: KLIK SINGKAT = AP DEV | TAHAN 3 DETIK = HAPUS WIFI ---
  if (digitalRead(PIN_RESET_WIFI) == LOW) {
    if (waktuTombolDitekan == 0) {
      waktuTombolDitekan = sekarangMs;
    }
    if (sekarangMs - waktuTombolDitekan > 3000) {
      digitalWrite(PIN_LED_BUILTIN, HIGH);
      preferences.begin("siram_cfg", false);
      preferences.remove("w1_ssid");
      preferences.remove("w1_pass");
      preferences.remove("w2_ssid");
      preferences.remove("w2_pass");
      preferences.end();
      delay(800);
      ESP.restart();
    }
  } else {
    if (waktuTombolDitekan > 0) {
      unsigned long lama = sekarangMs - waktuTombolDitekan;
      if (lama >= 40 && lama < 1500) { // >=40 ms: debounce
        if (devApAktif) matikanDevAP();
        else aktifkanDevAP();
      }
    }
    waktuTombolDitekan = 0;
  }

  // --- C. PENGAMAN DURASI POMPA ---
  // Jalur utama: esp_timer (pumpTimerCb). Di sini hanya logging + fallback.
  if (autoStopFlag) {
    autoStopFlag = false;
    durasiAktifMs = 0;
    logMsg("[AUTO-STOP] Durasi penyiraman selesai (relay mati).\n");
  } else if (pompaMenyala && (sekarangMs - waktuMulaiSiram >= durasiAktifMs)) {
    logMsg("[AUTO-STOP] Fallback loop.\n");
    hentikanPenyiraman();
  }

  // --- D. WAKTU (tanpa blok) & CEK MULTI-JADWAL ---
  time_t nowT = time(nullptr);
  localtime_r(&nowT, &timeinfo);
  waktuTersinkron = (timeinfo.tm_year >= (2024 - 1900)); // belum sync NTP -> tahun 1970

  if (waktuTersinkron) {
    int kunciSekarang = (timeinfo.tm_wday * 1440) + (timeinfo.tm_hour * 60) + timeinfo.tm_min;
    if (kunciSekarang != kunciMenitEksekusi) {
      bool adaPerubahanSekali = false;
      for (int i = 0; i < jumlahJadwal; i++) {
        if (!jadwalList[i].on) continue;
        if (jadwalList[i].jam == timeinfo.tm_hour && jadwalList[i].menit == timeinfo.tm_min) {
          bool cocokHari = (jadwalList[i].hari == 0) || ((jadwalList[i].hari & (1 << timeinfo.tm_wday)) != 0);
          if (cocokHari) {
            kunciMenitEksekusi = kunciSekarang;
            logMsg("[JADWAL #%d] Eksekusi (%s) %d dtk\n", jadwalList[i].id, jadwalList[i].nama, jadwalList[i].durasi);
            mulaiPenyiraman(jadwalList[i].durasi);
            if (jadwalList[i].hari == 0) {
              jadwalList[i].on = false;
              adaPerubahanSekali = true;
            }
            break;
          }
        }
      }
      if (adaPerubahanSekali) {
        simpanDaftarJadwalKeNVS();
        publishDaftarJadwal();
      }
    }
  }

  // --- E. KONEKSI MQTT TLS (HANYA JIKA INTERNET BEBAS & MQTT SUDAH DIKONFIGURASI) ---
  const bool mqttSiap = (mqtt_server[0] != 0 && topic_prefix[0] != 0);
  if (terhubung && mqttSiap) {
    if (!client.connected()) {
      if (sekarangMs - lastMqttReconnect > MQTT_RETRY_MS) {
        lastMqttReconnect = sekarangMs;
        internetBebas = cekInternet();
        if (internetBebas) {
          tanpaInternetSejak = 0;
        } else if (tanpaInternetSejak == 0) {
          tanpaInternetSejak = sekarangMs;
        }

        if (internetBebas) {
          IPAddress brokerIP;
          if (WiFi.hostByName(mqtt_server, brokerIP)) {
            logMsg("[MQTT] FreeHeap=%u | MaxAlloc=%u | Broker=%s\n",
                   (unsigned)ESP.getFreeHeap(), (unsigned)ESP.getMaxAllocHeap(), brokerIP.toString().c_str());

            char clientId[24];
            snprintf(clientId, sizeof(clientId), "ESP32_Siram_%08lX", (unsigned long)ESP.getEfuseMac());

            // CPU 160 MHz sementara agar TLS handshake cepat & tidak timeout
            setCpuFrequencyMhz(160);
            bool ok = (strlen(mqtt_user) > 0)
                ? client.connect(clientId, mqtt_user, mqtt_pass)
                : client.connect(clientId);
            setCpuFrequencyMhz(80);

            if (ok) {
              logMsg("[MQTT TLS] Terhubung ke broker MQTT!\n");
              mqttGagalBeruntun = 0;
              client.subscribe(topic_kontrol.c_str(), 1);
              client.subscribe(topic_jadwal_durasi.c_str(), 1);
              client.subscribe(topic_jadwal_set.c_str(), 1);
              publishDaftarJadwal();
            } else {
              char tlsErr[100] = {0};
              espClient.lastError(tlsErr, sizeof(tlsErr));
              logMsg("[MQTT TLS] Gagal konek, rc=%d | TLS: %s\n", client.state(), tlsErr);
              catatGagalMqtt();
            }
          } else {
            logMsg("[MQTT DNS] Gagal resolve %s\n", mqtt_server);
            catatGagalMqtt();
          }
        }
      }
    } else {
      client.loop();
      internetBebas = true;
      tanpaInternetSejak = 0;

      if (sekarangMs - lastStatusPublish > STATUS_PUBLISH_MS) {
        lastStatusPublish = sekarangMs;

        char jamStr[16] = "Belum Sync";
        if (waktuTersinkron) strftime(jamStr, sizeof(jamStr), "%H:%M:%S", &timeinfo);

        char nextStr[24];
        hitungJadwalBerikutnya(&timeinfo, waktuTersinkron, nextStr, sizeof(nextStr));

        const bool pompaOn = pompaMenyala;
        int durasiKirim = pompaOn ? durasiBerjalanDetik : manualDurasiDetik;
        int sisaDetik = 0;
        if (pompaOn) {
          unsigned long elapsed = sekarangMs - waktuMulaiSiram;
          sisaDetik = (elapsed < durasiAktifMs) ? (int)((durasiAktifMs - elapsed) / 1000UL) : 0;
        }

        char payload[160];
        snprintf(payload, sizeof(payload),
                 "{\"pompa\":\"%s\",\"jam_esp\":\"%s\",\"alarm\":\"%s\",\"durasi\":%d,\"sisa\":%d,\"rssi\":%d}",
                 pompaOn ? "ON" : "OFF", jamStr, nextStr, durasiKirim, sisaDetik, (int)WiFi.RSSI());
        client.publish(topic_status.c_str(), payload);
      }
    }
  }

  // --- F. LOG STATUS BERKALA ---
  if (sekarangMs - lastStatusLog > STATUS_LOG_MS) {
    lastStatusLog = sekarangMs;
    logMsg("[STATUS] WiFi=%s | SSID=%s | IP=%s | RSSI=%d | Net=%s | MQTT=%s\n",
           terhubung ? "OK" : "PUTUS",
           WiFi.SSID().c_str(),
           WiFi.localIP().toString().c_str(),
           (int)WiFi.RSSI(),
           internetBebas ? "YA" : "BELUM",
           client.connected() ? "ONLINE" : "OFFLINE");
  }

  // Beri waktu idle task: CPU turun, modem sleep efektif, watchdog aman
  delay(10);
}