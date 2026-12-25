import 'package:flutter/material.dart';
import '../core/api_client.dart';
import '../core/app_theme.dart';
import '../core/formatters.dart';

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

  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(length: 2, vsync: this);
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
        api.get('/cash/transactions', query: {'limit': 50}).catchError((_) => []),
        api.get('/wallets').catchError((_) => []),
        api.get('/wallets/transactions', query: {'limit': 50}).catchError((_) => []),
        api.get('/currencies').catchError((_) => []),
      ]);
      final cashMap = res[0];
      final cashBals = (cashMap is Map && cashMap['balances'] is List)
          ? (cashMap['balances'] as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
          : <Map<String, dynamic>>[];

      if (!mounted) return;
      setState(() {
        _cashBalances = cashBals;
        _cashTx = ApiClient.extractList(res[1]);
        _wallets = ApiClient.extractList(res[2]);
        _walletTx = ApiClient.extractList(res[3]);
        _currencies = ApiClient.extractList(res[4]);
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('فشل تحميل الصندوق والمحافظ: $e')));
    }
  }

  void _openTransferSheet() {
    String type = 'cash_in'; // cash_in (صندوق -> محفظة) | cash_out (محفظة -> صندوق) | wallet (محفظة -> محفظة)
    int? fromWalletId = _wallets.isNotEmpty ? Fmt.toInt(_wallets.first['id']) : null;
    int? toWalletId = _wallets.length > 1 ? Fmt.toInt(_wallets[1]['id']) : fromWalletId;
    int? currencyId = _currencies.isNotEmpty ? Fmt.toInt(_currencies.first['id']) : null;
    final amountCtrl = TextEditingController();
    final feeCtrl = TextEditingController(text: '0');
    final noteCtrl = TextEditingController();
    bool saving = false;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          return Padding(
            padding: EdgeInsets.fromLTRB(16, 16, 16, MediaQuery.of(ctx).viewInsets.bottom + 16),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('تحويل بين الصندوق والمحافظ', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    value: type,
                    decoration: const InputDecoration(labelText: 'نوع العملية'),
                    items: const [
                      DropdownMenuItem(value: 'cash_in', child: Text('إيداع من الصندوق إلى محفظة')),
                      DropdownMenuItem(value: 'cash_out', child: Text('سحب من محفظة إلى الصندوق')),
                      DropdownMenuItem(value: 'wallet', child: Text('تحويل من محفظة إلى محفظة')),
                    ],
                    onChanged: (v) => setSheetState(() => type = v ?? 'cash_in'),
                  ),
                  const SizedBox(height: 10),
                  if (type == 'wallet') ...[
                    DropdownButtonFormField<int?>(
                      value: fromWalletId,
                      decoration: const InputDecoration(labelText: 'من محفظة'),
                      items: _wallets
                          .map((w) => DropdownMenuItem<int?>(value: Fmt.toInt(w['id']), child: Text((w['name'] ?? '').toString())))
                          .toList(),
                      onChanged: (v) => setSheetState(() => fromWalletId = v),
                    ),
                    const SizedBox(height: 10),
                    DropdownButtonFormField<int?>(
                      value: toWalletId,
                      decoration: const InputDecoration(labelText: 'إلى محفظة'),
                      items: _wallets
                          .map((w) => DropdownMenuItem<int?>(value: Fmt.toInt(w['id']), child: Text((w['name'] ?? '').toString())))
                          .toList(),
                      onChanged: (v) => setSheetState(() => toWalletId = v),
                    ),
                  ] else ...[
                    DropdownButtonFormField<int?>(
                      value: fromWalletId,
                      decoration: InputDecoration(labelText: type == 'cash_in' ? 'المحفظة المستلمة' : 'المحفظة المسحوب منها'),
                      items: _wallets
                          .map((w) => DropdownMenuItem<int?>(value: Fmt.toInt(w['id']), child: Text((w['name'] ?? '').toString())))
                          .toList(),
                      onChanged: (v) => setSheetState(() => fromWalletId = v),
                    ),
                  ],
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: amountCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(labelText: 'المبلغ *'),
                        ),
                      ),
                      const SizedBox(width: 10),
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
                  TextField(
                    controller: feeCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'رسوم التحويل (إن وجدت)'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: noteCtrl,
                    decoration: const InputDecoration(labelText: 'ملاحظة'),
                  ),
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
                                  'amount': amt,
                                  'fee': Fmt.toDouble(feeCtrl.text),
                                  'note': noteCtrl.text.trim(),
                                });
                                if (!mounted) return;
                                Navigator.pop(ctx);
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text('تم تنفيذ التحويل بنجاح ✓'), backgroundColor: AppTheme.success),
                                );
                                _loadData();
                              } catch (e) {
                                setSheetState(() => saving = false);
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(content: Text('فشل التحويل: $e'), backgroundColor: AppTheme.danger),
                                );
                              }
                            },
                      icon: const Icon(Icons.swap_horiz),
                      label: Text(saving ? 'جاري التنفيذ...' : 'تنفيذ التحويل'),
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
        ],
        bottom: TabBar(
          controller: _tabCtrl,
          indicatorColor: Colors.white,
          labelColor: Colors.white,
          unselectedLabelColor: Colors.white70,
          tabs: const [
            Tab(text: 'الصندوق النقدي'),
            Tab(text: 'المحافظ'),
          ],
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: AppTheme.success,
        foregroundColor: Colors.white,
        icon: const Icon(Icons.swap_horiz),
        label: const Text('تحويل'),
        onPressed: _openTransferSheet,
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : TabBarView(
              controller: _tabCtrl,
              children: [
                _buildCashTab(),
                _buildWalletsTab(),
              ],
            ),
    );
  }

  Widget _buildCashTab() {
    return RefreshIndicator(
      onRefresh: _loadData,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 80),
        children: [
          const Text('أرصدة الصندوق حسب العملة', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
          const SizedBox(height: 8),
          if (_cashBalances.isEmpty)
            const Card(child: ListTile(title: Text('لا توجد أرصدة مسجلة')))
          else
            ..._cashBalances.map((b) => Card(
                  child: ListTile(
                    leading: const CircleAvatar(
                      backgroundColor: Color(0xFFE6F4EA),
                      child: Icon(Icons.payments_outlined, color: AppTheme.success),
                    ),
                    title: Text((b['code'] ?? b['currency_name'] ?? '').toString(), style: const TextStyle(fontWeight: FontWeight.w800)),
                    trailing: Text(
                      Fmt.money(b['balance']),
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: AppTheme.success),
                    ),
                  ),
                )),
          const SizedBox(height: 16),
          const Text('آخر حركات الصندوق', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
          const SizedBox(height: 8),
          ..._cashTx.take(30).map((tx) {
            final isIn = ['deposit', 'open', 'in'].contains((tx['type'] ?? '').toString());
            return Card(
              child: ListTile(
                dense: true,
                leading: Icon(isIn ? Icons.arrow_downward : Icons.arrow_upward, color: isIn ? AppTheme.success : AppTheme.danger),
                title: Text((tx['description'] ?? tx['note'] ?? tx['type'] ?? '').toString()),
                subtitle: Text(Fmt.dateShort(tx['created_at'])),
                trailing: Text(
                  '${isIn ? '+' : '-'}${Fmt.money(tx['amount'])} ${tx['currency_code'] ?? ''}',
                  style: TextStyle(fontWeight: FontWeight.w700, color: isIn ? AppTheme.success : AppTheme.danger),
                ),
              ),
            );
          }),
        ],
      ),
    );
  }

  Widget _buildWalletsTab() {
    return RefreshIndicator(
      onRefresh: _loadData,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 80),
        children: [
          const Text('أرصدة المحافظ', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
          const SizedBox(height: 8),
          ..._wallets.map((w) {
            final bals = (w['balances'] is List) ? (w['balances'] as List) : [];
            return Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text((w['name'] ?? '').toString(), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
                    const SizedBox(height: 6),
                    if (bals.isEmpty)
                      Text('الرصيد: ${Fmt.money(w['balance'])}', style: const TextStyle(color: AppTheme.primary, fontWeight: FontWeight.w700))
                    else
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: bals.map((b) {
                          return Chip(
                            label: Text(
                              '${Fmt.money(b['balance'])} ${b['code'] ?? ''}',
                              style: const TextStyle(fontWeight: FontWeight.w700),
                            ),
                          );
                        }).toList(),
                      ),
                  ],
                ),
              ),
            );
          }),
          const SizedBox(height: 16),
          const Text('آخر حركات المحافظ', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
          const SizedBox(height: 8),
          ..._walletTx.take(30).map((tx) {
            final isIn = ['deposit', 'in', 'credit'].contains((tx['type'] ?? '').toString());
            return Card(
              child: ListTile(
                dense: true,
                leading: Icon(isIn ? Icons.arrow_downward : Icons.arrow_upward, color: isIn ? AppTheme.success : AppTheme.danger),
                title: Text('${tx['wallet_name'] ?? ''} — ${tx['description'] ?? tx['note'] ?? ''}'),
                subtitle: Text(Fmt.dateShort(tx['created_at'])),
                trailing: Text(
                  '${isIn ? '+' : '-'}${Fmt.money(tx['amount'])} ${tx['currency_code'] ?? ''}',
                  style: TextStyle(fontWeight: FontWeight.w700, color: isIn ? AppTheme.success : AppTheme.danger),
                ),
              ),
            );
          }),
        ],
      ),
    );
  }
}
