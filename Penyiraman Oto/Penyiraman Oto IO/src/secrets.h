#pragma once
// Salin file ini menjadi "secrets.h" lalu isi nilainya.
// secrets.h JANGAN di-commit (sudah ada di .gitignore).
 
// Password hotspot developer ESP32 (minimal 8 karakter)
#define SECRET_AP_PASS     "12345678"
 
// Default koneksi MQTT (bisa kosong; app Flutter memakai config-nya sendiri)
#define SECRET_MQTT_HOST   ""
#define SECRET_MQTT_PORT   ""
#define SECRET_MQTT_USER   ""
#define SECRET_MQTT_PASS   ""
#define SECRET_MQTT_PREFIX ""
 