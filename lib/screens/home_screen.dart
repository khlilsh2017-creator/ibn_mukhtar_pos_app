import 'package:flutter/material.dart';
import '../core/api_client.dart';
import '../core/app_theme.dart';
import '../core/formatters.dart';
import 'server_settings_screen.dart';

class HomeScreen extends StatefulWidget {
  final ValueChanged<int> onNavigateTab;
  final VoidCallback onOpenAddOrder;
  final VoidCallback onLogout;

  const HomeScreen({
    super.key,
    required this.onNavigateTab,
    required this.onOpenAddOrder,
    required this.onLogout,
  });

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  bool _loading = true;
  String? _error;

  double _todaySalesTotal = 0;
  int _todaySalesCount = 0;
  double _cashBaseTotal = 0;
  double _walletsBaseTotal = 0;
  double _todayExpensesTotal = 0;
  int _activeOnlineOrders = 0;
  int _newOnlineOrders = 0;
  int _productsCount = 0;

  @override
  void initState() {
    super.initState();
    _loadDashboard();
  }

  Future<void> _loadDashboard() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final api = ApiClient.instance;
    final today = Fmt.todayIso();
    try {
      final results = await Future.wait([
        api.get('/sales', query: {'from': today, 'to': today, 'limit': 200, 'exclude_online': 1}).catchError((_) => []),
        api.get('/cash').catchError((_) => {}),
        api.get('/wallets').catchError((_) => []),
        api.get('/online-orders', query: {'page': 1, 'limit': 100}).catchError((_) => []),
        api.get('/expenses', query: {'from': today, 'to': today, 'status': 'active', 'limit': 100}).catchError((_) => []),
        api.get('/products', query: {'limit': 1, 'page': 1}).catchError((_) => {}),
      ]);

      final salesList = ApiClient.extractList(results[0]);
      double salesSum = 0;
      for (final s in salesList) {
        if ((s['status'] ?? 'completed').toString() != 'cancelled') {
          salesSum += Fmt.toDouble(s['total_amount'] ?? s['net_total'] ?? s['total']);
        }
      }

      double cashTotal = 0;
      final cashRes = results[1];
      if (cashRes is Map) {
        cashTotal = Fmt.toDouble(cashRes['total_base'] ?? cashRes['totalBase'] ?? cashRes['balance']);
        if (cashTotal == 0 && cashRes['balances'] is List) {
          for (final b in cashRes['balances']) {
            cashTotal += Fmt.toDouble(b['balance_base_book'] ?? b['balance_base_current'] ?? b['balance']);
          }
        }
      }

      final walletsList = ApiClient.extractList(results[2]);
      double walletsSum = 0;
      for (final w in walletsList) {
        if (w['balances'] is List) {
          for (final b in w['balances']) {
            walletsSum += Fmt.toDouble(b['balance']) * Fmt.toDouble(b['rate_to_base'], 1);
          }
        } else {
          walletsSum += Fmt.toDouble(w['balance']);
        }
      }

      final ordersList = ApiClient.extractList(results[3]);
      int activeOrd = 0;
      int newOrd = 0;
      for (final o in ordersList) {
        final st = (o['status'] ?? '').toString().trim();
        if (st == 'جديد') {
          newOrd++;
          activeOrd++;
        } else if (st == 'مُسند لمندوب' || st == 'قيد التوصيل') {
          activeOrd++;
        }
      }

      final expList = ApiClient.extractList(results[4]);
      double expSum = 0;
      for (final e in expList) {
        if ((e['status'] ?? 'active').toString() != 'cancelled') {
          expSum += Fmt.toDouble(e['amount']);
        }
      }

      int prodTotal = 0;
      final prodRes = results[5];
      if (prodRes is Map) {
        prodTotal = Fmt.toInt(prodRes['total'] ?? prodRes['count']);
      }

      if (!mounted) return;
      setState(() {
        _todaySalesTotal = salesSum;
        _todaySalesCount = salesList.length;
        _cashBaseTotal = cashTotal;
        _walletsBaseTotal = walletsSum;
        _activeOnlineOrders = activeOrd;
        _newOnlineOrders = newOrd;
        _todayExpensesTotal = expSum;
        _productsCount = prodTotal;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = ApiClient.instance.currentUser;
    final displayName = (user?['name'] ?? user?['username'] ?? 'المستخدم').toString();
    final isLan = ApiClient.instance.useLan;

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('ابن المختار POS'),
            Text(
              'مرحباً $displayName • ${isLan ? "شبكة محلية" : "Cloudflare"}',
              style: const TextStyle(fontSize: 11, color: Colors.white70),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'إعدادات الاتصال',
            icon: const Icon(Icons.settings_ethernet),
            onPressed: () async {
              final changed = await Navigator.of(context).push<bool>(
                MaterialPageRoute(builder: (_) => const ServerSettingsScreen()),
              );
              if (changed == true) _loadDashboard();
            },
          ),
          IconButton(
            tooltip: 'تسجيل الخروج',
            icon: const Icon(Icons.logout),
            onPressed: widget.onLogout,
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _loadDashboard,
        child: ListView(
          padding: const EdgeInsets.all(14),
          children: [
            if (_error != null)
              Card(
                color: Colors.red.shade50,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(_error!, style: const TextStyle(color: AppTheme.danger)),
                ),
              ),
            if (_loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 28),
                child: Center(child: CircularProgressIndicator()),
              )
            else ...[
              GridView.count(
                crossAxisCount: 2,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                crossAxisSpacing: 10,
                mainAxisSpacing: 10,
                childAspectRatio: 1.45,
                children: [
                  _kpiCard(
                    title: 'مبيعات اليوم',
                    value: Fmt.money(_todaySalesTotal),
                    subtitle: '$_todaySalesCount فاتورة',
                    icon: Icons.point_of_sale,
                    color: AppTheme.primary,
                    onTap: () => widget.onNavigateTab(1),
                  ),
                  _kpiCard(
                    title: 'طلبات الإنترنت النشطة',
                    value: '$_activeOnlineOrders',
                    subtitle: '$_newOnlineOrders طلب جديد',
                    icon: Icons.local_shipping_outlined,
                    color: AppTheme.accent,
                    onTap: () => widget.onNavigateTab(2),
                  ),
                  _kpiCard(
                    title: 'رصيد الصندوق',
                    value: Fmt.money(_cashBaseTotal),
                    subtitle: 'إجمالي العملة الأساسية',
                    icon: Icons.account_balance_wallet_outlined,
                    color: AppTheme.success,
                    onTap: () => widget.onNavigateTab(4),
                  ),
                  _kpiCard(
                    title: 'أرصدة المحافظ',
                    value: Fmt.money(_walletsBaseTotal),
                    subtitle: 'إجمالي كل المحافظ',
                    icon: Icons.credit_card,
                    color: Colors.indigo,
                    onTap: () => widget.onNavigateTab(4),
                  ),
                  _kpiCard(
                    title: 'مصروفات اليوم',
                    value: Fmt.money(_todayExpensesTotal),
                    subtitle: 'المصروفات النشطة',
                    icon: Icons.receipt_long_outlined,
                    color: AppTheme.danger,
                    onTap: () => widget.onNavigateTab(3),
                  ),
                  _kpiCard(
                    title: 'الأصناف المسجلة',
                    value: _productsCount > 0 ? Fmt.money(_productsCount) : 'متصل',
                    subtitle: ApiClient.instance.useLan ? 'اتصال محلي' : 'قناة Cloudflare',
                    icon: Icons.inventory_2_outlined,
                    color: Colors.teal,
                    onTap: () => widget.onNavigateTab(1),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              const Text(
                'الاختصارات السريعة',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 10),
              _quickAction(
                icon: Icons.qr_code_scanner,
                color: AppTheme.primary,
                title: 'نقطة البيع السريع (مع الكاميرا)',
                subtitle: 'إنشاء فاتورة بيع ومسح الباركود مباشرة',
                onTap: () => widget.onNavigateTab(1),
              ),
              _quickAction(
                icon: Icons.add_shopping_cart,
                color: AppTheme.accent,
                title: 'إنشاء طلب إنترنت جديد',
                subtitle: 'تسجيل طلب عميل وتوصيل ودفع مسبق/عند الاستلام',
                onTap: widget.onOpenAddOrder,
              ),
              _quickAction(
                icon: Icons.list_alt,
                color: Colors.deepPurple,
                title: 'إدارة طلبات الإنترنت',
                subtitle: 'متابعة الحالات وإسناد المناديب والإلغاء',
                onTap: () => widget.onNavigateTab(2),
              ),
              _quickAction(
                icon: Icons.money_off_csred_outlined,
                color: AppTheme.danger,
                title: 'المصروفات اليومية',
                subtitle: 'تسجيل مصروف تشغيلي أو إداري ومراجعة السجل',
                onTap: () => widget.onNavigateTab(3),
              ),
              _quickAction(
                icon: Icons.account_balance,
                color: AppTheme.success,
                title: 'الصندوق والمحافظ',
                subtitle: 'الأرصدة، الحركات، والتحويل بين الصندوق والمحافظ',
                onTap: () => widget.onNavigateTab(4),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _kpiCard({
    required String title,
    required String value,
    required String subtitle,
    required IconData icon,
    required Color color,
    required VoidCallback onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: color.withOpacity(0.12),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(icon, color: color, size: 18),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: Colors.grey.shade700, fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
              Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800, color: color),
              ),
              Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11, color: Colors.grey.shade600),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _quickAction({
    required IconData icon,
    required Color color,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return Card(
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: color.withOpacity(0.12),
          child: Icon(icon, color: color),
        ),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
        subtitle: Text(subtitle, style: const TextStyle(fontSize: 12)),
        trailing: const Icon(Icons.chevron_left),
        onTap: onTap,
      ),
    );
  }
}
