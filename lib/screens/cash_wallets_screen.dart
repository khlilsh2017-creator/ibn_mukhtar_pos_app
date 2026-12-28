import 'package:flutter/material.dart';
import '../core/api_client.dart';
import '../core/app_theme.dart';
import '../core/formatters.dart';
import '../widgets/notifications_sheet.dart';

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
  String _txFilter = 'all'; // all, cash, wallet, in, out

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
        api.get('/cash/transactions', query: {'limit': 60}).catchError((_) => []),
        api.get('/wallets').catchError((_) => []),
        api.get('/wallets/transactions', query: {'limit': 60}).catchError((_) => []),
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

  void _openTransferSheet({String initialType = 'cash_in'}) {
    String type = initialType;
    int? fromWalletId = _wallets.isNotEmpty ? Fmt.toInt(_wallets.first['id']) : null;
    int? toWalletId = _wallets.length > 1 ? Fmt.toInt(_wallets[1]['id']) : fromWalletId;
    int? currencyId = _currencies.isNotEmpty ? Fmt.toInt(_currencies.first['id']) : null;
    int? toCurrencyId = _currencies.length > 1 ? Fmt.toInt(_currencies[1]['id']) : currencyId;
    final amountCtrl = TextEditingController();
    final rateCtrl = TextEditingController();
    final feeCtrl = TextEditingController(text: '0');
    final noteCtrl = TextEditingController();
    bool feeDeducted = false;
    bool saving = false;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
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
                      DropdownMenuItem(value: 'cash_exchange', child: Text('مصارفة نقدية بين عملتين')),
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
                  ] else if (type == 'cash_in' || type == 'cash_out') ...[
                    DropdownButtonFormField<int?>(
                      value: fromWalletId,
                      decoration: InputDecoration(labelText: type == 'cash_in' ? 'المحفظة المستلمة' : 'المحفظة المسحوب منها'),
                      items: _wallets.map((w) => DropdownMenuItem<int?>(value: Fmt.toInt(w['id']), child: Text((w['name'] ?? '').toString()))).toList(),
                      onChanged: (v) => setSheetState(() => fromWalletId = v),
                    ),
                  ],
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(controller: amountCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'المبلغ *')),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: DropdownButtonFormField<int?>(
                          value: currencyId,
                          decoration: InputDecoration(labelText: type == 'cash_exchange' ? 'من عملة' : 'العملة'),
                          items: _currencies
                              .map((c) => DropdownMenuItem<int?>(value: Fmt.toInt(c['id']), child: Text((c['code'] ?? c['name'] ?? '').toString())))
                              .toList(),
                          onChanged: (v) => setSheetState(() => currencyId = v),
                        ),
                      ),
                    ],
                  ),
                  if (type == 'cash_exchange') ...[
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
                            keyboardType: const TextInputType.numberWithOptions(decimal: true),
                            decoration: const InputDecoration(labelText: 'سعر الصرف (اختياري)'),
                          ),
                        ),
                      ],
                    ),
                  ] else ...[
                    const SizedBox(height: 10),
                    TextField(controller: feeCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'رسوم التحويل (إن وجدت)')),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      value: feeDeducted,
                      onChanged: (v) => setSheetState(() => feeDeducted = v ?? false),
                      title: const Text('خصم الرسوم من المبلغ المحول', style: TextStyle(fontSize: 13)),
                    ),
                  ],
                  TextField(controller: noteCtrl, decoration: const InputDecoration(labelText: 'ملاحظة')),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      onPressed: saving
                          ? null
                          : () async {
                              final amt = Fmt.toDouble(amountCtrl.text);
                              if (amt <= 0) {
                                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('أدخل مبلغاً صحيحاً')));
                                return;
                              }
                              setSheetState(() => saving = true);
                              try {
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
                                  'fee': type == 'cash_exchange' ? 0 : Fmt.toDouble(feeCtrl.text),
                                  'fee_deducted_from_amount': feeDeducted,
                                  'note': noteCtrl.text.trim(),
                                });
                                if (!mounted) return;
                                Navigator.pop(ctx);
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text('تم تنفيذ العملية بنجاح ✓'), backgroundColor: AppTheme.success),
                                );
                                _loadData();
                              } catch (e) {
                                setSheetState(() => saving = false);
                                ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e'), backgroundColor: AppTheme.danger));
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
    );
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
              _quickOpBtn('توريد للصندوق', Icons.arrow_downward, AppTheme.success, 'cash_in'),
              const SizedBox(width: 6),
              _quickOpBtn('سحب لمحفظة', Icons.arrow_upward, AppTheme.danger, 'cash_out'),
              const SizedBox(width: 6),
              _quickOpBtn('تحويل محافظ', Icons.swap_horiz, AppTheme.primary, 'wallet_to_wallet'),
              const SizedBox(width: 6),
              _quickOpBtn('مصارفة', Icons.currency_exchange, AppTheme.purple, 'cash_exchange'),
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
                            '${Fmt.money(val)} ${b['code'] ?? ''}',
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

  Widget _buildAllTxTab() {
    final combined = [
      ..._cashTx.map((e) => {...e, '_src': 'صندوق', '_isCash': true}),
      ..._walletTx.map((e) => {...e, '_src': (e['wallet_name'] ?? 'محفظة').toString(), '_isCash': false}),
    ];
    combined.sort((a, b) => (b['created_at'] ?? '').toString().compareTo((a['created_at'] ?? '').toString()));

    final filtered = combined.where((tx) {
      final isIn = ['deposit', 'open', 'in', 'credit', 'cash_in'].contains((tx['type'] ?? '').toString().toLowerCase());
      if (_txFilter == 'cash') return tx['_isCash'] == true;
      if (_txFilter == 'wallet') return tx['_isCash'] == false;
      if (_txFilter == 'in') return isIn;
      if (_txFilter == 'out') return !isIn;
      return true;
    }).toList();

    Widget chip(String key, String label) => Padding(
          padding: const EdgeInsets.only(left: 6),
          child: ChoiceChip(
            label: Text(label, style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
            selected: _txFilter == key,
            onSelected: (_) => setState(() => _txFilter = key),
          ),
        );

    return Column(
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
          child: Row(
            children: [
              chip('all', 'الكل (${combined.length})'),
              chip('cash', 'الصندوق (${_cashTx.length})'),
              chip('wallet', 'المحافظ (${_walletTx.length})'),
              chip('in', 'وارد (+)'),
              chip('out', 'صادر (-)'),
            ],
          ),
        ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: _loadData,
            child: filtered.isEmpty
                ? const Center(child: Text('لا توجد حركات مطابقة'))
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(12, 6, 12, 84),
                    itemCount: filtered.length,
                    itemBuilder: (_, i) {
                      final tx = filtered[i];
                      final rawType = (tx['type'] ?? '').toString();
                      final isIn = ['deposit', 'open', 'in', 'credit', 'cash_in'].contains(rawType.toLowerCase());
                      final desc = (tx['description'] ?? tx['note'] ?? '').toString().trim();
                      final label = desc.isNotEmpty ? desc : _arTxType(rawType);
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
                            '${isIn ? '+' : '-'}${Fmt.money(tx['amount'])} ${tx['currency_code'] ?? ''}',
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
