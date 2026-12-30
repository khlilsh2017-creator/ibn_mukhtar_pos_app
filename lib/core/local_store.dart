import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Top-level isolate helpers for non-blocking JSON decode/encode.
dynamic _decodeJsonIsolate(String raw) => jsonDecode(raw);
String _encodeJsonIsolate(dynamic data) => jsonEncode(data);

/// High-speed Local-First disk + memory store with Delta Sync support.
/// Stores products, customers, categories, recent orders, recent sales, and
/// reference metadata (drivers, wallets, currencies) in separate JSON files
/// inside the app's private documents directory, parsed on background Isolates.
class LocalDataStore extends ChangeNotifier {
  LocalDataStore._();
  static final LocalDataStore instance = LocalDataStore._();

  static const _kLastSyncTime = 'delta_last_sync_time_v3';
  static const _kLastSyncEpochMs = 'delta_last_sync_epoch_v3';

  Directory? _storeDir;
  bool _initialized = false;

  String? _lastSyncTime;
  int _lastSyncEpochMs = 0;

  final Map<int, Map<String, dynamic>> _productsById = {};
  final Map<int, Map<String, dynamic>> _customersById = {};
  final Map<int, Map<String, dynamic>> _categoriesById = {};

  List<Map<String, dynamic>> _products = [];
  List<Map<String, dynamic>> _customers = [];
  List<Map<String, dynamic>> _categories = [];
  List<Map<String, dynamic>> _recentOrders = [];
  List<Map<String, dynamic>> _recentSales = [];
  List<Map<String, dynamic>> _drivers = [];
  List<Map<String, dynamic>> _wallets = [];
  List<Map<String, dynamic>> _currencies = [];

  bool get isInitialized => _initialized;
  String? get lastSyncTime => _lastSyncTime;
  int get lastSyncEpochMs => _lastSyncEpochMs;

  List<Map<String, dynamic>> get products => _products;
  List<Map<String, dynamic>> get customers => _customers;
  List<Map<String, dynamic>> get categories => _categories;
  List<Map<String, dynamic>> get recentOrders => _recentOrders;
  List<Map<String, dynamic>> get recentSales => _recentSales;
  List<Map<String, dynamic>> get drivers => _drivers;
  List<Map<String, dynamic>> get wallets => _wallets;
  List<Map<String, dynamic>> get currencies => _currencies;

  Future<Directory> _ensureDir() async {
    if (_storeDir != null) return _storeDir!;
    try {
      final docs = await getApplicationDocumentsDirectory();
      final dir = Directory('${docs.path}/pos_local_store_v2');
      if (!await dir.exists()) await dir.create(recursive: true);
      _storeDir = dir;
      return dir;
    } catch (_) {
      final tmp = Directory('${Directory.systemTemp.path}/pos_local_store_v2');
      if (!await tmp.exists()) await tmp.create(recursive: true);
      _storeDir = tmp;
      return tmp;
    }
  }

  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      _lastSyncTime = prefs.getString(_kLastSyncTime);
      _lastSyncEpochMs = prefs.getInt(_kLastSyncEpochMs) ?? 0;

      await _ensureDir();
      final results = await Future.wait([
        _readListFile('products.json'),
        _readListFile('customers.json'),
        _readListFile('categories.json'),
        _readListFile('orders.json'),
        _readListFile('sales.json'),
        _readListFile('drivers.json'),
        _readListFile('wallets.json'),
        _readListFile('currencies.json'),
      ]);

      _setProductsInMem(results[0]);
      _setCustomersInMem(results[1]);
      _setCategoriesInMem(results[2]);
      _recentOrders = results[3];
      _recentSales = results[4];
      _drivers = results[5];
      _wallets = results[6];
      _currencies = results[7];

      // One-time migration from legacy SharedPreferences product cache if new store is empty
      if (_products.isEmpty) {
        final legacyRaw = prefs.getString('cache_v1_products_catalog');
        if (legacyRaw != null && legacyRaw.isNotEmpty) {
          try {
            final decoded = await compute(_decodeJsonIsolate, legacyRaw);
            if (decoded is List) {
              final list = decoded.whereType<Map>().map((e) => _normalizeProduct(Map<String, dynamic>.from(e))).toList();
              if (list.isNotEmpty) {
                _setProductsInMem(list);
                unawaited(_writeListFile('products.json', _products));
              }
            }
          } catch (_) {}
        }
      }
      notifyListeners();
    } catch (_) {}
  }

  static int _toInt(dynamic v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    return int.tryParse((v ?? '').toString().trim()) ?? 0;
  }

  /// Normalizes product keys so both `/sync` (`price`, `cost`) and `/products`
  /// (`sale_price`, `sell_price`, `cost_price`) work identically across all screens.
  static Map<String, dynamic> _normalizeProduct(Map<String, dynamic> raw) {
    final m = Map<String, dynamic>.from(raw);
    final price = m['sale_price'] ?? m['sell_price'] ?? m['price'] ?? 0;
    final cost = m['cost_price'] ?? m['cost'] ?? m['purchase_price'] ?? 0;
    m['price'] = price;
    m['sale_price'] = price;
    m['sell_price'] = price;
    m['cost'] = cost;
    m['cost_price'] = cost;
    final rawMode = (m['variant_mode'] ?? '').toString().trim().toLowerCase();
    m['variant_mode'] = rawMode == 'variants' ? 'variants' : 'set';
    m['is_set'] = (m['is_set'] == true || _toInt(m['is_set']) == 1) ? 1 : 0;
    m['is_bundle'] = (m['is_bundle'] == true || _toInt(m['is_bundle']) == 1) ? 1 : 0;
    if (m['is_bundle'] == 1) {
      final bStock = m['available_bundle_qty'] ??
          m['available_bundles'] ??
          m['bundle_stock'] ??
          m['bundle_available'] ??
          m['available_qty'] ??
          m['available_quantity'] ??
          m['computed_stock'] ??
          m['effective_stock'] ??
          m['max_bundles'];
      if (bStock != null) {
        m['available_bundle_qty'] = bStock;
      }
    }
    return m;
  }

  void _setProductsInMem(List<Map<String, dynamic>> list) {
    _productsById.clear();
    final out = <Map<String, dynamic>>[];
    for (final raw in list) {
      final p = _normalizeProduct(raw);
      final id = _toInt(p['id']);
      if (id > 0) {
        _productsById[id] = p;
      } else {
        out.add(p);
      }
    }
    _products = [..._productsById.values, ...out];
  }

  void _setCustomersInMem(List<Map<String, dynamic>> list) {
    _customersById.clear();
    final out = <Map<String, dynamic>>[];
    for (final c in list) {
      final id = _toInt(c['id']);
      if (id > 0) {
        _customersById[id] = c;
      } else {
        out.add(c);
      }
    }
    _customers = [..._customersById.values, ...out];
  }

  void _setCategoriesInMem(List<Map<String, dynamic>> list) {
    _categoriesById.clear();
    final out = <Map<String, dynamic>>[];
    for (final c in list) {
      final id = _toInt(c['id']);
      if (id > 0) {
        _categoriesById[id] = c;
      } else {
        out.add(c);
      }
    }
    _categories = [..._categoriesById.values, ...out];
  }

  /// Merges incremental delta rows returned by `GET /sync?last_sync=...` into memory and disk.
  Future<int> mergeSyncDelta({
    required List<Map<String, dynamic>> productsDelta,
    required List<Map<String, dynamic>> customersDelta,
    required List<Map<String, dynamic>> categoriesDelta,
    String? serverTime,
  }) async {
    bool prodChanged = false;
    bool custChanged = false;
    bool catChanged = false;

    for (final raw in productsDelta) {
      final p = _normalizeProduct(raw);
      final id = _toInt(p['id']);
      if (id > 0) {
        final existing = _productsById[id];
        if (existing != null) {
          // Preserve any extra fields from full product fetch while updating changed fields
          final merged = Map<String, dynamic>.from(existing)..addAll(p);
          _productsById[id] = _normalizeProduct(merged);
        } else {
          _productsById[id] = p;
        }
        prodChanged = true;
      }
    }

    for (final c in customersDelta) {
      final id = _toInt(c['id']);
      if (id > 0) {
        final existing = _customersById[id];
        if (existing != null) {
          _customersById[id] = Map<String, dynamic>.from(existing)..addAll(c);
        } else {
          _customersById[id] = Map<String, dynamic>.from(c);
        }
        custChanged = true;
      }
    }

    for (final cat in categoriesDelta) {
      final id = _toInt(cat['id']);
      if (id > 0) {
        _categoriesById[id] = Map<String, dynamic>.from(cat);
        catChanged = true;
      }
    }

    if (prodChanged) {
      _products = _productsById.values.toList();
      unawaited(_writeListFile('products.json', _products));
    }
    if (custChanged) {
      _customers = _customersById.values.toList();
      unawaited(_writeListFile('customers.json', _customers));
    }
    if (catChanged) {
      _categories = _categoriesById.values.toList();
      unawaited(_writeListFile('categories.json', _categories));
    }

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    _lastSyncEpochMs = nowMs;
    if (serverTime != null && serverTime.trim().isNotEmpty) {
      _lastSyncTime = serverTime.trim();
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_lastSyncTime != null) await prefs.setString(_kLastSyncTime, _lastSyncTime!);
      await prefs.setInt(_kLastSyncEpochMs, _lastSyncEpochMs);
    } catch (_) {}

    final totalChanges = productsDelta.length + customersDelta.length + categoriesDelta.length;
    if (totalChanges > 0) notifyListeners();
    return totalChanges;
  }

  Future<void> replaceProducts(List<Map<String, dynamic>> list) async {
    _setProductsInMem(list);
    notifyListeners();
    unawaited(_writeListFile('products.json', _products));
  }

  Future<void> replaceCustomers(List<Map<String, dynamic>> list) async {
    _setCustomersInMem(list);
    notifyListeners();
    unawaited(_writeListFile('customers.json', _customers));
  }

  Future<void> saveRecentOrders(List<Map<String, dynamic>> list) async {
    _recentOrders = List<Map<String, dynamic>>.from(list.take(150));
    notifyListeners();
    unawaited(_writeListFile('orders.json', _recentOrders));
  }

  Future<void> saveRecentSales(List<Map<String, dynamic>> list) async {
    _recentSales = List<Map<String, dynamic>>.from(list.take(100));
    notifyListeners();
    unawaited(_writeListFile('sales.json', _recentSales));
  }

  Future<void> saveDrivers(List<Map<String, dynamic>> list) async {
    _drivers = List<Map<String, dynamic>>.from(list);
    unawaited(_writeListFile('drivers.json', _drivers));
  }

  Future<void> saveWallets(List<Map<String, dynamic>> list) async {
    _wallets = List<Map<String, dynamic>>.from(list);
    unawaited(_writeListFile('wallets.json', _wallets));
  }

  Future<void> saveCurrencies(List<Map<String, dynamic>> list) async {
    _currencies = List<Map<String, dynamic>>.from(list);
    unawaited(_writeListFile('currencies.json', _currencies));
  }

  Future<void> resetSyncCursor() async {
    _lastSyncTime = null;
    _lastSyncEpochMs = 0;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_kLastSyncTime);
      await prefs.remove(_kLastSyncEpochMs);
    } catch (_) {}
  }

  Future<List<Map<String, dynamic>>> _readListFile(String fileName) async {
    try {
      final dir = await _ensureDir();
      final f = File('${dir.path}/$fileName');
      if (!await f.exists()) return [];
      final raw = await f.readAsString();
      if (raw.trim().isEmpty) return [];
      final decoded = await compute(_decodeJsonIsolate, raw);
      if (decoded is List) {
        return decoded.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
      }
    } catch (_) {}
    return [];
  }

  Future<void> _writeListFile(String fileName, List<Map<String, dynamic>> list) async {
    try {
      final dir = await _ensureDir();
      final f = File('${dir.path}/$fileName');
      final encoded = await compute(_encodeJsonIsolate, list);
      await f.writeAsString(encoded, flush: true);
    } catch (_) {}
  }
}
