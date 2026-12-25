import 'dart:async';
import 'dart:convert';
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

  final FlutterSecureStorage _secure = const FlutterSecureStorage();

  String _tunnelUrl = '';
  String _lanUrl = 'http://192.168.1.100:3000';
  bool _useLan = false;
  String? _token;
  Map<String, dynamic>? _currentUser;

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
    _tunnelUrl = prefs.getString(_keyTunnelUrl) ?? '';
    _lanUrl = prefs.getString(_keyLanUrl) ?? 'http://192.168.1.100:3000';
    _useLan = prefs.getBool(_keyUseLan) ?? false;
    _token = await _secure.read(key: _keyToken);
    final userStr = await _secure.read(key: _keyUserJson);
    if (userStr != null && userStr.isNotEmpty) {
      try {
        _currentUser = jsonDecode(userStr) as Map<String, dynamic>;
      } catch (_) {}
    }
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

  Future<void> setConnectionMode(bool useLan) async {
    final prefs = await SharedPreferences.getInstance();
    _useLan = useLan;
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
    await _secure.delete(key: _keyToken);
    await _secure.delete(key: _keyUserJson);
  }

  Map<String, String> _headers({bool withAuth = true}) {
    final h = <String, String>{
      'Content-Type': 'application/json; charset=utf-8',
      'Accept': 'application/json',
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
      if (v != null && v.toString().isNotEmpty) {
        qp[k] = v.toString();
      }
    });
    return uri.replace(queryParameters: {...uri.queryParameters, ...qp});
  }

  Future<Map<String, dynamic>> checkHealth({String? customBaseUrl}) async {
    final base = customBaseUrl != null ? _normalizeBaseUrl(customBaseUrl) : activeBaseUrl;
    if (base.isEmpty) {
      throw ApiException(0, 'الرابط فارغ');
    }
    final sw = Stopwatch()..start();
    try {
      final res = await http
          .get(Uri.parse('$base/healthz'), headers: _headers(withAuth: false))
          .timeout(const Duration(seconds: 12));
      sw.stop();
      final decoded = _tryDecode(res.body);
      if (res.statusCode >= 200 && res.statusCode < 300) {
        return {
          'ok': true,
          'latencyMs': sw.elapsedMilliseconds,
          'data': decoded,
        };
      }
      throw ApiException(
        res.statusCode,
        _extractError(decoded, 'فشل الاتصال (${res.statusCode})'),
      );
    } on TimeoutException {
      throw ApiException(408, 'انتهت مهلة الاتصال بالخادم (تأكد أن الجهاز والـ Tunnel يعملان)');
    } catch (e) {
      if (e is ApiException) rethrow;
      throw ApiException(0, 'تعذر الوصول للخادم: $e');
    }
  }

  Future<Map<String, dynamic>> login(String username, String password) async {
    final res = await post(
      '/auth/login',
      {'username': username.trim(), 'password': password},
      withAuth: false,
    );
    final token = (res['token'] ?? '').toString();
    final user = (res['user'] is Map<String, dynamic>)
        ? (res['user'] as Map<String, dynamic>)
        : <String, dynamic>{'username': username.trim()};
    if (token.isEmpty) {
      throw ApiException(500, 'لم يتم استلام رمز الدخول من الخادم');
    }
    await saveSession(token, user);
    return user;
  }

  Future<dynamic> get(String path, {Map<String, dynamic>? query, bool withAuth = true}) async {
    final uri = _buildUri(path, query);
    try {
      final res = await http
          .get(uri, headers: _headers(withAuth: withAuth))
          .timeout(const Duration(seconds: 25));
      return _handleResponse(res);
    } on TimeoutException {
      throw ApiException(408, 'انتهت مهلة الطلب، تحقق من سرعة الاتصال');
    } catch (e) {
      if (e is ApiException) rethrow;
      throw ApiException(0, 'خطأ في الاتصال بالخادم: $e');
    }
  }

  Future<dynamic> post(String path, Map<String, dynamic> body, {bool withAuth = true}) async {
    final uri = _buildUri(path);
    try {
      final res = await http
          .post(uri, headers: _headers(withAuth: withAuth), body: jsonEncode(body))
          .timeout(const Duration(seconds: 30));
      return _handleResponse(res);
    } on TimeoutException {
      throw ApiException(408, 'انتهت مهلة الإرسال، يرجى التحقق قبل إعادة المحاولة');
    } catch (e) {
      if (e is ApiException) rethrow;
      throw ApiException(0, 'خطأ في الاتصال بالخادم: $e');
    }
  }

  Future<dynamic> put(String path, Map<String, dynamic> body) async {
    final uri = _buildUri(path);
    try {
      final res = await http
          .put(uri, headers: _headers(), body: jsonEncode(body))
          .timeout(const Duration(seconds: 30));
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
    if (res.statusCode >= 200 && res.statusCode < 300) {
      return decoded;
    }
    if (res.statusCode == 401) {
      throw ApiException(401, _extractError(decoded, 'انتهت الجلسة، يرجى تسجيل الدخول مجدداً'), decoded);
    }
    throw ApiException(
      res.statusCode,
      _extractError(decoded, 'حدث خطأ في الخادم (${res.statusCode})'),
      decoded,
    );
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
        if (v != null && v.toString().trim().isNotEmpty) {
          return v.toString().trim();
        }
      }
    }
    return fallback;
  }

  /// Helper to unwrap list responses that may come as `[...]` or `{data: [...]}` / `{items: [...]}` / `{orders: [...]}` / `{products: [...]}` / `{expenses: [...]}`
  static List<Map<String, dynamic>> extractList(dynamic data, [List<String> keys = const ['data', 'items', 'rows', 'products', 'orders', 'expenses', 'wallets', 'customers', 'drivers', 'currencies', 'sales', 'transactions']]) {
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
