import 'dart:typed_data';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../core/api_client.dart';
import '../core/local_store.dart';
import '../core/app_theme.dart';
import '../core/formatters.dart';
import '../core/pdf_invoice_service.dart';
import '../core/utils/smart_promo_pricing.dart';
import '../widgets/quick_toast.dart';
import '../widgets/notifications_sheet.dart';
import '../widgets/product_type_badge.dart';

class _CartLine {
  final int productId;
  final String name;
  final String code;
  final double costPrice;
  final double availableStock;
  double quantity;
  double unitPrice;
  double discount;
  int? variantId;
  String? variantName;
  String? saleMode;

  _CartLine({
    required this.productId,
    required this.name,
    required this.code,
    required this.unitPrice,
    required this.costPrice,
    required this.availableStock,
    this.quantity = 1,
    this.discount = 0,
    this.variantId,
    this.variantName,
    this.saleMode,
  });

  double get lineTotal => ((unitPrice - discount) * quantity).clamp(0, double.infinity);
}

class SaleScreen extends StatefulWidget {
  const SaleScreen({super.key});

  @override
  State<SaleScreen> createState() => _SaleScreenState();
}

class _SaleScreenState extends State<SaleScreen> {
  static const _kPrefCamAutoClose = 'sale_pref_cam_auto_close';
  static const _kPrefAutoSaveInvoice = 'sale_pref_auto_save_invoice';
  static const _kPrefShowCost = 'sale_pref_show_cost';
  static const _kPrefShowDiscount = 'sale_pref_show_discount';
  static const _kPrefConfirmRemove = 'sale_pref_confirm_remove';
  static const _kPrefOnlyInStock = 'sale_pref_only_in_stock';

  final _searchCtrl = TextEditingController();
  final _discountCtrl = TextEditingController(text: '0');
  final _noteCtrl = TextEditingController();
  final _cashMixedCtrl = TextEditingController();
  final _walletMixedCtrl = TextEditingController();
  final _wallet2MixedCtrl = TextEditingController();
  final _downPaymentCtrl = TextEditingController(text: '0');
  final _receivedCtrl = TextEditingController();

  bool _loadingCatalog = true;
  bool _syncingProducts = false;
  bool _loadingRecent = false;
  bool _submitting = false;

  // Sale screen persisted settings
  bool _prefCamAutoClose = true;
  String _prefAutoSaveInvoice = 'off'; // 'off' | 'image' | 'pdf'
  bool _showCost = false;
  bool _prefShowDiscount = true;
  bool _prefConfirmRemove = false;
  bool _onlyInStock = false;
  bool _prefShowNotesInInvoice = false;
  bool _prefSmartPromoDefault = false;
  String _promoLevel = SmartPromoPricing.levelBalanced;
  bool _promoDisplayEnabled = false;

  // Inline live barcode camera state (renders directly above search bar)
  bool _inlineCamOpen = false;
  bool _inlineCamPaused = false;
  bool _inlineCamTorch = false;
  bool _inlineCamBusy = false;
  MobileScannerController? _inlineCamController;
  String? _inlineCamFeedback;
  bool _inlineCamFeedbackIsErr = false;
  String _lastScanCode = '';
  DateTime? _lastScanAt;
  Timer? _inlineCamFeedbackTimer;

  List<Map<String, dynamic>> _products = [];
  List<Map<String, dynamic>> _customers = [];
  List<Map<String, dynamic>> _wallets = [];
  List<Map<String, dynamic>> _currencies = [];
  List<Map<String, dynamic>> _recentSales = [];
  final List<_CartLine> _cart = [];

  String _paymentMethod = 'cash';
  String _discountType = 'fixed';
  int? _selectedCustomerId;
  int? _selectedWalletId;
  int? _selectedWallet2Id;
  int? _selectedCurrencyId;
  int? _baseCurrencyId;

  @override
  void initState() {
    super.initState();
    _loadPrefs();
    _loadInitialData();
  }

  @override
  void dispose() {
    _inlineCamFeedbackTimer?.cancel();
    _inlineCamController?.dispose();
    _searchCtrl.dispose();
    _discountCtrl.dispose();
    _noteCtrl.dispose();
    _cashMixedCtrl.dispose();
    _walletMixedCtrl.dispose();
    _wallet2MixedCtrl.dispose();
    _downPaymentCtrl.dispose();
    _receivedCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final promo = await SmartPromoPricing.loadSettings();
      if (!mounted) return;
      setState(() {
        _prefCamAutoClose = prefs.getBool(_kPrefCamAutoClose) ?? true;
        _prefAutoSaveInvoice = prefs.getString(_kPrefAutoSaveInvoice) ?? 'off';
        _showCost = prefs.getBool(_kPrefShowCost) ?? false;
        _prefShowDiscount = prefs.getBool(_kPrefShowDiscount) ?? true;
        _prefConfirmRemove = prefs.getBool(_kPrefConfirmRemove) ?? false;
        _onlyInStock = prefs.getBool(_kPrefOnlyInStock) ?? false;
        _prefShowNotesInInvoice = prefs.getBool(PdfInvoiceService.kPrefShowNotesInInvoice) ?? false;
        _prefSmartPromoDefault = promo.posEnabled;
        _promoLevel = promo.level;
        _promoDisplayEnabled = promo.posEnabled;
      });
    } catch (_) {}
  }

  Future<void> _saveBoolPref(String key, bool val) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(key, val);
    } catch (_) {}
  }

  Future<void> _saveStringPref(String key, String val) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(key, val);
    } catch (_) {}
  }

  Future<void> _loadInitialData() async {
    final api = ApiClient.instance;
    if (mounted) {
      setState(() {
        if (_products.isEmpty) _loadingCatalog = true;
        _syncingProducts = true;
      });
    }

    // Instant local warm-up (0ms) from LocalDataStore
    final store = LocalDataStore.instance;
    if (store.customers.isNotEmpty || store.wallets.isNotEmpty || store.currencies.isNotEmpty || store.recentSales.isNotEmpty) {
      if (mounted) {
        setState(() {
          if (_customers.isEmpty && store.customers.isNotEmpty) _customers = List<Map<String, dynamic>>.from(store.customers);
          if (_wallets.isEmpty && store.wallets.isNotEmpty) _wallets = List<Map<String, dynamic>>.from(store.wallets);
          if (_currencies.isEmpty && store.currencies.isNotEmpty) _currencies = List<Map<String, dynamic>>.from(store.currencies);
          if (_recentSales.isEmpty && store.recentSales.isNotEmpty) _recentSales = List<Map<String, dynamic>>.from(store.recentSales);
        });
      }
    }

    Future<void> loadMeta() async {
      try {
        final res = await Future.wait([
          api.get('/wallets').catchError((_) => []),
          api.get('/currencies').catchError((_) => []),
        ]);
        final walls = ApiClient.extractList(res[0]);
        final currs = ApiClient.extractList(res[1]);
        if (walls.isNotEmpty) unawaited(store.saveWallets(walls));
        if (currs.isNotEmpty) unawaited(store.saveCurrencies(currs));
        final custs = store.customers;

        int? baseCur;
        for (final c in currs) {
          if (c['is_base'] == true || Fmt.toInt(c['is_base']) == 1) {
            baseCur = Fmt.toInt(c['id']);
            break;
          }
        }
        if (baseCur == null) {
          for (final c in currs) {
            final code = (c['code'] ?? '').toString().trim().toUpperCase();
            final name = (c['name'] ?? '').toString().trim();
            if (code == 'YER' || code == 'ر.ي' || name.contains('يمني')) {
              baseCur = Fmt.toInt(c['id']);
              break;
            }
          }
        }
        if (baseCur == null) {
          for (final c in currs) {
            if ((Fmt.toDouble(c['rate_to_base']) - 1.0).abs() < 0.0001) {
              baseCur = Fmt.toInt(c['id']);
              break;
            }
          }
        }
        baseCur ??= currs.isNotEmpty ? Fmt.toInt(currs.first['id']) : null;

        if (!mounted) return;
        setState(() {
          if (custs.isNotEmpty) _customers = custs;
          if (walls.isNotEmpty) _wallets = walls;
          if (currs.isNotEmpty) _currencies = currs;
          _baseCurrencyId = baseCur ?? _baseCurrencyId;
          _selectedCurrencyId ??= _baseCurrencyId;
          if (_selectedWalletId == null && _wallets.isNotEmpty) {
            _selectedWalletId = Fmt.toInt(_wallets.first['id']);
          }
        });
      } catch (_) {}
    }

    loadMeta();
    _loadRecentSales();

    try {
      await api.fetchProductsProgressive(
        onUpdate: (items, isDone, fromCache) {
          if (!mounted) return;
          setState(() {
            _products = items;
            if (store.customers.isNotEmpty) {
              _customers = List<Map<String, dynamic>>.from(store.customers);
            }
            if (items.isNotEmpty || isDone) _loadingCatalog = false;
            _syncingProducts = !isDone;
          });
        },
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingCatalog = false;
        _syncingProducts = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('تعذر تحميل الأصناف: $e'),
          action: SnackBarAction(label: 'إعادة المحاولة', onPressed: _loadInitialData),
        ),
      );
    }
  }

  Future<void> _loadRecentSales() async {
    final store = LocalDataStore.instance;
    if (_recentSales.isEmpty && store.recentSales.isNotEmpty && mounted) {
      setState(() => _recentSales = List<Map<String, dynamic>>.from(store.recentSales));
    }
    if (mounted && _recentSales.isEmpty) setState(() => _loadingRecent = true);
    try {
      final res = await ApiClient.instance.get('/sales', query: {'limit': 40, 'exclude_online': 1});
      final fresh = ApiClient.extractList(res);
      if (fresh.isNotEmpty) unawaited(store.saveRecentSales(fresh));
      if (!mounted) return;
      setState(() {
        _recentSales = fresh;
        _loadingRecent = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loadingRecent = false);
    }
  }

  static String _normAr(String s) => s
      .toLowerCase()
      .replaceAll(RegExp(r'[\u064B-\u065F\u0670]'), '')
      .replaceAll(RegExp(r'[إأآا]'), 'ا')
      .replaceAll('ة', 'ه')
      .replaceAll('ى', 'ي')
      .trim();

  double get _subTotal => _cart.fold(0.0, (s, item) => s + item.lineTotal);
  double get _invoiceDiscount {
    final raw = Fmt.toDouble(_discountCtrl.text);
    if (raw <= 0) return 0;
    if (_discountType == 'percent') return _subTotal * (raw.clamp(0, 100) / 100.0);
    return raw.clamp(0, _subTotal);
  }

  double get _grandTotal => (_subTotal - _invoiceDiscount).clamp(0, double.infinity);

  double _qtyInCart(int productId) {
    return _cart.where((e) => e.productId == productId).fold(0.0, (s, e) => s + e.quantity);
  }

  Map<String, dynamic>? get _selectedCustomer {
    if (_selectedCustomerId == null) return null;
    for (final c in _customers) {
      if (Fmt.toInt(c['id']) == _selectedCustomerId) return c;
    }
    return null;
  }

  List<Map<String, dynamic>> get _searchMatches {
    final q = _searchCtrl.text.trim();
    if (q.isEmpty) return const [];
    final normQ = _normAr(q);
    final rawQ = q.toLowerCase();
    return _products.where((p) {
      if (_onlyInStock && effectiveProductStock(p) <= 0) return false;
      final name = _normAr((p['name'] ?? '').toString());
      final code = (p['product_code'] ?? p['sku'] ?? '').toString().toLowerCase();
      final bar = (p['barcode'] ?? '').toString().toLowerCase();
      final secBar = (p['secondary_barcode'] ?? '').toString().toLowerCase();
      return name.contains(normQ) || code.contains(rawQ) || bar.contains(rawQ) || secBar.contains(rawQ);
    }).take(25).toList();
  }

  Future<void> _addProductToCart(Map<String, dynamic> p, {bool clearSearch = false, bool showToast = false}) async {
    final id = Fmt.toInt(p['id']);
    if (id <= 0) return;

    if (isTruthyFlag(p['is_set']) || isTruthyFlag(p['has_variants'])) {
      String effectiveMode = isIndependentVariants(p) ? 'variants' : 'set';
      try {
        final vRes = await ApiClient.instance.get('/products/$id/variants');
        final variants = ApiClient.extractList(vRes, ['variants', 'data', 'items']);
        if (vRes is Map && vRes['variant_mode'] != null) {
          final rm = vRes['variant_mode'].toString().trim().toLowerCase();
          if (rm == 'variants' || rm == 'set') effectiveMode = rm;
        }
        final defPrice = (vRes is Map && vRes['default_price'] != null)
            ? Fmt.toDouble(vRes['default_price'])
            : null;
        if (variants.isNotEmpty && mounted) {
          final picked = await showProductVariantPicker(
            context,
            p,
            variants: variants,
            variantMode: effectiveMode,
            defaultPrice: defPrice,
          );
          if (picked == null) return;
          final sMode = (picked['sale_mode'] ?? 'size').toString();
          final int? vid = picked['variant_id'] != null ? Fmt.toInt(picked['variant_id']) : null;
          final vLabel = (picked['variant_label'] ?? '').toString();
          final idx = _cart.indexWhere(
            (e) => e.productId == id && e.variantId == vid && (e.saleMode ?? '') == sMode,
          );
          setState(() {
            if (idx >= 0) {
              _cart[idx].quantity += 1;
            } else {
              _cart.add(_CartLine(
                productId: id,
                variantId: vid,
                variantName: vLabel,
                saleMode: sMode,
                name: (p['name'] ?? 'منتج #$id').toString(),
                code: (p['product_code'] ?? p['barcode'] ?? '').toString(),
                unitPrice: Fmt.toDouble(picked['unit_price']),
                costPrice: Fmt.toDouble(picked['cost']),
                availableStock: Fmt.toDouble(picked['stock']),
              ));
            }
            if (clearSearch) _searchCtrl.clear();
          });
          if (showToast && mounted) {
            QuickToast.show(context, 'تمت الإضافة للسلة: ${p['name']} ($vLabel)');
          }
          return;
        }
        if (effectiveMode == 'variants') {
          if (mounted) {
            QuickToast.show(context, 'لا توجد أشكال متاحة لهذا الصنف — يرجى اختيار شكل محدد', isError: true);
          }
          return;
        }
      } catch (_) {
        if (effectiveMode == 'variants') {
          if (mounted) {
            QuickToast.show(context, 'تعذر جلب أشكال هذا الصنف — يتطلب اختيار شكل محدد', isError: true);
          }
          return;
        }
      }
    }

    final idx = _cart.indexWhere((e) => e.productId == id && e.variantId == null && e.saleMode == null);
    setState(() {
      if (idx >= 0) {
        _cart[idx].quantity += 1;
      } else {
        _cart.add(_CartLine(
          productId: id,
          name: (p['name'] ?? 'منتج #$id').toString(),
          code: (p['product_code'] ?? p['barcode'] ?? '').toString(),
          unitPrice: Fmt.toDouble(p['sale_price'] ?? p['sell_price'] ?? p['price']),
          costPrice: Fmt.toDouble(p['cost_price'] ?? p['purchase_price']),
          availableStock: effectiveProductStock(p),
        ));
      }
      if (clearSearch) _searchCtrl.clear();
    });
    if (showToast && mounted) {
      QuickToast.show(context, 'تمت الإضافة للسلة: ${p['name']}');
    }
  }

  Future<void> _removeCartItemAt(int index) async {
    if (index < 0 || index >= _cart.length) return;
    if (_prefConfirmRemove) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('حذف الصنف'),
          content: Text('هل تريد حذف "${_cart[index].name}" من السلة؟'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('إلغاء')),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: AppTheme.danger),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('حذف'),
            ),
          ],
        ),
      );
      if (ok != true) return;
    }
    if (mounted) setState(() => _cart.removeAt(index));
  }

  void _editCartLine(_CartLine item) {
    final qtyCtrl = TextEditingController(text: Fmt.qty(item.quantity));
    final priceCtrl = TextEditingController(text: item.unitPrice.toStringAsFixed(2));
    final discCtrl = TextEditingController(text: item.discount.toStringAsFixed(2));

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => Padding(
        padding: EdgeInsets.fromLTRB(16, 16, 16, MediaQuery.of(ctx).viewInsets.bottom + 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(item.name, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
            if (_showCost)
              Text('سعر التكلفة: ${Fmt.money(item.costPrice)}',
                  style: const TextStyle(color: AppTheme.warning, fontSize: 12, fontWeight: FontWeight.w700)),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: qtyCtrl,
                    textDirection: TextDirection.ltr,
                    textAlign: TextAlign.right,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'الكمية'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    controller: priceCtrl,
                    textDirection: TextDirection.ltr,
                    textAlign: TextAlign.right,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'سعر الوحدة'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            TextField(
              controller: discCtrl,
              textDirection: TextDirection.ltr,
              textAlign: TextAlign.right,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'خصم على الوحدة'),
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                onPressed: () {
                  final q = Fmt.toDouble(qtyCtrl.text, item.quantity);
                  final pr = Fmt.toDouble(priceCtrl.text, item.unitPrice);
                  final ds = Fmt.toDouble(discCtrl.text, 0);
                  if (q <= 0) return;
                  setState(() {
                    item.quantity = q;
                    item.unitPrice = pr;
                    item.discount = ds.clamp(0, pr);
                  });
                  Navigator.pop(ctx);
                },
                icon: const Icon(Icons.check),
                label: const Text('تطبيق التعديلات'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ---- Inline Live Barcode Camera (matches AddOrderScreen) ----
  bool _matchesBarcode(Map<String, dynamic> p, String code) {
    final target = code.trim().toLowerCase();
    if (target.isEmpty) return false;
    for (final c in [p['barcode'], p['product_code'], p['sku'], p['secondary_barcode']]) {
      if (c != null && c.toString().trim().toLowerCase() == target) return true;
    }
    if (p['barcodes'] is List) {
      for (final b in p['barcodes']) {
        final s = (b is Map ? (b['barcode'] ?? b['code']) : b)?.toString().trim().toLowerCase();
        if (s == target) return true;
      }
    }
    return false;
  }

  void _showInlineCamFeedback(String msg, {bool isErr = false}) {
    _inlineCamFeedbackTimer?.cancel();
    if (!mounted) return;
    setState(() {
      _inlineCamFeedback = msg;
      _inlineCamFeedbackIsErr = isErr;
    });
    _inlineCamFeedbackTimer = Timer(Duration(milliseconds: isErr ? 2400 : 2000), () {
      if (mounted) setState(() => _inlineCamFeedback = null);
    });
  }

  void _closeInlineCamera() {
    _inlineCamFeedbackTimer?.cancel();
    final ctrl = _inlineCamController;
    _inlineCamController = null;
    ctrl?.dispose();
    if (mounted) {
      setState(() {
        _inlineCamOpen = false;
        _inlineCamPaused = false;
        _inlineCamTorch = false;
        _inlineCamBusy = false;
        _inlineCamFeedback = null;
      });
    }
  }

  Future<void> _toggleInlineCamera() async {
    if (_inlineCamOpen) {
      _closeInlineCamera();
      return;
    }
    var status = await Permission.camera.status;
    if (!status.isGranted) {
      status = await Permission.camera.request();
    }
    if (!status.isGranted) {
      if (!mounted) return;
      await showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('صلاحية الكاميرا مطلوبة'),
          content: const Text('يرجى السماح للتطبيق باستخدام الكاميرا لمسح باركود المنتجات.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء')),
            ElevatedButton(
              onPressed: () {
                Navigator.pop(ctx);
                openAppSettings();
              },
              child: const Text('فتح الإعدادات'),
            ),
          ],
        ),
      );
      return;
    }
    _inlineCamController?.dispose();
    _inlineCamController = MobileScannerController(
      detectionSpeed: DetectionSpeed.normal,
      facing: CameraFacing.back,
      autoStart: true,
      torchEnabled: false,
    );
    if (!mounted) return;
    setState(() {
      _inlineCamOpen = true;
      _inlineCamPaused = false;
      _inlineCamTorch = false;
      _inlineCamBusy = false;
      _inlineCamFeedback = null;
      _lastScanCode = '';
      _lastScanAt = null;
    });
  }

  Future<void> _toggleInlineCamPause() async {
    final ctrl = _inlineCamController;
    if (ctrl == null) return;
    try {
      if (_inlineCamPaused) {
        await ctrl.start();
        if (mounted) setState(() => _inlineCamPaused = false);
      } else {
        await ctrl.stop();
        if (mounted) setState(() => _inlineCamPaused = true);
      }
    } catch (_) {}
  }

  Future<void> _toggleInlineCamTorch() async {
    final ctrl = _inlineCamController;
    if (ctrl == null) return;
    try {
      await ctrl.toggleTorch();
      if (mounted) setState(() => _inlineCamTorch = !_inlineCamTorch);
    } catch (_) {}
  }

  Future<void> _switchInlineCamFacing() async {
    final ctrl = _inlineCamController;
    if (ctrl == null) return;
    try {
      await ctrl.switchCamera();
    } catch (_) {}
  }

  Future<void> _onInlineBarcodeDetect(BarcodeCapture capture) async {
    if (!_inlineCamOpen || _inlineCamPaused || _inlineCamBusy) return;
    String? raw;
    for (final b in capture.barcodes) {
      final v = b.rawValue?.trim();
      if (v != null && v.isNotEmpty) {
        raw = v;
        break;
      }
    }
    if (raw == null || raw.isEmpty) return;

    final now = DateTime.now();
    if (raw == _lastScanCode && _lastScanAt != null && now.difference(_lastScanAt!).inMilliseconds < 1800) {
      return;
    }
    _inlineCamBusy = true;
    _lastScanCode = raw;
    _lastScanAt = now;

    try {
      Map<String, dynamic>? matched;
      for (final p in _products) {
        if (_matchesBarcode(p, raw)) {
          matched = p;
          break;
        }
      }
      if (matched == null) {
        try {
          final res = await ApiClient.instance.get('/products', query: {'search': raw, 'limit': 10});
          final found = ApiClient.extractList(res);
          if (found.isNotEmpty) matched = found.first;
        } catch (_) {}
      }
      if (!mounted) return;
      if (matched != null) {
        HapticFeedback.mediumImpact();
        await _addProductToCart(matched);
        final pName = (matched['name'] ?? '').toString();
        if (_prefCamAutoClose) {
          _closeInlineCamera();
          if (mounted) QuickToast.show(context, 'تمت الإضافة: $pName');
        } else {
          _showInlineCamFeedback('✓ تمت الإضافة: $pName');
        }
      } else {
        HapticFeedback.vibrate();
        _showInlineCamFeedback('✗ الباركود غير مسجل: $raw', isErr: true);
      }
    } finally {
      _inlineCamBusy = false;
    }
  }

  Widget _buildInlineCameraBox() {
    final ctrl = _inlineCamController;
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 2),
      height: 196,
      decoration: BoxDecoration(
        color: const Color(0xFF0B1220),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFF0F3B7A).withOpacity(0.55), width: 1.5),
        boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.16), blurRadius: 10, offset: const Offset(0, 3))],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12.5),
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (ctrl != null)
              MobileScanner(
                controller: ctrl,
                onDetect: _onInlineBarcodeDetect,
                errorBuilder: (context, error) => Center(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Text(
                      'تعذر تشغيل الكاميرا: ${error.errorDetails?.message ?? error.errorCode.name}',
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white, fontSize: 12.5),
                    ),
                  ),
                ),
              ),
            if (_inlineCamPaused)
              Container(
                color: Colors.black.withOpacity(0.6),
                alignment: Alignment.center,
                child: const Text(
                  'الكاميرا متوقفة مؤقتاً',
                  style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 13.5),
                ),
              ),
            IgnorePointer(
              child: Center(
                child: Container(
                  width: 230,
                  height: 92,
                  decoration: BoxDecoration(
                    border: Border.all(
                      color: _inlineCamFeedbackIsErr ? Colors.redAccent : const Color(0xFF22C55E),
                      width: 2.2,
                    ),
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
            ),
            // Top Controls Bar
            Positioned(
              top: 6,
              left: 6,
              right: 6,
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: Colors.black.withOpacity(0.62),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      _prefCamAutoClose ? 'مسح وإغلاق تلقائي' : 'مسح مستمر',
                      style: const TextStyle(color: Colors.white, fontSize: 10.5, fontWeight: FontWeight.w700),
                    ),
                  ),
                  const Spacer(),
                  _camMiniBtn(
                    icon: _inlineCamPaused ? Icons.play_arrow_rounded : Icons.pause_rounded,
                    tooltip: _inlineCamPaused ? 'استئناف' : 'إيقاف مؤقت',
                    onTap: _toggleInlineCamPause,
                  ),
                  const SizedBox(width: 4),
                  _camMiniBtn(
                    icon: _inlineCamTorch ? Icons.flash_on_rounded : Icons.flash_off_rounded,
                    tooltip: 'الفلاش',
                    active: _inlineCamTorch,
                    onTap: _toggleInlineCamTorch,
                  ),
                  const SizedBox(width: 4),
                  _camMiniBtn(
                    icon: Icons.cameraswitch_rounded,
                    tooltip: 'تبديل الكاميرا',
                    onTap: _switchInlineCamFacing,
                  ),
                  const SizedBox(width: 4),
                  _camMiniBtn(
                    icon: Icons.close_rounded,
                    tooltip: 'إغلاق',
                    danger: true,
                    onTap: _closeInlineCamera,
                  ),
                ],
              ),
            ),
            if (_inlineCamFeedback != null)
              Positioned(
                bottom: 8,
                left: 10,
                right: 10,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: (_inlineCamFeedbackIsErr ? AppTheme.danger : AppTheme.success).withOpacity(0.92),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    _inlineCamFeedback!,
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w800),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _camMiniBtn({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
    bool active = false,
    bool danger = false,
  }) {
    return Material(
      color: danger
          ? AppTheme.danger.withOpacity(0.85)
          : (active ? AppTheme.warning.withOpacity(0.9) : Colors.black.withOpacity(0.58)),
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Tooltip(
          message: tooltip,
          child: Padding(
            padding: const EdgeInsets.all(5.5),
            child: Icon(icon, color: Colors.white, size: 17),
          ),
        ),
      ),
    );
  }

  // ---- Customer Picker & Quick Add (matches AddOrderScreen style) ----
  Future<void> _openCustomerPickerSheet() async {
    final qCtrl = TextEditingController();
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final q = _normAr(qCtrl.text);
          final filtered = _customers.where((c) {
            if (q.isEmpty) return true;
            final name = _normAr((c['name'] ?? '').toString());
            final phone = (c['phone'] ?? '').toString().toLowerCase();
            return name.contains(q) || phone.contains(q);
          }).take(40).toList();
          return DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.72,
            maxChildSize: 0.92,
            minChildSize: 0.45,
            builder: (_, scrollCtrl) => Padding(
              padding: EdgeInsets.fromLTRB(16, 14, 16, MediaQuery.of(ctx).viewInsets.bottom + 12),
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('اختيار العميل', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
                      TextButton.icon(
                        onPressed: () async {
                          Navigator.pop(ctx);
                          await _quickAddCustomer();
                        },
                        icon: const Icon(Icons.person_add, size: 18),
                        label: const Text('عميل جديد'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: qCtrl,
                    autofocus: true,
                    onChanged: (_) => setSheetState(() {}),
                    decoration: InputDecoration(
                      hintText: 'ابحث باسم العميل أو رقم الهاتف...',
                      prefixIcon: const Icon(Icons.search),
                      suffixIcon: qCtrl.text.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.clear),
                              onPressed: () {
                                qCtrl.clear();
                                setSheetState(() {});
                              },
                            )
                          : null,
                    ),
                  ),
                  const SizedBox(height: 8),
                  ListTile(
                    dense: true,
                    leading: const CircleAvatar(child: Icon(Icons.person_outline, size: 18)),
                    title: const Text('عميل نقدي عام', style: TextStyle(fontWeight: FontWeight.w800)),
                    trailing: _selectedCustomerId == null ? const Icon(Icons.check_circle, color: AppTheme.success) : null,
                    onTap: () {
                      setState(() => _selectedCustomerId = null);
                      Navigator.pop(ctx);
                    },
                  ),
                  const Divider(height: 1),
                  Expanded(
                    child: filtered.isEmpty
                        ? const Center(child: Text('لا يوجد عملاء مطابقون'))
                        : ListView.builder(
                            controller: scrollCtrl,
                            itemCount: filtered.length,
                            itemBuilder: (_, i) {
                              final c = filtered[i];
                              final cid = Fmt.toInt(c['id']);
                              final selected = _selectedCustomerId == cid;
                              final phone = (c['phone'] ?? '').toString().trim();
                              return ListTile(
                                dense: true,
                                leading: CircleAvatar(
                                  backgroundColor: AppTheme.primary.withOpacity(0.12),
                                  child: const Icon(Icons.person, size: 18, color: AppTheme.primary),
                                ),
                                title: Text((c['name'] ?? '').toString(),
                                    style: const TextStyle(fontWeight: FontWeight.w700)),
                                subtitle: phone.isNotEmpty ? Text(phone) : null,
                                trailing: selected ? const Icon(Icons.check_circle, color: AppTheme.success) : null,
                                onTap: () {
                                  setState(() => _selectedCustomerId = cid);
                                  Navigator.pop(ctx);
                                },
                              );
                            },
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

  Future<void> _quickAddCustomer() async {
    final nameCtrl = TextEditingController();
    final phoneCtrl = TextEditingController();
    final created = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('إضافة عميل جديد سريع'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'اسم العميل *')),
            const SizedBox(height: 10),
            TextField(
                controller: phoneCtrl,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(labelText: 'رقم الهاتف')),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء')),
          ElevatedButton(
            onPressed: () async {
              if (nameCtrl.text.trim().isEmpty) return;
              try {
                final res = await ApiClient.instance.post('/customers', {
                  'name': nameCtrl.text.trim(),
                  'phone': Fmt.normalizePhone(phoneCtrl.text),
                });
                if (!mounted) return;
                Navigator.pop(ctx, res is Map<String, dynamic> ? res : {'id': res});
              } catch (e) {
                ScaffoldMessenger.of(context)
                    .showSnackBar(SnackBar(content: Text('$e'), backgroundColor: AppTheme.danger));
              }
            },
            child: const Text('حفظ'),
          ),
        ],
      ),
    );
    if (created != null) {
      await _loadInitialData();
      final newId = Fmt.toInt(created['id'] ?? created['customer']?['id']);
      if (newId > 0 && mounted) setState(() => _selectedCustomerId = newId);
    }
  }

  // ---- Sale Screen Settings Sheet ----
  void _openSaleSettingsSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Icon(Icons.tune_rounded, color: AppTheme.primary),
                    SizedBox(width: 8),
                    Text('إعدادات شاشة البيع', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w900)),
                  ],
                ),
                const SizedBox(height: 10),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('إغلاق الكاميرا تلقائياً بعد مسح الباركود',
                      style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5)),
                  subtitle: Text(
                    _prefCamAutoClose
                        ? 'تُغلق الكاميرا مباشرة بعد إضافة الصنف'
                        : 'تبقى الكاميرا مفتوحة لمسح عدة أصناف متتالية',
                    style: const TextStyle(fontSize: 11.5),
                  ),
                  value: _prefCamAutoClose,
                  onChanged: (v) {
                    setState(() => _prefCamAutoClose = v);
                    setSheetState(() {});
                    _saveBoolPref(_kPrefCamAutoClose, v);
                  },
                ),
                const Divider(height: 10),
                const Text('الحفظ التلقائي للفاتورة بعد البيع',
                    style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  children: [
                    ('off', 'إيقاف'),
                    ('image', 'صورة تلقائياً'),
                    ('pdf', 'PDF تلقائياً'),
                  ].map((opt) {
                    return ChoiceChip(
                      label: Text(opt.$2, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                      selected: _prefAutoSaveInvoice == opt.$1,
                      onSelected: (_) {
                        setState(() => _prefAutoSaveInvoice = opt.$1);
                        setSheetState(() {});
                        _saveStringPref(_kPrefAutoSaveInvoice, opt.$1);
                      },
                    );
                  }).toList(),
                ),
                const Divider(height: 16),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('إظهار سعر التكلفة في البحث والتعديل',
                      style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5)),
                  value: _showCost,
                  onChanged: (v) {
                    setState(() => _showCost = v);
                    setSheetState(() {});
                    _saveBoolPref(_kPrefShowCost, v);
                  },
                ),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('إظهار خانة خصم الفاتورة في السلة',
                      style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5)),
                  value: _prefShowDiscount,
                  onChanged: (v) {
                    setState(() => _prefShowDiscount = v);
                    setSheetState(() {});
                    _saveBoolPref(_kPrefShowDiscount, v);
                  },
                ),
                const Divider(height: 16),
                const Row(
                  children: [
                    Icon(Icons.local_offer_outlined, size: 18, color: Color(0xFF15803D)),
                    SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'إظهار السعر قبل الخصم (الخصم الترويجي الذكي)',
                        style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13),
                      ),
                    ),
                  ],
                ),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('تفعيل «عرض التوفير» افتراضياً في شاشة البيع',
                      style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                  subtitle: const Text(
                    'طبقة عرض وطباعة للزبون فقط — لا تغيّر السعر أو الصافي الحقيقي',
                    style: TextStyle(fontSize: 11),
                  ),
                  value: _prefSmartPromoDefault,
                  onChanged: (v) {
                    setState(() {
                      _prefSmartPromoDefault = v;
                      _promoDisplayEnabled = v;
                    });
                    setSheetState(() {});
                    SmartPromoPricing.savePosEnabled(v);
                  },
                ),
                const SizedBox(height: 4),
                const Text('مستوى التوفير الترويجي',
                    style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  children: [
                    (SmartPromoPricing.levelLight, 'خفيف 6%–8%'),
                    (SmartPromoPricing.levelBalanced, 'متوازن 10%–12%'),
                    (SmartPromoPricing.levelStrong, 'قوي 14%–18%'),
                  ].map((opt) {
                    return ChoiceChip(
                      label: Text(opt.$2, style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
                      selected: _promoLevel == opt.$1,
                      onSelected: (_) {
                        setState(() => _promoLevel = opt.$1);
                        setSheetState(() {});
                        SmartPromoPricing.saveLevel(opt.$1);
                      },
                    );
                  }).toList(),
                ),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('إظهار الأصناف المتوفرة بالمخزون فقط في البحث',
                      style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5)),
                  value: _onlyInStock,
                  onChanged: (v) {
                    setState(() => _onlyInStock = v);
                    setSheetState(() {});
                    _saveBoolPref(_kPrefOnlyInStock, v);
                  },
                ),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('تأكيد قبل حذف صنف من السلة',
                      style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5)),
                  value: _prefConfirmRemove,
                  onChanged: (v) {
                    setState(() => _prefConfirmRemove = v);
                    setSheetState(() {});
                    _saveBoolPref(_kPrefConfirmRemove, v);
                  },
                ),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('إظهار الملاحظات داخل الفاتورة (PDF / صورة)',
                      style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5)),
                  value: _prefShowNotesInInvoice,
                  onChanged: (v) {
                    setState(() => _prefShowNotesInInvoice = v);
                    setSheetState(() {});
                    _saveBoolPref(PdfInvoiceService.kPrefShowNotesInInvoice, v);
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ---- Checkout & Post-Sale Dialog ----
  Future<void> _checkout() async {
    if (_cart.isEmpty) return;
    if (_paymentMethod == 'credit' && _selectedCustomerId == null) {
      QuickToast.show(context, 'يجب اختيار عميل للبيع الآجل', isError: true);
      return;
    }
    if ((_paymentMethod == 'wallet' || _paymentMethod == 'mixed') && _selectedWalletId == null) {
      QuickToast.show(context, 'يجب اختيار المحفظة', isError: true);
      return;
    }

    final curId = _selectedCurrencyId ?? _baseCurrencyId;
    final payload = <String, dynamic>{
      'customer_id': _selectedCustomerId,
      'payment_method': _paymentMethod,
      'discount': Fmt.toDouble(_discountCtrl.text),
      'discount_type': _discountType,
      'promo_display_enabled': _promoDisplayEnabled ? 1 : 0,
      'note': _noteCtrl.text.trim(),
      'items': _cart
          .map((e) {
            final dop = SmartPromoPricing.computeDisplayOriginalPrice(
              unitPrice: e.unitPrice,
              manualDiscount: e.discount,
              enabled: _promoDisplayEnabled,
              level: _promoLevel,
            );
            return {
              'product_id': e.productId,
              if (e.variantId != null) 'variant_id': e.variantId,
              if (e.variantName != null && e.variantName!.isNotEmpty) 'variant_label': e.variantName,
              if (e.saleMode != null && e.saleMode!.isNotEmpty) 'sale_mode': e.saleMode,
              'quantity': e.quantity,
              'unit_price': e.unitPrice,
              'discount': e.discount,
              'display_original_price': dop,
            };
          })
          .toList(),
    };

    if (_paymentMethod == 'cash') {
      payload['cash_amount'] = _grandTotal;
      payload['cash_currency_id'] = curId;
    } else if (_paymentMethod == 'wallet') {
      payload['wallet_id'] = _selectedWalletId;
      payload['wallet_amount'] = _grandTotal;
      payload['wallet_currency_id'] = curId;
    } else if (_paymentMethod == 'mixed') {
      payload['cash_amount'] = Fmt.toDouble(_cashMixedCtrl.text);
      payload['cash_currency_id'] = curId;
      payload['wallet_id'] = _selectedWalletId;
      payload['wallet_amount'] = Fmt.toDouble(_walletMixedCtrl.text);
      payload['wallet_currency_id'] = curId;
      final w2Amt = Fmt.toDouble(_wallet2MixedCtrl.text);
      if (_selectedWallet2Id != null && w2Amt > 0) {
        payload['wallet2_id'] = _selectedWallet2Id;
        payload['wallet2_amount'] = w2Amt;
        payload['wallet2_currency_id'] = curId;
      }
    } else if (_paymentMethod == 'credit') {
      final dp = Fmt.toDouble(_downPaymentCtrl.text);
      if (dp > 0) {
        payload['down_payment_amount'] = dp;
        payload['down_payment_method'] = 'cash';
        payload['down_payment_currency_id'] = curId;
      }
    }

    setState(() => _submitting = true);
    try {
      final res = await ApiClient.instance.post('/sales', payload);
      final invNo = (res is Map ? (res['invoice_number'] ?? res['sale_id'] ?? res['id'] ?? '') : '').toString();
      if (!mounted) return;
      final savedItems = _cart
          .map((e) {
            final dop = SmartPromoPricing.computeDisplayOriginalPrice(
              unitPrice: e.unitPrice,
              manualDiscount: e.discount,
              enabled: _promoDisplayEnabled,
              level: _promoLevel,
            );
            return {
              'name': e.name,
              'variant_label': e.variantName ?? '',
              'variant_name': e.variantName ?? '',
              if (e.saleMode != null) 'sale_mode': e.saleMode,
              'quantity': e.quantity,
              'unit_price': e.unitPrice,
              'discount': e.discount,
              if (dop != null) 'display_original_price': dop,
            };
          })
          .toList();
      final savedSub = _subTotal;
      final savedDisc = _invoiceDiscount;
      final savedGrand = _grandTotal;
      final savedPm = _paymentMethod;
      final savedNote = _noteCtrl.text.trim();
      final savedCustName = (_selectedCustomer?['name'] ?? 'عميل نقدي').toString();
      final savedCustPhone = (_selectedCustomer?['phone'] ?? '').toString();

      setState(() {
        _cart.clear();
        _discountCtrl.text = '0';
        _noteCtrl.clear();
        _cashMixedCtrl.clear();
        _walletMixedCtrl.clear();
        _wallet2MixedCtrl.clear();
        _downPaymentCtrl.text = '0';
        _receivedCtrl.clear();
        _promoDisplayEnabled = _prefSmartPromoDefault;
      });

      Future<Uint8List> buildBytes() => PdfInvoiceService.buildInvoicePdf(
            title: 'فاتورة مبيعات',
            invoiceNumber: invNo,
            dateStr: Fmt.todayIso(),
            customerName: savedCustName,
            customerPhone: savedCustPhone,
            paymentMethod: savedPm,
            items: savedItems,
            subTotal: savedSub,
            discount: savedDisc,
            grandTotal: savedGrand,
            notes: savedNote,
          );

      // Auto-save invoice if enabled in Sale Settings
      if (_prefAutoSaveInvoice == 'image' || _prefAutoSaveInvoice == 'pdf') {
        try {
          final bytes = await buildBytes();
          if (_prefAutoSaveInvoice == 'image') {
            await PdfInvoiceService.saveAndShareAsImage(bytes, 'invoice_$invNo', share: false);
            if (mounted) QuickToast.show(context, 'تم حفظ الفاتورة تلقائياً كصورة في المعرض');
          } else {
            await PdfInvoiceService.savePdfToDevice(bytes, 'invoice_$invNo');
            if (mounted) QuickToast.show(context, 'تم حفظ الفاتورة تلقائياً كملف PDF في الملفات');
          }
        } catch (_) {}
      }

      if (!mounted) return;
      await showDialog(
        context: context,
        builder: (dCtx) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: const Column(
            children: [
              Icon(Icons.check_circle_rounded, color: AppTheme.success, size: 46),
              SizedBox(height: 6),
              Text('تم حفظ الفاتورة بنجاح', textAlign: TextAlign.center, style: TextStyle(fontSize: 17, fontWeight: FontWeight.w900)),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('رقم الفاتورة: #$invNo', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
              const SizedBox(height: 4),
              Text('الإجمالي: ${Fmt.money(savedGrand)}',
                  style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 16, color: AppTheme.primary)),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(backgroundColor: AppTheme.primary, padding: const EdgeInsets.symmetric(vertical: 10)),
                      icon: const Icon(Icons.image_outlined, size: 18),
                      label: const Text('حفظ كصورة', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800)),
                      onPressed: () async {
                        final bytes = await buildBytes();
                        await PdfInvoiceService.saveAndShareAsImage(bytes, 'invoice_$invNo', share: false);
                        if (mounted) QuickToast.show(context, 'تم حفظ الفاتورة كصورة في المعرض');
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(backgroundColor: const Color(0xFF0F3B7A), padding: const EdgeInsets.symmetric(vertical: 10)),
                      icon: const Icon(Icons.picture_as_pdf_outlined, size: 18),
                      label: const Text('حفظ PDF', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800)),
                      onPressed: () async {
                        final bytes = await buildBytes();
                        await PdfInvoiceService.savePdfToDevice(bytes, 'invoice_$invNo');
                        if (mounted) QuickToast.show(context, 'تم حفظ الفاتورة كملف PDF في الملفات');
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.print_outlined, size: 18),
                      label: const Text('طباعة', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                      onPressed: () async {
                        final bytes = await buildBytes();
                        await PdfInvoiceService.printPdf(bytes, 'invoice_$invNo');
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.share_outlined, size: 18),
                      label: const Text('مشاركة صورة', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                      onPressed: () async {
                        final bytes = await buildBytes();
                        await PdfInvoiceService.saveAndShareAsImage(bytes, 'invoice_$invNo', share: true);
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: () => Navigator.pop(dCtx),
                  child: const Text('متابعة البيع'),
                ),
              ),
            ],
          ),
        ),
      );
      _loadInitialData();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('فشل حفظ الفاتورة: $e'), backgroundColor: AppTheme.danger),
      );
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  void _openCheckoutSheet() {
    if (_cart.isEmpty) {
      QuickToast.show(context, 'أضف منتجات للسلة أولاً', isError: true);
      return;
    }
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final received = Fmt.toDouble(_receivedCtrl.text);
          final change = (received - _grandTotal);
          return Padding(
            padding: EdgeInsets.fromLTRB(16, 16, 16, MediaQuery.of(ctx).viewInsets.bottom + 16),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('إتمام الفاتورة', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                        decoration: BoxDecoration(
                          color: AppTheme.primary.withOpacity(0.12),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          'الصافي: ${Fmt.money(_grandTotal)}',
                          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900, color: AppTheme.primary),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 8,
                    children: [
                      ('cash', 'نقداً'),
                      ('wallet', 'محفظة'),
                      ('credit', 'آجل'),
                      ('mixed', 'مختلط'),
                    ].map((e) {
                      return ChoiceChip(
                        label: Text(e.$2),
                        selected: _paymentMethod == e.$1,
                        onSelected: (_) {
                          setState(() => _paymentMethod = e.$1);
                          setSheetState(() {});
                        },
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<int?>(
                          value: _selectedCustomerId,
                          decoration: const InputDecoration(labelText: 'العميل'),
                          items: [
                            const DropdownMenuItem<int?>(value: null, child: Text('عميل نقدي عام')),
                            ..._customers.map((c) => DropdownMenuItem<int?>(
                                  value: Fmt.toInt(c['id']),
                                  child: Text((c['name'] ?? '').toString(), overflow: TextOverflow.ellipsis),
                                )),
                          ],
                          onChanged: (v) {
                            setState(() => _selectedCustomerId = v);
                            setSheetState(() {});
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      IconButton.filledTonal(
                        tooltip: 'عميل جديد',
                        icon: const Icon(Icons.person_add),
                        onPressed: () async {
                          await _quickAddCustomer();
                          setSheetState(() {});
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<int?>(
                    value: _selectedCurrencyId,
                    decoration: const InputDecoration(labelText: 'العملة'),
                    items: _currencies
                        .map((c) => DropdownMenuItem<int?>(
                              value: Fmt.toInt(c['id']),
                              child: Text('${c['code'] ?? ''} - ${c['name'] ?? ''}'),
                            ))
                        .toList(),
                    onChanged: (v) {
                      setState(() => _selectedCurrencyId = v);
                      setSheetState(() {});
                    },
                  ),
                  if (_paymentMethod == 'cash') ...[
                    const SizedBox(height: 10),
                    TextField(
                      controller: _receivedCtrl,
                      textDirection: TextDirection.ltr,
                      textAlign: TextAlign.right,
                      keyboardType: TextInputType.number,
                      onChanged: (_) => setSheetState(() {}),
                      decoration: InputDecoration(
                        labelText: 'المبلغ المستلم من العميل (لحساب الباقي)',
                        suffixText: received > 0 ? 'الباقي: ${Fmt.money(change)}' : null,
                      ),
                    ),
                  ],
                  if (_paymentMethod == 'wallet' || _paymentMethod == 'mixed') ...[
                    const SizedBox(height: 10),
                    DropdownButtonFormField<int?>(
                      value: _selectedWalletId,
                      decoration: const InputDecoration(labelText: 'المحفظة الأولى'),
                      items: _wallets
                          .map((w) => DropdownMenuItem<int?>(
                                value: Fmt.toInt(w['id']),
                                child: Text((w['name'] ?? '').toString()),
                              ))
                          .toList(),
                      onChanged: (v) {
                        setState(() => _selectedWalletId = v);
                        setSheetState(() {});
                      },
                    ),
                  ],
                  if (_paymentMethod == 'mixed') ...[
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _cashMixedCtrl,
                            textDirection: TextDirection.ltr,
                            textAlign: TextAlign.right,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(labelText: 'المبلغ النقدي'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: _walletMixedCtrl,
                            textDirection: TextDirection.ltr,
                            textAlign: TextAlign.right,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(labelText: 'مبلغ المحفظة 1'),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: DropdownButtonFormField<int?>(
                            value: _selectedWallet2Id,
                            decoration: const InputDecoration(labelText: 'محفظة ثانية (اختياري)'),
                            items: [
                              const DropdownMenuItem<int?>(value: null, child: Text('بدون')),
                              ..._wallets.map((w) => DropdownMenuItem<int?>(
                                    value: Fmt.toInt(w['id']),
                                    child: Text((w['name'] ?? '').toString()),
                                  )),
                            ],
                            onChanged: (v) {
                              setState(() => _selectedWallet2Id = v);
                              setSheetState(() {});
                            },
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: _wallet2MixedCtrl,
                            textDirection: TextDirection.ltr,
                            textAlign: TextAlign.right,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(labelText: 'مبلغ المحفظة 2'),
                          ),
                        ),
                      ],
                    ),
                  ],
                  if (_paymentMethod == 'credit') ...[
                    const SizedBox(height: 10),
                    TextField(
                      controller: _downPaymentCtrl,
                      textDirection: TextDirection.ltr,
                      textAlign: TextAlign.right,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'دفعة مقدمة نقدية (اختياري)'),
                    ),
                  ],
                  const SizedBox(height: 10),
                  TextField(controller: _noteCtrl, decoration: const InputDecoration(labelText: 'ملاحظة الفاتورة')),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      onPressed: _submitting
                          ? null
                          : () {
                              Navigator.pop(ctx);
                              _checkout();
                            },
                      icon: const Icon(Icons.check_circle),
                      label: Text('تأكيد وحفظ الفاتورة (${Fmt.money(_grandTotal)})'),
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

  // ---- Recent Sales Dedicated Modal Sheet ----
  Future<Uint8List> _buildRecentSalePdf(Map<String, dynamic> s) async {
    final id = Fmt.toInt(s['id']);
    final invKey = (s['invoice_number'] ?? id).toString();
    final detail = await ApiClient.instance.get('/sales/$invKey', query: {'no_filter': 1});
    final full = (detail is Map && detail['sale'] is Map)
        ? Map<String, dynamic>.from(detail['sale'])
        : (detail is Map ? Map<String, dynamic>.from(detail) : s);
    final items = ApiClient.extractList(full['items'] ?? detail, ['items', 'sale_items', 'data']);
    final totalAmt = Fmt.toDouble(full['total_amount'] ?? s['total_amount'] ?? s['net_total']);
    final discAmt = Fmt.toDouble(full['discount'] ?? s['discount']);
    final paidAmt = Fmt.toDouble(full['paid_amount'] ?? s['paid_amount']);
    return PdfInvoiceService.buildInvoicePdf(
      title: 'فاتورة مبيعات',
      invoiceNumber: (full['invoice_number'] ?? s['invoice_number'] ?? id).toString(),
      dateStr: Fmt.dateShort(full['created_at'] ?? s['created_at']),
      customerName: (full['customer_name'] ?? s['customer_name'] ?? 'عميل نقدي').toString(),
      customerPhone: (full['customer_phone'] ?? s['customer_phone'] ?? '').toString(),
      paymentMethod: (full['payment_method'] ?? s['payment_method'] ?? '').toString(),
      items: items,
      subTotal: totalAmt + discAmt,
      discount: discAmt,
      grandTotal: totalAmt,
      paidAmount: paidAmt,
      notes: (full['note'] ?? full['notes'] ?? s['note'] ?? '').toString(),
    );
  }

  Future<void> _returnSaleFull(int saleId, {VoidCallback? onDone}) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('مرتجع فاتورة كامل'),
        content: Text('هل تريد عمل مرتجع كامل للفاتورة #$saleId وإرجاع الأصناف للمخزون؟'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('تراجع')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppTheme.danger),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('تأكيد المرتجع'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await ApiClient.instance.post('/sales/full-return', {'sale_id': saleId});
      if (!mounted) return;
      QuickToast.show(context, 'تم تنفيذ المرتجع بنجاح ✓');
      await _loadRecentSales();
      onDone?.call();
    } catch (e) {
      if (!mounted) return;
      QuickToast.show(context, '$e', isError: true);
    }
  }

  void _openRecentSalesSheet() {
    final qCtrl = TextEditingController();
    _loadRecentSales();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final q = _normAr(qCtrl.text);
          final filtered = _recentSales.where((s) {
            if (q.isEmpty) return true;
            final inv = (s['invoice_number'] ?? s['id'] ?? '').toString().toLowerCase();
            final cust = _normAr((s['customer_name'] ?? '').toString());
            return inv.contains(q) || cust.contains(q);
          }).toList();
          return DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.85,
            maxChildSize: 0.95,
            minChildSize: 0.5,
            builder: (_, scrollCtrl) => Padding(
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 10),
              child: Column(
                children: [
                  Row(
                    children: [
                      const Icon(Icons.receipt_long_rounded, color: AppTheme.primary),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text('آخر الفواتير (${_recentSales.length})',
                            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w900)),
                      ),
                      IconButton(
                        tooltip: 'تحديث',
                        icon: const Icon(Icons.refresh),
                        onPressed: () async {
                          await _loadRecentSales();
                          setSheetState(() {});
                        },
                      ),
                      IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: () => Navigator.pop(ctx),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  TextField(
                    controller: qCtrl,
                    onChanged: (_) => setSheetState(() {}),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: 'ابحث برقم الفاتورة أو اسم العميل...',
                      prefixIcon: const Icon(Icons.search),
                      suffixIcon: qCtrl.text.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.clear),
                              onPressed: () {
                                qCtrl.clear();
                                setSheetState(() {});
                              },
                            )
                          : null,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Expanded(
                    child: _loadingRecent
                        ? const Center(child: CircularProgressIndicator())
                        : filtered.isEmpty
                            ? const Center(child: Text('لا توجد فواتير حديثة'))
                            : ListView.builder(
                                controller: scrollCtrl,
                                itemCount: filtered.length,
                                itemBuilder: (_, i) {
                                  final s = filtered[i];
                                  final id = Fmt.toInt(s['id']);
                                  final invKey = (s['invoice_number'] ?? id).toString();
                                  return Card(
                                    margin: const EdgeInsets.only(bottom: 8),
                                    child: Padding(
                                      padding: const EdgeInsets.all(10),
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Row(
                                            children: [
                                              Expanded(
                                                child: Text('فاتورة #$invKey',
                                                    style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14.5)),
                                              ),
                                              Text(Fmt.money(s['total_amount'] ?? s['net_total']),
                                                  style: const TextStyle(
                                                      fontWeight: FontWeight.w900,
                                                      color: AppTheme.primary,
                                                      fontSize: 15)),
                                            ],
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            '${s['customer_name'] ?? 'عميل نقدي'} • ${s['payment_method'] ?? ''} • ${Fmt.dateShort(s['created_at'])}',
                                            style: TextStyle(fontSize: 11.5, color: Colors.grey.shade600),
                                          ),
                                          const SizedBox(height: 8),
                                          Row(
                                            children: [
                                              Expanded(
                                                child: OutlinedButton.icon(
                                                  style: OutlinedButton.styleFrom(
                                                    visualDensity: VisualDensity.compact,
                                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                                                  ),
                                                  icon: const Icon(Icons.image_outlined, size: 15),
                                                  label: const Text('صورة', style: TextStyle(fontSize: 11.5)),
                                                  onPressed: () async {
                                                    try {
                                                      final bytes = await _buildRecentSalePdf(s);
                                                      await PdfInvoiceService.saveAndShareAsImage(
                                                          bytes, 'invoice_$invKey',
                                                          share: false);
                                                      if (mounted) QuickToast.show(context, 'تم حفظ الفاتورة كصورة في المعرض');
                                                    } catch (e) {
                                                      if (mounted) QuickToast.show(context, '$e', isError: true);
                                                    }
                                                  },
                                                ),
                                              ),
                                              const SizedBox(width: 6),
                                              Expanded(
                                                child: OutlinedButton.icon(
                                                  style: OutlinedButton.styleFrom(
                                                    visualDensity: VisualDensity.compact,
                                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                                                  ),
                                                  icon: const Icon(Icons.picture_as_pdf_outlined, size: 15),
                                                  label: const Text('PDF', style: TextStyle(fontSize: 11.5)),
                                                  onPressed: () async {
                                                    try {
                                                      final bytes = await _buildRecentSalePdf(s);
                                                      await PdfInvoiceService.savePdfToDevice(bytes, 'invoice_$invKey');
                                                      if (mounted) QuickToast.show(context, 'تم حفظ الفاتورة كملف PDF في الملفات');
                                                    } catch (e) {
                                                      if (mounted) QuickToast.show(context, '$e', isError: true);
                                                    }
                                                  },
                                                ),
                                              ),
                                              const SizedBox(width: 6),
                                              IconButton.filledTonal(
                                                visualDensity: VisualDensity.compact,
                                                tooltip: 'طباعة',
                                                icon: const Icon(Icons.print_outlined, size: 17),
                                                onPressed: () async {
                                                  try {
                                                    final bytes = await _buildRecentSalePdf(s);
                                                    await PdfInvoiceService.printPdf(bytes, 'invoice_$invKey');
                                                  } catch (e) {
                                                    if (mounted) QuickToast.show(context, '$e', isError: true);
                                                  }
                                                },
                                              ),
                                              IconButton(
                                                visualDensity: VisualDensity.compact,
                                                tooltip: 'مرتجع كامل',
                                                icon: const Icon(Icons.assignment_return_outlined,
                                                    color: AppTheme.danger, size: 19),
                                                onPressed: () => _returnSaleFull(id, onDone: () => setSheetState(() {})),
                                              ),
                                            ],
                                          ),
                                        ],
                                      ),
                                    ),
                                  );
                                },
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
    final totalQty = _cart.fold<double>(0, (s, e) => s + e.quantity);
    final matches = _searchMatches;
    final hasQuery = _searchCtrl.text.trim().isNotEmpty;
    final cust = _selectedCustomer;

    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            const Text('نقطة البيع POS'),
            if (_syncingProducts) ...[
              const SizedBox(width: 8),
              const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white70),
              ),
            ],
          ],
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 2),
            child: InkWell(
              borderRadius: BorderRadius.circular(18),
              onTap: () {
                setState(() => _promoDisplayEnabled = !_promoDisplayEnabled);
                QuickToast.show(
                  context,
                  _promoDisplayEnabled
                      ? 'تم تفعيل «عرض التوفير» لهذه الفاتورة'
                      : 'تم إيقاف «عرض التوفير» لهذه الفاتورة',
                );
              },
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: _promoDisplayEnabled
                      ? const Color(0xFF16A34A)
                      : Colors.white.withOpacity(0.14),
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: _promoDisplayEnabled
                        ? const Color(0xFF86EFAC)
                        : Colors.white38,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      _promoDisplayEnabled ? Icons.local_offer : Icons.local_offer_outlined,
                      size: 14,
                      color: Colors.white,
                    ),
                    const SizedBox(width: 4),
                    const Text(
                      'عرض التوفير',
                      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: Colors.white),
                    ),
                  ],
                ),
              ),
            ),
          ),
          IconButton(
            tooltip: 'آخر الفواتير',
            icon: const Icon(Icons.receipt_long_outlined),
            onPressed: _openRecentSalesSheet,
          ),
          IconButton(
            tooltip: 'إعدادات شاشة البيع',
            icon: const Icon(Icons.tune_rounded),
            onPressed: _openSaleSettingsSheet,
          ),
          const NotificationBellButton(),
        ],
      ),
      body: Column(
        children: [
          // 1. Inline Live Barcode Camera (directly above search bar, same as AddOrderScreen)
          if (_inlineCamOpen) _buildInlineCameraBox(),

          // 2. Top Search Bar + Inline Camera Toggle
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _searchCtrl,
                    onChanged: (_) => setState(() {}),
                    onSubmitted: (val) async {
                      final q = val.trim();
                      if (q.isEmpty) return;
                      for (final p in _products) {
                        if (_matchesBarcode(p, q)) {
                          await _addProductToCart(p, clearSearch: true, showToast: true);
                          return;
                        }
                      }
                      if (matches.length == 1) {
                        await _addProductToCart(matches.first, clearSearch: true, showToast: true);
                      }
                    },
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: _loadingCatalog
                          ? 'جاري تحميل الأصناف...'
                          : 'ابحث عن منتج بالاسم أو الباركود...',
                      prefixIcon: const Icon(Icons.search),
                      suffixIcon: hasQuery
                          ? IconButton(
                              icon: const Icon(Icons.clear),
                              onPressed: () {
                                _searchCtrl.clear();
                                setState(() {});
                              },
                            )
                          : null,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filled(
                  style: IconButton.styleFrom(
                    backgroundColor: _inlineCamOpen ? AppTheme.danger : AppTheme.primary,
                    foregroundColor: Colors.white,
                  ),
                  tooltip: _inlineCamOpen ? 'إغلاق الكاميرا' : 'مسح باركود بالكاميرا',
                  onPressed: _toggleInlineCamera,
                  icon: Icon(_inlineCamOpen ? Icons.videocam_off_outlined : Icons.qr_code_scanner),
                ),
              ],
            ),
          ),

          // 3. Live Dropdown Search Results (only visible while typing)
          if (hasQuery)
            Container(
              margin: const EdgeInsets.fromLTRB(12, 2, 12, 6),
              constraints: const BoxConstraints(maxHeight: 250),
              decoration: BoxDecoration(
                color: Theme.of(context).cardColor,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppTheme.primary.withOpacity(0.35), width: 1.2),
                boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.1), blurRadius: 10, offset: const Offset(0, 4))],
              ),
              child: matches.isEmpty
                  ? const Padding(
                      padding: EdgeInsets.all(14),
                      child: Center(child: Text('لا توجد أصناف مطابقة للبحث')),
                    )
                  : ListView.separated(
                      shrinkWrap: true,
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      itemCount: matches.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (_, i) {
                        final p = matches[i];
                        final id = Fmt.toInt(p['id']);
                        final stock = effectiveProductStock(p);
                        final inCart = _qtyInCart(id);
                        final stockColor = stock <= 0 ? AppTheme.danger : (stock <= 3 ? AppTheme.warning : AppTheme.success);
                        return ListTile(
                          dense: true,
                          onTap: () => _addProductToCart(p, clearSearch: true, showToast: true),
                          title: Row(
                            children: [
                              Flexible(
                                child: Text((p['name'] ?? '').toString(),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5)),
                              ),
                              if (isTruthyFlag(p['is_set']) || isBundleProduct(p)) ...[
                                const SizedBox(width: 6),
                                ProductTypeBadge(product: p, compact: true),
                              ],
                            ],
                          ),
                          subtitle: Row(
                            children: [
                              Text('متاح: ${Fmt.qty(stock)}',
                                  style: TextStyle(fontSize: 11.5, color: stockColor, fontWeight: FontWeight.w700)),
                              if (_showCost) ...[
                                const SizedBox(width: 8),
                                Text('تكلفة: ${Fmt.money(p['cost_price'] ?? p['purchase_price'])}',
                                    style: const TextStyle(fontSize: 11, color: AppTheme.warning, fontWeight: FontWeight.w700)),
                              ],
                            ],
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(Fmt.money(p['sale_price'] ?? p['sell_price'] ?? p['price']),
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w900, color: AppTheme.primary, fontSize: 14)),
                              const SizedBox(width: 6),
                              if (inCart > 0)
                                CircleAvatar(
                                  radius: 11,
                                  backgroundColor: AppTheme.primary,
                                  child: Text(Fmt.qty(inCart),
                                      style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w800)),
                                )
                              else
                                const Icon(Icons.add_circle, color: AppTheme.primary, size: 22),
                            ],
                          ),
                        );
                      },
                    ),
            ),

          // 4. Compact Customer Card (similar to AddOrderScreen)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 2, 12, 4),
            child: InkWell(
              onTap: _openCustomerPickerSheet,
              borderRadius: BorderRadius.circular(12),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: Theme.of(context).cardColor,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.grey.withOpacity(0.22)),
                ),
                child: Row(
                  children: [
                    CircleAvatar(
                      radius: 16,
                      backgroundColor: AppTheme.primary.withOpacity(0.12),
                      child: const Icon(Icons.person_outline, size: 18, color: AppTheme.primary),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            cust != null ? (cust['name'] ?? 'عميل').toString() : 'عميل نقدي عام',
                            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          if (cust != null && (cust['phone'] ?? '').toString().trim().isNotEmpty)
                            Text((cust['phone'] ?? '').toString(),
                                style: TextStyle(fontSize: 11, color: Colors.grey.shade600)),
                        ],
                      ),
                    ),
                    if (cust != null)
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        tooltip: 'إرجاع لعميل نقدي',
                        icon: const Icon(Icons.close, size: 18),
                        onPressed: () => setState(() => _selectedCustomerId = null),
                      ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: 'إضافة عميل جديد',
                      icon: const Icon(Icons.person_add_alt_1, size: 19, color: AppTheme.primary),
                      onPressed: _quickAddCustomer,
                    ),
                    const Icon(Icons.keyboard_arrow_down, size: 20, color: Colors.grey),
                  ],
                ),
              ),
            ),
          ),

          // 5. Large Prominent Cart Area (takes all remaining screen space)
          Expanded(
            child: _cart.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.shopping_cart_outlined, size: 70, color: Colors.grey.shade300),
                          const SizedBox(height: 12),
                          const Text('السلة فارغة', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
                          const SizedBox(height: 4),
                          Text('ابحث عن صنف بالأعلى أو امسح الباركود بالكاميرا',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: Colors.grey.shade600, fontSize: 13)),
                          const SizedBox(height: 14),
                          ElevatedButton.icon(
                            onPressed: _toggleInlineCamera,
                            icon: const Icon(Icons.qr_code_scanner),
                            label: Text(_inlineCamOpen ? 'إغلاق الكاميرا' : 'فتح قارئ الباركود'),
                          ),
                        ],
                      ),
                    ),
                  )
                : ListView(
                    padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            'السلة (${_cart.length} صنف • ${Fmt.qty(totalQty)} قطعة)',
                            style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w900),
                          ),
                          TextButton.icon(
                            style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                            onPressed: () => setState(() { _cart.clear(); _promoDisplayEnabled = _prefSmartPromoDefault; }),
                            icon: const Icon(Icons.delete_outline, color: AppTheme.danger, size: 17),
                            label: const Text('تفريغ السلة', style: TextStyle(color: AppTheme.danger, fontSize: 12.5)),
                          ),
                        ],
                      ),
                      ..._cart.asMap().entries.map((entry) {
                        final i = entry.key;
                        final item = entry.value;
                        return Card(
                          margin: const EdgeInsets.only(bottom: 8),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                            child: Column(
                              children: [
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(item.name,
                                              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14.5)),
                                          VariantChipBadge(variantLabel: item.variantName, saleMode: item.saleMode),
                                          const SizedBox(height: 3),
                                          Text(
                                            'السعر: ${Fmt.money(item.unitPrice)}${item.discount > 0 ? ' (خصم ${Fmt.money(item.discount)})' : ''} • متاح: ${Fmt.qty(item.availableStock)}',
                                            style: TextStyle(fontSize: 11.5, color: Colors.grey.shade600),
                                          ),
                                          if (_promoDisplayEnabled) ...[
                                            Builder(builder: (_) {
                                              final dop = SmartPromoPricing.computeDisplayOriginalPrice(
                                                unitPrice: item.unitPrice,
                                                manualDiscount: item.discount,
                                                enabled: _promoDisplayEnabled,
                                                level: _promoLevel,
                                              );
                                              if (dop == null) return const SizedBox.shrink();
                                              return Padding(
                                                padding: const EdgeInsets.only(top: 2),
                                                child: Text(
                                                  'للزبون: ${Fmt.money(dop, symbol: '')} ← توفير ${Fmt.money(dop - item.unitPrice, symbol: '')}',
                                                  style: const TextStyle(
                                                    fontSize: 11,
                                                    fontWeight: FontWeight.w700,
                                                    color: Color(0xFF15803D),
                                                  ),
                                                ),
                                              );
                                            }),
                                          ],
                                        ],
                                      ),
                                    ),
                                    IconButton(
                                      visualDensity: VisualDensity.compact,
                                      tooltip: 'تعديل السعر والخصم',
                                      icon: const Icon(Icons.edit_outlined, color: AppTheme.primary, size: 20),
                                      onPressed: () => _editCartLine(item),
                                    ),
                                    IconButton(
                                      visualDensity: VisualDensity.compact,
                                      tooltip: 'حذف',
                                      icon: const Icon(Icons.close, color: AppTheme.danger, size: 20),
                                      onPressed: () => _removeCartItemAt(i),
                                    ),
                                  ],
                                ),
                                const Divider(height: 12),
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: [
                                    Row(
                                      children: [
                                        IconButton.filledTonal(
                                          visualDensity: VisualDensity.compact,
                                          icon: const Icon(Icons.remove, size: 18),
                                          onPressed: () {
                                            if (item.quantity > 1) {
                                              setState(() => item.quantity -= 1);
                                            } else {
                                              _removeCartItemAt(i);
                                            }
                                          },
                                        ),
                                        Padding(
                                          padding: const EdgeInsets.symmetric(horizontal: 14),
                                          child: Text(Fmt.qty(item.quantity),
                                              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900)),
                                        ),
                                        IconButton.filledTonal(
                                          visualDensity: VisualDensity.compact,
                                          icon: const Icon(Icons.add, size: 18),
                                          onPressed: () => setState(() => item.quantity += 1),
                                        ),
                                      ],
                                    ),
                                    Text(
                                      Fmt.money(item.lineTotal),
                                      style: const TextStyle(
                                          fontSize: 17, fontWeight: FontWeight.w900, color: AppTheme.primary),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        );
                      }),
                      if (_prefShowDiscount) ...[
                        const SizedBox(height: 6),
                        Card(
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Column(
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: TextField(
                                        controller: _discountCtrl,
                                        textDirection: TextDirection.ltr,
                                        textAlign: TextAlign.right,
                                        keyboardType: TextInputType.number,
                                        onChanged: (_) => setState(() {}),
                                        decoration: const InputDecoration(
                                          isDense: true,
                                          labelText: 'خصم على إجمالي الفاتورة',
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    DropdownButton<String>(
                                      value: _discountType,
                                      items: const [
                                        DropdownMenuItem(value: 'fixed', child: Text('مبلغ ثابت')),
                                        DropdownMenuItem(value: 'percent', child: Text('نسبة %')),
                                      ],
                                      onChanged: (v) => setState(() => _discountType = v ?? 'fixed'),
                                    ),
                                  ],
                                ),
                                if (_invoiceDiscount > 0) ...[
                                  const SizedBox(height: 8),
                                  _summaryRow('المجموع الفرعي', Fmt.money(_subTotal)),
                                  _summaryRow('الخصم', '-${Fmt.money(_invoiceDiscount)}', color: AppTheme.danger),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
          ),
        ],
      ),
      bottomNavigationBar: _cart.isEmpty
          ? null
          : SafeArea(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  color: Theme.of(context).cardColor,
                  border: Border(top: BorderSide(color: Colors.grey.withOpacity(0.2))),
                  boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.06), blurRadius: 8, offset: const Offset(0, -2))],
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('${_cart.length} أصناف (${Fmt.qty(totalQty)} قطعة)',
                              style: TextStyle(fontSize: 11.5, color: Colors.grey.shade600)),
                          Text(Fmt.money(_grandTotal),
                              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w900, color: AppTheme.primary)),
                        ],
                      ),
                    ),
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                      ),
                      onPressed: _submitting ? null : _openCheckoutSheet,
                      icon: const Icon(Icons.payment),
                      label: const Text('الدفع والحفظ', style: TextStyle(fontWeight: FontWeight.w800)),
                    ),
                  ],
                ),
              ),
            ),
    );
  }

  Widget _summaryRow(String label, String val, {bool bold = false, Color? color}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: TextStyle(fontWeight: bold ? FontWeight.w800 : FontWeight.w600, fontSize: 13)),
          Text(val,
              style: TextStyle(
                fontSize: bold ? 17 : 13.5,
                fontWeight: bold ? FontWeight.w900 : FontWeight.w700,
                color: color,
              )),
        ],
      ),
    );
  }
}
