import 'package:flutter/material.dart';
import '../core/api_client.dart';
import '../core/app_theme.dart';
import '../core/formatters.dart';
import '../core/offline_expense_queue.dart';
import '../widgets/notifications_sheet.dart';

class ExpensesScreen extends StatefulWidget {
  const ExpensesScreen({super.key});

  @override
  State<ExpensesScreen> createState() => _ExpensesScreenState();
}

class _ExpensesScreenState extends State<ExpensesScreen> {
  final _searchCtrl = TextEditingController();
  bool _loading = true;
  bool _syncing = false;
  bool _onlyOffline = false;
  String _statusFilter = 'active';
  String _typeFilter = ''; // '' | operating | ga
  String _datePreset = 'month'; // today | week | month | all

  List<Map<String, dynamic>> _expenses = [];
  List<Map<String, dynamic>> _wallets = [];
  List<Map<String, dynamic>> _currencies = [];
  List<Map<String, dynamic>> _suggestions = [];

  @override
  void initState() {
    super.initState();
    OfflineExpenseQueue.instance.addListener(_onQueueChanged);
    _initScreen();
  }

  @override
  void dispose() {
    OfflineExpenseQueue.instance.removeListener(_onQueueChanged);
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onQueueChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _initScreen() async {
    await _loadData();
    if (OfflineExpenseQueue.instance.hasPending) {
      final res = await OfflineExpenseQueue.instance.syncAll(includeFailed: false);
      if (res.syncedCount > 0 && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('تمت مزامنة ${res.syncedCount} مصروف بنجاح'),
            backgroundColor: AppTheme.success,
          ),
        );
        _loadData();
      }
    }
  }

  Future<void> _syncPendingNow() async {
    final res = await OfflineExpenseQueue.instance.syncAll(includeFailed: true);
    if (!mounted) return;
    if (res.syncedCount > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('تمت مزامنة ${res.syncedCount} مصروف بنجاح${res.remainingCount > 0 ? " (المتبقي ${res.remainingCount})" : ""}'),
          backgroundColor: AppTheme.success,
        ),
      );
      await _loadData();
    } else if (res.failedCount > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('بعض المصروفات رُفضت من الخادم، راجع السبب وعدّلها'),
          backgroundColor: AppTheme.danger,
        ),
      );
    } else if (res.remainingCount > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('لا يوجد اتصال بالخادم حالياً، ستتم المزامنة تلقائياً عند عودة الشبكة'),
          backgroundColor: AppTheme.warning,
        ),
      );
    }
  }

  Map<String, dynamic> _dateQuery() {
    if (_datePreset == 'today') return {'from': Fmt.todayIso(), 'to': Fmt.todayIso()};
    if (_datePreset == 'week') return {'from': Fmt.daysAgoIso(7), 'to': Fmt.todayIso()};
    if (_datePreset == 'month') return {'from': Fmt.daysAgoIso(30), 'to': Fmt.todayIso()};
    return {};
  }

  Future<void> _loadData() async {
    final api = ApiClient.instance;
    if (_expenses.isEmpty) {
      final cachedExp = await api.loadCache('expenses_list');
      final cachedSugg = await api.loadCache('expenses_suggestions');
      final cachedWalls = await api.loadCache('wallets_list');
      final cachedCurrs = await api.loadCache('currencies_list');
      final expList = ApiClient.extractList(cachedExp);
      if (mounted) {
        setState(() {
          if (expList.isNotEmpty) _expenses = expList;
          if (_suggestions.isEmpty) _suggestions = ApiClient.extractList(cachedSugg);
          if (_wallets.isEmpty) _wallets = ApiClient.extractList(cachedWalls);
          if (_currencies.isEmpty) _currencies = ApiClient.extractList(cachedCurrs);
          if (expList.isNotEmpty || OfflineExpenseQueue.instance.hasPending) {
            _loading = false;
          }
          _syncing = true;
        });
      }
    }
    if (mounted) {
      setState(() {
        if (_expenses.isEmpty && !OfflineExpenseQueue.instance.hasPending) _loading = true;
        _syncing = true;
      });
    }
    try {
      final res = await Future.wait([
        api.get('/expenses', query: {
          'status': _statusFilter,
          if (_typeFilter.isNotEmpty) 'expense_type': _typeFilter,
          if (_searchCtrl.text.trim().isNotEmpty) 'search': _searchCtrl.text.trim(),
          ..._dateQuery(),
          'limit': 250,
        }),
        if (_wallets.isEmpty) api.get('/wallets').catchError((_) => []) else Future.value(_wallets),
        if (_currencies.isEmpty) api.get('/currencies').catchError((_) => []) else Future.value(_currencies),
        api.get('/expenses/suggestions').catchError((_) => []),
      ]);

      final expList = ApiClient.extractList(res[0]);
      final suggList = ApiClient.extractList(res[3]);
      final walls = _wallets.isEmpty ? ApiClient.extractList(res[1]) : _wallets;
      final currs = _currencies.isEmpty ? ApiClient.extractList(res[2]) : _currencies;

      if (_searchCtrl.text.trim().isEmpty && _statusFilter == 'active' && _typeFilter.isEmpty) {
        api.saveCache('expenses_list', expList);
      }
      if (suggList.isNotEmpty) api.saveCache('expenses_suggestions', suggList);
      if (walls.isNotEmpty) api.saveCache('wallets_list', walls);
      if (currs.isNotEmpty) api.saveCache('currencies_list', currs);

      if (!mounted) return;
      setState(() {
        _expenses = expList;
        _wallets = walls;
        _currencies = currs;
        if (suggList.isNotEmpty) _suggestions = suggList;
        _loading = false;
        _syncing = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _syncing = false;
      });
      if (_expenses.isEmpty && !OfflineExpenseQueue.instance.hasPending) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('فشل تحديث المصروفات: $e')));
      }
    }
  }

  String _paymentLabel(String method, [String? walletName]) {
    if (method == 'wallet') {
      return (walletName != null && walletName.isNotEmpty) ? 'محفظة ($walletName)' : 'محفظة';
    }
    if (method == 'mixed') {
      return (walletName != null && walletName.isNotEmpty) ? 'مختلط (نقد + $walletName)' : 'مختلط';
    }
    return 'نقداً (الصندوق)';
  }

  String _walletNameById(int? wid) {
    if (wid == null) return '';
    final m = _wallets.where((w) => Fmt.toInt(w['id']) == wid);
    return m.isNotEmpty ? (m.first['name'] ?? '').toString() : '';
  }

  List<OfflineExpenseItem> get _filteredOffline {
    final q = _searchCtrl.text.trim().toLowerCase();
    return OfflineExpenseQueue.instance.items.where((e) {
      if (_typeFilter.isNotEmpty && e.expenseType != _typeFilter) return false;
      if (q.isEmpty) return true;
      return e.name.toLowerCase().contains(q) ||
          e.note.toLowerCase().contains(q) ||
          e.walletName.toLowerCase().contains(q) ||
          e.paymentMethod.toLowerCase().contains(q);
    }).toList();
  }

  List<Map<String, dynamic>> get _filteredExpenses {
    if (_onlyOffline) return [];
    final q = _searchCtrl.text.trim().toLowerCase();
    if (q.isEmpty) return _expenses;
    return _expenses.where((e) {
      final name = (e['name'] ?? '').toString().toLowerCase();
      final note = (e['note'] ?? e['notes'] ?? '').toString().toLowerCase();
      final wallet = (e['wallet_name'] ?? '').toString().toLowerCase();
      final pm = (e['payment_method'] ?? '').toString().toLowerCase();
      return name.contains(q) || note.contains(q) || wallet.contains(q) || pm.contains(q);
    }).toList();
  }

  void _openAddExpenseSheet({Map<String, dynamic>? existing, OfflineExpenseItem? existingOffline}) {
    final isEditServer = existing != null;
    final isEditOffline = existingOffline != null;
    final isEdit = isEditServer || isEditOffline;
    final editId = isEditServer ? Fmt.toInt(existing['id']) : 0;

    final nameCtrl = TextEditingController(
      text: isEditOffline ? existingOffline.name : (isEditServer ? (existing['name'] ?? '').toString() : ''),
    );
    final amountCtrl = TextEditingController(
      text: isEditOffline
          ? existingOffline.amount.toString()
          : (isEditServer ? Fmt.toDouble(existing['amount']).toString() : ''),
    );
    final cashCtrl = TextEditingController(
      text: isEditOffline && existingOffline.cashAmount > 0
          ? existingOffline.cashAmount.toString()
          : (isEditServer && Fmt.toDouble(existing['cash_amount']) > 0 ? Fmt.toDouble(existing['cash_amount']).toString() : ''),
    );
    final walletCtrl = TextEditingController(
      text: isEditOffline && existingOffline.walletAmount > 0
          ? existingOffline.walletAmount.toString()
          : (isEditServer && Fmt.toDouble(existing['wallet_amount']) > 0 ? Fmt.toDouble(existing['wallet_amount']).toString() : ''),
    );
    final noteCtrl = TextEditingController(
      text: isEditOffline ? existingOffline.note : (isEditServer ? (existing['note'] ?? existing['notes'] ?? '').toString() : ''),
    );

    String paymentMethod = isEditOffline
        ? existingOffline.paymentMethod
        : (isEditServer ? (existing['payment_method'] ?? 'cash').toString() : 'cash');
    if (!['cash', 'wallet', 'mixed'].contains(paymentMethod)) paymentMethod = 'cash';

    String expenseType = isEditOffline
        ? existingOffline.expenseType
        : (isEditServer ? (existing['expense_type'] ?? 'operating').toString() : 'operating');
    if (!['operating', 'ga'].contains(expenseType)) expenseType = 'operating';

    String? autoFilledHint;
    bool fastOfflineSave = false;

    int? rawWalletId = isEditOffline
        ? existingOffline.walletId
        : (isEditServer && existing['wallet_id'] != null ? Fmt.toInt(existing['wallet_id']) : null);
    int? walletId = (rawWalletId != null && _wallets.any((w) => Fmt.toInt(w['id']) == rawWalletId))
        ? rawWalletId
        : (_wallets.isNotEmpty ? Fmt.toInt(_wallets.first['id']) : null);

    int? rawCurrId = isEditOffline
        ? existingOffline.currencyId
        : (isEditServer && existing['currency_id'] != null ? Fmt.toInt(existing['currency_id']) : null);
    int? currencyId;
    if (rawCurrId != null && _currencies.any((c) => Fmt.toInt(c['id']) == rawCurrId)) {
      currencyId = rawCurrId;
    } else {
      for (final c in _currencies) {
        if (Fmt.toInt(c['is_base']) == 1 || Fmt.toDouble(c['rate_to_base']) == 1.0) {
          currencyId = Fmt.toInt(c['id']);
          break;
        }
      }
      currencyId ??= _currencies.isNotEmpty ? Fmt.toInt(_currencies.first['id']) : null;
    }
    bool saving = false;

    void applySuggestion(Map<String, dynamic> s, StateSetter setSheetState, {bool setText = true}) {
      final sName = (s['name'] ?? '').toString().trim();
      final lastPm = (s['last_payment_method'] ?? s['payment_method'] ?? '').toString().trim();
      final lastWId = Fmt.toInt(s['last_wallet_id'] ?? s['wallet_id']);
      final lastWName = (s['last_wallet_name'] ?? s['wallet_name'] ?? '').toString().trim();
      final lastCurrId = Fmt.toInt(s['last_currency_id'] ?? s['currency_id']);
      final lastType = (s['last_expense_type'] ?? s['expense_type'] ?? '').toString().trim();

      setSheetState(() {
        if (setText && sName.isNotEmpty) {
          nameCtrl.text = sName;
          nameCtrl.selection = TextSelection.collapsed(offset: nameCtrl.text.length);
        }
        if (lastPm == 'cash' || lastPm == 'wallet' || lastPm == 'mixed') {
          paymentMethod = lastPm;
        }
        if (lastWId > 0 && _wallets.any((w) => Fmt.toInt(w['id']) == lastWId)) {
          walletId = lastWId;
        }
        if (lastCurrId > 0 && _currencies.any((c) => Fmt.toInt(c['id']) == lastCurrId)) {
          currencyId = lastCurrId;
        }
        if (lastType == 'operating' || lastType == 'ga') {
          expenseType = lastType;
        }
        final resolvedWName = lastWName.isNotEmpty ? lastWName : _walletNameById(walletId);
        autoFilledHint = 'تم ضبط آخر طريقة دفع تلقائياً: ${_paymentLabel(paymentMethod, resolvedWName)}';
      });
    }

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final q = nameCtrl.text.trim().toLowerCase();
          final matchingSuggs = q.isEmpty
              ? _suggestions.take(15).toList()
              : _suggestions
                  .where((s) => (s['name'] ?? '').toString().toLowerCase().contains(q))
                  .take(15)
                  .toList();

          return Padding(
            padding: EdgeInsets.fromLTRB(16, 16, 16, MediaQuery.of(ctx).viewInsets.bottom + 16),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    isEditOffline
                        ? 'تعديل مصروف غير متزامن (محلي)'
                        : (isEditServer ? 'تعديل المصروف #$editId' : 'تسجيل مصروف جديد'),
                    style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
                  ),
                  if (isEditOffline && existingOffline.lastError != null && existingOffline.lastError!.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: AppTheme.danger.withOpacity(0.10),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        'سبب رفض الخادم: ${existingOffline.lastError}',
                        style: const TextStyle(fontSize: 12, color: AppTheme.danger, fontWeight: FontWeight.w700),
                      ),
                    ),
                  ],
                  const SizedBox(height: 10),
                  TextField(
                    controller: nameCtrl,
                    decoration: InputDecoration(
                      labelText: 'ابحث أو اكتب اسم المصروف *',
                      prefixIcon: const Icon(Icons.search),
                      suffixIcon: nameCtrl.text.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.clear, size: 18),
                              onPressed: () => setSheetState(() {
                                nameCtrl.clear();
                                autoFilledHint = null;
                              }),
                            )
                          : null,
                    ),
                    onChanged: (val) {
                      final trimmed = val.trim().toLowerCase();
                      Map<String, dynamic>? exact;
                      if (trimmed.isNotEmpty) {
                        for (final s in _suggestions) {
                          if ((s['name'] ?? '').toString().trim().toLowerCase() == trimmed) {
                            exact = s;
                            break;
                          }
                        }
                        if (exact == null) {
                          for (final e in _expenses) {
                            if ((e['name'] ?? '').toString().trim().toLowerCase() == trimmed) {
                              exact = e;
                              break;
                            }
                          }
                        }
                      }
                      if (exact != null) {
                        applySuggestion(exact, setSheetState, setText: false);
                      } else {
                        setSheetState(() {
                          autoFilledHint = null;
                        });
                      }
                    },
                  ),
                  if (autoFilledHint != null) ...[
                    const SizedBox(height: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: AppTheme.success.withOpacity(0.10),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: AppTheme.success.withOpacity(0.35)),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.auto_fix_high, size: 16, color: AppTheme.success),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              autoFilledHint!,
                              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: AppTheme.success),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  if (matchingSuggs.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    SizedBox(
                      height: 38,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: matchingSuggs.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 6),
                        itemBuilder: (_, i) {
                          final s = matchingSuggs[i];
                          final sName = (s['name'] ?? '').toString();
                          final lastPm = (s['last_payment_method'] ?? 'cash').toString();
                          final lastW = (s['last_wallet_name'] ?? '').toString();
                          final pmShort = lastPm == 'wallet'
                              ? (lastW.isNotEmpty ? lastW : 'محفظة')
                              : (lastPm == 'mixed' ? 'مختلط' : 'نقد');
                          return ActionChip(
                            avatar: Icon(
                              lastPm == 'wallet' ? Icons.account_balance_wallet_outlined : Icons.payments_outlined,
                              size: 14,
                              color: AppTheme.primary,
                            ),
                            label: Text('$sName • $pmShort', style: const TextStyle(fontSize: 11.5)),
                            onPressed: () => applySuggestion(s, setSheetState),
                          );
                        },
                      ),
                    ),
                  ],
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: amountCtrl,
                          textDirection: TextDirection.ltr,
                          textAlign: TextAlign.right,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          decoration: const InputDecoration(labelText: 'المبلغ الإجمالي *'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      if (_currencies.isNotEmpty)
                        Expanded(
                          child: DropdownButtonFormField<int?>(
                            value: currencyId,
                            decoration: const InputDecoration(labelText: 'العملة'),
                            items: _currencies
                                .map((c) => DropdownMenuItem<int?>(value: Fmt.toInt(c['id']), child: Text((c['code'] ?? c['name'] ?? '').toString())))
                                .toList(),
                            onChanged: (v) => setSheetState(() => currencyId = v),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    value: expenseType,
                    decoration: const InputDecoration(labelText: 'تصنيف المصروف'),
                    items: const [
                      DropdownMenuItem(value: 'operating', child: Text('مصروف تشغيلي')),
                      DropdownMenuItem(value: 'ga', child: Text('مصروف إداري وعمومي')),
                    ],
                    onChanged: (v) => setSheetState(() => expenseType = v ?? 'operating'),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    value: paymentMethod,
                    decoration: const InputDecoration(labelText: 'طريقة الدفع'),
                    items: const [
                      DropdownMenuItem(value: 'cash', child: Text('نقداً (الصندوق)')),
                      DropdownMenuItem(value: 'wallet', child: Text('محفظة')),
                      DropdownMenuItem(value: 'mixed', child: Text('مختلط (نقد + محفظة)')),
                    ],
                    onChanged: (v) => setSheetState(() => paymentMethod = v ?? 'cash'),
                  ),
                  if ((paymentMethod == 'wallet' || paymentMethod == 'mixed') && _wallets.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    DropdownButtonFormField<int?>(
                      value: walletId,
                      decoration: const InputDecoration(labelText: 'المحفظة'),
                      items: _wallets
                          .map((w) => DropdownMenuItem<int?>(value: Fmt.toInt(w['id']), child: Text((w['name'] ?? '').toString())))
                          .toList(),
                      onChanged: (v) => setSheetState(() => walletId = v),
                    ),
                  ],
                  if (paymentMethod == 'mixed') ...[
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: cashCtrl,
                            textDirection: TextDirection.ltr,
                            textAlign: TextAlign.right,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(labelText: 'الجزء النقدي'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: walletCtrl,
                            textDirection: TextDirection.ltr,
                            textAlign: TextAlign.right,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(labelText: 'جزء المحفظة'),
                          ),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 10),
                  TextField(controller: noteCtrl, maxLines: 2, decoration: const InputDecoration(labelText: 'ملاحظات (اختياري)')),
                  if (!isEdit) ...[
                    const SizedBox(height: 6),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      title: const Text('حفظ سريع محلياً بدون انتظار الشبكة', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                      subtitle: const Text('يُحفظ فوراً على جهازك ويُزامن تلقائياً في الخلفية', style: TextStyle(fontSize: 11)),
                      value: fastOfflineSave,
                      onChanged: (v) => setSheetState(() => fastOfflineSave = v),
                    ),
                  ],
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(backgroundColor: fastOfflineSave ? AppTheme.warning : AppTheme.danger),
                      onPressed: saving
                          ? null
                          : () async {
                              final name = nameCtrl.text.trim();
                              final amount = Fmt.toDouble(amountCtrl.text);
                              if (name.isEmpty || amount <= 0) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text('يرجى إدخال اسم المصروف ومبلغ صحيح')),
                                );
                                return;
                              }
                              final wName = _walletNameById(walletId);
                              final cashAmt = Fmt.toDouble(cashCtrl.text);
                              final walAmt = Fmt.toDouble(walletCtrl.text);

                              // Mode 1: Edit local offline expense
                              if (isEditOffline) {
                                await OfflineExpenseQueue.instance.updateLocal(
                                  existingOffline.localId,
                                  name: name,
                                  amount: amount,
                                  paymentMethod: paymentMethod,
                                  expenseType: expenseType,
                                  currencyId: currencyId,
                                  walletId: walletId,
                                  walletName: wName,
                                  cashAmount: cashAmt,
                                  walletAmount: walAmt,
                                  note: noteCtrl.text.trim(),
                                );
                                if (!ctx.mounted) return;
                                Navigator.pop(ctx);
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                    content: Text('تم تحديث المصروف المحلي بنجاح'),
                                    backgroundColor: AppTheme.success,
                                  ),
                                );
                                return;
                              }

                              // Mode 2: Fast offline save (user toggled)
                              if (!isEditServer && fastOfflineSave) {
                                await OfflineExpenseQueue.instance.enqueue(
                                  name: name,
                                  amount: amount,
                                  paymentMethod: paymentMethod,
                                  expenseType: expenseType,
                                  currencyId: currencyId,
                                  walletId: walletId,
                                  walletName: wName,
                                  cashAmount: cashAmt,
                                  walletAmount: walAmt,
                                  note: noteCtrl.text.trim(),
                                );
                                if (!ctx.mounted) return;
                                Navigator.pop(ctx);
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                    content: Text('تم الحفظ محلياً — سيتم المزامنة تلقائياً عند توفر الشبكة'),
                                    backgroundColor: AppTheme.warning,
                                  ),
                                );
                                return;
                              }

                              setSheetState(() => saving = true);
                              final expOpId = !isEditServer
                                  ? OfflineExpenseQueue.instance.generateOperationId()
                                  : null;
                              try {
                                final body = <String, dynamic>{
                                  'name': name,
                                  'amount': amount,
                                  'payment_method': paymentMethod,
                                  'expense_type': expenseType,
                                  if (currencyId != null) 'currency_id': currencyId,
                                  if (paymentMethod == 'wallet' || paymentMethod == 'mixed') 'wallet_id': walletId,
                                  if (paymentMethod == 'mixed') ...{
                                    'cash_amount': cashAmt,
                                    'wallet_amount': walAmt,
                                  },
                                  'note': noteCtrl.text.trim(),
                                };
                                if (isEditServer && editId > 0) {
                                  await ApiClient.instance.put('/expenses/$editId', body, bypassCircuit: true);
                                } else {
                                  await ApiClient.instance.post(
                                    '/expenses',
                                    body,
                                    operationId: expOpId,
                                    bypassCircuit: true,
                                  );
                                }
                                if (!ctx.mounted) return;
                                Navigator.pop(ctx);
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(isEditServer ? 'تم تعديل المصروف بنجاح' : 'تم حفظ المصروف ومزامنته بنجاح'),
                                    backgroundColor: AppTheme.success,
                                  ),
                                );
                                _loadData();
                              } catch (e) {
                                // Automatic offline fallback ONLY for new expenses on network/timeout error
                                if (!isEditServer && OfflineExpenseQueue.isNetworkError(e)) {
                                  await OfflineExpenseQueue.instance.enqueue(
                                    operationId: expOpId,
                                    name: name,
                                    amount: amount,
                                    paymentMethod: paymentMethod,
                                    expenseType: expenseType,
                                    currencyId: currencyId,
                                    walletId: walletId,
                                    walletName: wName,
                                    cashAmount: cashAmt,
                                    walletAmount: walAmt,
                                    note: noteCtrl.text.trim(),
                                  );
                                  if (!ctx.mounted) return;
                                  Navigator.pop(ctx);
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                      content: Text('الشبكة ضعيفة/مقطوعة — تم حفظ المصروف محلياً وسيتم مزامنته تلقائياً'),
                                      backgroundColor: AppTheme.warning,
                                    ),
                                  );
                                  return;
                                }
                                if (ctx.mounted) setSheetState(() => saving = false);
                                if (mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(content: Text('فشل الحفظ: $e'), backgroundColor: AppTheme.danger),
                                  );
                                }
                              }
                            },
                      icon: Icon(fastOfflineSave ? Icons.offline_pin_outlined : Icons.save_outlined),
                      label: Text(
                        saving
                            ? 'جاري الحفظ...'
                            : (isEditOffline
                                ? 'حفظ التعديل المحلي'
                                : (isEditServer
                                    ? 'حفظ التعديلات'
                                    : (fastOfflineSave ? 'حفظ محلياً الآن' : 'حفظ المصروف'))),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    ).whenComplete(() {
      nameCtrl.dispose();
      amountCtrl.dispose();
      cashCtrl.dispose();
      walletCtrl.dispose();
      noteCtrl.dispose();
    });
  }

  Future<void> _deleteOfflineExpense(OfflineExpenseItem item) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('حذف مصروف محلي'),
        content: Text('هل تريد حذف المصروف غير المتزامن "${item.name}" بمبلغ ${Fmt.money(item.amount)} نهائياً من جهازك؟'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('تراجع')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppTheme.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('حذف نهائي'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await OfflineExpenseQueue.instance.deleteLocal(item.localId);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('تم حذف المصروف المحلي'), backgroundColor: AppTheme.success),
    );
  }

  Future<void> _cancelExpense(int id, String name) async {
    final reasonCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('إلغاء المصروف'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('هل تريد إلغاء المصروف "$name" وإعادة مبلغه للصندوق/المحفظة؟'),
            const SizedBox(height: 10),
            TextField(
              controller: reasonCtrl,
              decoration: const InputDecoration(labelText: 'سبب الإلغاء (اختياري)'),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('تراجع')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppTheme.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('تأكيد الإلغاء'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final reason = reasonCtrl.text.trim().isNotEmpty ? reasonCtrl.text.trim() : 'إلغاء من التطبيق';
      await ApiClient.instance.post('/expenses/$id/cancel', {'reason': reason});
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تم إلغاء المصروف بنجاح'), backgroundColor: AppTheme.success),
      );
      _loadData();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('فشل الإلغاء: $e'), backgroundColor: AppTheme.danger));
    }
  }

  Widget _statusPill(String text, Color col, IconData icon) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: col.withOpacity(0.12),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: col.withOpacity(0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 11, color: col),
          const SizedBox(width: 3),
          Text(text, style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: col)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final offlineList = _filteredOffline;
    final serverList = _filteredExpenses;
    final allPendingCount = OfflineExpenseQueue.instance.pendingCount;
    final queueSyncing = OfflineExpenseQueue.instance.isSyncing;

    double total = 0;
    double opSum = 0;
    double gaSum = 0;
    for (final e in serverList) {
      if ((e['status'] ?? 'active') == 'cancelled') continue;
      final amt = Fmt.toDouble(e['amount_base'] ?? e['amount']);
      total += amt;
      if (e['expense_type'] == 'ga') {
        gaSum += amt;
      } else {
        opSum += amt;
      }
    }
    for (final o in offlineList) {
      total += o.amount;
      if (o.expenseType == 'ga') {
        gaSum += o.amount;
      } else {
        opSum += o.amount;
      }
    }

    final totalRowCount = offlineList.length + serverList.length;

    return Scaffold(
      appBar: AppBar(
        title: const Text('المصروفات'),
        actions: [
          if (allPendingCount > 0)
            IconButton(
              tooltip: 'مزامنة المصروفات المعلقة',
              icon: queueSyncing
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : const Icon(Icons.cloud_upload_outlined),
              onPressed: queueSyncing ? null : _syncPendingNow,
            ),
          IconButton(icon: const Icon(Icons.refresh), onPressed: _initScreen),
          const NotificationBellButton(),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: AppTheme.danger,
        foregroundColor: Colors.white,
        icon: const Icon(Icons.add),
        label: const Text('مصروف جديد'),
        onPressed: () => _openAddExpenseSheet(),
      ),
      body: Column(
        children: [
          if (_syncing || queueSyncing) const LinearProgressIndicator(minHeight: 2),
          if (allPendingCount > 0)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              color: AppTheme.warning.withOpacity(0.14),
              child: Row(
                children: [
                  const Icon(Icons.cloud_off, size: 18, color: AppTheme.warning),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      queueSyncing
                          ? 'جاري مزامنة المصروفات المحلية مع الخادم...'
                          : 'لديك $allPendingCount مصروف غير متزامن (محفوظ على جهازك)',
                      style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: AppTheme.warning),
                    ),
                  ),
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      foregroundColor: AppTheme.warning,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    onPressed: queueSyncing ? null : _syncPendingNow,
                    icon: const Icon(Icons.sync, size: 16),
                    label: const Text('مزامنة الآن', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 12)),
                  ),
                ],
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
            child: Row(
              children: [
                _summaryChip(
                  offlineList.isNotEmpty ? 'الإجمالي (+${offlineList.length} محلي)' : 'الإجمالي',
                  Fmt.money(total),
                  AppTheme.danger,
                ),
                const SizedBox(width: 8),
                _summaryChip('تشغيلي', Fmt.money(opSum), AppTheme.primary),
                const SizedBox(width: 8),
                _summaryChip('إداري', Fmt.money(gaSum), AppTheme.purple),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
            child: TextField(
              controller: _searchCtrl,
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _loadData(),
              decoration: InputDecoration(
                hintText: 'بحث باسم المصروف أو الملاحظات أو المحفظة...',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_searchCtrl.text.isNotEmpty)
                      IconButton(
                        icon: const Icon(Icons.clear, size: 18),
                        onPressed: () {
                          _searchCtrl.clear();
                          setState(() {});
                          _loadData();
                        },
                      ),
                    IconButton(icon: const Icon(Icons.send), onPressed: _loadData),
                  ],
                ),
              ),
            ),
          ),
          SizedBox(
            height: 40,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: [
                if (allPendingCount > 0)
                  Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: FilterChip(
                      selectedColor: AppTheme.warning.withOpacity(0.22),
                      label: Text('غير متزامن ($allPendingCount)', style: const TextStyle(fontWeight: FontWeight.w700)),
                      selected: _onlyOffline,
                      onSelected: (v) => setState(() => _onlyOffline = v),
                    ),
                  ),
                for (final d in [('today', 'اليوم'), ('week', 'أسبوع'), ('month', 'شهر'), ('all', 'الكل')])
                  Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: ChoiceChip(
                      label: Text(d.$2),
                      selected: !_onlyOffline && _datePreset == d.$1,
                      onSelected: (_) {
                        setState(() {
                          _onlyOffline = false;
                          _datePreset = d.$1;
                        });
                        _loadData();
                      },
                    ),
                  ),
                const VerticalDivider(),
                for (final t in [('', 'الكل'), ('operating', 'تشغيلي'), ('ga', 'إداري')])
                  Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: FilterChip(
                      label: Text(t.$2),
                      selected: _typeFilter == t.$1,
                      onSelected: (_) {
                        setState(() => _typeFilter = t.$1);
                        _loadData();
                      },
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.only(left: 6),
                  child: FilterChip(
                    label: const Text('الملغية'),
                    selected: !_onlyOffline && _statusFilter == 'cancelled',
                    onSelected: (v) {
                      setState(() {
                        _onlyOffline = false;
                        _statusFilter = v ? 'cancelled' : 'active';
                      });
                      _loadData();
                    },
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          Expanded(
            child: _loading && totalRowCount == 0
                ? const Center(child: CircularProgressIndicator())
                : RefreshIndicator(
                    onRefresh: _initScreen,
                    child: totalRowCount == 0
                        ? const Center(child: Text('لا توجد مصروفات مطابقة'))
                        : ListView.builder(
                            padding: const EdgeInsets.fromLTRB(12, 2, 12, 84),
                            itemCount: totalRowCount,
                            itemBuilder: (_, idx) {
                              // 1. Offline local expenses appear first
                              if (idx < offlineList.length) {
                                final o = offlineList[idx];
                                final isFailed = o.status == 'failed';
                                final isItemSyncing = o.status == 'syncing';
                                final borderCol = isFailed
                                    ? AppTheme.danger
                                    : (isItemSyncing ? AppTheme.primary : AppTheme.warning);
                                final pmTxt = _paymentLabel(o.paymentMethod, o.walletName);
                                return Card(
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(14),
                                    side: BorderSide(color: borderCol.withOpacity(0.55), width: 1.2),
                                  ),
                                  color: borderCol.withOpacity(0.04),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            CircleAvatar(
                                              radius: 18,
                                              backgroundColor: borderCol.withOpacity(0.14),
                                              child: Icon(
                                                isFailed
                                                    ? Icons.error_outline
                                                    : (isItemSyncing ? Icons.sync : Icons.cloud_off),
                                                color: borderCol,
                                                size: 18,
                                              ),
                                            ),
                                            const SizedBox(width: 10),
                                            Expanded(
                                              child: Column(
                                                crossAxisAlignment: CrossAxisAlignment.start,
                                                children: [
                                                  Row(
                                                    children: [
                                                      Expanded(
                                                        child: Text(o.name,
                                                            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
                                                      ),
                                                      _statusPill(
                                                        isFailed
                                                            ? 'فشل الرفع'
                                                            : (isItemSyncing ? 'جاري المزامنة' : 'غير متزامن'),
                                                        borderCol,
                                                        isFailed
                                                            ? Icons.warning_amber
                                                            : (isItemSyncing ? Icons.sync : Icons.schedule),
                                                      ),
                                                    ],
                                                  ),
                                                  const SizedBox(height: 2),
                                                  Text(
                                                    '${o.expenseType == 'ga' ? 'إداري' : 'تشغيلي'} • $pmTxt • ${Fmt.dateShort(o.createdAt)}',
                                                    style: const TextStyle(fontSize: 11.5, color: Colors.grey),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ],
                                        ),
                                        if (isFailed && o.lastError != null && o.lastError!.isNotEmpty) ...[
                                          const SizedBox(height: 4),
                                          Text('السبب: ${o.lastError}',
                                              style: const TextStyle(fontSize: 11.5, color: AppTheme.danger, fontWeight: FontWeight.w700)),
                                        ],
                                        const SizedBox(height: 6),
                                        Row(
                                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                          children: [
                                            Text(Fmt.money(o.amount),
                                                style: TextStyle(fontWeight: FontWeight.w900, fontSize: 15, color: borderCol)),
                                            Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                TextButton.icon(
                                                  style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                                                  icon: const Icon(Icons.sync, size: 16),
                                                  label: const Text('مزامنة', style: TextStyle(fontSize: 12)),
                                                  onPressed: isItemSyncing
                                                      ? null
                                                      : () async {
                                                          final ok = await OfflineExpenseQueue.instance.syncSingle(o.localId);
                                                          if (ok && mounted) {
                                                            ScaffoldMessenger.of(context).showSnackBar(
                                                              const SnackBar(
                                                                content: Text('تمت مزامنة المصروف بنجاح'),
                                                                backgroundColor: AppTheme.success,
                                                              ),
                                                            );
                                                            _loadData();
                                                          }
                                                        },
                                                ),
                                                IconButton(
                                                  tooltip: 'تعديل محلي',
                                                  visualDensity: VisualDensity.compact,
                                                  icon: const Icon(Icons.edit_outlined, size: 18, color: AppTheme.primary),
                                                  onPressed: isItemSyncing
                                                      ? null
                                                      : () => _openAddExpenseSheet(existingOffline: o),
                                                ),
                                                IconButton(
                                                  tooltip: 'حذف محلي',
                                                  visualDensity: VisualDensity.compact,
                                                  icon: const Icon(Icons.delete_outline, size: 18, color: AppTheme.danger),
                                                  onPressed: isItemSyncing ? null : () => _deleteOfflineExpense(o),
                                                ),
                                              ],
                                            ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                );
                              }

                              // 2. Synced server expenses
                              final e = serverList[idx - offlineList.length];
                              final id = Fmt.toInt(e['id']);
                              final isCancelled = (e['status'] ?? 'active').toString() == 'cancelled';
                              final isGa = e['expense_type'] == 'ga';
                              final wName = (e['wallet_name'] ?? '').toString();
                              final pmTxt = _paymentLabel((e['payment_method'] ?? 'cash').toString(), wName);
                              return Card(
                                child: ListTile(
                                  leading: CircleAvatar(
                                    backgroundColor: (isGa ? AppTheme.purple : AppTheme.danger).withOpacity(0.12),
                                    child: Icon(isGa ? Icons.business_center_outlined : Icons.receipt_long,
                                        color: isGa ? AppTheme.purple : AppTheme.danger, size: 19),
                                  ),
                                  title: Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          (e['name'] ?? '').toString(),
                                          style: TextStyle(
                                            fontWeight: FontWeight.w800,
                                            decoration: isCancelled ? TextDecoration.lineThrough : null,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 4),
                                      _statusPill(
                                        isCancelled ? 'ملغي' : 'تم',
                                        isCancelled ? Colors.grey : AppTheme.success,
                                        isCancelled ? Icons.block : Icons.check_circle,
                                      ),
                                    ],
                                  ),
                                  subtitle: Text(
                                    '${isGa ? 'إداري' : 'تشغيلي'} • $pmTxt • ${Fmt.dateShort(e['created_at'])}',
                                    style: const TextStyle(fontSize: 12),
                                  ),
                                  trailing: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        Fmt.money(e['amount']),
                                        style: TextStyle(
                                          fontWeight: FontWeight.w900,
                                          color: isCancelled ? Colors.grey : AppTheme.danger,
                                        ),
                                      ),
                                      if (!isCancelled && id > 0) ...[
                                        IconButton(
                                          tooltip: 'تعديل المصروف',
                                          visualDensity: VisualDensity.compact,
                                          icon: const Icon(Icons.edit_outlined, size: 19, color: AppTheme.primary),
                                          onPressed: () => _openAddExpenseSheet(existing: e),
                                        ),
                                        IconButton(
                                          tooltip: 'إلغاء المصروف',
                                          visualDensity: VisualDensity.compact,
                                          icon: const Icon(Icons.cancel_outlined, size: 19, color: AppTheme.danger),
                                          onPressed: () => _cancelExpense(id, (e['name'] ?? '').toString()),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _summaryChip(String title, String val, Color col) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: col.withOpacity(0.09),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: col.withOpacity(0.2)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: TextStyle(fontSize: 10.5, color: col, fontWeight: FontWeight.w700), maxLines: 1, overflow: TextOverflow.ellipsis),
            const SizedBox(height: 2),
            Text(val, style: TextStyle(fontSize: 14, color: col, fontWeight: FontWeight.w900), maxLines: 1, overflow: TextOverflow.ellipsis),
          ],
        ),
      ),
    );
  }
}
