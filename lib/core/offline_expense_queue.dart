import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'api_client.dart';

class OfflineExpenseItem {
  final String localId;
  final String operationId;
  String name;
  double amount;
  String paymentMethod; // cash | wallet | mixed
  String expenseType; // operating | ga
  int? currencyId;
  int? walletId;
  String walletName;
  double cashAmount;
  double walletAmount;
  String note;
  final String createdAt; // ISO-8601 timestamp
  String status; // pending | syncing | failed
  String? lastError;

  OfflineExpenseItem({
    required this.localId,
    required this.operationId,
    required this.name,
    required this.amount,
    required this.paymentMethod,
    required this.expenseType,
    this.currencyId,
    this.walletId,
    this.walletName = '',
    this.cashAmount = 0,
    this.walletAmount = 0,
    this.note = '',
    required this.createdAt,
    this.status = 'pending',
    this.lastError,
  });

  Map<String, dynamic> toStorageMap() => {
        'localId': localId,
        'operationId': operationId,
        'name': name,
        'amount': amount,
        'paymentMethod': paymentMethod,
        'expenseType': expenseType,
        'currencyId': currencyId,
        'walletId': walletId,
        'walletName': walletName,
        'cashAmount': cashAmount,
        'walletAmount': walletAmount,
        'note': note,
        'createdAt': createdAt,
        'status': status == 'syncing' ? 'pending' : status,
        'lastError': lastError,
      };

  factory OfflineExpenseItem.fromStorageMap(Map<String, dynamic> m) {
    final locId = (m['localId'] ?? '').toString();
    final rawOpId = (m['operationId'] ?? '').toString().trim();
    final resolvedOpId = rawOpId.isNotEmpty
        ? rawOpId
        : (locId.isNotEmpty
            ? 'exp_$locId'
            : 'exp_${DateTime.now().millisecondsSinceEpoch}_${Random().nextInt(900000) + 100000}');
    return OfflineExpenseItem(
      localId: locId,
      operationId: resolvedOpId,
      name: (m['name'] ?? '').toString(),
      amount: (m['amount'] is num) ? (m['amount'] as num).toDouble() : double.tryParse((m['amount'] ?? '0').toString()) ?? 0,
      paymentMethod: (m['paymentMethod'] ?? 'cash').toString(),
      expenseType: (m['expenseType'] ?? 'operating').toString(),
      currencyId: m['currencyId'] != null ? int.tryParse(m['currencyId'].toString()) : null,
      walletId: m['walletId'] != null ? int.tryParse(m['walletId'].toString()) : null,
      walletName: (m['walletName'] ?? '').toString(),
      cashAmount: (m['cashAmount'] is num) ? (m['cashAmount'] as num).toDouble() : double.tryParse((m['cashAmount'] ?? '0').toString()) ?? 0,
      walletAmount: (m['walletAmount'] is num) ? (m['walletAmount'] as num).toDouble() : double.tryParse((m['walletAmount'] ?? '0').toString()) ?? 0,
      note: (m['note'] ?? '').toString(),
      createdAt: (m['createdAt'] ?? DateTime.now().toIso8601String()).toString(),
      status: (m['status'] ?? 'pending').toString() == 'syncing' ? 'pending' : (m['status'] ?? 'pending').toString(),
      lastError: m['lastError']?.toString(),
    );
  }

  Map<String, dynamic> toApiPayload() => <String, dynamic>{
        'name': name,
        'amount': amount,
        'payment_method': paymentMethod,
        'expense_type': expenseType,
        'expense_date': createdAt,
        if (currencyId != null) 'currency_id': currencyId,
        if (paymentMethod == 'wallet' || paymentMethod == 'mixed') 'wallet_id': walletId,
        if (paymentMethod == 'mixed') ...{
          'cash_amount': cashAmount,
          'wallet_amount': walletAmount,
        },
        'note': note,
      };
}

class SyncResult {
  final int syncedCount;
  final int failedCount;
  final int remainingCount;

  const SyncResult({
    required this.syncedCount,
    required this.failedCount,
    required this.remainingCount,
  });
}

class OfflineExpenseQueue extends ChangeNotifier {
  OfflineExpenseQueue._();
  static final OfflineExpenseQueue instance = OfflineExpenseQueue._();

  static const _storageKey = 'offline_expenses_queue_v1';

  final List<OfflineExpenseItem> _items = [];
  final Set<String> _syncingIds = {};
  final Random _rng = Random();
  Timer? _autoSyncTimer;
  bool _initialized = false;
  bool _isSyncing = false;
  int _seq = 0;

  String generateOperationId() {
    _seq++;
    final rand = _rng.nextInt(900000) + 100000;
    return 'exp_${DateTime.now().millisecondsSinceEpoch}_${_seq}_$rand';
  }

  List<OfflineExpenseItem> get items => List.unmodifiable(_items);
  int get pendingCount => _items.length;
  bool get hasPending => _items.isNotEmpty;
  bool get isSyncing => _isSyncing;

  static bool isNetworkError(Object e) {
    if (e is TimeoutException || e is SocketException || e is http.ClientException) return true;
    if (e is ApiException) {
      return e.statusCode == 0 || e.statusCode == 408 || e.statusCode == 429 || e.statusCode >= 500;
    }
    final msg = e.toString().toLowerCase();
    return msg.contains('socket') ||
        msg.contains('timeout') ||
        msg.contains('connection') ||
        msg.contains('network') ||
        msg.contains('مهلة') ||
        msg.contains('الاتصال');
  }

  Future<void> init() async {
    if (_initialized) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_storageKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          _items
            ..clear()
            ..addAll(decoded.whereType<Map>().map((e) => OfflineExpenseItem.fromStorageMap(Map<String, dynamic>.from(e))));
        }
      }
    } catch (e) {
      debugPrint('OfflineExpenseQueue.init error: $e');
    }
    _initialized = true;
    notifyListeners();
  }

  Future<void> _persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_storageKey, jsonEncode(_items.map((e) => e.toStorageMap()).toList()));
    } catch (e) {
      debugPrint('OfflineExpenseQueue._persist error: $e');
    }
  }

  Future<OfflineExpenseItem> enqueue({
    String? operationId,
    required String name,
    required double amount,
    required String paymentMethod,
    required String expenseType,
    int? currencyId,
    int? walletId,
    String walletName = '',
    double cashAmount = 0,
    double walletAmount = 0,
    String note = '',
  }) async {
    await init();
    final opId = (operationId != null && operationId.trim().isNotEmpty)
        ? operationId.trim()
        : generateOperationId();
    // Deduplicate if already enqueued with same operationId
    final existingIdx = _items.indexWhere((e) => e.operationId == opId);
    if (existingIdx >= 0) {
      return _items[existingIdx];
    }
    _seq++;
    final item = OfflineExpenseItem(
      localId: 'local_${DateTime.now().millisecondsSinceEpoch}_$_seq',
      operationId: opId,
      name: name,
      amount: amount,
      paymentMethod: paymentMethod,
      expenseType: expenseType,
      currencyId: currencyId,
      walletId: walletId,
      walletName: walletName,
      cashAmount: cashAmount,
      walletAmount: walletAmount,
      note: note,
      createdAt: DateTime.now().toIso8601String(),
      status: 'pending',
    );
    _items.insert(0, item);
    await _persist();
    notifyListeners();
    return item;
  }

  Future<void> updateLocal(
    String localId, {
    required String name,
    required double amount,
    required String paymentMethod,
    required String expenseType,
    int? currencyId,
    int? walletId,
    String walletName = '',
    double cashAmount = 0,
    double walletAmount = 0,
    String note = '',
  }) async {
    final idx = _items.indexWhere((e) => e.localId == localId);
    if (idx < 0 || _syncingIds.contains(localId)) return;
    final it = _items[idx];
    it.name = name;
    it.amount = amount;
    it.paymentMethod = paymentMethod;
    it.expenseType = expenseType;
    it.currencyId = currencyId;
    it.walletId = walletId;
    it.walletName = walletName;
    it.cashAmount = cashAmount;
    it.walletAmount = walletAmount;
    it.note = note;
    it.status = 'pending';
    it.lastError = null;
    await _persist();
    notifyListeners();
  }

  Future<void> deleteLocal(String localId) async {
    if (_syncingIds.contains(localId)) return;
    _items.removeWhere((e) => e.localId == localId);
    await _persist();
    notifyListeners();
  }

  void startAutoSync() {
    stopAutoSync();
    _autoSyncTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (ApiClient.instance.isLoggedIn && _items.any((e) => e.status == 'pending') && !_isSyncing) {
        syncAll(includeFailed: false);
      }
    });
  }

  void stopAutoSync() {
    _autoSyncTimer?.cancel();
    _autoSyncTimer = null;
  }

  Future<bool> syncSingle(String localId) async {
    if (!ApiClient.instance.isLoggedIn || _syncingIds.contains(localId)) return false;
    final idx = _items.indexWhere((e) => e.localId == localId);
    if (idx < 0) return false;
    final item = _items[idx];
    _syncingIds.add(localId);
    item.status = 'syncing';
    item.lastError = null;
    notifyListeners();
    try {
      await ApiClient.instance.post('/expenses', item.toApiPayload(), operationId: item.operationId, bypassCircuit: true);
      _items.removeWhere((e) => e.localId == localId);
      await _persist();
      return true;
    } catch (e) {
      final stillIdx = _items.indexWhere((x) => x.localId == localId);
      if (stillIdx >= 0) {
        if (isNetworkError(e)) {
          _items[stillIdx].status = 'pending';
          _items[stillIdx].lastError = null;
        } else {
          _items[stillIdx].status = 'failed';
          _items[stillIdx].lastError = e.toString();
        }
        await _persist();
      }
      return false;
    } finally {
      _syncingIds.remove(localId);
      notifyListeners();
    }
  }

  Future<SyncResult> syncAll({bool includeFailed = false}) async {
    if (_isSyncing || !ApiClient.instance.isLoggedIn || _items.isEmpty) {
      return SyncResult(syncedCount: 0, failedCount: 0, remainingCount: _items.length);
    }
    _isSyncing = true;
    notifyListeners();

    int synced = 0;
    int failed = 0;

    try {
      // FIFO order: oldest created first
      final candidates = _items
          .where((e) => e.status == 'pending' || (includeFailed && e.status == 'failed'))
          .toList()
        ..sort((a, b) => a.createdAt.compareTo(b.createdAt));

      for (final item in candidates) {
        if (_syncingIds.contains(item.localId)) continue;
        _syncingIds.add(item.localId);
        item.status = 'syncing';
        item.lastError = null;
        notifyListeners();
        try {
          await ApiClient.instance.post('/expenses', item.toApiPayload(), operationId: item.operationId, bypassCircuit: true);
          _items.removeWhere((e) => e.localId == item.localId);
          synced++;
          await _persist();
        } catch (e) {
          final stillIdx = _items.indexWhere((x) => x.localId == item.localId);
          if (isNetworkError(e)) {
            if (stillIdx >= 0) {
              _items[stillIdx].status = 'pending';
              _items[stillIdx].lastError = null;
            }
            await _persist();
            _syncingIds.remove(item.localId);
            // Stop loop on network drop so we don't hammer an offline server
            break;
          } else {
            if (stillIdx >= 0) {
              _items[stillIdx].status = 'failed';
              _items[stillIdx].lastError = e.toString();
            }
            failed++;
            await _persist();
          }
        } finally {
          _syncingIds.remove(item.localId);
          notifyListeners();
        }
      }
    } finally {
      _isSyncing = false;
      notifyListeners();
    }

    return SyncResult(syncedCount: synced, failedCount: failed, remainingCount: _items.length);
  }
}
