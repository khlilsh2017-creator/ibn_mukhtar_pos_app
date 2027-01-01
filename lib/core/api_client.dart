import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'local_store.dart';

enum ConnectionMode { auto, lan, tunnel, cloudPos }

enum ActiveRouteState { lan, tunnel, cloudPos, offline }

class DiscoveredLanServer {
  final String url;
  final int latencyMs;
  final String subnet;

  const DiscoveredLanServer({
    required this.url,
    required this.latencyMs,
    required this.subnet,
  });
}

class ApiException implements Exception {
  final int statusCode;
  final String message;
  final dynamic body;

  ApiException(this.statusCode, this.message, [this.body]);

  @override
  String toString() => message;
}

class ApiClient extends ChangeNotifier {
  ApiClient._internal();
  static final ApiClient instance = ApiClient._internal();

  static const _keyTunnelUrl = 'pos_tunnel_url';
  static const _keyLanUrl = 'pos_lan_url';
  static const _keyCloudPosUrl = 'pos_cloud_api_url';
  static const _keyCloudPosEnabled = 'pos_cloud_api_enabled';
  static const _keyUseLan = 'pos_use_lan';
  static const _keyConnMode = 'pos_connection_mode';
  static const _keySubnetLanMap = 'pos_subnet_lan_map';
  static const _keyToken = 'pos_jwt_token';
  static const _keyCloudToken = 'pos_cloud_jwt_token';
  static const _keySavedUser = 'pos_saved_username';
  static const _keySavedPass = 'pos_saved_password';
  static const _keyCloudUser = 'pos_cloud_username';
  static const _keyCloudPass = 'pos_cloud_password';
  static const _keyUserJson = 'pos_user_json';
  static const _keyShopName = 'pos_shop_name';
  static const _keyShopPhone = 'pos_shop_phone';
  static const _keyShopAddress = 'pos_shop_address';
  static const _keyInvoiceFooter = 'pos_invoice_footer';
  static const _keyAllowNegStock = 'pos_allow_neg_stock';
  static const _keyAllowBelowCost = 'pos_allow_below_cost';

  final FlutterSecureStorage _secure = const FlutterSecureStorage();
  final http.Client _http = http.Client();
  final Map<String, dynamic> _memCache = {};
  final Map<String, int> _cacheTimestamps = {};
  final Map<String, String> _etagCache = {};
  final Map<String, dynamic> _etagBodyCache = {};
  static const int _maxEtagEntries = 120;

  // Smart Circuit Breaker: avoids 35s hangs when Internet is ON but Server/Tunnel is OFF
  DateTime? _circuitOpenUntil;
  Timer? _bgProbeTimer;
  Timer? _lanRecoveryTimer;
  Timer? _connDebounceTimer;
  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;
  VoidCallback? _onBackOnlineCallback;
  bool _isAppPaused = false;
  bool _isOnWifi = false;
  final Map<String, DateTime> _lastAutoScanBySubnet = {};
  static const Duration _subnetScanCooldown = Duration(seconds: 90);
  static const List<String> _excludedIfaceTokens = [
    'lo',
    'rmnet',
    'ccmni',
    'pdp',
    'tun',
    'ppp',
    'dummy',
  ];
  Future<int>? _activeDeltaSync;
  DateTime? _lastDeltaAttemptAt;

  bool get isCircuitOpen =>
      _circuitOpenUntil != null && DateTime.now().isBefore(_circuitOpenUntil!);

  static bool _isServerDownStatus(int code) {
    return code == 502 ||
        code == 503 ||
        code == 504 ||
        (code >= 520 && code <= 530);
  }

  void _tripCircuitBreaker() {
    _circuitOpenUntil = DateTime.now().add(const Duration(seconds: 20));
    _setActiveRoute(ActiveRouteState.offline);
    _ensureBackgroundProbe();
  }

  void _resetCircuitBreaker(String baseUsed) {
    _circuitOpenUntil = null;
    _bgProbeTimer?.cancel();
    _bgProbeTimer = null;
    _markOnlineFromBase(baseUsed);
  }

  void _ensureBackgroundProbe() {
    if (_bgProbeTimer != null || _isAppPaused) return;
    _bgProbeTimer = Timer.periodic(const Duration(seconds: 15), (_) async {
      if (_isAppPaused) return;
      if (_activeRoute != ActiveRouteState.offline && !isCircuitOpen) {
        _bgProbeTimer?.cancel();
        _bgProbeTimer = null;
        return;
      }
      await resolveBestConnection(allowSubnetScan: false, silent: true);
      if (_activeRoute != ActiveRouteState.offline) {
        _circuitOpenUntil = null;
        _bgProbeTimer?.cancel();
        _bgProbeTimer = null;
        _onBackOnlineCallback?.call();
      }
    });
  }

  void _ensureLanRecoveryTimer() {
    final isFallbackRoute = _activeRoute == ActiveRouteState.tunnel || _activeRoute == ActiveRouteState.cloudPos;
    if (_isAppPaused ||
        _connectionMode != ConnectionMode.auto ||
        !isFallbackRoute) {
      _lanRecoveryTimer?.cancel();
      _lanRecoveryTimer = null;
      return;
    }
    if (_lanRecoveryTimer != null) return;
    _lanRecoveryTimer = Timer.periodic(const Duration(seconds: 60), (_) async {
      final stillFallback = _activeRoute == ActiveRouteState.tunnel || _activeRoute == ActiveRouteState.cloudPos;
      if (_isAppPaused ||
          _connectionMode != ConnectionMode.auto ||
          !stillFallback) {
        _lanRecoveryTimer?.cancel();
        _lanRecoveryTimer = null;
        return;
      }
      try {
        final conn = await Connectivity().checkConnectivity();
        final onWifi = conn.contains(ConnectivityResult.wifi) ||
            conn.contains(ConnectivityResult.ethernet);
        _isOnWifi = onWifi;
        if (!onWifi) return;
        final localIps = await getLocalIpv4Addresses();
        if (localIps.isEmpty) return;
        final sub = _subnetOfIp(localIps.first);
        if (sub == null) return;
        final candidates = <String>[];
        final mapped = _subnetLanMap[sub];
        if (mapped != null && mapped.isNotEmpty && _urlMatchesSubnet(mapped, sub)) {
          candidates.add(mapped);
        }
        final normLan = _normalizeBaseUrl(_lanUrl);
        if (normLan.isNotEmpty &&
            _urlMatchesSubnet(normLan, sub) &&
            !candidates.contains(normLan)) {
          candidates.add(normLan);
        }
        for (final cand in candidates) {
          if (await _quickHealthPing(cand, timeout: const Duration(milliseconds: 900))) {
            await _rememberSubnetLan(sub, cand);
            _circuitOpenUntil = null;
            _setActiveRoute(ActiveRouteState.lan);
            _lanRecoveryTimer?.cancel();
            _lanRecoveryTimer = null;
            return;
          }
        }
        // If currently on cloud pos-api fallback, check if primary Tunnel recovered
        if (_activeRoute == ActiveRouteState.cloudPos && _normalizeBaseUrl(_tunnelUrl).isNotEmpty) {
          if (await _quickHealthPing(_tunnelUrl, timeout: const Duration(seconds: 3))) {
            _circuitOpenUntil = null;
            _setActiveRoute(ActiveRouteState.tunnel);
            return;
          }
        }
      } catch (_) {}
    });
  }

  void setAppPaused(bool paused) {
    _isAppPaused = paused;
    if (paused) {
      _bgProbeTimer?.cancel();
      _bgProbeTimer = null;
      _lanRecoveryTimer?.cancel();
      _lanRecoveryTimer = null;
      _connDebounceTimer?.cancel();
      _connDebounceTimer = null;
    } else {
      if (_activeRoute == ActiveRouteState.offline || isCircuitOpen) {
        _ensureBackgroundProbe();
      } else if (_connectionMode == ConnectionMode.auto &&
          (_activeRoute == ActiveRouteState.tunnel || _activeRoute == ActiveRouteState.cloudPos)) {
        _ensureLanRecoveryTimer();
      }
    }
  }

  void startNetworkMonitoring({VoidCallback? onBackOnline}) {
    if (onBackOnline != null) {
      _onBackOnlineCallback = onBackOnline;
    }
    _connectivitySub?.cancel();
    _connectivitySub = Connectivity().onConnectivityChanged.listen((results) {
      final hasNet = results.any((r) => r != ConnectivityResult.none);
      final onWifi = results.contains(ConnectivityResult.wifi) ||
          results.contains(ConnectivityResult.ethernet);
      _isOnWifi = onWifi;

      if (!hasNet) {
        _connDebounceTimer?.cancel();
        _lanRecoveryTimer?.cancel();
        _lanRecoveryTimer = null;
        _setActiveRoute(ActiveRouteState.offline);
        return;
      }

      if (_isAppPaused) return;
      _connDebounceTimer?.cancel();
      _connDebounceTimer = Timer(const Duration(milliseconds: 550), () async {
        if (_isAppPaused) return;
        _circuitOpenUntil = null;
        final route = await resolveBestConnection(
          allowSubnetScan: onWifi,
          silent: true,
        );
        if (route != ActiveRouteState.offline) {
          _onBackOnlineCallback?.call();
        }
      });
    });
    _ensureLanRecoveryTimer();
  }

  void stopNetworkMonitoring() {
    _connectivitySub?.cancel();
    _connectivitySub = null;
    _connDebounceTimer?.cancel();
    _connDebounceTimer = null;
    _lanRecoveryTimer?.cancel();
    _lanRecoveryTimer = null;
    _bgProbeTimer?.cancel();
    _bgProbeTimer = null;
  }
  final Map<String, String> _subnetLanMap = {};

  static const String defaultTunnelUrl = 'https://cashier.ibnalmukhtar.com';
  static const String defaultLanUrl = 'http://192.168.1.102:3000';
  static const String defaultCloudPosUrl = 'https://api2.ibnalmukhtar.com';

  String _tunnelUrl = defaultTunnelUrl;
  String _lanUrl = defaultLanUrl;
  String _cloudPosUrl = defaultCloudPosUrl;
  bool _cloudPosEnabled = true;
  ConnectionMode _connectionMode = ConnectionMode.auto;
  ActiveRouteState _activeRoute = ActiveRouteState.tunnel;
  bool _resolvingRoute = false;
  String? _currentSubnet;
  String? _token;
  String? _cloudToken;
  String? _savedUsername;
  String? _savedPassword;
  String? _cloudUsername;
  String? _cloudPassword;
  final Map<String, Future<bool>> _reloginInFlight = {};
  Map<String, dynamic>? _currentUser;
  String shopName = 'لمسات منزلية';
  String shopPhone = '';
  String shopAddress = '';
  String invoiceFooter = '';
  bool allowNegativeStock = false;
  bool allowBelowCost = false;
  bool _shopSettingsLoaded = false;

  String get tunnelUrl => _tunnelUrl;
  String get lanUrl => _lanUrl;
  String get cloudPosUrl => _cloudPosUrl;
  bool get cloudPosEnabled => _cloudPosEnabled;
  bool get hasCloudPosUrl => _normalizeBaseUrl(_cloudPosUrl).isNotEmpty;
  bool get canUseCloudPosFallback => _cloudPosEnabled && hasCloudPosUrl;
  bool get isCloudPosActive => _activeRoute == ActiveRouteState.cloudPos;
  ConnectionMode get connectionMode => _connectionMode;
  ActiveRouteState get activeRoute => _activeRoute;
  bool get isResolvingRoute => _resolvingRoute;
  String? get currentSubnet => _currentSubnet;
  Map<String, String> get subnetLanMap => Map.unmodifiable(_subnetLanMap);
  bool get useLan => _activeRoute == ActiveRouteState.lan;
  bool get isOffline => _activeRoute == ActiveRouteState.offline;
  bool _isCloudBase(String baseUrl) {
    final clean = _normalizeBaseUrl(baseUrl);
    final cloud = _normalizeBaseUrl(_cloudPosUrl);
    return cloud.isNotEmpty && clean == cloud;
  }

  String? _tokenForBase(String baseUrl) {
    if (_isCloudBase(baseUrl)) {
      if (_cloudToken != null && _cloudToken!.isNotEmpty) return _cloudToken;
      return _token;
    }
    if (_token != null && _token!.isNotEmpty) return _token;
    return _cloudToken;
  }

  String? get token => _tokenForBase(activeBaseUrl);
  String? get localToken => _token;
  String? get cloudToken => _cloudToken;
  bool get hasLocalSession => _token != null && _token!.isNotEmpty;
  bool get hasCloudSession => _cloudToken != null && _cloudToken!.isNotEmpty;
  bool get hasActiveSession => isCloudPosActive ? hasCloudSession : hasLocalSession;
  bool get hasSavedCredentials =>
      (_savedUsername != null && _savedUsername!.isNotEmpty && _savedPassword != null && _savedPassword!.isNotEmpty) ||
      (_cloudUsername != null && _cloudUsername!.isNotEmpty && _cloudPassword != null && _cloudPassword!.isNotEmpty);
  String get savedUsername =>
      (_savedUsername != null && _savedUsername!.isNotEmpty)
          ? _savedUsername!
          : (_currentUser?['username']?.toString() ?? '');
  String get cloudUsername =>
      (_cloudUsername != null && _cloudUsername!.isNotEmpty) ? _cloudUsername! : savedUsername;
  Map<String, dynamic>? get currentUser => _currentUser;
  bool get isLoggedIn => hasLocalSession || hasCloudSession;

  String get activeRouteLabel {
    switch (_activeRoute) {
      case ActiveRouteState.lan:
        return 'محلي سريع (LAN)';
      case ActiveRouteState.tunnel:
        return 'نفق السيرفر (Tunnel)';
      case ActiveRouteState.cloudPos:
        return 'سحابي (pos-api)';
      case ActiveRouteState.offline:
        return 'بدون اتصال (محلي)';
    }
  }

  String get activeRouteShortLabel {
    switch (_activeRoute) {
      case ActiveRouteState.lan:
        return 'محلي';
      case ActiveRouteState.tunnel:
        return 'نفق';
      case ActiveRouteState.cloudPos:
        return 'POS سحابي';
      case ActiveRouteState.offline:
        return 'أوفلاين';
    }
  }

  String get activeRouteCompactLabel {
    switch (_activeRoute) {
      case ActiveRouteState.lan:
        return 'محلي';
      case ActiveRouteState.tunnel:
        return 'نفق';
      case ActiveRouteState.cloudPos:
        return 'سحابي';
      case ActiveRouteState.offline:
        return 'أوفلاين';
    }
  }

  String get activeBaseUrl {
    if (_connectionMode == ConnectionMode.lan) return _normalizeBaseUrl(_lanUrl);
    if (_connectionMode == ConnectionMode.tunnel) return _normalizeBaseUrl(_tunnelUrl);
    if (_connectionMode == ConnectionMode.cloudPos) return _normalizeBaseUrl(_cloudPosUrl);
    if (_activeRoute == ActiveRouteState.lan) return _normalizeBaseUrl(_lanUrl);
    if (_activeRoute == ActiveRouteState.cloudPos && hasCloudPosUrl) {
      return _normalizeBaseUrl(_cloudPosUrl);
    }
    return _normalizeBaseUrl(_tunnelUrl);
  }

  static String _normalizeBaseUrl(String raw) {
    var u = raw.trim();
    if (u.isEmpty) return '';
    if (!u.startsWith('http://') && !u.startsWith('https://')) {
      u = 'https://$u';
    }
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    return u;
  }

  static int _extractPort(String rawUrl, {int fallback = 3000}) {
    try {
      final uri = Uri.parse(_normalizeBaseUrl(rawUrl));
      if (uri.hasPort && uri.port > 0) return uri.port;
    } catch (_) {}
    return fallback;
  }

  static bool _isPrivateLanIp(String ip) {
    final parts = ip.split('.');
    if (parts.length != 4) return false;
    final a = int.tryParse(parts[0]) ?? -1;
    final b = int.tryParse(parts[1]) ?? -1;
    if (a == 192 && b == 168) return true;
    if (a == 10) return true;
    if (a == 172 && b >= 16 && b <= 31) return true;
    return false;
  }

  static String? _subnetOfIp(String ip) {
    final parts = ip.split('.');
    if (parts.length != 4) return null;
    return '${parts[0]}.${parts[1]}.${parts[2]}';
  }

  static bool _urlMatchesSubnet(String url, String subnet) {
    final host = Uri.tryParse(_normalizeBaseUrl(url))?.host ?? '';
    return host.startsWith('$subnet.');
  }

  Future<void> init() async {
    final prefs = await SharedPreferences.getInstance();
    final savedTunnel = prefs.getString(_keyTunnelUrl);
    _tunnelUrl = (savedTunnel != null && savedTunnel.trim().isNotEmpty) ? savedTunnel : defaultTunnelUrl;
    final savedLan = prefs.getString(_keyLanUrl);
    _lanUrl = (savedLan != null && savedLan.trim().isNotEmpty) ? savedLan : defaultLanUrl;
    final savedCloudPos = prefs.getString(_keyCloudPosUrl);
    _cloudPosUrl = (savedCloudPos != null && savedCloudPos.trim().isNotEmpty)
        ? savedCloudPos
        : defaultCloudPosUrl;
    _cloudPosEnabled = prefs.getBool(_keyCloudPosEnabled) ?? true;

    final savedMode = prefs.getString(_keyConnMode);
    if (savedMode == 'lan') {
      _connectionMode = ConnectionMode.lan;
      _activeRoute = ActiveRouteState.lan;
    } else if (savedMode == 'tunnel') {
      _connectionMode = ConnectionMode.tunnel;
      _activeRoute = ActiveRouteState.tunnel;
    } else if (savedMode == 'cloudPos') {
      _connectionMode = ConnectionMode.cloudPos;
      _activeRoute = ActiveRouteState.cloudPos;
    } else if (savedMode == 'auto') {
      _connectionMode = ConnectionMode.auto;
      _activeRoute = ActiveRouteState.tunnel;
    } else {
      // Default to Smart Auto for seamless LAN <-> Cloud switching
      final legacyUseLan = prefs.getBool(_keyUseLan) ?? false;
      _connectionMode = ConnectionMode.auto;
      _activeRoute = legacyUseLan ? ActiveRouteState.lan : ActiveRouteState.tunnel;
    }

    final mapRaw = prefs.getString(_keySubnetLanMap);
    if (mapRaw != null && mapRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(mapRaw);
        if (decoded is Map) {
          decoded.forEach((k, v) {
            if (v != null && v.toString().isNotEmpty) {
              _subnetLanMap[k.toString()] = _normalizeBaseUrl(v.toString());
            }
          });
        }
      } catch (_) {}
    }

    _token = await _secure.read(key: _keyToken);
    _cloudToken = await _secure.read(key: _keyCloudToken);
    _savedUsername = await _secure.read(key: _keySavedUser);
    _savedPassword = await _secure.read(key: _keySavedPass);
    _cloudUsername = await _secure.read(key: _keyCloudUser);
    _cloudPassword = await _secure.read(key: _keyCloudPass);
    final userStr = await _secure.read(key: _keyUserJson);
    if (userStr != null && userStr.isNotEmpty) {
      try {
        _currentUser = jsonDecode(userStr) as Map<String, dynamic>;
      } catch (_) {}
    }
    final savedShop = prefs.getString(_keyShopName);
    if (savedShop != null && savedShop.trim().isNotEmpty) shopName = savedShop.trim();
    shopPhone = prefs.getString(_keyShopPhone) ?? '';
    shopAddress = prefs.getString(_keyShopAddress) ?? '';
    invoiceFooter = prefs.getString(_keyInvoiceFooter) ?? '';
    allowNegativeStock = prefs.getBool(_keyAllowNegStock) ?? false;
    allowBelowCost = prefs.getBool(_keyAllowBelowCost) ?? false;
  }

  /// Returns the device's current private Wi-Fi/Ethernet IPv4 addresses,
  /// excluding cellular (CGNAT), VPN, tunnel, loopback, and dummy interfaces.
  Future<List<String>> getLocalIpv4Addresses() async {
    final ips = <String>[];
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final iface in interfaces) {
        final name = iface.name.toLowerCase();
        if (_excludedIfaceTokens.any((tok) => name.contains(tok))) {
          continue;
        }
        for (final addr in iface.addresses) {
          final ip = addr.address.trim();
          if (_isPrivateLanIp(ip) && !ips.contains(ip)) {
            ips.add(ip);
          }
        }
      }
    } catch (_) {}
    return ips;
  }

  /// Verifies that the endpoint is genuinely the Ibn Al-Mukhtar POS backend
  /// by checking HTTP 2xx AND JSON payload `{"status": "ok"}` (and `database == "ok"` if present).
  Future<bool> _quickHealthPing(
    String baseUrl, {
    Duration timeout = const Duration(milliseconds: 1300),
    bool isCloudPos = false,
  }) async {
    final clean = _normalizeBaseUrl(baseUrl);
    if (clean.isEmpty) return false;
    try {
      final res = await _http
          .get(Uri.parse('$clean/healthz'), headers: _headers(withAuth: false))
          .timeout(timeout);
      if (res.statusCode >= 200 && res.statusCode < 300) {
        final decoded = _tryDecode(res.body);
        if (isCloudPos) return true;
        if (decoded is! Map) return false;
        final status = (decoded['status'] ?? '').toString().trim().toLowerCase();
        if (status != 'ok') return false;
        if (decoded.containsKey('database') && decoded['database'] != null) {
          final db = decoded['database'].toString().trim().toLowerCase();
          if (db != 'ok') return false;
        }
        return true;
      }
      // Cloud pos-api worker builds without /healthz still respond on /currencies
      if (isCloudPos && (res.statusCode == 404 || res.statusCode == 405)) {
        final probe = await _http
            .get(Uri.parse('$clean/currencies'), headers: _headers(withAuth: true, baseUrl: clean))
            .timeout(timeout);
        return (probe.statusCode >= 200 && probe.statusCode < 300) || probe.statusCode == 401;
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  /// Fast batched TCP + HTTP `/healthz` scanner on the current local Wi-Fi subnet(s).
  Future<List<DiscoveredLanServer>> discoverLanServers({
    int? port,
    void Function(String status)? onProgress,
  }) async {
    final targetPort = port ?? _extractPort(_lanUrl, fallback: 3000);
    final localIps = await getLocalIpv4Addresses();
    final subnets = <String>[];
    for (final ip in localIps) {
      final sub = _subnetOfIp(ip);
      if (sub != null && !subnets.contains(sub)) subnets.add(sub);
    }
    if (subnets.isEmpty) {
      onProgress?.call('لا توجد شبكة Wi-Fi محلية متصلة حالياً');
      return [];
    }

    _currentSubnet = subnets.first;
    final found = <DiscoveredLanServer>[];

    for (final subnet in subnets) {
      onProgress?.call('جاري فحص الشبكة المحلية $subnet.x على المنفذ $targetPort...');
      final openHosts = <String>[];

      // Check remembered subnet host & configured LAN host first for instant hit
      final priorityIps = <String>[];
      final remembered = _subnetLanMap[subnet];
      if (remembered != null && _urlMatchesSubnet(remembered, subnet)) {
        final host = Uri.tryParse(_normalizeBaseUrl(remembered))?.host ?? '';
        if (host.isNotEmpty) priorityIps.add(host);
      }
      if (_urlMatchesSubnet(_lanUrl, subnet)) {
        final cfgHost = Uri.tryParse(_normalizeBaseUrl(_lanUrl))?.host ?? '';
        if (cfgHost.isNotEmpty && !priorityIps.contains(cfgHost)) {
          priorityIps.add(cfgHost);
        }
      }

      final allCandidates = <String>[
        ...priorityIps,
        for (int i = 1; i <= 254; i++)
          if (!localIps.contains('$subnet.$i') && !priorityIps.contains('$subnet.$i')) '$subnet.$i',
      ];

      // Batched fast TCP socket check (36 concurrent, 260ms timeout -> ~1.8s full /24 scan)
      const batchSize = 36;
      for (int start = 0; start < allCandidates.length; start += batchSize) {
        final end = (start + batchSize > allCandidates.length) ? allCandidates.length : start + batchSize;
        final batch = allCandidates.sublist(start, end);
        await Future.wait(batch.map((host) async {
          try {
            final sock = await Socket.connect(host, targetPort, timeout: const Duration(milliseconds: 260));
            sock.destroy();
            openHosts.add(host);
          } catch (_) {}
        }));
        // If we already found a verified host in priority batch, verify immediately
        if (start == 0 && openHosts.isNotEmpty) {
          for (final h in List<String>.from(openHosts)) {
            final url = 'http://$h:$targetPort';
            final sw = Stopwatch()..start();
            if (await _quickHealthPing(url, timeout: const Duration(milliseconds: 900))) {
              sw.stop();
              found.add(DiscoveredLanServer(url: url, latencyMs: sw.elapsedMilliseconds, subnet: subnet));
            }
          }
          if (found.isNotEmpty) break;
        }
      }

      if (found.isEmpty && openHosts.isNotEmpty) {
        onProgress?.call('تم العثور على ${openHosts.length} جهاز مفتوح، جاري التحقق من خادم النظام...');
        await Future.wait(openHosts.map((host) async {
          final url = 'http://$host:$targetPort';
          final sw = Stopwatch()..start();
          if (await _quickHealthPing(url, timeout: const Duration(milliseconds: 1200))) {
            sw.stop();
            found.add(DiscoveredLanServer(url: url, latencyMs: sw.elapsedMilliseconds, subnet: subnet));
          }
        }));
      }
    }

    found.sort((a, b) => a.latencyMs.compareTo(b.latencyMs));
    if (found.isNotEmpty) {
      final best = found.first;
      await _rememberSubnetLan(best.subnet, best.url);
    }
    return found;
  }

  Future<void> _rememberSubnetLan(String subnet, String url) async {
    final clean = _normalizeBaseUrl(url);
    _lanUrl = clean;
    _subnetLanMap[subnet] = clean;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_keyLanUrl, _lanUrl);
      await prefs.setString(_keySubnetLanMap, jsonEncode(_subnetLanMap));
    } catch (_) {}
  }

  /// Automatically resolves the fastest reachable route:
  /// - In `auto` mode: checks LAN (saved for current subnet -> configured LAN -> optional subnet scan),
  ///   otherwise switches seamlessly to Cloudflare Tunnel, or `offline` if neither is reachable.
  Future<ActiveRouteState> resolveBestConnection({
    bool allowSubnetScan = true,
    bool silent = true,
  }) async {
    if (_resolvingRoute) return _activeRoute;
    _resolvingRoute = true;
    if (!silent) notifyListeners();

    try {
      final localIps = await getLocalIpv4Addresses();
      _currentSubnet = localIps.isNotEmpty ? _subnetOfIp(localIps.first) : null;

      if (_connectionMode == ConnectionMode.tunnel) {
        final ok = await _quickHealthPing(_tunnelUrl, timeout: const Duration(seconds: 4));
        _setActiveRoute(ok ? ActiveRouteState.tunnel : ActiveRouteState.offline);
        return _activeRoute;
      }

      if (_connectionMode == ConnectionMode.cloudPos) {
        final ok = hasCloudPosUrl &&
            await _quickHealthPing(_cloudPosUrl, timeout: const Duration(seconds: 4), isCloudPos: true);
        _setActiveRoute(ok ? ActiveRouteState.cloudPos : ActiveRouteState.offline);
        return _activeRoute;
      }

      if (_connectionMode == ConnectionMode.lan) {
        if (await _quickHealthPing(_lanUrl, timeout: const Duration(milliseconds: 1500))) {
          _setActiveRoute(ActiveRouteState.lan);
          return _activeRoute;
        }
        if (_currentSubnet != null && _subnetLanMap.containsKey(_currentSubnet)) {
          final mapped = _subnetLanMap[_currentSubnet!]!;
          if (mapped != _lanUrl && await _quickHealthPing(mapped, timeout: const Duration(milliseconds: 1500))) {
            _lanUrl = mapped;
            _setActiveRoute(ActiveRouteState.lan);
            return _activeRoute;
          }
        }
        if (allowSubnetScan && _currentSubnet != null && _canAutoScanSubnet(_currentSubnet!)) {
          _lastAutoScanBySubnet[_currentSubnet!] = DateTime.now();
          final discovered = await discoverLanServers();
          if (discovered.isNotEmpty) {
            _setActiveRoute(ActiveRouteState.lan);
            return _activeRoute;
          }
        }
        _setActiveRoute(ActiveRouteState.offline);
        return _activeRoute;
      }

      // ---- ConnectionMode.auto ----
      Future<bool>? parallelTunnelCheck;

      // 1. If connected to a private Wi-Fi subnet, try matching LAN candidates first
      if (_currentSubnet != null) {
        final sub = _currentSubnet!;
        final candidates = <String>[];
        final mapped = _subnetLanMap[sub];
        if (mapped != null && mapped.isNotEmpty && _urlMatchesSubnet(mapped, sub)) {
          candidates.add(mapped);
        }
        final normLan = _normalizeBaseUrl(_lanUrl);
        if (normLan.isNotEmpty &&
            _urlMatchesSubnet(normLan, sub) &&
            !candidates.contains(normLan)) {
          candidates.add(normLan);
        }

        for (final cand in candidates) {
          if (await _quickHealthPing(cand, timeout: const Duration(milliseconds: 1200))) {
            await _rememberSubnetLan(sub, cand);
            _setActiveRoute(ActiveRouteState.lan);
            return _activeRoute;
          }
        }

        // If on Wi-Fi and known LAN didn't respond, scan subnet (respecting 90s cooldown)
        // in PARALLEL with checking Cloudflare Tunnel for instant fallback.
        if (allowSubnetScan && _canAutoScanSubnet(sub)) {
          _lastAutoScanBySubnet[sub] = DateTime.now();
          parallelTunnelCheck = _quickHealthPing(_tunnelUrl, timeout: const Duration(seconds: 4));
          final discovered = await discoverLanServers();
          if (discovered.isNotEmpty) {
            _setActiveRoute(ActiveRouteState.lan);
            return _activeRoute;
          }
        }
      }

      // 2. Fallback to Cloudflare Tunnel (reuses parallel result if already running)
      final tunnelOk = parallelTunnelCheck != null
          ? await parallelTunnelCheck
          : await _quickHealthPing(_tunnelUrl, timeout: const Duration(seconds: 4));
      if (tunnelOk) {
        _setActiveRoute(ActiveRouteState.tunnel);
        return _activeRoute;
      }

      // 3. Fallback to independent Cloud POS API worker (pos-api) when enabled
      if (canUseCloudPosFallback) {
        final cloudOk = await _quickHealthPing(
          _cloudPosUrl,
          timeout: const Duration(seconds: 4),
          isCloudPos: true,
        );
        if (cloudOk) {
          _setActiveRoute(ActiveRouteState.cloudPos);
          return _activeRoute;
        }
      }

      _setActiveRoute(ActiveRouteState.offline);
      return _activeRoute;
    } finally {
      _resolvingRoute = false;
      notifyListeners();
    }
  }

  bool _canAutoScanSubnet(String subnet) {
    final last = _lastAutoScanBySubnet[subnet];
    if (last == null) return true;
    return DateTime.now().difference(last) >= _subnetScanCooldown;
  }

  void _setActiveRoute(ActiveRouteState next) {
    final changed = _activeRoute != next;
    _activeRoute = next;
    if ((next == ActiveRouteState.tunnel || next == ActiveRouteState.cloudPos) &&
        _connectionMode == ConnectionMode.auto) {
      _ensureLanRecoveryTimer();
    } else {
      _lanRecoveryTimer?.cancel();
      _lanRecoveryTimer = null;
    }
    if (changed) {
      notifyListeners();
    }
  }

  /// Fetches shop identity (name, phone, address, footer) from GET /settings and caches locally.
  Future<void> loadShopSettings({bool force = false}) async {
    if (_shopSettingsLoaded && !force) return;
    if (!isLoggedIn) return;
    try {
      final res = await get('/settings', retries: 1);
      final map = (res is Map && res['settings'] is Map)
          ? Map<String, dynamic>.from(res['settings'])
          : (res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{});
      final name = (map['shop_name'] ?? map['store_name'] ?? '').toString().trim();
      final phone = (map['shop_phone'] ?? map['store_phone'] ?? '').toString().trim();
      final addr = (map['shop_address'] ?? map['store_address'] ?? '').toString().trim();
      final footer = (map['invoice_footer'] ?? '').toString().trim();
      final prefs = await SharedPreferences.getInstance();
      if (name.isNotEmpty) {
        shopName = name;
        await prefs.setString(_keyShopName, name);
      }
      shopPhone = phone;
      shopAddress = addr;
      invoiceFooter = footer;
      await prefs.setString(_keyShopPhone, phone);
      await prefs.setString(_keyShopAddress, addr);
      await prefs.setString(_keyInvoiceFooter, footer);
      allowNegativeStock = map['allow_negative_stock'] == '1' || map['allow_negative_stock'] == true || map['allow_negative_stock'] == 1;
      allowBelowCost = map['allow_below_cost'] == '1' || map['allow_below_cost'] == true || map['allow_below_cost'] == 1;
      await prefs.setBool(_keyAllowNegStock, allowNegativeStock);
      await prefs.setBool(_keyAllowBelowCost, allowBelowCost);
      _shopSettingsLoaded = true;
    } catch (_) {}
  }

  Future<void> saveServerConfig({
    required String tunnelUrl,
    required String lanUrl,
    String? cloudPosUrl,
    bool? cloudPosEnabled,
    bool? useLan,
    ConnectionMode? mode,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final prevBase = activeBaseUrl;
    _tunnelUrl = _normalizeBaseUrl(tunnelUrl);
    _lanUrl = _normalizeBaseUrl(lanUrl);
    if (cloudPosUrl != null) {
      _cloudPosUrl = _normalizeBaseUrl(cloudPosUrl);
    }
    if (cloudPosEnabled != null) {
      _cloudPosEnabled = cloudPosEnabled;
    }
    if (mode != null) {
      _connectionMode = mode;
    } else if (useLan != null) {
      _connectionMode = useLan ? ConnectionMode.lan : ConnectionMode.tunnel;
    }
    _circuitOpenUntil = null;
    if (_connectionMode == ConnectionMode.lan) {
      _activeRoute = ActiveRouteState.lan;
    } else if (_connectionMode == ConnectionMode.tunnel) {
      _activeRoute = ActiveRouteState.tunnel;
    } else if (_connectionMode == ConnectionMode.cloudPos) {
      _activeRoute = ActiveRouteState.cloudPos;
    }
    if (activeBaseUrl != prevBase) {
      _etagCache.clear();
      _etagBodyCache.clear();
    }
    await prefs.setString(_keyTunnelUrl, _tunnelUrl);
    await prefs.setString(_keyLanUrl, _lanUrl);
    await prefs.setString(_keyCloudPosUrl, _cloudPosUrl);
    await prefs.setBool(_keyCloudPosEnabled, _cloudPosEnabled);
    await prefs.setString(_keyConnMode, _connectionMode.name);
    await prefs.setBool(_keyUseLan, _connectionMode == ConnectionMode.lan);
    notifyListeners();
    if (_connectionMode == ConnectionMode.auto) {
      await resolveBestConnection(allowSubnetScan: false, silent: true);
    }
    if (!hasActiveSession && hasSavedCredentials && activeBaseUrl.isNotEmpty) {
      await _attemptAutoRelogin(activeBaseUrl);
    }
  }

  Future<void> saveSession(String token, Map<String, dynamic> user, {String? forBaseUrl}) async {
    final targetBase = forBaseUrl ?? activeBaseUrl;
    if (_isCloudBase(targetBase)) {
      _cloudToken = token;
      await _secure.write(key: _keyCloudToken, value: token);
    } else {
      _token = token;
      await _secure.write(key: _keyToken, value: token);
    }
    _currentUser = user;
    await _secure.write(key: _keyUserJson, value: jsonEncode(user));
    notifyListeners();
  }

  Future<void> saveCredentials(String username, String password, {bool forCloudOnly = false}) async {
    final u = username.trim();
    if (u.isEmpty || password.isEmpty) return;
    if (forCloudOnly) {
      _cloudUsername = u;
      _cloudPassword = password;
      await _secure.write(key: _keyCloudUser, value: u);
      await _secure.write(key: _keyCloudPass, value: password);
    } else {
      _savedUsername = u;
      _savedPassword = password;
      await _secure.write(key: _keySavedUser, value: u);
      await _secure.write(key: _keySavedPass, value: password);
    }
  }

  Future<void> logout() async {
    _token = null;
    _cloudToken = null;
    _savedUsername = null;
    _savedPassword = null;
    _cloudUsername = null;
    _cloudPassword = null;
    _currentUser = null;
    _memCache.clear();
    _etagCache.clear();
    _etagBodyCache.clear();
    await _secure.delete(key: _keyToken);
    await _secure.delete(key: _keyCloudToken);
    await _secure.delete(key: _keySavedUser);
    await _secure.delete(key: _keySavedPass);
    await _secure.delete(key: _keyCloudUser);
    await _secure.delete(key: _keyCloudPass);
    await _secure.delete(key: _keyUserJson);
    notifyListeners();
  }

  // ---- Local + Memory Instant Cache (with timestamps) ----
  Future<void> saveCache(String key, dynamic data) async {
    _memCache[key] = data;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    _cacheTimestamps[key] = nowMs;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('cache_v1_$key', jsonEncode(data));
      await prefs.setInt('cache_ts_$key', nowMs);
    } catch (_) {}
  }

  Future<dynamic> loadCache(String key) async {
    if (_memCache.containsKey(key)) return _memCache[key];
    try {
      final prefs = await SharedPreferences.getInstance();
      final ts = prefs.getInt('cache_ts_$key');
      if (ts != null) _cacheTimestamps[key] = ts;
      final raw = prefs.getString('cache_v1_$key');
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        _memCache[key] = decoded;
        return decoded;
      }
    } catch (_) {}
    return null;
  }

  Future<String?> cacheAgeLabel(String key) async {
    int? ts = _cacheTimestamps[key];
    if (ts == null) {
      try {
        final prefs = await SharedPreferences.getInstance();
        ts = prefs.getInt('cache_ts_$key');
        if (ts != null) _cacheTimestamps[key] = ts;
      } catch (_) {}
    }
    if (ts == null) return null;
    final diff = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(ts));
    if (diff.inSeconds < 60) return 'الآن';
    if (diff.inMinutes < 60) return 'منذ ${diff.inMinutes} دقيقة';
    if (diff.inHours < 24) return 'منذ ${diff.inHours} ساعة';
    return 'منذ ${diff.inDays} يوم';
  }

  List<Map<String, dynamic>>? getMemoryCacheList(String key) {
    final val = _memCache[key];
    if (val is List) {
      return val.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    }
    return null;
  }

  Map<String, String> _headers({bool withAuth = true, String? operationId, String? baseUrl}) {
    final h = <String, String>{
      'Content-Type': 'application/json; charset=utf-8',
      'Accept': 'application/json',
      'Accept-Encoding': 'gzip',
      'Connection': 'keep-alive',
    };
    final activeTok = _tokenForBase(baseUrl ?? activeBaseUrl);
    if (withAuth && activeTok != null && activeTok.isNotEmpty) {
      h['Authorization'] = 'Bearer $activeTok';
    }
    if (operationId != null && operationId.trim().isNotEmpty) {
      h['X-Offline-Operation-Id'] = operationId.trim();
    }
    return h;
  }

  Uri _buildUri(String path, [Map<String, dynamic>? query, String? overrideBase]) {
    final base = overrideBase != null ? _normalizeBaseUrl(overrideBase) : activeBaseUrl;
    if (base.isEmpty) {
      throw ApiException(0, 'يرجى إدخال رابط قناة Cloudflare في إعدادات الاتصال أولاً');
    }
    final cleanPath = path.startsWith('/') ? path : '/$path';
    final uri = Uri.parse('$base$cleanPath');
    if (query == null || query.isEmpty) return uri;
    final qp = <String, String>{};
    query.forEach((k, v) {
      if (v != null && v.toString().isNotEmpty) qp[k] = v.toString();
    });
    return uri.replace(queryParameters: {...uri.queryParameters, ...qp});
  }

  Future<Map<String, dynamic>> checkHealth({
    String? customBaseUrl,
    bool isCloudPos = false,
  }) async {
    final base = customBaseUrl != null ? _normalizeBaseUrl(customBaseUrl) : activeBaseUrl;
    if (base.isEmpty) throw ApiException(0, 'الرابط فارغ');
    final sw = Stopwatch()..start();
    try {
      final res = await _http
          .get(Uri.parse('$base/healthz'), headers: _headers(withAuth: false))
          .timeout(const Duration(seconds: 15));
      sw.stop();
      final decoded = _tryDecode(res.body);
      if (res.statusCode >= 200 && res.statusCode < 300) {
        return {'ok': true, 'latencyMs': sw.elapsedMilliseconds, 'data': decoded};
      }
      if (isCloudPos && (res.statusCode == 404 || res.statusCode == 405)) {
        final sw2 = Stopwatch()..start();
        final probe = await _http
            .get(Uri.parse('$base/currencies'), headers: _headers(withAuth: true, baseUrl: base))
            .timeout(const Duration(seconds: 15));
        sw2.stop();
        if ((probe.statusCode >= 200 && probe.statusCode < 300) || probe.statusCode == 401) {
          return {'ok': true, 'latencyMs': sw2.elapsedMilliseconds, 'data': {'status': 'ok'}};
        }
      }
      throw ApiException(res.statusCode, _extractError(decoded, 'فشل الاتصال (${res.statusCode})'));
    } on TimeoutException {
      throw ApiException(408, 'انتهت مهلة الاتصال بالخادم (تأكد أن الجهاز والـ Tunnel يعملان)');
    } catch (e) {
      if (e is ApiException) rethrow;
      throw ApiException(0, 'تعذر الوصول للخادم: $e');
    }
  }

  Future<Map<String, dynamic>> _directLoginForBase(
    String baseUrl,
    String username,
    String password, {
    bool saveCreds = true,
    bool forCloudOnly = false,
  }) async {
    final clean = _normalizeBaseUrl(baseUrl);
    if (clean.isEmpty) throw ApiException(0, 'رابط الخادم فارغ');
    final res = await _http
        .post(
          Uri.parse('$clean/auth/login'),
          headers: _headers(withAuth: false, baseUrl: clean),
          body: jsonEncode({'username': username.trim(), 'password': password}),
        )
        .timeout(const Duration(seconds: 16));
    final parsed = _handleResponse(res);
    final token = (parsed is Map ? (parsed['token'] ?? '') : '').toString();
    final user = (parsed is Map && parsed['user'] is Map<String, dynamic>)
        ? (parsed['user'] as Map<String, dynamic>)
        : <String, dynamic>{'username': username.trim()};
    if (token.isEmpty) throw ApiException(500, 'لم يتم استلام رمز الدخول من الخادم');
    await saveSession(token, user, forBaseUrl: clean);
    if (saveCreds) {
      await saveCredentials(username, password, forCloudOnly: forCloudOnly);
    }
    return user;
  }

  Future<Map<String, dynamic>> loginToServer(
    String baseUrl,
    String username,
    String password, {
    bool forCloudOnly = false,
  }) async {
    final clean = _normalizeBaseUrl(baseUrl);
    final user = await _directLoginForBase(
      clean,
      username,
      password,
      saveCreds: true,
      forCloudOnly: forCloudOnly,
    );
    if (!forCloudOnly && hasCloudPosUrl && !_isCloudBase(clean)) {
      unawaited(_attemptAutoRelogin(_cloudPosUrl));
    }
    return user;
  }

  Future<Map<String, dynamic>> login(String username, String password) async {
    final res = await post(
      '/auth/login',
      {'username': username.trim(), 'password': password},
      withAuth: false,
      bypassCircuit: true,
    );
    final token = (res['token'] ?? '').toString();
    final user = (res['user'] is Map<String, dynamic>)
        ? (res['user'] as Map<String, dynamic>)
        : <String, dynamic>{'username': username.trim()};
    if (token.isEmpty) throw ApiException(500, 'لم يتم استلام رمز الدخول من الخادم');
    final baseUsed = activeBaseUrl;
    await saveSession(token, user, forBaseUrl: baseUsed);
    await saveCredentials(username, password, forCloudOnly: false);
    if (hasCloudPosUrl && !_isCloudBase(baseUsed)) {
      unawaited(_attemptAutoRelogin(_cloudPosUrl));
    }
    return user;
  }

  /// Single-flight silent re-login against [baseUrl] when a server returns 401
  /// (e.g., switching between Local/Tunnel and Cloud pos-api with different JWT secrets).
  Future<bool> _attemptAutoRelogin(String baseUrl) async {
    final clean = _normalizeBaseUrl(baseUrl);
    if (clean.isEmpty) return false;
    final existing = _reloginInFlight[clean];
    if (existing != null) return existing;

    final fut = () async {
      final isCloud = _isCloudBase(clean);
      final candidates = <List<String>>[];
      if (isCloud) {
        if (_cloudUsername != null && _cloudUsername!.isNotEmpty && _cloudPassword != null && _cloudPassword!.isNotEmpty) {
          candidates.add([_cloudUsername!, _cloudPassword!]);
        }
        if (_savedUsername != null && _savedUsername!.isNotEmpty && _savedPassword != null && _savedPassword!.isNotEmpty) {
          candidates.add([_savedUsername!, _savedPassword!]);
        }
      } else {
        if (_savedUsername != null && _savedUsername!.isNotEmpty && _savedPassword != null && _savedPassword!.isNotEmpty) {
          candidates.add([_savedUsername!, _savedPassword!]);
        }
        if (_cloudUsername != null && _cloudUsername!.isNotEmpty && _cloudPassword != null && _cloudPassword!.isNotEmpty) {
          candidates.add([_cloudUsername!, _cloudPassword!]);
        }
      }
      for (final creds in candidates) {
        try {
          await _directLoginForBase(clean, creds[0], creds[1], saveCreds: false);
          return true;
        } catch (_) {}
      }
      return false;
    }();

    _reloginInFlight[clean] = fut;
    try {
      return await fut;
    } finally {
      _reloginInFlight.remove(clean);
    }
  }

  ApiException _build401Exception(String baseUrl, dynamic decoded) {
    final baseMsg = _extractError(decoded, 'انتهت الجلسة، يرجى تسجيل الدخول مجدداً');
    if (_isCloudBase(baseUrl) && !hasSavedCredentials) {
      return ApiException(
        401,
        'جلسة السحابي غير مفعّلة بعد — اضغط زر الخادم بالأعلى لتسجيل الدخول مرة واحدة',
        decoded,
      );
    }
    return ApiException(401, baseMsg, decoded);
  }

  void _markOnlineFromBase(String baseUsed) {
    final clean = _normalizeBaseUrl(baseUsed);
    if (clean == _normalizeBaseUrl(_lanUrl) && clean.isNotEmpty) {
      _setActiveRoute(ActiveRouteState.lan);
    } else if (hasCloudPosUrl && clean == _normalizeBaseUrl(_cloudPosUrl)) {
      _setActiveRoute(ActiveRouteState.cloudPos);
    } else {
      _setActiveRoute(ActiveRouteState.tunnel);
    }
  }

  String? _nextAutoFallbackBase(String currentBase, Set<String> visited) {
    if (_connectionMode != ConnectionMode.auto) return null;
    final cleanCurrent = _normalizeBaseUrl(currentBase);
    final lan = _normalizeBaseUrl(_lanUrl);
    final tunnel = _normalizeBaseUrl(_tunnelUrl);
    final cloud = canUseCloudPosFallback ? _normalizeBaseUrl(_cloudPosUrl) : '';

    if (cleanCurrent == lan) {
      if (tunnel.isNotEmpty && !visited.contains(tunnel)) return tunnel;
      if (cloud.isNotEmpty && !visited.contains(cloud)) return cloud;
      return null;
    }
    if (cleanCurrent == tunnel) {
      if (cloud.isNotEmpty && !visited.contains(cloud)) return cloud;
      return null;
    }
    return null;
  }

  Future<dynamic> get(
    String path, {
    Map<String, dynamic>? query,
    bool withAuth = true,
    Duration timeout = const Duration(seconds: 25),
    int retries = 1,
    bool bypassCircuit = false,
  }) async {
    if (!bypassCircuit && isCircuitOpen) {
      throw ApiException(503, 'الخادم غير متصل حالياً — يتم العمل بالوضع المحلي');
    }

    String currentBase = activeBaseUrl;
    final visitedBases = <String>{_normalizeBaseUrl(currentBase)};
    final retriedAuthBases = <String>{};
    Object? lastErr;

    for (int attempt = 0; attempt <= retries; attempt++) {
      final uri = _buildUri(path, query, currentBase);
      try {
        final isLanBase = currentBase == _normalizeBaseUrl(_lanUrl);
        final effectiveTimeout = isLanBase ? const Duration(seconds: 16) : timeout;
        final reqHeaders = _headers(withAuth: withAuth, baseUrl: currentBase);
        final etagKey = uri.toString();
        final cachedEtag = _etagCache[etagKey];
        if (cachedEtag != null && cachedEtag.isNotEmpty && _etagBodyCache.containsKey(etagKey)) {
          reqHeaders['If-None-Match'] = cachedEtag;
        }
        final res = await _http.get(uri, headers: reqHeaders).timeout(effectiveTimeout);

        if (res.statusCode == 304 && _etagBodyCache.containsKey(etagKey)) {
          _resetCircuitBreaker(currentBase);
          return _etagBodyCache[etagKey];
        }

        if (res.statusCode == 401 && withAuth && !path.contains('/auth/login')) {
          _resetCircuitBreaker(currentBase);
          final normBase = _normalizeBaseUrl(currentBase);
          if (!retriedAuthBases.contains(normBase)) {
            retriedAuthBases.add(normBase);
            final refreshed = await _attemptAutoRelogin(currentBase);
            if (refreshed) {
              attempt--;
              continue;
            }
          }
          throw _build401Exception(currentBase, _tryDecode(res.body));
        }

        if (_isServerDownStatus(res.statusCode)) {
          final nextBase = _nextAutoFallbackBase(currentBase, visitedBases);
          if (nextBase != null) {
            visitedBases.add(nextBase);
            currentBase = nextBase;
            attempt = -1;
            continue;
          }
          if (attempt < retries) {
            await Future.delayed(Duration(milliseconds: 450 * (attempt + 1)));
            continue;
          }
          _tripCircuitBreaker();
          throw ApiException(res.statusCode, 'الخادم غير متاح حالياً (${res.statusCode})');
        }

        _resetCircuitBreaker(currentBase);
        final parsed = _handleResponse(res);
        final resEtag = (res.headers['etag'] ?? '').trim();
        if (resEtag.isNotEmpty) {
          if (_etagCache.length >= _maxEtagEntries && !_etagCache.containsKey(etagKey)) {
            final oldest = _etagCache.keys.first;
            _etagCache.remove(oldest);
            _etagBodyCache.remove(oldest);
          }
          _etagCache[etagKey] = resEtag;
          _etagBodyCache[etagKey] = parsed;
        }
        return parsed;
      } on TimeoutException catch (e) {
        lastErr = e;
        final nextBase = _nextAutoFallbackBase(currentBase, visitedBases);
        if (nextBase != null) {
          visitedBases.add(nextBase);
          currentBase = nextBase;
          attempt = -1;
          continue;
        }
        if (attempt < retries) {
          await Future.delayed(Duration(milliseconds: 450 * (attempt + 1)));
          continue;
        }
        _tripCircuitBreaker();
        throw ApiException(408, 'انتهت مهلة الطلب، تحقق من اتصال الخادم');
      } on SocketException catch (e) {
        lastErr = e;
        final nextBase = _nextAutoFallbackBase(currentBase, visitedBases);
        if (nextBase != null) {
          visitedBases.add(nextBase);
          currentBase = nextBase;
          attempt = -1;
          continue;
        }
        if (attempt < retries) {
          await Future.delayed(Duration(milliseconds: 500 * (attempt + 1)));
          continue;
        }
        _tripCircuitBreaker();
        throw ApiException(0, 'تعذر الاتصال بالخادم، يتم العمل بالوضع المحلي');
      } on http.ClientException catch (e) {
        lastErr = e;
        final nextBase = _nextAutoFallbackBase(currentBase, visitedBases);
        if (nextBase != null) {
          visitedBases.add(nextBase);
          currentBase = nextBase;
          attempt = -1;
          continue;
        }
        if (attempt < retries) {
          await Future.delayed(Duration(milliseconds: 500 * (attempt + 1)));
          continue;
        }
        _tripCircuitBreaker();
        throw ApiException(0, 'انقطع الاتصال بالخادم أثناء التحميل');
      } catch (e) {
        if (e is ApiException) rethrow;
        lastErr = e;
        if (attempt < retries) {
          await Future.delayed(Duration(milliseconds: 450 * (attempt + 1)));
          continue;
        }
        _tripCircuitBreaker();
        throw ApiException(0, 'خطأ في الاتصال بالخادم: $lastErr');
      }
    }
    _tripCircuitBreaker();
    throw ApiException(0, 'تعذر الاتصال بالخادم');
  }

  /// Lightweight Delta Sync via `GET /sync?last_sync=<timestamp>`.
  /// Downloads ONLY new/modified products, customers, and categories — super fast
  /// on Cloudflare Tunnel and LAN, and merges them into LocalDataStore.
  Future<int> syncCatalogDelta({bool force = false, bool silent = true}) async {
    await LocalDataStore.instance.init();
    if (!isLoggedIn) return 0;

    final minIntervalSec = _activeRoute == ActiveRouteState.lan ? 20 : 60;
    if (!force && _lastDeltaAttemptAt != null) {
      final elapsed = DateTime.now().difference(_lastDeltaAttemptAt!).inSeconds;
      if (elapsed < minIntervalSec && LocalDataStore.instance.products.isNotEmpty) {
        return 0;
      }
    }

    if (_activeDeltaSync != null) {
      return _activeDeltaSync!;
    }

    final completer = Completer<int>();
    _activeDeltaSync = completer.future;
    _lastDeltaAttemptAt = DateTime.now();

    try {
      final store = LocalDataStore.instance;
      final cursor = (store.products.isNotEmpty && store.lastSyncTime != null && store.lastSyncTime!.isNotEmpty)
          ? store.lastSyncTime!
          : '1970-01-01 00:00:00';

      final res = await get(
        '/sync',
        query: {'last_sync': cursor},
        timeout: const Duration(seconds: 28),
        retries: 1,
        bypassCircuit: force,
      );

      if (res is Map) {
        final data = res['data'] is Map ? Map<String, dynamic>.from(res['data']) : res;
        final prods = extractList(data['products']);
        final custs = extractList(data['customers']);
        final cats = extractList(data['categories']);
        final serverTime = (res['server_time'] ?? '').toString();

        final changes = await store.mergeSyncDelta(
          productsDelta: prods,
          customersDelta: custs,
          categoriesDelta: cats,
          serverTime: serverTime,
        );
        completer.complete(changes);
        return changes;
      }
      completer.complete(0);
      return 0;
    } catch (e) {
      if (!silent) {
        completer.completeError(e);
        rethrow;
      }
      completer.complete(0);
      return 0;
    } finally {
      _activeDeltaSync = null;
    }
  }

  /// Offline-First & Delta-Synced product loader:
  /// 1. Immediately returns cached local products in 0ms (no waiting, no UI freeze).
  /// 2. Runs lightweight `GET /sync?last_sync=...` to pull ONLY new/changed products,
  ///    customers, and categories over Cloudflare or LAN.
  /// 3. Falls back to `/products` only if `/sync` is unavailable or local catalog is still empty.
  Future<List<Map<String, dynamic>>> fetchProductsProgressive({
    required void Function(List<Map<String, dynamic>> items, bool isDone, bool fromCache) onUpdate,
    bool includeArchived = false,
  }) async {
    await LocalDataStore.instance.init();
    final store = LocalDataStore.instance;

    List<Map<String, dynamic>> currentProducts() {
      if (includeArchived) return store.products;
      return store.products.where((p) {
        final active = p['is_active'];
        final archived = p['is_archived'];
        if (archived == true || archived == 1 || archived == '1') return false;
        if (active == false || active == 0 || active == '0') return false;
        return true;
      }).toList();
    }

    final initial = currentProducts();
    if (initial.isNotEmpty) {
      onUpdate(initial, false, true);
    }

    // Try ultra-light Delta Sync first
    try {
      await syncCatalogDelta(force: initial.isEmpty, silent: false);
      final updated = currentProducts();
      if (updated.isNotEmpty) {
        onUpdate(updated, true, false);
        // If any bundle product lacks computed bundle stock from /sync, refresh from /products in background
        final needsBundleStock = updated.any((p) {
          final isB = p['is_bundle'] == true || p['is_bundle'] == 1 || p['is_bundle']?.toString() == '1';
          if (!isB) return false;
          final hasCompStock = p['available_bundle_qty'] != null ||
              p['available_bundles'] != null ||
              p['bundle_stock'] != null ||
              p['bundle_available'] != null ||
              p['available_qty'] != null ||
              p['available_quantity'] != null ||
              p['computed_stock'] != null;
          final rawStock = (p['stock_quantity'] is num) ? (p['stock_quantity'] as num).toDouble() : (double.tryParse('${p['stock_quantity'] ?? 0}') ?? 0.0);
          return !hasCompStock && rawStock <= 0;
        });
        if (needsBundleStock) {
          unawaited(() async {
            try {
              final res = await get(
                '/products',
                query: {'page': 1, 'limit': 5000, if (includeArchived) 'include_archived': 1},
                retries: 1,
              );
              final fullList = extractList(res);
              if (fullList.isNotEmpty) {
                await store.replaceProducts(fullList);
                onUpdate(currentProducts(), true, false);
              }
            } catch (_) {}
          }());
        }
        return updated;
      }
    } catch (_) {
      // If offline and we have local products, finish cleanly without error!
      if (initial.isNotEmpty) {
        onUpdate(initial, true, true);
        return initial;
      }
    }

    // Fallback to /products only if local store is still empty and server is reachable
    try {
      final res = await get(
        '/products',
        query: {
          'page': 1,
          'limit': 5000,
          if (includeArchived) 'include_archived': 1,
        },
        retries: 1,
      );
      final list = extractList(res);
      if (list.isNotEmpty) {
        await store.replaceProducts(list);
      }
      final finalList = currentProducts();
      onUpdate(finalList, true, false);
      return finalList;
    } catch (e) {
      if (initial.isNotEmpty) {
        onUpdate(initial, true, true);
        return initial;
      }
      rethrow;
    }
  }

  Future<List<Map<String, dynamic>>> searchProductsRemote(String query, {bool includeArchived = false}) async {
    final q = query.trim();
    if (q.isEmpty) return [];
    final params = <String, dynamic>{'search': q, 'limit': 60};
    if (includeArchived) params['include_archived'] = 1;
    final res = await get('/products', query: params, retries: 0);
    return extractList(res);
  }

  Future<dynamic> post(
    String path,
    Map<String, dynamic> body, {
    bool withAuth = true,
    String? operationId,
    bool bypassCircuit = false,
  }) async {
    if (!bypassCircuit && isCircuitOpen) {
      throw ApiException(503, 'الخادم غير متصل حالياً — يتم الحفظ بالوضع المحلي');
    }

    String currentBase = activeBaseUrl;
    final visitedBases = <String>{_normalizeBaseUrl(currentBase)};
    final retriedAuthBases = <String>{};
    for (int attempt = 0; attempt < 4; attempt++) {
      final uri = _buildUri(path, null, currentBase);
      final isLanBase = currentBase == _normalizeBaseUrl(_lanUrl);
      try {
        final res = await _http
            .post(
              uri,
              headers: _headers(withAuth: withAuth, operationId: operationId, baseUrl: currentBase),
              body: jsonEncode(body),
            )
            .timeout(Duration(seconds: isLanBase ? 12 : 16));

        if (res.statusCode == 401 && withAuth && !path.contains('/auth/login')) {
          _resetCircuitBreaker(currentBase);
          final normBase = _normalizeBaseUrl(currentBase);
          if (!retriedAuthBases.contains(normBase)) {
            retriedAuthBases.add(normBase);
            final refreshed = await _attemptAutoRelogin(currentBase);
            if (refreshed) continue;
          }
          throw _build401Exception(currentBase, _tryDecode(res.body));
        }

        if (_isServerDownStatus(res.statusCode)) {
          final nextBase = _nextAutoFallbackBase(currentBase, visitedBases);
          if (nextBase != null) {
            visitedBases.add(nextBase);
            currentBase = nextBase;
            continue;
          }
          _tripCircuitBreaker();
          throw ApiException(res.statusCode, 'الخادم غير متاح حالياً (${res.statusCode})');
        }

        _resetCircuitBreaker(currentBase);
        return _handleResponse(res);
      } on SocketException catch (e) {
        final nextBase = _nextAutoFallbackBase(currentBase, visitedBases);
        if (nextBase != null) {
          visitedBases.add(nextBase);
          currentBase = nextBase;
          continue;
        }
        _tripCircuitBreaker();
        throw ApiException(0, 'تعذر الاتصال بالخادم: $e');
      } on TimeoutException {
        if (operationId != null && operationId.trim().isNotEmpty) {
          final nextBase = _nextAutoFallbackBase(currentBase, visitedBases);
          if (nextBase != null) {
            visitedBases.add(nextBase);
            currentBase = nextBase;
            continue;
          }
        }
        _tripCircuitBreaker();
        throw ApiException(408, 'انتهت مهلة الإرسال، تحقق قبل إعادة المحاولة');
      } catch (e) {
        if (e is ApiException) rethrow;
        _tripCircuitBreaker();
        throw ApiException(0, 'خطأ في الاتصال بالخادم: $e');
      }
    }
    _tripCircuitBreaker();
    throw ApiException(0, 'تعذر الاتصال بالخادم');
  }

  Future<dynamic> put(
    String path,
    Map<String, dynamic> body, {
    String? operationId,
    bool bypassCircuit = false,
  }) async {
    if (!bypassCircuit && isCircuitOpen) {
      throw ApiException(503, 'الخادم غير متصل حالياً — يتم الحفظ بالوضع المحلي');
    }

    String currentBase = activeBaseUrl;
    final visitedBases = <String>{_normalizeBaseUrl(currentBase)};
    final retriedAuthBases = <String>{};
    for (int attempt = 0; attempt < 4; attempt++) {
      final uri = _buildUri(path, null, currentBase);
      final isLanBase = currentBase == _normalizeBaseUrl(_lanUrl);
      try {
        final res = await _http
            .put(
              uri,
              headers: _headers(operationId: operationId, baseUrl: currentBase),
              body: jsonEncode(body),
            )
            .timeout(Duration(seconds: isLanBase ? 12 : 16));

        if (res.statusCode == 401) {
          _resetCircuitBreaker(currentBase);
          final normBase = _normalizeBaseUrl(currentBase);
          if (!retriedAuthBases.contains(normBase)) {
            retriedAuthBases.add(normBase);
            final refreshed = await _attemptAutoRelogin(currentBase);
            if (refreshed) continue;
          }
          throw _build401Exception(currentBase, _tryDecode(res.body));
        }

        if (_isServerDownStatus(res.statusCode)) {
          final nextBase = _nextAutoFallbackBase(currentBase, visitedBases);
          if (nextBase != null) {
            visitedBases.add(nextBase);
            currentBase = nextBase;
            continue;
          }
          _tripCircuitBreaker();
          throw ApiException(res.statusCode, 'الخادم غير متاح حالياً (${res.statusCode})');
        }

        _resetCircuitBreaker(currentBase);
        return _handleResponse(res);
      } on SocketException catch (e) {
        final nextBase = _nextAutoFallbackBase(currentBase, visitedBases);
        if (nextBase != null) {
          visitedBases.add(nextBase);
          currentBase = nextBase;
          continue;
        }
        _tripCircuitBreaker();
        throw ApiException(0, 'تعذر الاتصال بالخادم: $e');
      } on TimeoutException {
        _tripCircuitBreaker();
        throw ApiException(408, 'انتهت مهلة التحديث');
      } catch (e) {
        if (e is ApiException) rethrow;
        _tripCircuitBreaker();
        throw ApiException(0, 'خطأ في الاتصال بالخادم: $e');
      }
    }
    _tripCircuitBreaker();
    throw ApiException(0, 'تعذر الاتصال بالخادم');
  }

  Future<dynamic> delete(
    String path, {
    String? operationId,
    bool bypassCircuit = false,
  }) async {
    if (!bypassCircuit && isCircuitOpen) {
      throw ApiException(503, 'الخادم غير متصل حالياً — تعذر تنفيذ الحذف');
    }

    String currentBase = activeBaseUrl;
    final visitedBases = <String>{_normalizeBaseUrl(currentBase)};
    final retriedAuthBases = <String>{};
    for (int attempt = 0; attempt < 4; attempt++) {
      final uri = _buildUri(path, null, currentBase);
      final isLanBase = currentBase == _normalizeBaseUrl(_lanUrl);
      try {
        final res = await _http
            .delete(uri, headers: _headers(operationId: operationId, baseUrl: currentBase))
            .timeout(Duration(seconds: isLanBase ? 12 : 16));

        if (res.statusCode == 401) {
          _resetCircuitBreaker(currentBase);
          final normBase = _normalizeBaseUrl(currentBase);
          if (!retriedAuthBases.contains(normBase)) {
            retriedAuthBases.add(normBase);
            final refreshed = await _attemptAutoRelogin(currentBase);
            if (refreshed) continue;
          }
          throw _build401Exception(currentBase, _tryDecode(res.body));
        }

        if (_isServerDownStatus(res.statusCode)) {
          final nextBase = _nextAutoFallbackBase(currentBase, visitedBases);
          if (nextBase != null) {
            visitedBases.add(nextBase);
            currentBase = nextBase;
            continue;
          }
          _tripCircuitBreaker();
          throw ApiException(res.statusCode, 'الخادم غير متاح حالياً (${res.statusCode})');
        }

        _resetCircuitBreaker(currentBase);
        return _handleResponse(res);
      } on SocketException catch (e) {
        final nextBase = _nextAutoFallbackBase(currentBase, visitedBases);
        if (nextBase != null) {
          visitedBases.add(nextBase);
          currentBase = nextBase;
          continue;
        }
        _tripCircuitBreaker();
        throw ApiException(0, 'تعذر الاتصال بالخادم: $e');
      } on TimeoutException {
        _tripCircuitBreaker();
        throw ApiException(408, 'انتهت مهلة الحذف');
      } catch (e) {
        if (e is ApiException) rethrow;
        _tripCircuitBreaker();
        throw ApiException(0, 'خطأ في الاتصال بالخادم: $e');
      }
    }
    _tripCircuitBreaker();
    throw ApiException(0, 'تعذر الاتصال بالخادم');
  }

  dynamic _handleResponse(http.Response res) {
    final decoded = _tryDecode(res.body);
    if (res.statusCode >= 200 && res.statusCode < 300) return decoded;
    if (res.statusCode == 401) {
      throw ApiException(401, _extractError(decoded, 'انتهت الجلسة، يرجى تسجيل الدخول مجدداً'), decoded);
    }
    throw ApiException(res.statusCode, _extractError(decoded, 'حدث خطأ في الخادم (${res.statusCode})'), decoded);
  }

  dynamic _tryDecode(String body) {
    if (body.trim().isEmpty) return {};
    try {
      return jsonDecode(body);
    } catch (_) {
      return {'raw': body};
    }
  }

  String _extractError(dynamic decoded, String fallback) {
    if (decoded is Map) {
      for (final k in ['error', 'message', 'detail']) {
        final v = decoded[k];
        if (v != null && v.toString().trim().isNotEmpty) return v.toString().trim();
      }
    }
    return fallback;
  }

  static List<Map<String, dynamic>> extractList(dynamic data,
      [List<String> keys = const [
        'data',
        'items',
        'rows',
        'notifications',
        'products',
        'orders',
        'expenses',
        'wallets',
        'customers',
        'drivers',
        'currencies',
        'categories',
        'sales',
        'transactions',
        'suggestions',
        'suppliers',
      ]]) {
    if (data is List) {
      return data.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    }
    if (data is Map) {
      for (final k in keys) {
        final val = data[k];
        if (val is List) {
          return val.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
        }
      }
    }
    return [];
  }
}
