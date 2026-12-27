import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class ApiException implements Exception {
  final int statusCode;
  final String message;
  final dynamic body;

  ApiException(this.statusCode, this.message, [this.body]);

  @override
  String toString() => message;
}

class ApiClient {
  ApiClient._internal();
  static final ApiClient instance = ApiClient._internal();

  static const _keyTunnelUrl = 'pos_tunnel_url';
  static const _keyLanUrl = 'pos_lan_url';
  static const _keyUseLan = 'pos_use_lan';
  static const _keyToken = 'pos_jwt_token';
  static const _keyUserJson = 'pos_user_json';
  static const _keyShopName = 'pos_shop_name';
  static const _keyShopPhone = 'pos_shop_phone';
  static const _keyShopAddress = 'pos_shop_address';
  static const _keyInvoiceFooter = 'pos_invoice_footer';

  final FlutterSecureStorage _secure = const FlutterSecureStorage();
  final http.Client _http = http.Client();
  final Map<String, dynamic> _memCache = {};

  static const String defaultTunnelUrl = 'https://cashier.ibnalmukhtar.com';
  static const String defaultLanUrl = 'http://192.168.1.102:3000';

  String _tunnelUrl = defaultTunnelUrl;
  String _lanUrl = defaultLanUrl;
  bool _useLan = false;
  String? _token;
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
  bool get useLan => _useLan;
  String? get token => _token;
  Map<String, dynamic>? get currentUser => _currentUser;
  bool get isLoggedIn => _token != null && _token!.isNotEmpty;

  String get activeBaseUrl {
    final raw = _useLan ? _lanUrl : _tunnelUrl;
    return _normalizeBaseUrl(raw);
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

  Future<void> init() async {
    final prefs = await SharedPreferences.getInstance();
    final savedTunnel = prefs.getString(_keyTunnelUrl);
    _tunnelUrl = (savedTunnel != null && savedTunnel.trim().isNotEmpty) ? savedTunnel : defaultTunnelUrl;
    final savedLan = prefs.getString(_keyLanUrl);
    _lanUrl = (savedLan != null && savedLan.trim().isNotEmpty) ? savedLan : defaultLanUrl;
    _useLan = prefs.getBool(_keyUseLan) ?? false;
    _token = await _secure.read(key: _keyToken);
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
      _shopSettingsLoaded = true;
    } catch (_) {}
  }

  Future<void> saveServerConfig({
    required String tunnelUrl,
    required String lanUrl,
    required bool useLan,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    _tunnelUrl = _normalizeBaseUrl(tunnelUrl);
    _lanUrl = _normalizeBaseUrl(lanUrl);
    _useLan = useLan;
    await prefs.setString(_keyTunnelUrl, _tunnelUrl);
    await prefs.setString(_keyLanUrl, _lanUrl);
    await prefs.setBool(_keyUseLan, _useLan);
  }

  Future<void> saveSession(String token, Map<String, dynamic> user) async {
    _token = token;
    _currentUser = user;
    await _secure.write(key: _keyToken, value: token);
    await _secure.write(key: _keyUserJson, value: jsonEncode(user));
  }

  Future<void> logout() async {
    _token = null;
    _currentUser = null;
    _memCache.clear();
    await _secure.delete(key: _keyToken);
    await _secure.delete(key: _keyUserJson);
  }

  // ---- Local + Memory Instant Cache ----
  Future<void> saveCache(String key, dynamic data) async {
    _memCache[key] = data;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('cache_v1_$key', jsonEncode(data));
    } catch (_) {}
  }

  Future<dynamic> loadCache(String key) async {
    if (_memCache.containsKey(key)) return _memCache[key];
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('cache_v1_$key');
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        _memCache[key] = decoded;
        return decoded;
      }
    } catch (_) {}
    return null;
  }

  List<Map<String, dynamic>>? getMemoryCacheList(String key) {
    final val = _memCache[key];
    if (val is List) {
      return val.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
    }
    return null;
  }

  Map<String, String> _headers({bool withAuth = true}) {
    final h = <String, String>{
      'Content-Type': 'application/json; charset=utf-8',
      'Accept': 'application/json',
      'Accept-Encoding': 'gzip',
      'Connection': 'keep-alive',
    };
    if (withAuth && _token != null && _token!.isNotEmpty) {
      h['Authorization'] = 'Bearer $_token';
    }
    return h;
  }

  Uri _buildUri(String path, [Map<String, dynamic>? query]) {
    final base = activeBaseUrl;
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

  Future<Map<String, dynamic>> checkHealth({String? customBaseUrl}) async {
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
      throw ApiException(res.statusCode, _extractError(decoded, 'فشل الاتصال (${res.statusCode})'));
    } on TimeoutException {
      throw ApiException(408, 'انتهت مهلة الاتصال بالخادم (تأكد أن الجهاز والـ Tunnel يعملان)');
    } catch (e) {
      if (e is ApiException) rethrow;
      throw ApiException(0, 'تعذر الوصول للخادم: $e');
    }
  }

  Future<Map<String, dynamic>> login(String username, String password) async {
    final res = await post('/auth/login', {'username': username.trim(), 'password': password}, withAuth: false);
    final token = (res['token'] ?? '').toString();
    final user = (res['user'] is Map<String, dynamic>)
        ? (res['user'] as Map<String, dynamic>)
        : <String, dynamic>{'username': username.trim()};
    if (token.isEmpty) throw ApiException(500, 'لم يتم استلام رمز الدخول من الخادم');
    await saveSession(token, user);
    return user;
  }

  Future<dynamic> get(
    String path, {
    Map<String, dynamic>? query,
    bool withAuth = true,
    Duration timeout = const Duration(seconds: 40),
    int retries = 2,
  }) async {
    final uri = _buildUri(path, query);
    Object? lastErr;
    for (int attempt = 0; attempt <= retries; attempt++) {
      try {
        final res = await _http.get(uri, headers: _headers(withAuth: withAuth)).timeout(timeout);
        if ((res.statusCode == 502 || res.statusCode == 503 || res.statusCode == 504) && attempt < retries) {
          await Future.delayed(Duration(milliseconds: 600 * (attempt + 1)));
          continue;
        }
        return _handleResponse(res);
      } on TimeoutException catch (e) {
        lastErr = e;
        if (attempt < retries) {
          await Future.delayed(Duration(milliseconds: 600 * (attempt + 1)));
          continue;
        }
        throw ApiException(408, 'انتهت مهلة الطلب، تحقق من سرعة الاتصال');
      } on SocketException catch (e) {
        lastErr = e;
        if (attempt < retries) {
          await Future.delayed(Duration(milliseconds: 700 * (attempt + 1)));
          continue;
        }
        throw ApiException(0, 'تعذر الاتصال بالخادم، تحقق من الإنترنت أو قناة Cloudflare');
      } on http.ClientException catch (e) {
        lastErr = e;
        if (attempt < retries) {
          await Future.delayed(Duration(milliseconds: 700 * (attempt + 1)));
          continue;
        }
        throw ApiException(0, 'انقطع الاتصال بالخادم أثناء التحميل، أعد المحاولة');
      } catch (e) {
        if (e is ApiException) rethrow;
        lastErr = e;
        if (attempt < retries) {
          await Future.delayed(Duration(milliseconds: 600 * (attempt + 1)));
          continue;
        }
        throw ApiException(0, 'خطأ في الاتصال بالخادم: $lastErr');
      }
    }
    throw ApiException(0, 'تعذر الاتصال بالخادم');
  }

  /// Full smooth product loading (matches the cloud web app):
  /// - Immediately shows cached products (if any) so UI opens with zero delay.
  /// - Fetches all products in one request (`limit=5000` + `include_archived=1` when requested)
  ///   so no products are ever skipped due to mismatched page limits.
  /// - If the server caps a page size, safely continues with consistent pagination.
  Future<List<Map<String, dynamic>>> fetchProductsProgressive({
    required void Function(List<Map<String, dynamic>> items, bool isDone, bool fromCache) onUpdate,
    bool includeArchived = false,
  }) async {
    final cacheKey = includeArchived ? 'products_catalog_all' : 'products_catalog';
    final cachedRaw = await loadCache(cacheKey);
    final cachedList = extractList(cachedRaw);
    if (cachedList.isNotEmpty) {
      onUpdate(cachedList, false, true);
    }

    final Map<int, Map<String, dynamic>> byId = {};
    final List<Map<String, dynamic>> merged = [];

    int addChunk(List<Map<String, dynamic>> chunk) {
      int added = 0;
      for (final p in chunk) {
        final id = int.tryParse((p['id'] ?? '').toString()) ?? 0;
        if (id > 0) {
          if (!byId.containsKey(id)) {
            byId[id] = p;
            merged.add(p);
            added++;
          } else {
            final idx = merged.indexWhere((e) => (int.tryParse((e['id'] ?? '').toString()) ?? 0) == id);
            if (idx >= 0) merged[idx] = p;
            byId[id] = p;
          }
        } else {
          merged.add(p);
          added++;
        }
      }
      return added;
    }

    try {
      const bulkLimit = 5000;
      final baseQuery = <String, dynamic>{
        'limit': bulkLimit,
        if (includeArchived) 'include_archived': 1,
      };
      final firstRes = await get('/products', query: {...baseQuery, 'page': 1}, retries: 2);
      final firstList = extractList(firstRes);
      addChunk(firstList);

      // Extract total count if the backend returns pagination metadata
      int? totalFromServer;
      if (firstRes is Map) {
        final rawTotal = firstRes['total'] ?? firstRes['total_count'] ?? (firstRes['pagination'] is Map ? firstRes['pagination']['total'] : null);
        if (rawTotal != null) totalFromServer = int.tryParse(rawTotal.toString());
      }

      // Done if backend returned fewer than limit and not capped below totalFromServer
      final serverCapped = totalFromServer != null && merged.length < totalFromServer;
      if (!serverCapped && firstList.length < bulkLimit) {
        onUpdate(List<Map<String, dynamic>>.from(merged), true, false);
        if (merged.isNotEmpty) {
          unawaited(saveCache(cacheKey, merged));
        }
        return merged;
      }

      // Otherwise, paginate with the EXACT page size the server returned so zero rows are skipped
      final pageSize = firstList.isNotEmpty ? firstList.length : 500;
      onUpdate(List<Map<String, dynamic>>.from(merged), false, false);

      for (int page = 2; page <= 30; page++) {
        try {
          final res = await get(
            '/products',
            query: {
              'page': page,
              'limit': pageSize,
              if (includeArchived) 'include_archived': 1,
            },
            retries: 1,
          );
          final chunk = extractList(res);
          if (chunk.isEmpty) break;
          final added = addChunk(chunk);
          if (added == 0) break; // Backend ignored `page`; avoid infinite duplicate loop
          final reachedTotal = totalFromServer != null && merged.length >= totalFromServer;
          final done = reachedTotal || chunk.length < pageSize;
          onUpdate(List<Map<String, dynamic>>.from(merged), done, false);
          if (done) break;
        } catch (_) {
          break;
        }
      }

      onUpdate(List<Map<String, dynamic>>.from(merged), true, false);
      if (merged.isNotEmpty) {
        unawaited(saveCache(cacheKey, merged));
      }
      return merged;
    } catch (e) {
      if (cachedList.isNotEmpty) {
        onUpdate(cachedList, true, true);
        return cachedList;
      }
      rethrow;
    }
  }

  Future<List<Map<String, dynamic>>> searchProductsRemote(String query, {bool includeArchived = false}) async {
    final q = query.trim();
    if (q.isEmpty) return [];
    final params = <String, dynamic>{'search': q, 'limit': 60};
    if (includeArchived) params['include_archived'] = 1;
    final res = await get('/products', query: params, retries: 1);
    return extractList(res);
  }

  Future<dynamic> post(String path, Map<String, dynamic> body, {bool withAuth = true}) async {
    final uri = _buildUri(path);
    try {
      final res = await _http
          .post(uri, headers: _headers(withAuth: withAuth), body: jsonEncode(body))
          .timeout(const Duration(seconds: 35));
      return _handleResponse(res);
    } on TimeoutException {
      throw ApiException(408, 'انتهت مهلة الإرسال، تحقق قبل إعادة المحاولة');
    } catch (e) {
      if (e is ApiException) rethrow;
      throw ApiException(0, 'خطأ في الاتصال بالخادم: $e');
    }
  }

  Future<dynamic> put(String path, Map<String, dynamic> body) async {
    final uri = _buildUri(path);
    try {
      final res = await _http
          .put(uri, headers: _headers(), body: jsonEncode(body))
          .timeout(const Duration(seconds: 35));
      return _handleResponse(res);
    } on TimeoutException {
      throw ApiException(408, 'انتهت مهلة التحديث');
    } catch (e) {
      if (e is ApiException) rethrow;
      throw ApiException(0, 'خطأ في الاتصال بالخادم: $e');
    }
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
