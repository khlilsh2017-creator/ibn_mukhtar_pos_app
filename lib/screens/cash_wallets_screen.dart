import 'dart:math';
import 'package:flutter/material.dart';
import '../core/api_client.dart';
import '../core/app_theme.dart';
import '../core/formatters.dart';
import '../core/pdf_invoice_service.dart';
import '../widgets/notifications_sheet.dart';
import '../widgets/quick_toast.dart';

class CashWalletsScreen extends StatefulWidget {
  const CashWalletsScreen({super.key});

  @override
  State<CashWalletsScreen> createState() => _CashWalletsScreenState();
}

class _CashWalletsScreenState extends State<CashWalletsScreen> with SingleTickerProviderStateMixin {
  late final TabController _tabCtrl;
  bool _loading = true;

  List<Map<String, dynamic>> _cashBalances = [];
  List<Map<String, dynamic>> _cashTx = [];
  List<Map<String, dynamic>> _wallets = [];
  List<Map<String, dynamic>> _walletTx = [];
  List<Map<String, dynamic>> _currencies = [];
  double _cashBaseTotal = 0;
  double _walletsBaseTotal = 0;
  String _txSourceFilter = 'all'; // all, cash, wallets, wallet:<id>
  String _txTypeFilter = 'all'; // all, deposit, withdraw, exchange, transfer
  String _txDatePreset = 'all'; // all, today, 7d, 30d, custom
  DateTimeRange? _txCustomRange;
  bool _exportingPdf = false;

  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(length: 3, vsync: this);
    _loadData();
  }

  @override
  void dispose() {
    _tabCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadData() async {
    setState(() => _loading = true);
    final api = ApiClient.instance;
    try {
      final res = await Future.wait([
        api.get('/cash').catchError((_) => {}),
        api.get('/cash/transactions', query: {'limit': 200}).catchError((_) => []),
        api.get('/wallets').catchError((_) => []),
        api.get('/wallets/transactions', query: {'limit': 200}).catchError((_) => []),
        api.get('/currencies').catchError((_) => []),
      ]);
      final cashMap = res[0];
      final List<Map<String, dynamic>> cashBals = [];
      if (cashMap is Map) {
        final rawBals = cashMap['cash_balances'] ?? cashMap['balances'];
        if (rawBals is Map) {
          rawBals.forEach((k, v) {
            if (v is Map) {
              final m = Map<String, dynamic>.from(v);
              m['currency_id'] ??= k;
              cashBals.add(m);
            }
          });
        } else if (rawBals is List) {
          for (final e in rawBals) {
            if (e is Map) cashBals.add(Map<String, dynamic>.from(e));
          }
        }
      }

      double cTotal = (cashMap is Map)
          ? Fmt.toDouble(
              cashMap['total_cash_base'] ??
                  cashMap['totalCashBase'] ??
                  cashMap['total_base'] ??
                  cashMap['totalBase'] ??
                  cashMap['balance'],
            )
          : 0.0;
      if (cTotal == 0 && cashBals.isNotEmpty) {
        for (final b in cashBals) {
          cTotal += Fmt.toDouble(
            b['balance_base'] ??
                b['balance_base_book'] ??
                b['balance_base_current'] ??
                b['amount'] ??
                b['balance'],
          );
        }
      }

      final walls = ApiClient.extractList(res[2]);
      double wTotal = 0;
      for (final w in walls) {
        if (w['balances'] is List) {
          for (final b in w['balances']) {
            wTotal += Fmt.toDouble(b['balance']) * Fmt.toDouble(b['rate_to_base'], 1);
          }
        } else {
          wTotal += Fmt.toDouble(w['balance']);
        }
      }

      if (!mounted) return;
      setState(() {
        _cashBalances = cashBals;
        _cashTx = ApiClient.extractList(res[1]);
        _wallets = walls;
        _walletTx = ApiClient.extractList(res[3]);
        _currencies = ApiClient.extractList(res[4]);
        _cashBaseTotal = cTotal;
        _walletsBaseTotal = wTotal;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('فشل تحميل الصندوق والمحافظ: $e')));
    }
  }

  int? _baseCurrencyId() {
    if (_currencies.isEmpty) return null;
    for (final c in _currencies) {
      if (c['is_base'] == true || c['is_base'] == 1 || c['is_base'] == '1') {
        return Fmt.toInt(c['id']);
      }
    }
    for (final c in _currencies) {
      final code = (c['code'] ?? '').toString().trim().toUpperCase();
      final name = (c['name'] ?? '').toString().trim();
      if (code == 'YER' || code == 'ر.ي' || name.contains('يمني')) {
        return Fmt.toInt(c['id']);
      }
    }
    for (final c in _currencies) {
      if ((Fmt.toDouble(c['rate_to_base'], 0) - 1.0).abs() < 0.0001) {
        return Fmt.toInt(c['id']);
      }
    }
    return Fmt.toInt(_currencies.first['id']);
  }

  int? _secondaryCurrencyId(int? excludeId) {
    for (final c in _currencies) {
      final id = Fmt.toInt(c['id']);
      if (id != excludeId) return id;
    }
    return excludeId;
  }

  Map<String, dynamic>? _currencyById(int? id) {
    if (id == null) return null;
    for (final c in _currencies) {
      if (Fmt.toInt(c['id']) == id) return c;
    }
    return null;
  }

  void _openTransferSheet({String initialType = 'cash_in', int? initialWalletId}) {
    const validTypes = {'cash_in', 'cash_out', 'wallet', 'cash_exchange', 'wallet_exchange'};
    String type = validTypes.contains(initialType) ? initialType : 'cash_in';
    int? fromWalletId = (initialWalletId != null && _wallets.any((w) => Fmt.toInt(w['id']) == initialWalletId))
        ? initialWalletId
        : (_wallets.isNotEmpty ? Fmt.toInt(_wallets.first['id']) : null);
    int? toWalletId = _wallets.length > 1
        ? Fmt.toInt(_wallets.firstWhere((w) => Fmt.toInt(w['id']) != fromWalletId, orElse: () => _wallets.first)['id'])
        : fromWalletId;
    int? currencyId = _baseCurrencyId();
    int? toCurrencyId = _secondaryCurrencyId(currencyId);
    final amountCtrl = TextEditingController();
    final rateCtrl = TextEditingController();
    final feeCtrl = TextEditingController(text: '0');
    final noteCtrl = TextEditingController();
    String newOpId() => 'cw_${DateTime.now().millisecondsSinceEpoch}_${Random().nextInt(900000) + 100000}';
    String operationId = newOpId();
    bool feeDeducted = false;
    bool saving = false;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final isExchange = type == 'cash_exchange' || type == 'wallet_exchange';
          final amtVal = Fmt.toDouble(amountCtrl.text);
          final fromCur = _currencyById(currencyId);
          final toCur = _currencyById(toCurrencyId);
          final fromRate = Fmt.toDouble(fromCur?['rate_to_base'], 1.0);
          final toRate = Fmt.toDouble(toCur?['rate_to_base'], 1.0);
          final customRate = Fmt.toDouble(rateCtrl.text);
          double? previewDest;
          if (isExchange && amtVal > 0 && fromCur != null && toCur != null && currencyId != toCurrencyId) {
            final fromIsBase = (fromRate - 1.0).abs() < 0.0001 || Fmt.toInt(fromCur['is_base']) == 1;
            final toIsBase = (toRate - 1.0).abs() < 0.0001 || Fmt.toInt(toCur['is_base']) == 1;
            if (customRate > 0) {
              previewDest = fromIsBase && !toIsBase
                  ? (amtVal / customRate)
                  : (!fromIsBase && toIsBase ? (amtVal * customRate) : (amtVal * customRate));
            } else if (toRate > 0) {
              previewDest = (amtVal * fromRate) / toRate;
            }
          }

          return Padding(
            padding: EdgeInsets.fromLTRB(16, 16, 16, MediaQuery.of(ctx).viewInsets.bottom + 16),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('عمليات الصندوق والمحافظ', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    value: type,
                    decoration: const InputDecoration(labelText: 'نوع العملية'),
                    items: const [
                      DropdownMenuItem(value: 'cash_in', child: Text('إيداع من الصندوق إلى محفظة')),
                      DropdownMenuItem(value: 'cash_out', child: Text('سحب من محفظة إلى الصندوق')),
                      DropdownMenuItem(value: 'wallet', child: Text('تحويل من محفظة إلى محفظة')),
                      DropdownMenuItem(value: 'cash_exchange', child: Text('مصارفة نقدية داخل الصندوق')),
                      DropdownMenuItem(value: 'wallet_exchange', child: Text('مصارفة داخلية للمحفظة')),
                    ],
                    onChanged: (v) => setSheetState(() => type = v ?? 'cash_in'),
                  ),
                  const SizedBox(height: 10),
                  if (type == 'wallet') ...[
                    DropdownButtonFormField<int?>(
                      value: fromWalletId,
                      decoration: const InputDecoration(labelText: 'من محفظة'),
                      items: _wallets.map((w) => DropdownMenuItem<int?>(value: Fmt.toInt(w['id']), child: Text((w['name'] ?? '').toString()))).toList(),
                      onChanged: (v) => setSheetState(() => fromWalletId = v),
                    ),
                    const SizedBox(height: 10),
                    DropdownButtonFormField<int?>(
                      value: toWalletId,
                      decoration: const InputDecoration(labelText: 'إلى محفظة'),
                      items: _wallets.map((w) => DropdownMenuItem<int?>(value: Fmt.toInt(w['id']), child: Text((w['name'] ?? '').toString()))).toList(),
                      onChanged: (v) => setSheetState(() => toWalletId = v),
                    ),
                  ] else if (type == 'cash_in' || type == 'cash_out' || type == 'wallet_exchange') ...[
                    DropdownButtonFormField<int?>(
                      value: fromWalletId,
                      decoration: InputDecoration(
                        labelText: type == 'wallet_exchange'
                            ? 'المحفظة المراد المصارفة داخلها'
                            : (type == 'cash_in' ? 'المحفظة المستلمة' : 'المحفظة المسحوب منها'),
                      ),
                      items: _wallets.map((w) => DropdownMenuItem<int?>(value: Fmt.toInt(w['id']), child: Text((w['name'] ?? '').toString()))).toList(),
                      onChanged: (v) => setSheetState(() => fromWalletId = v),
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
                          onChanged: (_) => setSheetState(() {}),
                          decoration: const InputDecoration(labelText: 'المبلغ *'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: DropdownButtonFormField<int?>(
                          value: currencyId,
                          decoration: InputDecoration(labelText: isExchange ? 'من عملة' : 'العملة'),
                          items: _currencies
                              .map((c) => DropdownMenuItem<int?>(value: Fmt.toInt(c['id']), child: Text((c['code'] ?? c['name'] ?? '').toString())))
                              .toList(),
                          onChanged: (v) => setSheetState(() {
                            currencyId = v;
                            if (toCurrencyId == v) {
                              toCurrencyId = _secondaryCurrencyId(v);
                            }
                          }),
                        ),
                      ),
                    ],
                  ),
                  if (isExchange) ...[
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: DropdownButtonFormField<int?>(
                            value: toCurrencyId,
                            decoration: const InputDecoration(labelText: 'إلى عملة'),
                            items: _currencies
                                .map((c) => DropdownMenuItem<int?>(value: Fmt.toInt(c['id']), child: Text((c['code'] ?? c['name'] ?? '').toString())))
                                .toList(),
                            onChanged: (v) => setSheetState(() => toCurrencyId = v),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: rateCtrl,
                            textDirection: TextDirection.ltr,
                            textAlign: TextAlign.right,
                            keyboardType: const TextInputType.numberWithOptions(decimal: true),
                            onChanged: (_) => setSheetState(() {}),
                            decoration: const InputDecoration(labelText: 'سعر الصرف (اختياري)'),
                          ),
                        ),
                      ],
                    ),
                    if (previewDest != null) ...[
                      const SizedBox(height: 8),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        decoration: BoxDecoration(
                          color: AppTheme.purple.withOpacity(0.08),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: AppTheme.purple.withOpacity(0.25)),
                        ),
                        child: Text(
                          'المبلغ المتوقع بعد المصارفة: ${Fmt.money(previewDest, symbol: '')} ${toCur?['code'] ?? ''}',
                          style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: AppTheme.purple),
                        ),
                      ),
                    ],
                  ] else ...[
                    const SizedBox(height: 10),
                    TextField(
                      controller: feeCtrl,
                      textDirection: TextDirection.ltr,
                      textAlign: TextAlign.right,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(labelText: 'رسوم التحويل (إن وجدت)'),
                    ),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      value: feeDeducted,
                      onChanged: (v) => setSheetState(() => feeDeducted = v ?? false),
                      title: const Text('خصم الرسوم من المبلغ المحول', style: TextStyle(fontSize: 13)),
                    ),
                  ],
                  const SizedBox(height: 6),
                  TextField(controller: noteCtrl, decoration: const InputDecoration(labelText: 'ملاحظة')),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      onPressed: saving
                          ? null
                          : () async {
                              final amt = Fmt.toDouble(amountCtrl.text);
                              final fee = isExchange ? 0.0 : Fmt.toDouble(feeCtrl.text);
                              if (amt <= 0) {
                                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('أدخل مبلغاً صحيحاً')));
                                return;
                              }
                              if (isExchange && (currencyId == null || toCurrencyId == null || currencyId == toCurrencyId)) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text('اختر عملتين مختلفتين للمصارفة'), backgroundColor: AppTheme.danger),
                                );
                                return;
                              }
                              if (type == 'wallet' && (fromWalletId == null || toWalletId == null || fromWalletId == toWalletId)) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text('اختر محفظتين مختلفتين للتحويل'), backgroundColor: AppTheme.danger),
                                );
                                return;
                              }
                              if (!isExchange && feeDeducted && fee >= amt) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text('رسوم التحويل المخصومة يجب أن تكون أقل من المبلغ'), backgroundColor: AppTheme.danger),
                                );
                                return;
                              }
                              setSheetState(() => saving = true);
                              try {
                                if (type == 'wallet_exchange') {
                                  await ApiClient.instance.post('/wallets/exchange', {
                                    'wallet_id': fromWalletId,
                                    'from_currency_id': currencyId,
                                    'to_currency_id': toCurrencyId,
                                    'amount': amt,
                                    if (rateCtrl.text.trim().isNotEmpty) 'exchange_rate': Fmt.toDouble(rateCtrl.text),
                                    'fee': 0,
                                  }, operationId: operationId);
                                } else {
                                  await ApiClient.instance.post('/wallets/transfer', {
                                    'type': type,
                                    'wallet_id': fromWalletId,
                                    'from_wallet_id': fromWalletId,
                                    'to_wallet_id': toWalletId,
                                    'currency_id': currencyId,
                                    if (type == 'cash_exchange') 'from_currency_id': currencyId,
                                    if (type == 'cash_exchange') 'to_currency_id': toCurrencyId,
                                    if (type == 'cash_exchange' && rateCtrl.text.trim().isNotEmpty)
                                      'exchange_rate': Fmt.toDouble(rateCtrl.text),
                                    'amount': amt,
                                    'fee': fee,
                                    'fee_deducted_from_amount': feeDeducted,
                                    'note': noteCtrl.text.trim(),
                                  }, operationId: operationId);
                                }
                                if (!mounted) return;
                                Navigator.pop(ctx);
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text('تم تنفيذ العملية بنجاح ✓'), backgroundColor: AppTheme.success),
                                );
                                _loadData();
                              } catch (e) {
                                // إذا كان الخطأ من السيرفر (مثل 400 رصيد غير كافٍ) نولّد معرفاً جديداً حتى لا يعيد السيرفر نفس الرد المخزن عند التصحيح
                                if (e is ApiException && e.statusCode >= 400 && e.statusCode < 500) {
                                  operationId = newOpId();
                                }
                                if (ctx.mounted) setSheetState(() => saving = false);
                                if (mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e'), backgroundColor: AppTheme.danger));
                                }
                              }
                            },
                      icon: const Icon(Icons.swap_horiz),
                      label: Text(saving ? 'جاري التنفيذ...' : 'تنفيذ العملية'),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    ).whenComplete(() {
      amountCtrl.dispose();
      rateCtrl.dispose();
      feeCtrl.dispose();
      noteCtrl.dispose();
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('الصندوق والمحافظ'),
        actions: [
          IconButton(icon: const Icon(Icons.refresh), onPressed: _loadData),
          const NotificationBellButton(),
        ],
        bottom: TabBar(
          controller: _tabCtrl,
          indicatorColor: Colors.white,
          labelColor: Colors.white,
          unselectedLabelColor: Colors.white70,
          tabs: const [
            Tab(text: 'الصندوق'),
            Tab(text: 'المحافظ'),
            Tab(text: 'الحركات'),
          ],
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: AppTheme.success,
        foregroundColor: Colors.white,
        icon: const Icon(Icons.swap_horiz),
        label: const Text('تحويل / مصارفة'),
        onPressed: _openTransferSheet,
      ),
      body: Column(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            color: AppTheme.primary.withOpacity(0.06),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('إجمالي الصندوق', style: TextStyle(fontSize: 11, color: Colors.grey)),
                      Text(Fmt.money(_cashBaseTotal), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900, color: AppTheme.success)),
                    ],
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('إجمالي المحافظ', style: TextStyle(fontSize: 11, color: Colors.grey)),
                      Text(Fmt.money(_walletsBaseTotal), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900, color: AppTheme.primary)),
                    ],
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      const Text('السيولة الكلية', style: TextStyle(fontSize: 11, color: Colors.grey)),
                      Text(Fmt.money(_cashBaseTotal + _walletsBaseTotal),
                          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900, color: AppTheme.purple)),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : TabBarView(
                    controller: _tabCtrl,
                    children: [
                      _buildCashTab(),
                      _buildWalletsTab(),
                      _buildAllTxTab(),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _quickOpBtn(String label, IconData icon, Color color, String opType) {
    return Expanded(
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _openTransferSheet(initialType: opType),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
          decoration: BoxDecoration(
            color: color.withOpacity(0.1),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: color.withOpacity(0.28)),
          ),
          child: Column(
            children: [
              Icon(icon, color: color, size: 20),
              const SizedBox(height: 4),
              Text(label, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: color), textAlign: TextAlign.center),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCashTab() {
    return RefreshIndicator(
      onRefresh: _loadData,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 84),
        children: [
          Row(
            children: [
              _quickOpBtn('توريد للصندوق', Icons.arrow_downward, AppTheme.success, 'cash_out'),
              const SizedBox(width: 6),
              _quickOpBtn('إيداع لمحفظة', Icons.arrow_upward, AppTheme.danger, 'cash_in'),
              const SizedBox(width: 6),
              _quickOpBtn('تحويل محافظ', Icons.swap_horiz, AppTheme.primary, 'wallet'),
              const SizedBox(width: 6),
              _quickOpBtn('مصارفة صندوق', Icons.currency_exchange, AppTheme.purple, 'cash_exchange'),
            ],
          ),
          const SizedBox(height: 14),
          const Text('أرصدة الصندوق النقدي', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
          const SizedBox(height: 8),
          if (_cashBalances.isEmpty)
            const Card(child: ListTile(title: Text('لا توجد أرصدة نقدية')))
          else
            ..._cashBalances.map((b) {
              final bal = Fmt.toDouble(b['amount'] ?? b['balance']);
              final balBase = Fmt.toDouble(b['balance_base'] ?? b['balance_base_current']);
              final code = (b['code'] ?? b['currency_name'] ?? '').toString();
              return Card(
                child: ListTile(
                  leading: const CircleAvatar(
                    backgroundColor: Color(0xFFD1FAE5),
                    child: Icon(Icons.payments_outlined, color: AppTheme.success),
                  ),
                  title: Text(code, style: const TextStyle(fontWeight: FontWeight.w800)),
                  subtitle: Text(
                    balBase > 0 && balBase != bal
                        ? 'المعادل بالعملة الأساسية: ${Fmt.money(balBase)}'
                        : 'رصيد نقدي متاح بالصندوق',
                    style: const TextStyle(fontSize: 11.5),
                  ),
                  trailing: Text(
                    '${Fmt.money(bal, symbol: '')} $code',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w900,
                      color: bal >= 0 ? AppTheme.success : AppTheme.danger,
                    ),
                  ),
                ),
              );
            }),
          const SizedBox(height: 16),
          const Text('أسعار الصرف المعتمدة', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: _currencies
                .map((c) => Chip(
                      avatar: const Icon(Icons.currency_exchange, size: 16, color: AppTheme.primary),
                      label: Text('${c['code'] ?? ''}: ${Fmt.money(c['rate_to_base'])}',
                          style: const TextStyle(fontWeight: FontWeight.w700)),
                    ))
                .toList(),
          ),
        ],
      ),
    );
  }

  Widget _buildWalletsTab() {
    return RefreshIndicator(
      onRefresh: _loadData,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 84),
        children: _wallets.map((w) {
          final bals = (w['balances'] is List) ? (w['balances'] as List) : [];
          return Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const CircleAvatar(
                        radius: 16,
                        backgroundColor: Color(0xFFDBEAFE),
                        child: Icon(Icons.account_balance_wallet, size: 17, color: AppTheme.primary),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text((w['name'] ?? '').toString(),
                            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15.5)),
                      ),
                      TextButton.icon(
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                          foregroundColor: AppTheme.purple,
                        ),
                        onPressed: () => _openTransferSheet(
                          initialType: 'wallet_exchange',
                          initialWalletId: Fmt.toInt(w['id']),
                        ),
                        icon: const Icon(Icons.currency_exchange, size: 16),
                        label: const Text('مصارفة داخلية', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  if (bals.isEmpty)
                    Text('الرصيد: ${Fmt.money(w['balance'])}',
                        style: const TextStyle(color: AppTheme.primary, fontWeight: FontWeight.w900, fontSize: 16))
                  else
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: bals.map((b) {
                        final val = Fmt.toDouble(b['balance']);
                        return Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          decoration: BoxDecoration(
                            color: (val >= 0 ? AppTheme.primary : AppTheme.danger).withOpacity(0.1),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            '${Fmt.money(val, symbol: '')} ${b['code'] ?? ''}',
                            style: TextStyle(
                              fontWeight: FontWeight.w800,
                              color: val >= 0 ? AppTheme.primary : AppTheme.danger,
                            ),
                          ),
                        );
                      }).toList(),
                    ),
                ],
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  static String _arTxType(String raw) {
    switch (raw.toLowerCase()) {
      case 'deposit':
      case 'in':
      case 'cash_in':
        return 'إيداع / توريد';
      case 'withdraw':
      case 'out':
      case 'cash_out':
        return 'سحب / صرف';
      case 'open':
        return 'رصيد افتتاحي';
      case 'credit':
        return 'دائن (+)';
      case 'debit':
        return 'مدين (-)';
      case 'transfer':
      case 'wallet_to_wallet':
        return 'تحويل بين المحافظ';
      case 'cash_exchange':
      case 'exchange':
        return 'مصارفة عملات';
      default:
        return raw;
    }
  }

  String _txCategory(Map<String, dynamic> tx) {
    final raw = (tx['type'] ?? '').toString().toLowerCase();
    final desc = (tx['description'] ?? tx['note'] ?? '').toString().toLowerCase();
    if (raw.contains('exchange') || desc.contains('مصارفة')) return 'exchange';
    if (raw.contains('transfer') || raw == 'wallet_to_wallet' || desc.contains('تحويل بين')) return 'transfer';
    if (['deposit', 'open', 'in', 'credit', 'cash_in'].contains(raw)) return 'deposit';
    return 'withdraw';
  }

  double _txRateToBase(Map<String, dynamic> tx) {
    final directRate = Fmt.toDouble(tx['rate_to_base'] ?? tx['exchange_rate'], 0);
    if (directRate > 0) return directRate;
    final cid = tx['currency_id'] != null ? Fmt.toInt(tx['currency_id']) : null;
    if (cid != null) {
      final cur = _currencyById(cid);
      final r = Fmt.toDouble(cur?['rate_to_base'], 0);
      if (r > 0) return r;
    }
    final rawCode = (tx['currency_code'] ?? tx['currency'] ?? '').toString().trim().toUpperCase();
    if (rawCode.isNotEmpty && rawCode != 'YER' && rawCode != 'ر.ي' && rawCode != 'ريال') {
      for (final c in _currencies) {
        final cCode = (c['code'] ?? '').toString().trim().toUpperCase();
        if (cCode == rawCode) {
          final r = Fmt.toDouble(c['rate_to_base'], 0);
          if (r > 0) return r;
        }
      }
    }
    return 1.0;
  }

  bool _matchesDatePreset(dynamic rawDate) {
    if (_txDatePreset == 'all') return true;
    final s = (rawDate ?? '').toString().trim();
    if (s.isEmpty) return false;
    final dt = DateTime.tryParse(s) ?? DateTime.tryParse(s.replaceAll(' ', 'T'));
    if (dt == null) return false;
    final local = dt.toLocal();
    final d = DateTime(local.year, local.month, local.day);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    if (_txDatePreset == 'today') return d == today;
    if (_txDatePreset == '7d') return !d.isBefore(today.subtract(const Duration(days: 6)));
    if (_txDatePreset == '30d') return !d.isBefore(today.subtract(const Duration(days: 29)));
    if (_txDatePreset == 'custom' && _txCustomRange != null) {
      final start = DateTime(_txCustomRange!.start.year, _txCustomRange!.start.month, _txCustomRange!.start.day);
      final end = DateTime(_txCustomRange!.end.year, _txCustomRange!.end.month, _txCustomRange!.end.day);
      return !d.isBefore(start) && !d.isAfter(end);
    }
    return true;
  }

  Future<void> _pickCustomDateRange() async {
    final now = DateTime.now();
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: DateTime(now.year + 1, 12, 31),
      initialDateRange: _txCustomRange ??
          DateTimeRange(
            start: now.subtract(const Duration(days: 7)),
            end: now,
          ),
      helpText: 'اختر الفترة الزمنية للحركات',
      saveText: 'تطبيق',
      cancelText: 'إلغاء',
    );
    if (picked != null && mounted) {
      setState(() {
        _txCustomRange = picked;
        _txDatePreset = 'custom';
      });
    }
  }

  String _formatDateYmd(DateTime d) {
    return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  String _sourceFilterLabel() {
    if (_txSourceFilter == 'all') return 'الكل (الصندوق والمحافظ)';
    if (_txSourceFilter == 'cash') return 'الصندوق فقط';
    if (_txSourceFilter == 'wallets') return 'كل المحافظ';
    if (_txSourceFilter.startsWith('wallet:')) {
      final wid = int.tryParse(_txSourceFilter.substring(7));
      for (final w in _wallets) {
        if (Fmt.toInt(w['id']) == wid) return 'محفظة ${(w['name'] ?? '').toString()}';
      }
      return 'محفظة محددة';
    }
    return 'الكل';
  }

  String _typeFilterLabel() {
    switch (_txTypeFilter) {
      case 'deposit':
        return 'إيداع / توريد';
      case 'withdraw':
        return 'سحب / صرف';
      case 'exchange':
        return 'مصارفة';
      case 'transfer':
        return 'تحويل';
      default:
        return 'كل العمليات';
    }
  }

  String _dateFilterLabel() {
    switch (_txDatePreset) {
      case 'today':
        return 'اليوم';
      case '7d':
        return 'آخر 7 أيام';
      case '30d':
        return 'آخر 30 يوماً';
      case 'custom':
        if (_txCustomRange != null) {
          return '${_formatDateYmd(_txCustomRange!.start)} إلى ${_formatDateYmd(_txCustomRange!.end)}';
        }
        return 'فترة مخصصة';
      default:
        return 'كل التواريخ';
    }
  }

  Future<void> _exportMovements(List<Map<String, dynamic>> filtered, double totalIn, double totalOut, {bool asImage = false}) async {
    if (_exportingPdf) return;
    if (filtered.isEmpty) {
      QuickToast.show(context, 'لا توجد حركات لتصديرها', isError: true);
      return;
    }
    setState(() => _exportingPdf = true);
    try {
      final summary = '${_sourceFilterLabel()} • ${_typeFilterLabel()} • ${_dateFilterLabel()}';
      final bytes = await PdfInvoiceService.buildCashMovementsPdf(
        filterSummary: summary,
        rows: filtered,
        totalIn: totalIn,
        totalOut: totalOut,
        cashBaseTotal: _cashBaseTotal,
        walletsBaseTotal: _walletsBaseTotal,
      );
      final stamp = Fmt.todayIso().replaceAll('-', '');
      if (asImage) {
        await PdfInvoiceService.saveAndShareAsImage(bytes, 'cash_movements_$stamp', share: false);
        if (mounted) QuickToast.show(context, 'تم حفظ كشف الحركات كصورة في المعرض');
      } else {
        await PdfInvoiceService.savePdfToDevice(bytes, 'cash_movements_$stamp');
        if (mounted) QuickToast.show(context, 'تم حفظ كشف حركات الصندوق كملف PDF في الملفات');
      }
    } catch (e) {
      if (mounted) QuickToast.show(context, 'تعذر حفظ الكشف: $e', isError: true);
    } finally {
      if (mounted) setState(() => _exportingPdf = false);
    }
  }

  Widget _buildAllTxTab() {
    final combined = [
      ..._cashTx.map((e) => {...e, '_src': 'صندوق', '_isCash': true}),
      ..._walletTx.map((e) => {...e, '_src': (e['wallet_name'] ?? 'محفظة').toString(), '_isCash': false}),
    ];
    combined.sort((a, b) => (b['created_at'] ?? '').toString().compareTo((a['created_at'] ?? '').toString()));

    final filtered = combined.where((tx) {
      // Source / Wallet filter
      if (_txSourceFilter == 'cash' && tx['_isCash'] != true) return false;
      if (_txSourceFilter == 'wallets' && tx['_isCash'] == true) return false;
      if (_txSourceFilter.startsWith('wallet:')) {
        if (tx['_isCash'] == true) return false;
        final wid = int.tryParse(_txSourceFilter.substring(7));
        if (wid != null && Fmt.toInt(tx['wallet_id']) != wid) {
          String? wName;
          for (final w in _wallets) {
            if (Fmt.toInt(w['id']) == wid) {
              wName = (w['name'] ?? '').toString();
              break;
            }
          }
          if (wName == null || (tx['_src'] ?? '').toString() != wName) return false;
        }
      }
      // Operation type filter
      if (_txTypeFilter != 'all' && _txCategory(tx) != _txTypeFilter) return false;
      // Date filter
      if (!_matchesDatePreset(tx['created_at'] ?? tx['date'])) return false;
      return true;
    }).toList();

    double totalIn = 0;
    double totalOut = 0;
    for (final tx in filtered) {
      final rawType = (tx['type'] ?? '').toString().toLowerCase();
      final isIn = ['deposit', 'open', 'in', 'credit', 'cash_in'].contains(rawType);
      final amtBase = Fmt.toDouble(tx['amount']) * _txRateToBase(tx);
      if (isIn) {
        totalIn += amtBase;
      } else {
        totalOut += amtBase;
      }
    }

    final validSourceKeys = <String>{
      'all',
      'cash',
      'wallets',
      ..._wallets.map((w) => 'wallet:${Fmt.toInt(w['id'])}'),
    };
    final effectiveSource = validSourceKeys.contains(_txSourceFilter) ? _txSourceFilter : 'all';

    Widget dateChip(String key, String label, {VoidCallback? onTap}) => Padding(
          padding: const EdgeInsets.only(left: 6),
          child: ChoiceChip(
            visualDensity: VisualDensity.compact,
            label: Text(label, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700)),
            selected: _txDatePreset == key,
            onSelected: (_) {
              if (onTap != null) {
                onTap();
              } else {
                setState(() => _txDatePreset = key);
              }
            },
          ),
        );

    Widget typeChip(String key, String label) => Padding(
          padding: const EdgeInsets.only(left: 6),
          child: ChoiceChip(
            visualDensity: VisualDensity.compact,
            label: Text(label, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700)),
            selected: _txTypeFilter == key,
            onSelected: (_) => setState(() => _txTypeFilter = key),
          ),
        );

    final hasActiveFilter = effectiveSource != 'all' || _txTypeFilter != 'all' || _txDatePreset != 'all';

    return Column(
      children: [
        // Filter Panel
        Container(
          color: Theme.of(context).cardColor,
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Row 1: Source/Wallet Dropdown + Export PDF / Image
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      value: effectiveSource,
                      isDense: true,
                      decoration: const InputDecoration(
                        labelText: 'الحساب / المحفظة',
                        contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      ),
                      items: [
                        const DropdownMenuItem(value: 'all', child: Text('الكل (الصندوق والمحافظ)', overflow: TextOverflow.ellipsis)),
                        DropdownMenuItem(value: 'cash', child: Text('الصندوق فقط (${_cashTx.length})')),
                        DropdownMenuItem(value: 'wallets', child: Text('كل المحافظ (${_walletTx.length})')),
                        ..._wallets.map((w) => DropdownMenuItem(
                              value: 'wallet:${Fmt.toInt(w['id'])}',
                              child: Text('محفظة: ${(w['name'] ?? '').toString()}', overflow: TextOverflow.ellipsis),
                            )),
                      ],
                      onChanged: (v) => setState(() => _txSourceFilter = v ?? 'all'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: AppTheme.primary,
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                    ),
                    onPressed: _exportingPdf ? null : () => _exportMovements(filtered, totalIn, totalOut, asImage: false),
                    icon: _exportingPdf
                        ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                        : const Icon(Icons.picture_as_pdf_outlined, size: 17),
                    label: const Text('حفظ PDF', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
                  ),
                  const SizedBox(width: 6),
                  IconButton.filledTonal(
                    tooltip: 'حفظ الكشف كصورة',
                    onPressed: _exportingPdf ? null : () => _exportMovements(filtered, totalIn, totalOut, asImage: true),
                    icon: const Icon(Icons.image_outlined, size: 19),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              // Row 2: Date Presets
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    dateChip('all', 'كل التواريخ'),
                    dateChip('today', 'اليوم'),
                    dateChip('7d', 'آخر 7 أيام'),
                    dateChip('30d', 'آخر 30 يوماً'),
                    dateChip(
                      'custom',
                      _txDatePreset == 'custom' && _txCustomRange != null
                          ? '${_formatDateYmd(_txCustomRange!.start)} .. ${_formatDateYmd(_txCustomRange!.end)}'
                          : 'فترة مخصصة 📅',
                      onTap: _pickCustomDateRange,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 4),
              // Row 3: Operation Type Chips
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    typeChip('all', 'كل العمليات'),
                    typeChip('deposit', 'إيداع (+)'),
                    typeChip('withdraw', 'سحب (-)'),
                    typeChip('exchange', 'مصارفة'),
                    typeChip('transfer', 'تحويل'),
                    if (hasActiveFilter)
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: TextButton(
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                          ),
                          onPressed: () => setState(() {
                            _txSourceFilter = 'all';
                            _txTypeFilter = 'all';
                            _txDatePreset = 'all';
                            _txCustomRange = null;
                          }),
                          child: const Text('إعادة ضبط', style: TextStyle(fontSize: 11.5, color: AppTheme.danger)),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 6),
              // Compact Filtered Summary Bar
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: AppTheme.primary.withOpacity(0.06),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text('النتائج: ${filtered.length}', style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800)),
                    Text('وارد: +${Fmt.money(totalIn, symbol: '')}',
                        style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: AppTheme.success)),
                    Text('صادر: -${Fmt.money(totalOut, symbol: '')}',
                        style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: AppTheme.danger)),
                  ],
                ),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: RefreshIndicator(
            onRefresh: _loadData,
            child: filtered.isEmpty
                ? const Center(child: Text('لا توجد حركات مطابقة لمعايير التصفية'))
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(12, 6, 12, 84),
                    itemCount: filtered.length,
                    itemBuilder: (_, i) {
                      final tx = filtered[i];
                      final rawType = (tx['type'] ?? '').toString();
                      final isIn = ['deposit', 'open', 'in', 'credit', 'cash_in'].contains(rawType.toLowerCase());
                      final desc = (tx['description'] ?? tx['note'] ?? '').toString().trim();
                      final label = desc.isNotEmpty ? desc : _arTxType(rawType);
                      final rawCurr = (tx['currency_code'] ?? tx['currency'] ?? '').toString().trim();
                      final currLabel = (rawCurr.isEmpty || rawCurr.toUpperCase() == 'YER' || rawCurr == 'ر.ي') ? 'ريال' : rawCurr;
                      return Card(
                        child: ListTile(
                          dense: true,
                          leading: CircleAvatar(
                            radius: 16,
                            backgroundColor: (isIn ? AppTheme.success : AppTheme.danger).withOpacity(0.12),
                            child: Icon(isIn ? Icons.arrow_downward : Icons.arrow_upward,
                                size: 16, color: isIn ? AppTheme.success : AppTheme.danger),
                          ),
                          title: Text('${tx['_src']} - $label',
                              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5)),
                          subtitle: Text('${_arTxType(rawType)} | ${Fmt.dateShort(tx['created_at'])}',
                              style: const TextStyle(fontSize: 11.5)),
                          trailing: Text(
                            '${isIn ? '+' : '-'}${Fmt.money(tx['amount'], symbol: '')} $currLabel',
                            style: TextStyle(fontWeight: FontWeight.w900, color: isIn ? AppTheme.success : AppTheme.danger),
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ),
      ],
    );
  }
}
