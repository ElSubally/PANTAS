import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:http/http.dart' as http;
import 'package:mqtt_client/mqtt_client.dart';
import 'package:mqtt_client/mqtt_server_client.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

// ============================================================================
// Konstanta & util
// ============================================================================

const Color kEmerald = Color(0xFF10B981);
const Color kSlate = Color(0xFF0F172A);
const Color kSlateCard = Color(0xFF1E293B);
const Color kSlateLine = Color(0xFF334155);

Color alpha(Color c, double o) =>
    c.withAlpha((o.clamp(0.0, 1.0) * 255).round());

class MqttConfig {
  final String host;
  final int port;
  final String username;
  final String password;
  final String prefix;

  const MqttConfig({
    required this.host,
    required this.port,
    required this.username,
    required this.password,
    required this.prefix,
  });

  /// Default KOSONG: tidak ada kredensial yang tertanam di source code.
  /// Pengguna mengisinya sendiri lewat tab Pengaturan.
  static const MqttConfig defaults = MqttConfig(
    host: '',
    port: 8883,
    username: '',
    password: '',
    prefix: '',
  );

  /// Konfigurasi dianggap siap jika semua field terisi.
  bool get isConfigured =>
      host.trim().isNotEmpty &&
      username.trim().isNotEmpty &&
      password.isNotEmpty &&
      prefix.trim().isNotEmpty;

  static String cleanPrefix(String s) {
    var p = s.trim();
    while (p.startsWith('/')) {
      p = p.substring(1);
    }
    while (p.endsWith('/')) {
      p = p.substring(0, p.length - 1);
    }
    return p;
  }

  static Future<MqttConfig> load() async {
    final sp = await SharedPreferences.getInstance();
    final d = defaults;
    return MqttConfig(
      host: sp.getString('mqtt_host') ?? d.host,
      port: sp.getInt('mqtt_port') ?? d.port,
      username: sp.getString('mqtt_user') ?? d.username,
      password: sp.getString('mqtt_pass') ?? d.password,
      prefix: sp.getString('mqtt_prefix') ?? d.prefix,
    );
  }

  Future<void> save() async {
    final sp = await SharedPreferences.getInstance();
    await sp.setString('mqtt_host', host);
    await sp.setInt('mqtt_port', port);
    await sp.setString('mqtt_user', username);
    await sp.setString('mqtt_pass', password);
    await sp.setString('mqtt_prefix', prefix);
  }
}

enum ConnState {
  notConfigured,
  disconnected,
  connecting,
  connected,
  reconnecting,
  authError,
}

String fmtDuration(int sec) {
  if (sec < 0) sec = 0;
  final m = sec ~/ 60;
  final s = sec % 60;
  if (m == 0) return '${s}d';
  return '${m}m ${s.toString().padLeft(2, '0')}d';
}

// ============================================================================
// App
// ============================================================================

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
  ]);
  runApp(const PenyiramanApp());
}

class PenyiramanApp extends StatelessWidget {
  const PenyiramanApp({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme =
        ColorScheme.fromSeed(
          seedColor: kEmerald,
          brightness: Brightness.dark,
        ).copyWith(
          primary: kEmerald,
          surface: kSlate,
          onSurface: const Color(0xFFE2E8F0),
        );
    return MaterialApp(
      title: 'PANTAS',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: scheme,
        scaffoldBackgroundColor: kSlate,
        appBarTheme: const AppBarTheme(
          backgroundColor: kSlate,
          elevation: 0,
          scrolledUnderElevation: 0,
          centerTitle: false,
        ),
        navigationBarTheme: NavigationBarThemeData(
          backgroundColor: kSlateCard,
          indicatorColor: alpha(kEmerald, 0.25),
          height: 68,
        ),
        sliderTheme: SliderThemeData(
          activeTrackColor: kEmerald,
          thumbColor: kEmerald,
          inactiveTrackColor: kSlateLine,
          overlayColor: alpha(kEmerald, 0.2),
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: kSlateCard,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16),
            borderSide: BorderSide.none,
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16),
            borderSide: const BorderSide(color: kEmerald, width: 1.5),
          ),
        ),
      ),
      home: const SplashPage(),
    );
  }
}

// ============================================================================
// Splash / Loading screen
// ============================================================================

class SplashPage extends StatefulWidget {
  const SplashPage({super.key});

  @override
  State<SplashPage> createState() => _SplashPageState();
}

class _SplashPageState extends State<SplashPage>
    with SingleTickerProviderStateMixin {
  static const String _logo = 'assets/logo_silhouette.png';
  late final AnimationController _c;
  String _version = '';

  Future<void> _loadVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (mounted) {
        setState(
          () => _version = 'v${info.version} (build ${info.buildNumber})',
        );
      }
    } catch (_) {}
  }

  @override
  void initState() {
    super.initState();
    _loadVersion();
    _c = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 5000),
    );
    _c.forward().whenComplete(() async {
      await Future.delayed(const Duration(milliseconds: 350));
      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        PageRouteBuilder(
          transitionDuration: const Duration(milliseconds: 600),
          pageBuilder: (_, __, ___) => const HomePage(),
          transitionsBuilder: (_, anim, __, child) =>
              FadeTransition(opacity: anim, child: child),
        ),
      );
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    precacheImage(const AssetImage(_logo), context);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final logoSize = (size.shortestSide * 0.62).clamp(180.0, 320.0);

    return Scaffold(
      backgroundColor: kSlate,
      body: Stack(
        children: [
          Positioned.fill(
            child: AnimatedBuilder(
              animation: _c,
              builder: (context, _) {
                final t = Curves.easeInOutCubic.transform(_c.value);
                final fadeIn = (_c.value / 0.2).clamp(0.0, 1.0);
                final s1 = (t * 1.25).clamp(0.0, 1.0);
                final s0 = (t * 1.25 - 0.25).clamp(0.0, 1.0);
                final glow = _c.value > 0.8 ? (_c.value - 0.8) / 0.2 : 0.0;

                return Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Opacity(
                        opacity: fadeIn,
                        child: SizedBox(
                          width: logoSize,
                          height: logoSize,
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              Image.asset(
                                _logo,
                                color: alpha(kEmerald, 0.12),
                                colorBlendMode: BlendMode.srcIn,
                              ),
                              ShaderMask(
                                blendMode: BlendMode.dstIn,
                                shaderCallback: (rect) => LinearGradient(
                                  begin: Alignment.bottomCenter,
                                  end: Alignment.topCenter,
                                  stops: [s0, s1],
                                  colors: const [
                                    Colors.white,
                                    Colors.transparent,
                                  ],
                                ).createShader(rect),
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    boxShadow: [
                                      BoxShadow(
                                        color: alpha(kEmerald, 0.35 * glow),
                                        blurRadius: 40,
                                      ),
                                    ],
                                  ),
                                  child: Image.asset(
                                    _logo,
                                    color: kEmerald,
                                    colorBlendMode: BlendMode.srcIn,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 28),
                      Opacity(
                        opacity: ((_c.value - 0.3) / 0.3).clamp(0.0, 1.0),
                        child: Column(
                          children: [
                            const Text(
                              'PANTAS',
                              style: TextStyle(
                                fontSize: 24,
                                fontWeight: FontWeight.w800,
                                letterSpacing: 2.0,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              'Penyiraman Tanaman Otomatis',
                              style: TextStyle(
                                color: alpha(Colors.white, 0.55),
                                fontSize: 13,
                                letterSpacing: 1.2,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 28),
                      SizedBox(
                        width: 120,
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(4),
                          child: LinearProgressIndicator(
                            value: _c.value,
                            minHeight: 4,
                            backgroundColor: alpha(kEmerald, 0.15),
                            color: kEmerald,
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: Text(
                  _version.isEmpty ? '' : 'Versi $_version',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: alpha(Colors.white, 0.4),
                    fontSize: 11,
                    letterSpacing: 0.8,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ============================================================================
// Model jadwal
// ============================================================================

const int kMaxSchedules = 10;

/// Index = tm_wday di ESP32 (0 = Minggu).
const List<String> kDayShort = [
  'Min',
  'Sen',
  'Sel',
  'Rab',
  'Kam',
  'Jum',
  'Sab',
];

/// Urutan tampilan: Senin .. Minggu.
const List<int> kDayOrder = [1, 2, 3, 4, 5, 6, 0];

String describeDays(int mask) {
  final m = mask & 127;
  if (m == 127) return 'Setiap hari';
  if (m == 0) return 'Sekali';
  if (m == 62) return 'Senin–Jumat';
  if (m == 65) return 'Akhir pekan';
  return kDayOrder
      .where((d) => (m & (1 << d)) != 0)
      .map((d) => kDayShort[d])
      .join(', ');
}

class Schedule {
  final int id;
  final bool enabled;
  final int hour;
  final int minute;
  final int days; // bitmask, bit0 = Minggu ... bit6 = Sabtu, 0 = sekali
  final int durasi; // detik
  final String nama;

  const Schedule({
    required this.id,
    required this.enabled,
    required this.hour,
    required this.minute,
    required this.days,
    required this.durasi,
    required this.nama,
  });

  Schedule copyWith({
    int? id,
    bool? enabled,
    int? hour,
    int? minute,
    int? days,
    int? durasi,
    String? nama,
  }) {
    return Schedule(
      id: id ?? this.id,
      enabled: enabled ?? this.enabled,
      hour: hour ?? this.hour,
      minute: minute ?? this.minute,
      days: days ?? this.days,
      durasi: durasi ?? this.durasi,
      nama: nama ?? this.nama,
    );
  }

  String get timeText =>
      '${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}';

  int get sortKey => hour * 60 + minute;

  factory Schedule.fromJson(Map<String, dynamic> j) {
    final jam = (j['jam'] ?? '07:00').toString().split(':');
    final h = int.tryParse(jam.isNotEmpty ? jam[0] : '') ?? 7;
    final m = int.tryParse(jam.length > 1 ? jam[1] : '') ?? 0;
    return Schedule(
      id: (j['id'] as num?)?.toInt() ?? 0,
      enabled: j['on'] == true || j['on'] == 1,
      hour: h.clamp(0, 23).toInt(),
      minute: m.clamp(0, 59).toInt(),
      days: ((j['hari'] as num?)?.toInt() ?? 127) & 127,
      durasi: ((j['durasi'] as num?)?.toInt() ?? 30).clamp(1, 3600).toInt(),
      nama: (j['nama'] ?? '').toString(),
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'on': enabled,
    'jam': timeText,
    'hari': days,
    'durasi': durasi,
    'nama': nama,
  };
}

// ============================================================================
// Controller: MQTT + state bersama untuk semua halaman
// ============================================================================

class PumpController extends ChangeNotifier {
  MqttConfig cfg = MqttConfig.defaults;
  bool ready = false;
  ConnState state = ConnState.disconnected;
  String? errorText;
  void Function(String msg)? onToast;

  // Telemetri
  bool pumpOn = false;
  bool hasData = false;
  String jamEsp = '--:--:--';
  String nextInfo = '-';
  int durasi = 30;
  int? rssi;

  // Durasi siram manual
  int manualDurasi = 30;
  DateTime? _lastManualEdit;

  // Jadwal
  List<Schedule> schedules = [];
  bool scheduleLoaded = false;
  DateTime? _lastScheduleEdit;

  // Countdown
  final ValueNotifier<int> remaining = ValueNotifier<int>(0);
  Timer? _ticker;

  MqttServerClient? _client;
  StreamSubscription<List<MqttReceivedMessage<MqttMessage?>>>? _sub;
  bool _manualDisconnect = false;
  bool _disposed = false;

  bool devMode = false;

  bool get connected => state == ConnState.connected;

  String get tStatus => '${cfg.prefix}/pompa/status';
  String get tKontrol => '${cfg.prefix}/pompa/kontrol';
  String get tDurasi => '${cfg.prefix}/pompa/jadwal/durasi';
  String get tDaftar => '${cfg.prefix}/pompa/jadwal/daftar';
  String get tSet => '${cfg.prefix}/pompa/jadwal/set';

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _toast(String m) => onToast?.call(m);

  Future<void> init() async {
    cfg = await MqttConfig.load();
    final sp = await SharedPreferences.getInstance();
    devMode = sp.getBool('dev_mode') ?? false;
    ready = true;
    _notify();
    await connect();
  }

  Future<void> setDevMode(bool v) async {
    devMode = v;
    _notify();
    final sp = await SharedPreferences.getInstance();
    await sp.setBool('dev_mode', v);
  }

  @override
  void dispose() {
    _disposed = true;
    _ticker?.cancel();
    _sub?.cancel();
    _manualDisconnect = true;
    _client?.autoReconnect = false;
    _client?.disconnect();
    remaining.dispose();
    super.dispose();
  }

  // ------------------------------------------------------------ koneksi ----

  void _setState(ConnState s, {String? error}) {
    state = s;
    errorText = error;
    _notify();
  }

  Future<void> _teardown() async {
    _manualDisconnect = true;
    await _sub?.cancel();
    _sub = null;
    final c = _client;
    _client = null;
    c?.autoReconnect = false;
    c?.disconnect();
  }

  Future<void> connect() async {
    await _teardown();
    _manualDisconnect = false;

    if (!cfg.isConfigured) {
      _setState(
        ConnState.notConfigured,
        error: 'Isi koneksi MQTT di tab Pengaturan',
      );
      return;
    }

    _setState(ConnState.connecting);

    final clientId = 'Flutter_App_${DateTime.now().millisecondsSinceEpoch}';
    final c = MqttServerClient.withPort(cfg.host, clientId, cfg.port);
    c.secure = true;
    c.securityContext = SecurityContext.defaultContext;
    c.keepAlivePeriod = 30;
    c.connectTimeoutPeriod = 8000;
    c.autoReconnect = true;
    c.resubscribeOnAutoReconnect = true;
    c.logging(on: false);
    c.setProtocolV311();

    c.onAutoReconnect = () => _setState(ConnState.reconnecting);
    c.onAutoReconnected = () {
      _setState(ConnState.connected);
      _subscribe();
    };
    c.onDisconnected = () {
      if (_manualDisconnect) return;
      if (state == ConnState.reconnecting || state == ConnState.authError) {
        return;
      }
      _setState(ConnState.disconnected);
    };

    c.connectionMessage = MqttConnectMessage()
        .withClientIdentifier(clientId)
        .authenticateAs(cfg.username, cfg.password)
        .startClean();

    _client = c;

    try {
      await c.connect();
    } on NoConnectionException catch (e) {
      _handleConnectFail(c, e.toString());
      return;
    } on SocketException catch (e) {
      _handleConnectFail(c, e.message);
      return;
    } on HandshakeException catch (e) {
      _handleConnectFail(c, 'TLS gagal: ${e.message}');
      return;
    } catch (e) {
      _handleConnectFail(c, e.toString());
      return;
    }

    if (c.connectionStatus?.state == MqttConnectionState.connected) {
      _setState(ConnState.connected);
      _subscribe();
    } else {
      _handleConnectFail(c, c.connectionStatus?.returnCode?.toString() ?? '');
    }
  }

  void _handleConnectFail(MqttServerClient c, String msg) {
    final rc = c.connectionStatus?.returnCode;
    final isAuth =
        rc == MqttConnectReturnCode.badUsernameOrPassword ||
        rc == MqttConnectReturnCode.notAuthorized ||
        msg.contains('badUsernameOrPassword') ||
        msg.contains('notAuthorized');
    c.autoReconnect = false;
    c.disconnect();
    _setState(
      isAuth ? ConnState.authError : ConnState.disconnected,
      error: isAuth ? 'Username / password ditolak broker' : msg,
    );
  }

  void _subscribe() {
    final c = _client;
    if (c == null) return;
    c.subscribe(tStatus, MqttQos.atLeastOnce);
    c.subscribe(tDaftar, MqttQos.atLeastOnce);
    _sub?.cancel();
    _sub = c.updates?.listen(_onMessage);
  }

  void _onMessage(List<MqttReceivedMessage<MqttMessage?>> events) {
    for (final e in events) {
      final msg = e.payload as MqttPublishMessage;
      final text = MqttPublishPayload.bytesToStringAsString(
        msg.payload.message,
      );
      if (e.topic == tStatus) {
        _parseStatus(text);
      } else if (e.topic == tDaftar) {
        _parseDaftar(text);
      }
    }
  }

  // ------------------------------------------------------------- parsing ----

  void _parseStatus(String text) {
    try {
      final m = jsonDecode(text) as Map<String, dynamic>;
      final on = (m['pompa'] ?? 'OFF').toString().toUpperCase() == 'ON';
      final dur = (m['durasi'] as num?)?.toInt() ?? durasi;
      final sisa = (m['sisa'] as num?)?.toInt();

      final wasOn = pumpOn;
      pumpOn = on;
      hasData = true;
      jamEsp = (m['jam_esp'] ?? '--:--:--').toString();
      nextInfo = (m['alarm'] ?? '-').toString();
      durasi = dur;
      rssi = (m['rssi'] as num?)?.toInt();

      if (!on) {
        final edited =
            _lastManualEdit != null &&
            DateTime.now().difference(_lastManualEdit!) <
                const Duration(seconds: 8);
        if (!edited) manualDurasi = dur;
      }

      if (on) {
        if (!wasOn || _ticker == null) {
          _startCountdown(sisa ?? dur);
        } else if (sisa != null) {
          remaining.value = sisa;
        }
      } else if (wasOn || _ticker != null) {
        _stopCountdown();
      }
      _notify();
    } catch (_) {}
  }

  void _parseDaftar(String text) {
    if (_lastScheduleEdit != null &&
        DateTime.now().difference(_lastScheduleEdit!) <
            const Duration(seconds: 3)) {
      return;
    }
    try {
      final m = jsonDecode(text) as Map<String, dynamic>;
      final list = (m['jadwal'] as List? ?? [])
          .map((e) => Schedule.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      schedules = list;
      scheduleLoaded = true;
      _notify();
    } catch (_) {}
  }

  void _startCountdown(int seconds) {
    _ticker?.cancel();
    remaining.value = seconds;
    _ticker = Timer.periodic(const Duration(seconds: 1), (t) {
      if (remaining.value > 0) remaining.value = remaining.value - 1;
    });
  }

  void _stopCountdown() {
    _ticker?.cancel();
    _ticker = null;
    remaining.value = 0;
  }

  // -------------------------------------------------------------- aksi ----

  bool _publish(String topic, String payload) {
    final c = _client;
    if (c == null ||
        c.connectionStatus?.state != MqttConnectionState.connected) {
      _toast('Tidak terhubung ke broker');
      return false;
    }
    final b = MqttClientPayloadBuilder()..addString(payload);
    c.publishMessage(topic, MqttQos.atLeastOnce, b.payload!, retain: false);
    return true;
  }

  void pump(bool on) => _publish(tKontrol, on ? 'ON' : 'OFF');

  void setManualDurasi(int sec) {
    if (_publish(tDurasi, sec.toString())) {
      manualDurasi = sec;
      _lastManualEdit = DateTime.now();
      _notify();
    }
  }

  bool _commitSchedules(List<Schedule> next) {
    final payload = jsonEncode({
      'jadwal': next.map((e) => e.toJson()).toList(),
    });
    if (!_publish(tSet, payload)) return false;
    schedules = next;
    scheduleLoaded = true;
    _lastScheduleEdit = DateTime.now();
    _notify();
    return true;
  }

  bool upsertSchedule(Schedule s) {
    final list = [...schedules];
    final i = list.indexWhere((e) => e.id == s.id && s.id != 0);
    if (i >= 0) {
      list[i] = s;
    } else {
      final nid = s.id != 0
          ? s.id
          : list.fold<int>(0, (a, e) => e.id > a ? e.id : a) + 1;
      list.add(s.copyWith(id: nid));
    }
    return _commitSchedules(list);
  }

  bool deleteSchedule(int id) =>
      _commitSchedules(schedules.where((e) => e.id != id).toList());

  bool toggleSchedule(int id, bool value) => _commitSchedules(
    schedules.map((e) => e.id == id ? e.copyWith(enabled: value) : e).toList(),
  );

  Future<void> saveConfig(MqttConfig c) async {
    await c.save();
    cfg = c;
    hasData = false;
    pumpOn = false;
    scheduleLoaded = false;
    schedules = [];
    _stopCountdown();
    _notify();
    await connect();
  }
}

// ============================================================================
// Home (shell dengan menu di bawah)
// ============================================================================

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final PumpController ctrl = PumpController();
  int _tab = 0;

  static const _titles = [
    'PANTAS',
    'Jadwal Penyiraman',
    'Pengaturan',
    'Developer',
  ];

  @override
  void initState() {
    super.initState();
    ctrl.onToast = _toast;
    ctrl.init();
  }

  @override
  void dispose() {
    ctrl.onToast = null;
    ctrl.dispose();
    super.dispose();
  }

  void _toast(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(m)));
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: ctrl,
      builder: (context, _) {
        if (!ctrl.ready) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator(color: kEmerald)),
          );
        }
        final tabCount = ctrl.devMode ? 4 : 3;
        final tab = _tab >= tabCount ? 0 : _tab;
        return Scaffold(
          appBar: AppBar(
            title: Row(
              children: [
                if (tab == 0) ...[
                  const Icon(Icons.eco_rounded, color: kEmerald),
                  const SizedBox(width: 10),
                ],
                Text(
                  _titles[tab],
                  style: Theme.of(
                    context,
                  ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
                ),
              ],
            ),
          ),
          body: SafeArea(
            top: false,
            child: IndexedStack(
              index: tab,
              children: [
                DashboardTab(ctrl: ctrl),
                ScheduleTab(ctrl: ctrl),
                SettingsTab(ctrl: ctrl),
                if (ctrl.devMode) DeveloperTab(ctrl: ctrl, active: tab == 3),
              ],
            ),
          ),
          floatingActionButton: tab == 1
              ? FloatingActionButton(
                  backgroundColor: kEmerald,
                  foregroundColor: kSlate,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(20),
                  ),
                  onPressed: () => openScheduleEditor(context, ctrl, null),
                  child: const Icon(Icons.add_rounded, size: 30),
                )
              : null,
          bottomNavigationBar: NavigationBar(
            selectedIndex: tab,
            onDestinationSelected: (i) => setState(() => _tab = i),
            destinations: [
              NavigationDestination(
                icon: Icon(Icons.home_outlined),
                selectedIcon: Icon(Icons.home_rounded, color: kEmerald),
                label: 'Utama',
              ),
              NavigationDestination(
                icon: Icon(Icons.alarm_outlined),
                selectedIcon: Icon(Icons.alarm_rounded, color: kEmerald),
                label: 'Jadwal',
              ),
              NavigationDestination(
                icon: Icon(Icons.settings_outlined),
                selectedIcon: Icon(Icons.settings_rounded, color: kEmerald),
                label: 'Pengaturan',
              ),
              if (ctrl.devMode)
                const NavigationDestination(
                  icon: Icon(Icons.developer_mode_outlined),
                  selectedIcon: Icon(
                    Icons.developer_mode_rounded,
                    color: kEmerald,
                  ),
                  label: 'Developer',
                ),
            ],
          ),
        );
      },
    );
  }
}

void openScheduleEditor(
  BuildContext context,
  PumpController ctrl,
  Schedule? existing,
) {
  if (existing == null && ctrl.schedules.length >= kMaxSchedules) {
    ctrl.onToast?.call('Maksimal $kMaxSchedules jadwal');
    return;
  }
  Navigator.of(context).push(
    MaterialPageRoute(
      builder: (_) => EditSchedulePage(ctrl: ctrl, existing: existing),
    ),
  );
}

// ============================================================================
// Banner koneksi
// ============================================================================

class ConnectionBanner extends StatelessWidget {
  final PumpController ctrl;
  const ConnectionBanner({super.key, required this.ctrl});

  @override
  Widget build(BuildContext context) {
    late Color color;
    late IconData icon;
    late String label;
    switch (ctrl.state) {
      case ConnState.connected:
        color = kEmerald;
        icon = Icons.cloud_done_rounded;
        label = 'Connected';
        break;
      case ConnState.connecting:
        color = Colors.amber;
        icon = Icons.cloud_sync_rounded;
        label = 'Connecting...';
        break;
      case ConnState.reconnecting:
        color = Colors.orange;
        icon = Icons.sync_rounded;
        label = 'Reconnecting...';
        break;
      case ConnState.authError:
        color = Colors.redAccent;
        icon = Icons.lock_outline_rounded;
        label = 'Auth Error';
        break;
      case ConnState.notConfigured:
        color = Colors.amber;
        icon = Icons.settings_suggest_rounded;
        label = 'Belum dikonfigurasi';
        break;
      case ConnState.disconnected:
        color = Colors.redAccent;
        icon = Icons.cloud_off_rounded;
        label = 'Disconnected';
        break;
    }
    final showReconnect =
        ctrl.state == ConnState.disconnected ||
        ctrl.state == ConnState.authError;
    final showError =
        ctrl.errorText != null &&
        (showReconnect || ctrl.state == ConnState.notConfigured);
    final busy =
        ctrl.state == ConnState.connecting ||
        ctrl.state == ConnState.reconnecting;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: alpha(color, 0.12),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: alpha(color, 0.4)),
      ),
      child: Row(
        children: [
          if (busy)
            SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(strokeWidth: 2.5, color: color),
            )
          else
            Icon(icon, color: color),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'MQTT · $label',
                  style: TextStyle(
                    color: color,
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                  ),
                ),
                Text(
                  showError
                      ? ctrl.errorText!
                      : (ctrl.cfg.host.isEmpty
                            ? '-'
                            : '${ctrl.cfg.host}:${ctrl.cfg.port}'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: alpha(Colors.white, 0.55),
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          if (showReconnect)
            FilledButton.tonalIcon(
              onPressed: ctrl.connect,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('Reconnect'),
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
              ),
            ),
        ],
      ),
    );
  }
}

// ============================================================================
// Tab 1: Utama
// ============================================================================

class DashboardTab extends StatefulWidget {
  final PumpController ctrl;
  const DashboardTab({super.key, required this.ctrl});

  @override
  State<DashboardTab> createState() => _DashboardTabState();
}

class _DashboardTabState extends State<DashboardTab>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse;
  double? _dragDur;

  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1300),
    );
    _syncPulse();
  }

  @override
  void didUpdateWidget(covariant DashboardTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncPulse();
  }

  void _syncPulse() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final on = widget.ctrl.pumpOn;
      if (on && !_pulse.isAnimating) {
        _pulse.repeat(reverse: true);
      } else if (!on && _pulse.isAnimating) {
        _pulse.stop();
        _pulse.value = 0;
      }
    });
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.ctrl;
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
          child: Column(
            children: [
              ConnectionBanner(ctrl: c),
              const SizedBox(height: 14),
              _telemetry(c),
              const SizedBox(height: 14),
              _pumpCard(c),
              const SizedBox(height: 14),
              _durasiCard(c),
            ],
          ),
        ),
      ),
    );
  }

  Widget _vDivider() => Container(
    width: 1,
    height: 48,
    margin: const EdgeInsets.symmetric(horizontal: 6),
    color: kSlateLine,
  );

  Widget _telemetry(PumpController c) {
    final next = (c.nextInfo.isEmpty || c.nextInfo == '-')
        ? 'Tidak ada'
        : c.nextInfo;
    return _GlassCard(
      child: Row(
        children: [
          Expanded(
            child: _TeleItem(
              icon: Icons.access_time_rounded,
              label: 'Jam ESP32',
              value: c.hasData ? c.jamEsp : '--',
            ),
          ),
          _vDivider(),
          Expanded(
            child: _TeleItem(
              icon: Icons.alarm_rounded,
              label: 'Jadwal berikutnya',
              value: c.hasData ? next : '--',
            ),
          ),
          _vDivider(),
          Expanded(
            child: Column(
              children: [
                _SignalBars(rssi: c.hasData ? c.rssi : null),
                const SizedBox(height: 6),
                Text(
                  c.hasData && c.rssi != null ? '${c.rssi} dBm' : '--',
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                  ),
                ),
                Text(
                  'WiFi',
                  style: TextStyle(
                    color: alpha(Colors.white, 0.55),
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _pumpCard(PumpController c) {
    final on = c.pumpOn;
    final color = on ? kEmerald : const Color(0xFF64748B);

    return AnimatedBuilder(
      animation: Listenable.merge([_pulse, c.remaining]),
      builder: (context, _) {
        final rem = c.remaining.value;
        final total = c.durasi <= 0 ? 1 : c.durasi;
        final progress = on ? (rem / total).clamp(0.0, 1.0).toDouble() : 0.0;
        final p = on ? _pulse.value : 0.0;

        return Container(
          padding: const EdgeInsets.all(22),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [alpha(color, on ? 0.22 : 0.08), kSlateCard],
            ),
            border: Border.all(color: alpha(color, on ? 0.6 : 0.25)),
          ),
          child: Column(
            children: [
              Text(
                on ? 'POMPA MENYALA' : 'POMPA MATI',
                style: TextStyle(
                  color: color,
                  letterSpacing: 2,
                  fontWeight: FontWeight.w800,
                  fontSize: 13,
                ),
              ),
              const SizedBox(height: 18),
              SizedBox(
                width: 190,
                height: 190,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Container(
                      width: 150 + 36 * p,
                      height: 150 + 36 * p,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: alpha(color, on ? 0.16 * (1 - p) + 0.04 : 0.05),
                      ),
                    ),
                    SizedBox(
                      width: 164,
                      height: 164,
                      child: CircularProgressIndicator(
                        value: on ? progress : 0,
                        strokeWidth: 6,
                        backgroundColor: alpha(color, 0.18),
                        color: color,
                        strokeCap: StrokeCap.round,
                      ),
                    ),
                    Container(
                      width: 126,
                      height: 126,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: kSlate,
                        boxShadow: on
                            ? [
                                BoxShadow(
                                  color: alpha(color, 0.45),
                                  blurRadius: 24 + 12 * p,
                                  spreadRadius: 2,
                                ),
                              ]
                            : null,
                      ),
                      child: Icon(
                        on
                            ? Icons.water_drop_rounded
                            : Icons.water_drop_outlined,
                        size: 58,
                        color: color,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 250),
                child: on
                    ? Column(
                        key: const ValueKey('cd'),
                        children: [
                          Text(
                            fmtDuration(rem),
                            style: const TextStyle(
                              fontSize: 34,
                              fontWeight: FontWeight.w800,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                          Text(
                            'sisa waktu sebelum auto-stop',
                            style: TextStyle(
                              color: alpha(Colors.white, 0.55),
                              fontSize: 12,
                            ),
                          ),
                        ],
                      )
                    : Text(
                        c.hasData
                            ? 'Siram manual: ${fmtDuration(c.manualDurasi)}'
                            : 'Menunggu data dari ESP32...',
                        key: const ValueKey('idle'),
                        style: TextStyle(color: alpha(Colors.white, 0.6)),
                      ),
              ),
              const SizedBox(height: 20),
              Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: 54,
                      child: FilledButton.icon(
                        onPressed: on ? null : () => c.pump(true),
                        icon: const Icon(Icons.play_arrow_rounded),
                        label: const Text('SIRAM SEKARANG'),
                        style: FilledButton.styleFrom(
                          backgroundColor: kEmerald,
                          foregroundColor: kSlate,
                          textStyle: const TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 13,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: SizedBox(
                      height: 54,
                      child: FilledButton.icon(
                        onPressed: on ? () => c.pump(false) : null,
                        icon: const Icon(Icons.stop_rounded),
                        label: const Text('MATIKAN POMPA'),
                        style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xFFEF4444),
                          foregroundColor: Colors.white,
                          textStyle: const TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 13,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _durasiCard(PumpController c) {
    final shown = (_dragDur ?? c.manualDurasi.toDouble())
        .clamp(5.0, 600.0)
        .toDouble();
    const presets = [15, 30, 60, 120];
    return _GlassCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.timer_outlined, color: kEmerald, size: 20),
              const SizedBox(width: 8),
              const Text(
                'Durasi Siram Manual',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
              ),
              const Spacer(),
              Text(
                fmtDuration(shown.round()),
                style: const TextStyle(
                  color: kEmerald,
                  fontWeight: FontWeight.w800,
                  fontSize: 16,
                ),
              ),
            ],
          ),
          Slider(
            value: shown,
            min: 5,
            max: 600,
            divisions: 119,
            label: '${shown.round()}d',
            onChanged: (v) => setState(() => _dragDur = v),
            onChangeEnd: (v) {
              setState(() => _dragDur = null);
              c.setManualDurasi(v.round());
            },
          ),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final p in presets)
                ChoiceChip(
                  label: Text('${p}d'),
                  selected: c.manualDurasi == p,
                  onSelected: (_) => c.setManualDurasi(p),
                  selectedColor: alpha(kEmerald, 0.3),
                  side: BorderSide(
                    color: c.manualDurasi == p ? kEmerald : kSlateLine,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

// ============================================================================
// Tab 2: Jadwal (daftar ala alarm HP)
// ============================================================================

class ScheduleTab extends StatelessWidget {
  final PumpController ctrl;
  const ScheduleTab({super.key, required this.ctrl});

  Future<bool> _confirmDelete(BuildContext context, Schedule s) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: kSlateCard,
        title: const Text('Hapus jadwal?'),
        content: Text(
          'Jadwal ${s.timeText} (${describeDays(s.days)}) akan dihapus.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Batal'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFEF4444),
              foregroundColor: Colors.white,
            ),
            child: const Text('Hapus'),
          ),
        ],
      ),
    );
    if (ok != true) return false;
    if (!ctrl.connected) {
      ctrl.onToast?.call('Tidak terhubung ke broker');
      return false;
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final list = [...ctrl.schedules]
      ..sort((a, b) => a.sortKey.compareTo(b.sortKey));

    Widget body;
    if (!ctrl.scheduleLoaded && list.isEmpty) {
      body = _empty(
        Icons.hourglass_top_rounded,
        ctrl.connected
            ? 'Menunggu daftar jadwal dari ESP32...'
            : 'Belum terhubung ke broker',
        ctrl.connected
            ? 'Jika tidak muncul, ketuk + untuk membuat jadwal pertama.'
            : 'Hubungkan dulu agar jadwal bisa dimuat.',
      );
    } else if (list.isEmpty) {
      body = _empty(
        Icons.alarm_add_rounded,
        'Belum ada jadwal',
        'Ketuk tombol + untuk menambah jadwal penyiraman.',
      );
    } else {
      body = ListView.separated(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 100),
        itemCount: list.length,
        separatorBuilder: (_, __) => const SizedBox(height: 12),
        itemBuilder: (context, i) => _item(context, list[i]),
      );
    }

    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: body,
      ),
    );
  }

  Widget _empty(IconData icon, String title, String sub) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 56, color: alpha(kEmerald, 0.6)),
            const SizedBox(height: 14),
            Text(
              title,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 6),
            Text(
              sub,
              textAlign: TextAlign.center,
              style: TextStyle(color: alpha(Colors.white, 0.55)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _item(BuildContext context, Schedule s) {
    final dim = !s.enabled;
    final timeColor = dim ? alpha(Colors.white, 0.4) : Colors.white;
    final subColor = dim
        ? alpha(Colors.white, 0.35)
        : alpha(Colors.white, 0.65);

    return Dismissible(
      key: ValueKey('sch_${s.id}'),
      direction: DismissDirection.endToStart,
      confirmDismiss: (_) => _confirmDelete(context, s),
      onDismissed: (_) => ctrl.deleteSchedule(s.id),
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 24),
        decoration: BoxDecoration(
          color: alpha(const Color(0xFFEF4444), 0.8),
          borderRadius: BorderRadius.circular(20),
        ),
        child: const Icon(Icons.delete_rounded, color: Colors.white),
      ),
      child: Material(
        color: kSlateCard,
        borderRadius: BorderRadius.circular(20),
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: () => openScheduleEditor(context, ctrl, s),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 14, 14),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (s.nama.isNotEmpty)
                        Text(
                          s.nama,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: dim ? alpha(kEmerald, 0.4) : kEmerald,
                            fontWeight: FontWeight.w700,
                            fontSize: 13,
                          ),
                        ),
                      Text(
                        s.timeText,
                        style: TextStyle(
                          fontSize: 46,
                          height: 1.1,
                          fontWeight: FontWeight.w300,
                          color: timeColor,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      Text(
                        '${describeDays(s.days)} · ${fmtDuration(s.durasi)}',
                        style: TextStyle(color: subColor, fontSize: 14),
                      ),
                    ],
                  ),
                ),
                Switch(
                  value: s.enabled,
                  onChanged: (v) => ctrl.toggleSchedule(s.id, v),
                  activeColor: kSlate,
                  activeTrackColor: kEmerald,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ============================================================================
// Halaman edit jadwal (ala "Edit alarm")
// ============================================================================

class EditSchedulePage extends StatefulWidget {
  final PumpController ctrl;
  final Schedule? existing;
  const EditSchedulePage({super.key, required this.ctrl, this.existing});

  @override
  State<EditSchedulePage> createState() => _EditSchedulePageState();
}

class _EditSchedulePageState extends State<EditSchedulePage> {
  late int _hour;
  late int _minute;
  late int _days;
  late int _durasi;
  late String _nama;
  late final FixedExtentScrollController _hc;
  late final FixedExtentScrollController _mc;

  static const double _itemExtent = 56;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    final now = TimeOfDay.now();
    _hour = e?.hour ?? now.hour;
    _minute = e?.minute ?? now.minute;
    _days = e?.days ?? 127;
    _durasi = e?.durasi ?? 30;
    _nama = e?.nama ?? '';
    _hc = FixedExtentScrollController(initialItem: _hour + 24 * 200);
    _mc = FixedExtentScrollController(initialItem: _minute + 60 * 200);
  }

  @override
  void dispose() {
    _hc.dispose();
    _mc.dispose();
    super.dispose();
  }

  void _save() {
    final s = Schedule(
      id: widget.existing?.id ?? 0,
      enabled: true,
      hour: _hour,
      minute: _minute,
      days: _days,
      durasi: _durasi,
      nama: _nama,
    );
    if (widget.ctrl.upsertSchedule(s)) Navigator.of(context).pop();
  }

  Future<void> _delete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: kSlateCard,
        title: const Text('Hapus jadwal?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Batal'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFEF4444),
              foregroundColor: Colors.white,
            ),
            child: const Text('Hapus'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    if (widget.ctrl.deleteSchedule(widget.existing!.id)) {
      Navigator.of(context).pop();
    }
  }

  Widget _wheel({
    required FixedExtentScrollController controller,
    required int count,
    required int selected,
    required ValueChanged<int> onChanged,
  }) {
    return ListWheelScrollView.useDelegate(
      controller: controller,
      itemExtent: _itemExtent,
      physics: const FixedExtentScrollPhysics(),
      perspective: 0.002,
      onSelectedItemChanged: (i) {
        HapticFeedback.selectionClick();
        onChanged(i % count);
      },
      childDelegate: ListWheelChildLoopingListDelegate(
        children: List.generate(count, (i) {
          final sel = i == selected;
          return Center(
            child: Text(
              i.toString().padLeft(2, '0'),
              style: TextStyle(
                fontSize: sel ? 40 : 26,
                fontWeight: sel ? FontWeight.w600 : FontWeight.w400,
                color: sel ? kEmerald : alpha(Colors.white, 0.7),
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          );
        }),
      ),
    );
  }

  Widget _row(String title, String value, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: kSlateLine, width: 0.6)),
        ),
        child: Row(
          children: [
            Expanded(child: Text(title, style: const TextStyle(fontSize: 17))),
            Flexible(
              child: Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: alpha(Colors.white, 0.6), fontSize: 15),
              ),
            ),
            const SizedBox(width: 6),
            Icon(Icons.chevron_right_rounded, color: alpha(Colors.white, 0.4)),
          ],
        ),
      ),
    );
  }

  Future<void> _pickRepeat() {
    const presets = <(String, int)>[
      ('Sekali', 0),
      ('Setiap hari', 127),
      ('Senin–Jumat', 62),
      ('Akhir pekan', 65),
    ];
    return showModalBottomSheet<void>(
      context: context,
      backgroundColor: kSlateCard,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) {
          void apply(int m) {
            setS(() {});
            setState(() => _days = m & 127);
          }

          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Ulangi',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      for (final p in presets)
                        ChoiceChip(
                          label: Text(p.$1),
                          selected: _days == p.$2,
                          onSelected: (_) => apply(p.$2),
                          selectedColor: alpha(kEmerald, 0.3),
                          side: BorderSide(
                            color: _days == p.$2 ? kEmerald : kSlateLine,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      for (final d in kDayOrder)
                        GestureDetector(
                          onTap: () => apply(_days ^ (1 << d)),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 150),
                            width: 40,
                            height: 40,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: (_days & (1 << d)) != 0
                                  ? kEmerald
                                  : kSlate,
                              border: Border.all(
                                color: (_days & (1 << d)) != 0
                                    ? kEmerald
                                    : kSlateLine,
                              ),
                            ),
                            child: Text(
                              kDayShort[d],
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 11,
                                color: (_days & (1 << d)) != 0
                                    ? kSlate
                                    : Colors.white,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    describeDays(_days),
                    style: TextStyle(color: alpha(Colors.white, 0.55)),
                  ),
                  const SizedBox(height: 14),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: () => Navigator.pop(ctx),
                      style: FilledButton.styleFrom(
                        backgroundColor: kEmerald,
                        foregroundColor: kSlate,
                      ),
                      child: const Text('Selesai'),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _pickName() async {
    final tc = TextEditingController(text: _nama);
    final r = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: kSlateCard,
        title: const Text('Nama jadwal'),
        content: TextField(
          controller: tc,
          autofocus: true,
          maxLength: 20,
          decoration: const InputDecoration(hintText: 'mis. Siram pagi'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Batal'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, tc.text.trim()),
            child: const Text('Simpan'),
          ),
        ],
      ),
    );
    if (r != null) setState(() => _nama = r);
  }

  Future<void> _pickDurasi() {
    const presets = [15, 30, 60, 120, 300];
    return showModalBottomSheet<void>(
      context: context,
      backgroundColor: kSlateCard,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) {
          void apply(int v) {
            setS(() {});
            setState(() => _durasi = v);
          }

          final sv = _durasi.clamp(5, 600).toDouble();
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Text(
                        'Durasi Penyiraman',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const Spacer(),
                      Text(
                        fmtDuration(_durasi),
                        style: const TextStyle(
                          color: kEmerald,
                          fontWeight: FontWeight.w800,
                          fontSize: 18,
                        ),
                      ),
                    ],
                  ),
                  Slider(
                    value: sv,
                    min: 5,
                    max: 600,
                    divisions: 119,
                    label: '${sv.round()}d',
                    onChanged: (v) => apply(v.round()),
                  ),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      for (final p in presets)
                        ChoiceChip(
                          label: Text(fmtDuration(p)),
                          selected: _durasi == p,
                          onSelected: (_) => apply(p),
                          selectedColor: alpha(kEmerald, 0.3),
                          side: BorderSide(
                            color: _durasi == p ? kEmerald : kSlateLine,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: () => Navigator.pop(ctx),
                      style: FilledButton.styleFrom(
                        backgroundColor: kEmerald,
                        foregroundColor: kSlate,
                      ),
                      child: const Text('Selesai'),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isNew = widget.existing == null;
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.close_rounded),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Text(isNew ? 'Jadwal baru' : 'Edit jadwal'),
        actions: [
          IconButton(
            tooltip: 'Simpan',
            icon: const Icon(Icons.check_rounded, color: kEmerald, size: 28),
            onPressed: _save,
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: ListView(
              children: [
                const SizedBox(height: 12),
                SizedBox(
                  height: _itemExtent * 5,
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: Center(
                          child: Container(
                            height: _itemExtent,
                            margin: const EdgeInsets.symmetric(horizontal: 24),
                            decoration: BoxDecoration(
                              border: Border.symmetric(
                                horizontal: BorderSide(color: kSlateLine),
                              ),
                            ),
                          ),
                        ),
                      ),
                      Row(
                        children: [
                          Expanded(
                            child: _wheel(
                              controller: _hc,
                              count: 24,
                              selected: _hour,
                              onChanged: (v) => setState(() => _hour = v),
                            ),
                          ),
                          Expanded(
                            child: _wheel(
                              controller: _mc,
                              count: 60,
                              selected: _minute,
                              onChanged: (v) => setState(() => _minute = v),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Container(height: 8, color: kSlateCard),
                _row('Ulangi', describeDays(_days), _pickRepeat),
                _row('Durasi penyiraman', fmtDuration(_durasi), _pickDurasi),
                _row(
                  'Nama jadwal',
                  _nama.isEmpty ? 'Tanpa nama' : _nama,
                  _pickName,
                ),
                const SizedBox(height: 40),
                if (!isNew)
                  Center(
                    child: SizedBox(
                      width: 260,
                      height: 54,
                      child: FilledButton(
                        onPressed: _delete,
                        style: FilledButton.styleFrom(
                          backgroundColor: kSlateCard,
                          foregroundColor: const Color(0xFFFB923C),
                          shape: const StadiumBorder(),
                          textStyle: const TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 16,
                          ),
                        ),
                        child: const Text('HAPUS JADWAL'),
                      ),
                    ),
                  ),
                const SizedBox(height: 24),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ============================================================================
// Tab 3: Pengaturan koneksi
// ============================================================================

class SettingsTab extends StatefulWidget {
  final PumpController ctrl;
  const SettingsTab({super.key, required this.ctrl});

  @override
  State<SettingsTab> createState() => _SettingsTabState();
}

class _SettingsTabState extends State<SettingsTab> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _host = TextEditingController(
    text: widget.ctrl.cfg.host,
  );
  late final TextEditingController _port = TextEditingController(
    text: widget.ctrl.cfg.host.isEmpty ? '' : widget.ctrl.cfg.port.toString(),
  );
  late final TextEditingController _user = TextEditingController(
    text: widget.ctrl.cfg.username,
  );
  late final TextEditingController _pass = TextEditingController(
    text: widget.ctrl.cfg.password,
  );
  late final TextEditingController _prefix = TextEditingController(
    text: widget.ctrl.cfg.prefix,
  );
  bool _hide = true;

  int _taps = 0;
  DateTime? _lastTap;
  String _version = '';

  @override
  void initState() {
    super.initState();
    PackageInfo.fromPlatform()
        .then((i) {
          if (mounted) setState(() => _version = 'v${i.version}');
        })
        .catchError((_) {});
  }

  void _onVersionTap() {
    final c = widget.ctrl;
    final now = DateTime.now();
    if (_lastTap == null ||
        now.difference(_lastTap!) > const Duration(seconds: 2)) {
      _taps = 0;
    }
    _lastTap = now;
    _taps++;
    if (c.devMode) {
      if (_taps >= 7) {
        _taps = 0;
        c.onToast?.call('Developer Mode sudah aktif');
      }
      return;
    }
    if (_taps >= 7) {
      _taps = 0;
      c.setDevMode(true);
      c.onToast?.call('Developer Mode Aktif');
    } else if (_taps >= 4) {
      c.onToast?.call('Tinggal ${7 - _taps} ketukan lagi untuk Developer Mode');
    }
  }

  @override
  void dispose() {
    _host.dispose();
    _port.dispose();
    _user.dispose();
    _pass.dispose();
    _prefix.dispose();
    super.dispose();
  }

  String? _required(String? v, String name) =>
      (v == null || v.trim().isEmpty) ? '$name wajib diisi' : null;

  void _reset() {
    setState(() {
      _host.clear();
      _port.clear();
      _user.clear();
      _pass.clear();
      _prefix.clear();
    });
    _formKey.currentState?.reset();
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    FocusScope.of(context).unfocus();
    final host = _host.text
        .trim()
        .replaceFirst(RegExp(r'^(mqtts?|ssl|tls|https?|wss?)://'), '')
        .replaceAll(RegExp(r'/+$'), '');
    final cfg = MqttConfig(
      host: host,
      port: int.parse(_port.text.trim()),
      username: _user.text.trim(),
      password: _pass.text,
      prefix: MqttConfig.cleanPrefix(_prefix.text),
    );
    widget.ctrl.onToast?.call('Tersimpan. Menghubungkan ulang...');
    await widget.ctrl.saveConfig(cfg);
  }

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          child: Form(
            key: _formKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ConnectionBanner(ctrl: widget.ctrl),
                const SizedBox(height: 18),
                const Text(
                  'Koneksi MQTT',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 14),
                TextFormField(
                  controller: _host,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  decoration: const InputDecoration(
                    labelText: 'MQTT Broker Host / URL',
                    hintText: 'contoh: broker.example.com',
                    prefixIcon: Icon(Icons.dns_rounded),
                  ),
                  validator: (v) => _required(v, 'Broker'),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _port,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: const InputDecoration(
                    labelText: 'Port TLS',
                    hintText: 'umumnya 8883',
                    prefixIcon: Icon(Icons.numbers_rounded),
                  ),
                  validator: (v) {
                    final r = _required(v, 'Port');
                    if (r != null) return r;
                    final n = int.tryParse(v!.trim());
                    if (n == null || n < 1 || n > 65535) {
                      return 'Port harus 1 - 65535';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _user,
                  autocorrect: false,
                  decoration: const InputDecoration(
                    labelText: 'Username',
                    prefixIcon: Icon(Icons.person_rounded),
                  ),
                  validator: (v) => _required(v, 'Username'),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _pass,
                  obscureText: _hide,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: InputDecoration(
                    labelText: 'Password',
                    prefixIcon: const Icon(Icons.lock_rounded),
                    suffixIcon: IconButton(
                      icon: Icon(
                        _hide
                            ? Icons.visibility_rounded
                            : Icons.visibility_off_rounded,
                      ),
                      onPressed: () => setState(() => _hide = !_hide),
                    ),
                  ),
                  validator: (v) =>
                      (v == null || v.isEmpty) ? 'Password wajib diisi' : null,
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _prefix,
                  autocorrect: false,
                  decoration: const InputDecoration(
                    labelText: 'Topic Prefix',
                    hintText: 'contoh: nama_kebun',
                    prefixIcon: Icon(Icons.tag_rounded),
                  ),
                  validator: (v) => MqttConfig.cleanPrefix(v ?? '').isEmpty
                      ? 'Topic prefix wajib diisi'
                      : null,
                ),
                const SizedBox(height: 22),
                SizedBox(
                  width: double.infinity,
                  height: 52,
                  child: FilledButton.icon(
                    onPressed: _save,
                    icon: const Icon(Icons.sync_rounded),
                    label: const Text('Simpan & Hubungkan Ulang'),
                    style: FilledButton.styleFrom(
                      backgroundColor: kEmerald,
                      foregroundColor: kSlate,
                      textStyle: const TextStyle(fontWeight: FontWeight.w800),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  height: 48,
                  child: OutlinedButton.icon(
                    onPressed: _reset,
                    icon: const Icon(Icons.restore_rounded),
                    label: const Text('Reset ke Default (Kosongkan)'),
                    style: OutlinedButton.styleFrom(
                      side: const BorderSide(color: kSlateLine),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 28),
                Center(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: _onVersionTap,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 24,
                        vertical: 12,
                      ),
                      child: Column(
                        children: [
                          Text(
                            'PANTAS · Penyiraman Tanaman Otomatis',
                            style: TextStyle(
                              color: alpha(Colors.white, 0.45),
                              fontSize: 12,
                              letterSpacing: 0.6,
                            ),
                          ),
                          if (_version.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Text(
                                'Versi $_version',
                                style: TextStyle(
                                  color: alpha(Colors.white, 0.3),
                                  fontSize: 11,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ============================================================================
// Tab 4: Developer (In-App Developer Mode)
// BLE trigger -> hotspot ESP32 -> HTTP lokal 192.168.4.1
// ============================================================================

const String kDevBase = 'http://192.168.4.1';
const String kBleName = 'ESP32_Siram_BLE';
const String kBleServiceUuid = '4fafc201-1fb5-459e-8fcc-c5c9c331914b';
const String kBleCharUuid = 'beb5483e-36e1-4688-b7f5-ea07361b26a8';
const String kDevApSsid = 'ESP32_Dev_Mode';

class _DevErr implements Exception {
  final String msg;
  const _DevErr(this.msg);
  @override
  String toString() => msg;
}

String _fmtBytes(int b) {
  if (b < 1024) return '$b B';
  if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(1)} KB';
  return '${(b / 1024 / 1024).toStringAsFixed(2)} MB';
}

/// Formatter: ubah input MAC menjadi huruf besar.
class _UpperCaseFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) => newValue.copyWith(text: newValue.text.toUpperCase());
}

class DeveloperTab extends StatefulWidget {
  final PumpController ctrl;
  final bool active;
  const DeveloperTab({super.key, required this.ctrl, required this.active});

  @override
  State<DeveloperTab> createState() => _DeveloperTabState();
}

class _DeveloperTabState extends State<DeveloperTab> {
  // --- Kartu 1: BLE & koneksi lokal ---
  bool _bleBusy = false;
  bool _bleOk = false;
  String? _bleMsg;
  bool _localChecking = false;
  bool? _localOk;
  String? _localMsg;

  // --- Kartu 2: WiFi ---
  Map<String, dynamic>? _info;
  bool _infoBusy = false;
  bool _wifiBusy = false;
  final _w1s = TextEditingController();
  final _w1p = TextEditingController();
  final _w2s = TextEditingController();
  final _w2p = TextEditingController();
  bool _w1Open = false;
  bool _w2Open = false;
  bool _showPass = false;
  String? _wifiMsg;
  bool _wifiOk = false;

  // --- Kartu 2B: Broker MQTT ESP32 ---
  final _mHost = TextEditingController();
  final _mPort = TextEditingController(text: '8883');
  final _mUser = TextEditingController();
  final _mPass = TextEditingController();
  final _mPrefix = TextEditingController();
  bool _mShowPass = false;
  bool _mqttBusy = false;
  String? _mqttMsg;
  bool _mqttOk = false;

  // --- Kartu 3: Custom MAC ---
  final _macC = TextEditingController();
  bool _macBusy = false;
  bool _macReading = false;
  String? _macMsg;
  bool _macOk = false;

  // --- Kartu 4: Serial monitor ---
  List<String> _logs = [];
  bool _polling = false;
  bool _resumePolling = false;
  bool _logBusy = false;
  String? _logErr;
  String? _rawLast;
  String? _clearMarker;
  Timer? _pollTimer;
  final ScrollController _logScroll = ScrollController();

  // --- Kartu 5: OTA ---
  PlatformFile? _file;
  bool _uploading = false;
  double _progress = 0;
  String? _otaMsg;
  Color _otaColor = kEmerald;

  @override
  void didUpdateWidget(covariant DeveloperTab old) {
    super.didUpdateWidget(old);
    if (old.active && !widget.active) {
      _resumePolling = _polling;
      _stopPolling();
    } else if (!old.active && widget.active && _resumePolling) {
      _resumePolling = false;
      _startPolling();
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _logScroll.dispose();
    _w1s.dispose();
    _w1p.dispose();
    _w2s.dispose();
    _w2p.dispose();
    _mHost.dispose();
    _mPort.dispose();
    _mUser.dispose();
    _mPass.dispose();
    _mPrefix.dispose();
    _macC.dispose();
    super.dispose();
  }

  void _toast(String m) => widget.ctrl.onToast?.call(m);

  // ------------------------------------------------------------ HTTP util ----

  Future<http.Response> _get(String path, {int sec = 5}) =>
      http.get(Uri.parse('$kDevBase$path')).timeout(Duration(seconds: sec));

  Future<http.Response> _post(
    String path, {
    Object? body,
    Map<String, String>? headers,
    int sec = 8,
  }) => http
      .post(Uri.parse('$kDevBase$path'), headers: headers, body: body)
      .timeout(Duration(seconds: sec));

  String _errText(Object e) {
    if (e is TimeoutException) return 'Timeout: ESP32 tidak merespons';
    if (e is SocketException) return 'Tidak bisa menjangkau 192.168.4.1';
    if (e is http.ClientException) return 'Gagal terhubung: ${e.message}';
    return e.toString();
  }

  static const String _netHint =
      'Pastikan WiFi HP tersambung ke $kDevApSsid. Jika tetap gagal, matikan '
      'data seluler sementara (Android sering memakai data seluler untuk WiFi tanpa internet).';

  // ------------------------------------------------------------------ BLE ----

  Future<void> _bleSend(String cmd) async {
    if (_bleBusy) return;
    setState(() {
      _bleBusy = true;
      _bleOk = false;
      _bleMsg = 'Memeriksa Bluetooth...';
    });

    StreamSubscription<List<ScanResult>>? sub;
    BluetoothDevice? dev;
    try {
      if (!await FlutterBluePlus.isSupported) {
        throw const _DevErr('Perangkat ini tidak mendukung Bluetooth LE');
      }
      var st = await FlutterBluePlus.adapterState
          .where((s) => s != BluetoothAdapterState.unknown)
          .first;
      if (st != BluetoothAdapterState.on) {
        if (Platform.isAndroid) {
          await FlutterBluePlus.turnOn();
        }
        st = await FlutterBluePlus.adapterState
            .where((s) => s == BluetoothAdapterState.on)
            .first
            .timeout(const Duration(seconds: 10));
      }

      if (mounted) setState(() => _bleMsg = 'Mencari $kBleName...');
      final completer = Completer<BluetoothDevice?>();
      final target = Guid(kBleServiceUuid);
      sub = FlutterBluePlus.scanResults.listen((list) {
        for (final r in list) {
          final n = r.advertisementData.advName.isNotEmpty
              ? r.advertisementData.advName
              : r.device.platformName;
          if (n == kBleName ||
              r.advertisementData.serviceUuids.contains(target)) {
            if (!completer.isCompleted) completer.complete(r.device);
          }
        }
      });
      FlutterBluePlus.startScan(
        timeout: const Duration(seconds: 12),
      ).catchError((Object e) {
        if (!completer.isCompleted) completer.completeError(e);
      });
      dev = await completer.future.timeout(
        const Duration(seconds: 13),
        onTimeout: () => null,
      );
      await FlutterBluePlus.stopScan();
      if (dev == null) {
        throw const _DevErr(
          '$kBleName tidak ditemukan. Dekatkan HP ke ESP32 dan pastikan ESP32 menyala.',
        );
      }

      if (mounted) setState(() => _bleMsg = 'Menghubungkan ke ESP32...');
      await dev.connect(timeout: const Duration(seconds: 12));
      final services = await dev.discoverServices();
      BluetoothCharacteristic? ch;
      for (final s in services) {
        if (s.serviceUuid == Guid(kBleServiceUuid)) {
          for (final c in s.characteristics) {
            if (c.characteristicUuid == Guid(kBleCharUuid)) ch = c;
          }
        }
      }
      if (ch == null) {
        throw const _DevErr('Characteristic BLE tidak ditemukan di ESP32');
      }
      final useWithoutResponse =
          !ch.properties.write && ch.properties.writeWithoutResponse;
      await ch.write(utf8.encode(cmd), withoutResponse: useWithoutResponse);
      await Future.delayed(const Duration(milliseconds: 400));

      if (mounted) {
        setState(() {
          _bleOk = true;
          _bleMsg = cmd == 'AP_ON'
              ? 'Perintah AP_ON terkirim.'
              : 'Perintah AP_OFF terkirim. ESP32 kembali ke mode hemat daya.';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _bleOk = false;
          _bleMsg = e is _DevErr ? e.msg : 'Gagal: $e';
        });
      }
    } finally {
      await sub?.cancel();
      try {
        await FlutterBluePlus.stopScan();
      } catch (_) {}
      try {
        await dev?.disconnect();
      } catch (_) {}
      if (mounted) setState(() => _bleBusy = false);
    }
  }

  Future<void> _apOff() async {
    if (_bleBusy) return;
    setState(() {
      _bleBusy = true;
      _bleOk = false;
      _bleMsg = 'Mengirim /ap/off ke ESP32...';
    });
    try {
      final r = await _post('/ap/off', sec: 5);
      if (r.statusCode >= 200 && r.statusCode < 300) {
        if (mounted) {
          setState(() {
            _bleBusy = false;
            _bleOk = true;
            _bleMsg =
                'Hotspot dimatikan via HTTP. ESP32 kembali ke mode hemat daya.';
            _localOk = null;
            _info = null;
          });
        }
        return;
      }
    } catch (_) {}
    if (mounted) setState(() => _bleBusy = false);
    await _bleSend('AP_OFF');
  }

  // ------------------------------------------------------- Info & WiFi ----

  Future<void> _loadInfo({bool fromLocalButton = false}) async {
    if (_infoBusy || _localChecking) return;
    setState(() {
      if (fromLocalButton) {
        _localChecking = true;
        _localMsg = null;
      } else {
        _infoBusy = true;
      }
    });
    try {
      final r = await _get('/info', sec: 5);
      if (r.statusCode != 200) {
        throw _DevErr('ESP32 membalas HTTP ${r.statusCode}');
      }
      final m = jsonDecode(r.body) as Map<String, dynamic>;
      if (!mounted) return;
      setState(() {
        _info = m;
        _localOk = true;
        _localMsg = 'Terhubung ke ESP32 (192.168.4.1)';
        if (_w1s.text.isEmpty && m['w1_ssid'] != null) {
          _w1s.text = m['w1_ssid'].toString();
        }
        if (_w2s.text.isEmpty && m['w2_ssid'] != null) {
          _w2s.text = m['w2_ssid'].toString();
        }
        if (_mHost.text.isEmpty && m['mqtt_host'] != null) {
          _mHost.text = m['mqtt_host'].toString();
        }
        if (m['mqtt_port'] != null) {
          _mPort.text = m['mqtt_port'].toString();
        }
        if (_mUser.text.isEmpty && m['mqtt_user'] != null) {
          _mUser.text = m['mqtt_user'].toString();
        }
        if (_mPrefix.text.isEmpty && m['mqtt_prefix'] != null) {
          _mPrefix.text = m['mqtt_prefix'].toString();
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _localOk = false;
        _localMsg = '${e is _DevErr ? e.msg : _errText(e)}\n$_netHint';
      });
    } finally {
      if (mounted) {
        setState(() {
          _localChecking = false;
          _infoBusy = false;
        });
      }
    }
  }

  Future<void> _saveWifi() async {
    final s1 = _w1s.text.trim();
    final s2 = _w2s.text.trim();
    if (s1.isEmpty && s2.isEmpty) {
      _toast('Isi minimal satu SSID WiFi');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _wifiBusy = true;
      _wifiMsg = null;
    });
    try {
      final body = jsonEncode({
        'w1_ssid': s1,
        'w1_pass': _w1Open ? '' : _w1p.text,
        'w1_open': _w1Open,
        'w2_ssid': s2,
        'w2_pass': _w2Open ? '' : _w2p.text,
        'w2_open': _w2Open,
      });
      final r = await _post(
        '/wifi',
        body: body,
        headers: {'Content-Type': 'application/json'},
        sec: 8,
      );
      if (!mounted) return;
      final ok = r.statusCode >= 200 && r.statusCode < 300;
      setState(() {
        _wifiOk = ok;
        _wifiMsg = ok
            ? 'WiFi tersimpan di ESP32. ESP32 akan mencoba menyambung ke jaringan baru.'
            : 'ESP32 menolak (HTTP ${r.statusCode}) ${r.body}';
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _wifiOk = false;
          _wifiMsg = '${_errText(e)}\n$_netHint';
        });
      }
    } finally {
      if (mounted) setState(() => _wifiBusy = false);
    }
  }

  // ------------------------------------------------------- Broker MQTT ----

  void _copyMqttFromApp() {
    final appCfg = widget.ctrl.cfg;
    if (!appCfg.isConfigured) {
      _toast('Isi dulu koneksi MQTT di tab Pengaturan aplikasi');
      return;
    }
    setState(() {
      _mHost.text = appCfg.host;
      _mPort.text = appCfg.port.toString();
      _mUser.text = appCfg.username;
      _mPass.text = appCfg.password;
      _mPrefix.text = appCfg.prefix;
      _mqttMsg = null;
    });
    _toast('Kredensial dari tab Pengaturan disalin');
  }

  Future<void> _saveMqttToEsp() async {
    final host = _mHost.text
        .trim()
        .replaceFirst(RegExp(r'^(mqtts?|ssl|tls|https?|wss?)://'), '')
        .replaceAll(RegExp(r'/+$'), '');
    final port = int.tryParse(_mPort.text.trim()) ?? 8883;
    final user = _mUser.text.trim();
    final pass = _mPass.text;
    final prefix = MqttConfig.cleanPrefix(_mPrefix.text);

    if (host.isEmpty || prefix.isEmpty) {
      _toast('Broker Host dan Topic Prefix wajib diisi');
      return;
    }
    if (port < 1 || port > 65535) {
      _toast('Port harus antara 1 - 65535');
      return;
    }

    FocusScope.of(context).unfocus();
    setState(() {
      _mqttBusy = true;
      _mqttMsg = null;
    });

    try {
      final body = jsonEncode({
        'mqtt_host': host,
        'mqtt_port': port,
        'mqtt_user': user,
        'mqtt_pass': pass,
        'mqtt_prefix': prefix,
      });
      final r = await _post(
        '/mqtt',
        body: body,
        headers: {'Content-Type': 'application/json'},
        sec: 8,
      );
      if (!mounted) return;
      final ok = r.statusCode >= 200 && r.statusCode < 300;
      setState(() {
        _mqttOk = ok;
        _mqttMsg = ok
            ? 'Konfigurasi MQTT tersimpan di ESP32. ESP32 akan menyambung ke broker baru.'
            : 'ESP32 menolak (HTTP ${r.statusCode}) ${r.body}';
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _mqttOk = false;
          _mqttMsg = '${_errText(e)}\n$_netHint';
        });
      }
    } finally {
      if (mounted) setState(() => _mqttBusy = false);
    }
  }

  // ----------------------------------------------------------- Custom MAC ----

  static final RegExp _nonHex = RegExp(r'[^0-9A-F]');
  static final RegExp _hex12 = RegExp(r'^[0-9A-F]{12}$');

  String? _normalizeMac(String raw) {
    final s = raw.toUpperCase().replaceAll(_nonHex, '');
    if (!_hex12.hasMatch(s)) return null;
    return [for (var i = 0; i < 12; i += 2) s.substring(i, i + 2)].join(':');
  }

  String? _macProblem(String mac) {
    final first = int.parse(mac.substring(0, 2), radix: 16);
    if ((first & 1) == 1) {
      return 'MAC multicast/broadcast tidak boleh dipakai. '
          'Byte pertama harus genap (mis. 02, 0A, 12, 1A ...).';
    }
    if (mac == '00:00:00:00:00:00') {
      return 'MAC 00:00:00:00:00:00 tidak valid.';
    }
    return null;
  }

  void _randomMac() {
    final r = Random.secure();
    final b = List<int>.generate(6, (_) => r.nextInt(256));
    b[0] = (b[0] & 0xFE) | 0x02;
    final mac = b
        .map((e) => e.toRadixString(16).padLeft(2, '0').toUpperCase())
        .join(':');
    setState(() {
      _macC.text = mac;
      _macMsg = null;
    });
  }

  Future<void> _readMac() async {
    if (_macReading || _macBusy) return;
    setState(() {
      _macReading = true;
      _macMsg = null;
    });
    try {
      final r = await _get('/info', sec: 5);
      if (r.statusCode != 200) {
        throw _DevErr('ESP32 membalas HTTP ${r.statusCode}');
      }
      final m = jsonDecode(r.body) as Map<String, dynamic>;
      final mac = _normalizeMac((m['mac'] ?? '').toString());
      if (!mounted) return;
      if (mac == null) {
        setState(() {
          _macOk = false;
          _macMsg = 'ESP32 tidak mengirim MAC yang valid.';
        });
      } else {
        setState(() {
          _info = m;
          _macC.text = mac;
          _macOk = true;
          _macMsg = 'MAC saat ini di ESP32: $mac';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _macOk = false;
          _macMsg = '${e is _DevErr ? e.msg : _errText(e)}\n$_netHint';
        });
      }
    } finally {
      if (mounted) setState(() => _macReading = false);
    }
  }

  Future<void> _applyMac() async {
    if (_macBusy) return;
    final mac = _normalizeMac(_macC.text);
    if (mac == null) {
      setState(() {
        _macOk = false;
        _macMsg =
            'Format MAC salah. Gunakan 12 digit hex, '
            'contoh: 02:AB:CD:12:34:56';
      });
      return;
    }
    final problem = _macProblem(mac);
    if (problem != null) {
      setState(() {
        _macOk = false;
        _macMsg = problem;
      });
      return;
    }
    FocusScope.of(context).unfocus();

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: kSlateCard,
        title: const Text('Ubah MAC address?'),
        content: Text(
          'MAC ESP32 akan diubah menjadi:\n\n$mac\n\n'
          'ESP32 akan restart untuk menerapkan MAC baru. '
          'Jika router memakai MAC filter, daftarkan MAC ini dulu.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Batal'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(
              backgroundColor: kEmerald,
              foregroundColor: kSlate,
            ),
            child: const Text('Terapkan'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    setState(() {
      _macBusy = true;
      _macMsg = null;
    });
    try {
      final r = await _post(
        '/mac',
        body: jsonEncode({'mac': mac}),
        headers: {'Content-Type': 'application/json'},
        sec: 8,
      );
      if (!mounted) return;
      final good = r.statusCode >= 200 && r.statusCode < 300;
      setState(() {
        _macOk = good;
        _macMsg = good
            ? 'MAC $mac dikirim ke ESP32. ESP32 akan restart; tunggu ±15 detik '
                  'lalu cek koneksi lagi.'
            : 'ESP32 menolak (HTTP ${r.statusCode}) ${r.body}';
        if (good) {
          _info = null;
          _localOk = null;
        }
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _macOk = false;
          _macMsg = '${_errText(e)}\n$_netHint';
        });
      }
    } finally {
      if (mounted) setState(() => _macBusy = false);
    }
  }

  Future<void> _resetMac() async {
    if (_macBusy) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: kSlateCard,
        title: const Text('Kembalikan MAC bawaan?'),
        content: const Text(
          'Custom MAC akan dihapus dan ESP32 memakai MAC asli (eFuse) '
          'setelah restart.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Batal'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFFB923C),
              foregroundColor: kSlate,
            ),
            child: const Text('Kembalikan'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    setState(() {
      _macBusy = true;
      _macMsg = null;
    });
    try {
      final r = await _post(
        '/mac',
        body: jsonEncode({'reset': true}),
        headers: {'Content-Type': 'application/json'},
        sec: 8,
      );
      if (!mounted) return;
      final good = r.statusCode >= 200 && r.statusCode < 300;
      setState(() {
        _macOk = good;
        _macMsg = good
            ? 'Custom MAC dihapus. ESP32 akan restart dengan MAC bawaan.'
            : 'ESP32 menolak (HTTP ${r.statusCode}) ${r.body}';
        if (good) {
          _macC.clear();
          _info = null;
          _localOk = null;
        }
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _macOk = false;
          _macMsg = '${_errText(e)}\n$_netHint';
        });
      }
    } finally {
      if (mounted) setState(() => _macBusy = false);
    }
  }

  // ---------------------------------------------------------------- Logs ----

  void _togglePolling() => _polling ? _stopPolling() : _startPolling();

  void _startPolling() {
    setState(() => _polling = true);
    _fetchLogs();
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(
      const Duration(milliseconds: 1500),
      (_) => _fetchLogs(),
    );
  }

  void _stopPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
    if (mounted) setState(() => _polling = false);
  }

  Future<void> _fetchLogs() async {
    if (_logBusy || !mounted) return;
    _logBusy = true;
    try {
      final r = await _get('/logs', sec: 4);
      if (r.statusCode != 200) throw _DevErr('HTTP ${r.statusCode}');
      final m = jsonDecode(r.body) as Map<String, dynamic>;
      final raw = (m['logs'] as List? ?? []).map((e) => e.toString()).toList();
      _rawLast = raw.isNotEmpty ? raw.last : null;
      var lines = raw;
      if (_clearMarker != null) {
        final i = lines.lastIndexOf(_clearMarker!);
        if (i >= 0) lines = lines.sublist(i + 1);
      }
      if (lines.length > 300) lines = lines.sublist(lines.length - 300);
      if (!mounted) return;
      setState(() {
        _logs = lines;
        _logErr = null;
      });
      _scrollLogsToEnd();
    } catch (e) {
      if (mounted) {
        setState(() => _logErr = e is _DevErr ? e.msg : _errText(e));
      }
    } finally {
      _logBusy = false;
    }
  }

  void _scrollLogsToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_logScroll.hasClients) {
        _logScroll.jumpTo(_logScroll.position.maxScrollExtent);
      }
    });
  }

  void _clearLogs() {
    setState(() {
      _clearMarker = _rawLast;
      _logs = [];
    });
  }

  Color _logColor(String l) {
    final u = l.toLowerCase();
    if (u.contains('gagal') || u.contains('error') || u.contains('err')) {
      return const Color(0xFFF87171);
    }
    if (u.contains('[mqtt')) return const Color(0xFF67E8F9);
    if (u.contains('[pompa') || u.contains('[jadwal') || u.contains('[auto')) {
      return const Color(0xFFFBBF24);
    }
    return const Color(0xFF86EFAC);
  }

  // ----------------------------------------------------------------- OTA ----

  Future<void> _pickFile() async {
    try {
      final res = await FilePicker.platform.pickFiles(
        type: FileType.any,
        withData: false,
      );
      if (res == null || res.files.isEmpty) return;
      setState(() {
        _file = res.files.single;
        _otaMsg = null;
        _progress = 0;
      });
    } catch (e) {
      _toast('Gagal memilih file: $e');
    }
  }

  Future<void> _upload() async {
    final f = _file;
    if (f == null || f.path == null) {
      _toast('Pilih file firmware dulu');
      return;
    }
    if (!f.name.toLowerCase().endsWith('.bin')) {
      _toast('File harus berformat .bin');
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: kSlateCard,
        title: const Text('Flash firmware?'),
        content: Text(
          '${f.name} (${_fmtBytes(f.size)}) akan dikirim ke ESP32 dan ESP32 akan restart. '
          'Jangan matikan daya atau putuskan WiFi selama proses berlangsung.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Batal'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(
              backgroundColor: kEmerald,
              foregroundColor: kSlate,
            ),
            child: const Text('Flash'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    setState(() {
      _uploading = true;
      _progress = 0;
      _otaMsg = 'Mengirim firmware...';
      _otaColor = kEmerald;
    });

    final client = http.Client();
    int sent = 0;
    int total = 0;
    try {
      final uri = Uri.parse('$kDevBase/update');
      final mreq = http.MultipartRequest('POST', uri)
        ..files.add(
          await http.MultipartFile.fromPath(
            'update',
            f.path!,
            filename: f.name,
          ),
        );
      total = mreq.contentLength;
      final bodyStream = mreq.finalize();

      final sreq = http.StreamedRequest('POST', uri)
        ..headers.addAll(mreq.headers)
        ..contentLength = total;

      final sendFuture = client.send(sreq);
      sendFuture.ignore();

      final counted = bodyStream.map((chunk) {
        sent += chunk.length;
        final p = total == 0 ? 0.0 : sent / total;
        if (mounted && (p - _progress >= 0.01 || p >= 1)) {
          setState(() => _progress = p);
        }
        return chunk;
      });
      await sreq.sink.addStream(counted);
      await sreq.sink.close();

      if (mounted) {
        setState(() => _otaMsg = 'Menunggu ESP32 menyelesaikan flash...');
      }
      final streamed = await sendFuture.timeout(const Duration(seconds: 90));
      final body = await streamed.stream.bytesToString();
      if (!mounted) return;
      if (streamed.statusCode >= 200 && streamed.statusCode < 300) {
        setState(() {
          _progress = 1;
          _otaColor = kEmerald;
          _otaMsg = 'Berhasil! ESP32 sedang restart. ${body.trim()}';
        });
      } else {
        setState(() {
          _otaColor = const Color(0xFFF87171);
          _otaMsg =
              'ESP32 menolak firmware (HTTP ${streamed.statusCode}) ${body.trim()}';
        });
      }
    } catch (e) {
      if (!mounted) return;
      final allSent = total > 0 && sent >= total;
      final linkLost =
          e is SocketException ||
          e is http.ClientException ||
          e is TimeoutException;
      setState(() {
        if (allSent && linkLost) {
          _progress = 1;
          _otaColor = const Color(0xFFFBBF24);
          _otaMsg =
              'Semua data terkirim, tetapi ESP32 tidak membalas (kemungkinan sedang '
              'restart). Tunggu ±15 detik lalu cek koneksi dan versi firmware.';
        } else {
          _otaColor = const Color(0xFFF87171);
          _otaMsg = 'Upload gagal: ${_errText(e)}\n$_netHint';
        }
      });
    } finally {
      client.close();
      if (mounted) setState(() => _uploading = false);
    }
  }

  // ------------------------------------------------------------------ UI ----

  Widget _title(IconData icon, String text) => Row(
    children: [
      Icon(icon, color: kEmerald, size: 20),
      const SizedBox(width: 8),
      Expanded(
        child: Text(
          text,
          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
        ),
      ),
    ],
  );

  Widget _btn(
    String label,
    IconData icon,
    VoidCallback? onPressed, {
    bool busy = false,
    bool primary = true,
    Color? color,
  }) {
    final child = busy
        ? SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(
              strokeWidth: 2.4,
              color: primary ? kSlate : kEmerald,
            ),
          )
        : Icon(icon, size: 20);
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(14),
    );
    return SizedBox(
      width: double.infinity,
      height: 48,
      child: primary
          ? FilledButton.icon(
              onPressed: busy ? null : onPressed,
              icon: child,
              label: Text(label),
              style: FilledButton.styleFrom(
                backgroundColor: color ?? kEmerald,
                foregroundColor: kSlate,
                textStyle: const TextStyle(fontWeight: FontWeight.w800),
                shape: shape,
              ),
            )
          : OutlinedButton.icon(
              onPressed: busy ? null : onPressed,
              icon: child,
              label: Text(label),
              style: OutlinedButton.styleFrom(
                foregroundColor: color ?? Colors.white,
                side: BorderSide(color: color ?? kSlateLine),
                shape: shape,
              ),
            ),
    );
  }

  Widget _msgBox(String text, Color color, IconData icon) => Container(
    width: double.infinity,
    margin: const EdgeInsets.only(top: 12),
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: alpha(color, 0.12),
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: alpha(color, 0.4)),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, color: color, size: 18),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              color: alpha(Colors.white, 0.85),
              fontSize: 12.5,
              height: 1.35,
            ),
          ),
        ),
      ],
    ),
  );

  Widget _infoRow(String k, String v) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(
      children: [
        SizedBox(
          width: 92,
          child: Text(
            k,
            style: TextStyle(color: alpha(Colors.white, 0.55), fontSize: 12.5),
          ),
        ),
        Expanded(
          child: Text(
            v,
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
          ),
        ),
      ],
    ),
  );

  String _infoVal(String key, {String suffix = ''}) {
    final v = _info?[key];
    if (v == null) return '-';
    if (v is bool) return v ? 'Ya' : 'Tidak';
    final s = v.toString();
    if (s == 'true') return 'Ya';
    if (s == 'false') return 'Tidak';
    return '$s$suffix';
  }

  Widget _bleCard() {
    return _GlassCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _title(
            Icons.bluetooth_searching_rounded,
            'BLE Trigger · Hotspot ESP32',
          ),
          const SizedBox(height: 6),
          Text(
            'Saat normal ESP32 hemat daya (tanpa hotspot) dan hanya mengiklankan BLE '
            '"$kBleName". Kirim sinyal BLE untuk menyalakan hotspot sementara.',
            style: TextStyle(
              color: alpha(Colors.white, 0.6),
              fontSize: 12.5,
              height: 1.35,
            ),
          ),
          const SizedBox(height: 14),
          _btn(
            'Nyalakan Hotspot ESP32 via BLE',
            Icons.bluetooth_rounded,
            () => _bleSend('AP_ON'),
            busy: _bleBusy,
          ),
          if (_bleMsg != null)
            _msgBox(
              _bleMsg!,
              _bleBusy
                  ? Colors.amber
                  : (_bleOk ? kEmerald : const Color(0xFFF87171)),
              _bleBusy
                  ? Icons.hourglass_top_rounded
                  : (_bleOk ? Icons.check_circle_rounded : Icons.error_rounded),
            ),
          if (_bleOk && (_bleMsg ?? '').contains('AP_ON'))
            _msgBox(
              'Hotspot "$kDevApSsid" aktif selama 15 menit. '
              'Sambungkan WiFi HP ke "$kDevApSsid" (sandi: 12345678) '
              'lalu tekan Cek Koneksi Lokal.',
              Colors.lightBlueAccent,
              Icons.wifi_rounded,
            ),
          const SizedBox(height: 12),
          _btn(
            'Cek Koneksi Lokal',
            Icons.lan_rounded,
            () => _loadInfo(fromLocalButton: true),
            busy: _localChecking,
            primary: false,
            color: kEmerald,
          ),
          if (_localMsg != null)
            _msgBox(
              _localMsg!,
              _localOk == true ? kEmerald : const Color(0xFFF87171),
              _localOk == true
                  ? Icons.check_circle_rounded
                  : Icons.wifi_off_rounded,
            ),
          const SizedBox(height: 12),
          _btn(
            'Matikan Hotspot ESP32',
            Icons.wifi_off_rounded,
            _apOff,
            busy: false,
            primary: false,
            color: const Color(0xFFFB923C),
          ),
        ],
      ),
    );
  }

  Widget _wifiField(
    TextEditingController c,
    String label,
    IconData icon, {
    bool obscure = false,
    bool enabled = true,
    Widget? suffix,
  }) {
    return TextField(
      controller: c,
      enabled: enabled,
      obscureText: obscure,
      autocorrect: false,
      enableSuggestions: false,
      decoration: InputDecoration(
        labelText: label,
        prefixIcon: Icon(icon),
        suffixIcon: suffix,
      ),
    );
  }

  Widget _wifiCard() {
    return _GlassCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _title(Icons.wifi_password_rounded, 'WiFi ESP32 (192.168.4.1)'),
          const SizedBox(height: 12),
          _btn(
            'Muat Status & WiFi ESP32',
            Icons.download_rounded,
            () => _loadInfo(),
            busy: _infoBusy,
            primary: false,
            color: kEmerald,
          ),
          if (_info != null) ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: kSlate,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Column(
                children: [
                  _infoRow('SSID', _infoVal('connected_ssid')),
                  _infoRow('IP', _infoVal('ip')),
                  _infoRow('RSSI', _infoVal('rssi', suffix: ' dBm')),
                  _infoRow('Internet', _infoVal('internet')),
                  _infoRow('MQTT', _infoVal('mqtt')),
                  _infoRow('MAC', _infoVal('mac')),
                ],
              ),
            ),
          ],
          const SizedBox(height: 16),
          const Text(
            'WiFi 1 (Utama)',
            style: TextStyle(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          _wifiField(_w1s, 'SSID WiFi 1', Icons.wifi_rounded),
          const SizedBox(height: 8),
          _wifiField(
            _w1p,
            'Password WiFi 1',
            Icons.lock_rounded,
            obscure: !_showPass,
            enabled: !_w1Open,
            suffix: IconButton(
              icon: Icon(
                _showPass
                    ? Icons.visibility_off_rounded
                    : Icons.visibility_rounded,
              ),
              onPressed: () => setState(() => _showPass = !_showPass),
            ),
          ),
          CheckboxListTile(
            value: _w1Open,
            onChanged: (v) => setState(() => _w1Open = v ?? false),
            dense: true,
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            activeColor: kEmerald,
            checkColor: kSlate,
            title: const Text(
              'WiFi terbuka (tanpa password)',
              style: TextStyle(fontSize: 13),
            ),
          ),
          const Divider(color: kSlateLine),
          const Text(
            'WiFi 2 (Cadangan)',
            style: TextStyle(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          _wifiField(_w2s, 'SSID WiFi 2', Icons.wifi_rounded),
          const SizedBox(height: 8),
          _wifiField(
            _w2p,
            'Password WiFi 2',
            Icons.lock_rounded,
            obscure: !_showPass,
            enabled: !_w2Open,
          ),
          CheckboxListTile(
            value: _w2Open,
            onChanged: (v) => setState(() => _w2Open = v ?? false),
            dense: true,
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            activeColor: kEmerald,
            checkColor: kSlate,
            title: const Text(
              'WiFi terbuka (tanpa password)',
              style: TextStyle(fontSize: 13),
            ),
          ),
          const SizedBox(height: 4),
          _btn(
            'Simpan WiFi ke ESP32',
            Icons.save_rounded,
            _saveWifi,
            busy: _wifiBusy,
          ),
          if (_wifiMsg != null)
            _msgBox(
              _wifiMsg!,
              _wifiOk ? kEmerald : const Color(0xFFF87171),
              _wifiOk ? Icons.check_circle_rounded : Icons.error_rounded,
            ),
        ],
      ),
    );
  }

  Widget _mqttCard() {
    return _GlassCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _title(Icons.cloud_sync_rounded, 'Broker MQTT ESP32 (192.168.4.1)'),
          const SizedBox(height: 6),
          Text(
            'Atur server EMQX / broker TLS yang digunakan ESP32 agar bebas '
            'gonta-ganti broker langsung dari HP tanpa kompilasi ulang firmware.',
            style: TextStyle(
              color: alpha(Colors.white, 0.6),
              fontSize: 12.5,
              height: 1.35,
            ),
          ),
          const SizedBox(height: 12),
          _btn(
            'Salin dari Tab Pengaturan Aplikasi',
            Icons.content_copy_rounded,
            _copyMqttFromApp,
            primary: false,
            color: kEmerald,
          ),
          const SizedBox(height: 12),
          _wifiField(_mHost, 'MQTT Broker Host / URL', Icons.dns_rounded),
          const SizedBox(height: 8),
          TextField(
            controller: _mPort,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            decoration: const InputDecoration(
              labelText: 'Port TLS (umumnya 8883)',
              prefixIcon: Icon(Icons.numbers_rounded),
            ),
          ),
          const SizedBox(height: 8),
          _wifiField(_mUser, 'Username MQTT', Icons.person_rounded),
          const SizedBox(height: 8),
          _wifiField(
            _mPass,
            'Password MQTT',
            Icons.lock_rounded,
            obscure: !_mShowPass,
            suffix: IconButton(
              icon: Icon(
                _mShowPass
                    ? Icons.visibility_off_rounded
                    : Icons.visibility_rounded,
              ),
              onPressed: () => setState(() => _mShowPass = !_mShowPass),
            ),
          ),
          const SizedBox(height: 8),
          _wifiField(
            _mPrefix,
            'Topic Prefix (mis. kebun_1)',
            Icons.tag_rounded,
          ),
          const SizedBox(height: 12),
          _btn(
            'Simpan Broker MQTT ke ESP32',
            Icons.save_rounded,
            _saveMqttToEsp,
            busy: _mqttBusy,
          ),
          if (_mqttMsg != null)
            _msgBox(
              _mqttMsg!,
              _mqttOk ? kEmerald : const Color(0xFFF87171),
              _mqttOk ? Icons.check_circle_rounded : Icons.error_rounded,
            ),
        ],
      ),
    );
  }

  Widget _macCard() {
    return _GlassCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _title(Icons.badge_rounded, 'Custom MAC Address ESP32'),
          const SizedBox(height: 6),
          Text(
            'Ubah MAC WiFi (station) ESP32, mis. untuk MAC filter router atau '
            'mengganti perangkat. Gunakan byte pertama genap '
            '(contoh 02:AB:CD:12:34:56). ESP32 akan restart setelah MAC diterapkan. '
            'Butuh koneksi hotspot lokal (192.168.4.1) dan firmware yang mendukung '
            'endpoint POST /mac.',
            style: TextStyle(
              color: alpha(Colors.white, 0.6),
              fontSize: 12.5,
              height: 1.35,
            ),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _macC,
            autocorrect: false,
            enableSuggestions: false,
            maxLength: 17,
            textCapitalization: TextCapitalization.characters,
            inputFormatters: [
              FilteringTextInputFormatter.allow(RegExp(r'[0-9a-fA-F:\-]')),
              _UpperCaseFormatter(),
            ],
            decoration: const InputDecoration(
              labelText: 'MAC Address',
              hintText: 'AA:BB:CC:DD:EE:FF',
              prefixIcon: Icon(Icons.memory_rounded),
              counterText: '',
            ),
          ),
          const SizedBox(height: 12),
          _btn(
            'Ambil MAC saat ini dari ESP32',
            Icons.download_rounded,
            _readMac,
            busy: _macReading,
            primary: false,
            color: kEmerald,
          ),
          const SizedBox(height: 10),
          _btn(
            'Buat MAC acak',
            Icons.casino_rounded,
            _randomMac,
            primary: false,
          ),
          const SizedBox(height: 10),
          _btn(
            'Terapkan MAC ke ESP32',
            Icons.save_rounded,
            _applyMac,
            busy: _macBusy,
          ),
          const SizedBox(height: 10),
          _btn(
            'Kembalikan MAC Bawaan',
            Icons.restore_rounded,
            _resetMac,
            busy: false,
            primary: false,
            color: const Color(0xFFFB923C),
          ),
          if (_macMsg != null)
            _msgBox(
              _macMsg!,
              _macOk ? kEmerald : const Color(0xFFF87171),
              _macOk ? Icons.check_circle_rounded : Icons.error_rounded,
            ),
        ],
      ),
    );
  }

  Widget _logCard() {
    return _GlassCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: _title(Icons.terminal_rounded, 'Serial Monitor')),
              Container(
                width: 9,
                height: 9,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: _polling ? kEmerald : kSlateLine,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                _polling ? 'LIVE' : 'PAUSE',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                  color: _polling ? kEmerald : alpha(Colors.white, 0.5),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Container(
            height: 260,
            width: double.infinity,
            decoration: BoxDecoration(
              color: Colors.black,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: kSlateLine),
            ),
            child: _logs.isEmpty
                ? Center(
                    child: Text(
                      _logErr ??
                          (_polling
                              ? 'Menunggu log dari ESP32...'
                              : 'Tekan Start untuk mulai membaca log'),
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: _logErr != null
                            ? const Color(0xFFF87171)
                            : alpha(Colors.white, 0.45),
                        fontFamily: 'monospace',
                        fontSize: 12,
                      ),
                    ),
                  )
                : Scrollbar(
                    controller: _logScroll,
                    child: SingleChildScrollView(
                      controller: _logScroll,
                      padding: const EdgeInsets.all(10),
                      child: Align(
                        alignment: Alignment.topLeft,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            for (final l in _logs)
                              Text(
                                l,
                                style: TextStyle(
                                  color: _logColor(l),
                                  fontFamily: 'monospace',
                                  fontSize: 11.5,
                                  height: 1.35,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
          ),
          if (_logErr != null && _logs.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                _logErr!,
                style: const TextStyle(color: Color(0xFFF87171), fontSize: 12),
              ),
            ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _btn(
                  _polling ? 'Pause' : 'Start Live',
                  _polling ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  _togglePolling,
                  primary: !_polling,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _btn(
                  'Clear',
                  Icons.delete_sweep_rounded,
                  _clearLogs,
                  primary: false,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _otaCard() {
    final f = _file;
    return _GlassCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _title(
            Icons.system_update_alt_rounded,
            'Upload Firmware (OTA Lokal)',
          ),
          const SizedBox(height: 6),
          Text(
            'Kirim file .bin ke ESP32 lewat hotspot lokal. Pastikan firmware valid '
            'untuk board ini; firmware yang salah dapat membuat ESP32 tidak bisa boot.',
            style: TextStyle(
              color: alpha(Colors.white, 0.6),
              fontSize: 12.5,
              height: 1.35,
            ),
          ),
          const SizedBox(height: 14),
          _btn(
            'Pilih File Firmware (.bin)',
            Icons.folder_open_rounded,
            _uploading ? null : _pickFile,
            primary: false,
            color: kEmerald,
          ),
          if (f != null)
            Container(
              width: double.infinity,
              margin: const EdgeInsets.only(top: 12),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: kSlate,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Row(
                children: [
                  const Icon(Icons.memory_rounded, color: kEmerald),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          f.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        Text(
                          _fmtBytes(f.size),
                          style: TextStyle(
                            color: alpha(Colors.white, 0.55),
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 12),
          _btn(
            'Upload & Flash Firmware',
            Icons.bolt_rounded,
            (f == null || _uploading) ? null : _upload,
            busy: _uploading,
          ),
          if (_uploading || _progress > 0) ...[
            const SizedBox(height: 14),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(
                value: _uploading && _progress >= 1 ? null : _progress,
                minHeight: 8,
                backgroundColor: alpha(kEmerald, 0.15),
                color: _otaColor,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '${(_progress * 100).toStringAsFixed(0)}%',
              style: TextStyle(color: alpha(Colors.white, 0.6), fontSize: 12),
            ),
          ],
          if (_otaMsg != null)
            _msgBox(
              _otaMsg!,
              _otaColor,
              _otaColor == kEmerald
                  ? Icons.check_circle_rounded
                  : Icons.info_rounded,
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          child: Column(
            children: [
              _msgBox(
                'Developer Mode aktif. Saat HP tersambung ke hotspot ESP32 (tanpa internet), '
                'koneksi MQTT aplikasi akan terputus sementara.',
                kEmerald,
                Icons.developer_mode_rounded,
              ),
              const SizedBox(height: 14),
              _bleCard(),
              const SizedBox(height: 14),
              _wifiCard(),
              const SizedBox(height: 14),
              _mqttCard(),
              const SizedBox(height: 14),
              _macCard(),
              const SizedBox(height: 14),
              _logCard(),
              const SizedBox(height: 14),
              _otaCard(),
              const SizedBox(height: 18),
              SizedBox(
                width: double.infinity,
                height: 48,
                child: OutlinedButton.icon(
                  onPressed: () async {
                    _stopPolling();
                    await widget.ctrl.setDevMode(false);
                    widget.ctrl.onToast?.call('Developer Mode dinonaktifkan');
                  },
                  icon: const Icon(Icons.power_settings_new_rounded),
                  label: const Text('Nonaktifkan Developer Mode'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: const Color(0xFFF87171),
                    side: const BorderSide(color: Color(0xFF7F1D1D)),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ============================================================================
// Widget kecil
// ============================================================================

class _GlassCard extends StatelessWidget {
  final Widget child;
  const _GlassCard({required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        color: alpha(kSlateCard, 0.8),
        border: Border.all(color: alpha(Colors.white, 0.07)),
        boxShadow: [
          BoxShadow(
            color: alpha(Colors.black, 0.25),
            blurRadius: 18,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: child,
    );
  }
}

class _TeleItem extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  const _TeleItem({
    required this.icon,
    required this.label,
    required this.value,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Icon(icon, color: kEmerald, size: 22),
        const SizedBox(height: 6),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            value,
            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
          ),
        ),
        Text(
          label,
          style: TextStyle(color: alpha(Colors.white, 0.55), fontSize: 11),
        ),
      ],
    );
  }
}

class _SignalBars extends StatelessWidget {
  final int? rssi;
  const _SignalBars({required this.rssi});

  int get _level {
    final r = rssi;
    if (r == null) return 0;
    if (r >= -55) return 4;
    if (r >= -65) return 3;
    if (r >= -75) return 2;
    return 1;
  }

  @override
  Widget build(BuildContext context) {
    final lvl = _level;
    final color = lvl >= 3
        ? kEmerald
        : lvl == 2
        ? Colors.amber
        : Colors.redAccent;
    return SizedBox(
      height: 22,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (var i = 1; i <= 4; i++)
            Container(
              width: 6,
              height: 6.0 + i * 4,
              margin: const EdgeInsets.symmetric(horizontal: 1.5),
              decoration: BoxDecoration(
                color: i <= lvl ? color : alpha(Colors.white, 0.15),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
        ],
      ),
    );
  }
}
