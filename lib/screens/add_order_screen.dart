import 'dart:typed_data';
import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:image_picker/image_picker.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:permission_handler/permission_handler.dart';
import '../core/api_client.dart';
import '../core/local_store.dart';
import '../core/app_theme.dart';
import '../core/formatters.dart';
import '../core/offline_order_queue.dart';
import '../core/pdf_invoice_service.dart';
import '../core/utils/smart_promo_pricing.dart';
import '../widgets/notifications_sheet.dart';
import '../widgets/image_annotator_dialog.dart';
import '../widgets/quick_toast.dart';
import '../widgets/store_inbox_view.dart';
import '../widgets/product_type_badge.dart';
import '../widgets/server_route_switcher.dart';
import '../widgets/order_details_sheet.dart';
import 'server_settings_screen.dart';

class _OrderLine {
  final int productId;
  final String name;
  double quantity;
  double unitPrice;
  double cost;
  double discount; // per-unit fixed discount (in base currency)
  String note;
  final bool isInventoried;
  final bool isBarcodeVerified;
  final bool isArchived;
  int? variantId;
  String? variantLabel;
  String? saleMode;

  _OrderLine({
    required this.productId,
    required this.name,
    required this.unitPrice,
    this.cost = 0,
    this.quantity = 1,
    this.discount = 0,
    this.note = '',
    this.isInventoried = false,
    this.isBarcodeVerified = false,
    this.isArchived = false,
    this.variantId,
    this.variantLabel,
    this.saleMode,
  });

  double get grossTotal => quantity * unitPrice;
  double get totalDiscount => quantity * discount;
  double get netTotal => (grossTotal - totalDiscount).clamp(0.0, double.infinity);

  Map<String, dynamic> toJson() => {
        'product_id': productId,
        'name': name,
        'quantity': quantity,
        'unit_price': unitPrice,
        'cost': cost,
        'discount': discount,
        'note': note,
        'is_inventoried': isInventoried,
        'is_barcode_verified': isBarcodeVerified,
        'is_archived': isArchived,
        if (variantId != null) 'variant_id': variantId,
        if (variantLabel != null && variantLabel!.isNotEmpty) 'variant_label': variantLabel,
        if (saleMode != null && saleMode!.isNotEmpty) 'sale_mode': saleMode,
      };

  factory _OrderLine.fromJson(Map<String, dynamic> j) => _OrderLine(
        productId: Fmt.toInt(j['product_id'] ?? j['id']),
        name: (j['name'] ?? j['product_name'] ?? 'صنف').toString(),
        unitPrice: Fmt.toDouble(j['unit_price'] ?? j['price']),
        cost: Fmt.toDouble(j['cost']),
        quantity: Fmt.toDouble(j['quantity'], 1),
        discount: Fmt.toDouble(j['discount']),
        note: (j['note'] ?? j['notes'] ?? '').toString(),
        isInventoried: j['is_inventoried'] == true,
        isBarcodeVerified: j['is_barcode_verified'] == true,
        isArchived: j['is_archived'] == true,
        variantId: j['variant_id'] != null ? Fmt.toInt(j['variant_id']) : null,
        variantLabel: (j['variant_label'] ?? j['variant_name'])?.toString(),
        saleMode: j['sale_mode']?.toString(),
      );
}

class _SelectedCustomer {
  int? id;
  String mainPhone;
  String name;
  String governorate;
  String address;
  String deliveryType;
  List<String> extraPhones;

  _SelectedCustomer({
    this.id,
    required this.mainPhone,
    required this.name,
    required this.governorate,
    required this.address,
    required this.deliveryType,
    List<String>? extraPhones,
  }) : extraPhones = extraPhones ?? [];

  Map<String, dynamic> toJson() => {
        'id': id,
        'mainPhone': mainPhone,
        'name': name,
        'governorate': governorate,
        'address': address,
        'deliveryType': deliveryType,
        'extraPhones': extraPhones,
      };

  factory _SelectedCustomer.fromJson(Map<String, dynamic> j) => _SelectedCustomer(
        id: j['id'] != null ? Fmt.toInt(j['id']) : null,
        mainPhone: (j['mainPhone'] ?? j['phone'] ?? '').toString(),
        name: (j['name'] ?? 'عميل عام').toString(),
        governorate: (j['governorate'] ?? 'صنعاء').toString(),
        address: (j['address'] ?? '').toString(),
        deliveryType: (j['deliveryType'] ?? j['delivery_type'] ?? 'داخل صنعاء').toString(),
        extraPhones: (j['extraPhones'] is List)
            ? (j['extraPhones'] as List).map((e) => e.toString()).where((e) => e.isNotEmpty).toList()
            : [],
      );
}

class AddOrderScreen extends StatefulWidget {
  final bool embedded;
  final VoidCallback? onOpenDrawer;
  final VoidCallback? onOrderCreated;
  final int? initialEditOrderId;
  final int? initialStoreOrderId;

  const AddOrderScreen({
    super.key,
    this.embedded = false,
    this.onOpenDrawer,
    this.onOrderCreated,
    this.initialEditOrderId,
    this.initialStoreOrderId,
  });

  @override
  State<AddOrderScreen> createState() => _AddOrderScreenState();
}

class _AddOrderScreenState extends State<AddOrderScreen> {
  static const _kDraftsKey = 'pos_order_drafts_v1';
  static const _kCustomGovsKey = 'pos_custom_governorates_v1';
  static const _kPrefShowArchived = 'ord_pref_show_archived';
  static const _kPrefShowInventoried = 'ord_pref_show_inventoried';
  static const _kPrefShowDiscount = 'ord_pref_show_discount';
  static const _kPrefShowProfit = 'ord_pref_show_profit';
  static const _kPrefConfirmRemove = 'ord_pref_confirm_remove';
  static const _kPrefAutoDraft = 'ord_pref_auto_draft';
  static const _kPrefRememberDriver = 'ord_pref_remember_driver';
  static const _kLastDriverId = 'ord_last_driver_id';
  static const _kPrefCamAutoClose = 'ord_pref_cam_auto_close';
  static const _kPrefAutoSaveInvoice = 'ord_pref_auto_save_invoice';

  static const _baseGovernorates = [
    'صنعاء',
    'عدن',
    'تعز',
    'حضرموت',
    'إب',
    'الحديدة',
    'حجة',
    'صعدة',
    'ذمار',
    'المحويت',
    'ريمة',
    'الضالع',
    'لحج',
    'أبين',
    'شبوة',
    'البيضاء',
    'الجوف',
    'مأرب',
    'المهرة',
    'سقطرى',
  ];

  final _searchCtrl = TextEditingController();
  final _deliveryFeeCtrl = TextEditingController();
  final _discountCtrl = TextEditingController();
  final _prepaidWalletCtrl = TextEditingController(text: '0');
  final _remainingCashCtrl = TextEditingController(text: '0');
  final _notesCtrl = TextEditingController();

  _SelectedCustomer? _customer;
  int? _editingOrderId;
  String? _editingOrderStatus;
  String? _editingOfflineLocalId;
  String? _currentDraftId;
  int? _activeStoreOrderId;
  String? _activeStoreOrderRef;
  String? _storePaymentProofUrl;
  List<Map<String, dynamic>> _unmatchedStoreItems = [];
  List<Map<String, dynamic>> _storeProductLinks = [];

  String _paymentMethod = 'عند الاستلام';
  String _deliveryFeePayment = 'مع الطلب'; // 'مع الطلب' or 'عند الاستلام'
  String _orderDiscountType = 'fixed'; // 'fixed' or 'percentage'
  int? _driverId;
  int? _walletId;
  int? _currencyId;

  bool _loading = true;
  bool _syncingProducts = false;
  bool _submitting = false;

  // Preferences (persisted in SharedPreferences)
  bool _prefShowArchived = false;
  bool _prefShowInventoried = true;
  bool _prefShowDiscount = true;
  bool _prefShowProfit = true;
  bool _prefConfirmRemove = false;
  bool _prefAutoDraft = true;
  bool _prefRememberDriver = true;
  bool _prefShowNotesInInvoice = false;
  bool _prefSmartPromoDefault = false;
  String _promoLevel = SmartPromoPricing.levelBalanced;
  bool _promoDisplayEnabled = false;
  bool _prefCamAutoClose = true;
  String _prefAutoSaveInvoice = 'off'; // 'off' | 'image' | 'pdf'
  int? _lastDriverId;

  // Inline Barcode Camera state (renders directly above search bar)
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

  List<String> _customGovernorates = [];
  List<Map<String, dynamic>> _drafts = [];
  List<Map<String, dynamic>> _products = [];
  List<Map<String, dynamic>> _drivers = [];
  List<Map<String, dynamic>> _wallets = [];
  List<Map<String, dynamic>> _currencies = [];
  List<Map<String, dynamic>> _categories = [];
  final List<_OrderLine> _items = [];
  final List<String> _orderImages = [];

  Timer? _autoDraftTimer;
  bool _syncingMixed = false;

  @override
  void initState() {
    super.initState();
    _initAll();
  }

  @override
  void dispose() {
    _autoDraftTimer?.cancel();
    _inlineCamFeedbackTimer?.cancel();
    _inlineCamController?.dispose();
    _searchCtrl.dispose();
    _deliveryFeeCtrl.dispose();
    _discountCtrl.dispose();
    _prepaidWalletCtrl.dispose();
    _remainingCashCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  Future<void> _initAll() async {
    await _loadPrefsAndDrafts();
    await _loadData();
  }

  Future<void> _loadPrefsAndDrafts() async {
    final prefs = await SharedPreferences.getInstance();
    final promo = await SmartPromoPricing.loadSettings();
    final draftsRaw = prefs.getString(_kDraftsKey);
    List<Map<String, dynamic>> parsedDrafts = [];
    if (draftsRaw != null && draftsRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(draftsRaw);
        if (decoded is List) {
          parsedDrafts = decoded.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
        }
      } catch (_) {}
    }
    if (!mounted) return;
    setState(() {
      _prefShowArchived = prefs.getBool(_kPrefShowArchived) ?? false;
      _prefShowInventoried = prefs.getBool(_kPrefShowInventoried) ?? true;
      _prefShowDiscount = prefs.getBool(_kPrefShowDiscount) ?? true;
      _prefShowProfit = prefs.getBool(_kPrefShowProfit) ?? true;
      _prefConfirmRemove = prefs.getBool(_kPrefConfirmRemove) ?? false;
      _prefAutoDraft = prefs.getBool(_kPrefAutoDraft) ?? true;
      _prefRememberDriver = prefs.getBool(_kPrefRememberDriver) ?? true;
      _prefShowNotesInInvoice = prefs.getBool(PdfInvoiceService.kPrefShowNotesInInvoice) ?? false;
      _prefSmartPromoDefault = promo.orderEnabled;
      _promoLevel = promo.level;
      if (_editingOrderId == null && _editingOfflineLocalId == null) {
        _promoDisplayEnabled = promo.orderEnabled;
      }
      _prefCamAutoClose = prefs.getBool(_kPrefCamAutoClose) ?? true;
      _prefAutoSaveInvoice = prefs.getString(_kPrefAutoSaveInvoice) ?? 'off';
      _lastDriverId = prefs.getInt(_kLastDriverId);
      _customGovernorates = prefs.getStringList(_kCustomGovsKey) ?? [];
      _drafts = parsedDrafts;
    });
  }

  Future<void> _savePref(String key, bool val) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(key, val);
  }

  Future<void> _saveStringPref(String key, String val) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(key, val);
  }

  Future<void> _saveLastDriver(int? driverId) async {
    _lastDriverId = driverId;
    final prefs = await SharedPreferences.getInstance();
    if (driverId != null && driverId > 0) {
      await prefs.setInt(_kLastDriverId, driverId);
    } else {
      await prefs.remove(_kLastDriverId);
    }
  }

  int? _resolvedDefaultDriverId([List<Map<String, dynamic>>? list]) {
    if (!_prefRememberDriver || _lastDriverId == null) return null;
    final src = list ?? _drivers;
    if (src.any((d) => Fmt.toInt(d['id']) == _lastDriverId)) {
      return _lastDriverId;
    }
    return null;
  }

  Future<String?> _pickProductImageDataUri(ImageSource source) async {
    try {
      final picker = ImagePicker();
      final picked = await picker.pickImage(
        source: source,
        maxWidth: 1000,
        maxHeight: 1000,
        imageQuality: 78,
      );
      if (picked == null) return null;
      final bytes = await picked.readAsBytes();
      if (bytes.isEmpty) return null;
      return 'data:image/jpeg;base64,${base64Encode(bytes)}';
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('تعذر اختيار الصورة: $e'), backgroundColor: AppTheme.danger),
        );
      }
      return null;
    }
  }

  Uint8List? _decodeDataUriBytes(String raw) {
    final comma = raw.indexOf(',');
    if (comma < 0 || comma >= raw.length - 1) return null;
    try {
      return base64Decode(raw.substring(comma + 1).trim());
    } catch (_) {
      return null;
    }
  }

  Widget _buildProductImageWidget(String? rawUrl, {double size = 42}) {
    final s = (rawUrl ?? '').trim();
    if (s.isEmpty) {
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: AppTheme.primary.withOpacity(0.08),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Icon(Icons.add_a_photo_outlined, size: size * 0.48, color: AppTheme.primary),
      );
    }
    if (s.startsWith('data:image')) {
      final bytes = _decodeDataUriBytes(s);
      if (bytes != null) {
        return ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: Image.memory(bytes, width: size, height: size, fit: BoxFit.cover),
        );
      }
    }
    final resolved = (s.startsWith('http://') || s.startsWith('https://'))
        ? s
        : '${ApiClient.instance.activeBaseUrl}${s.startsWith('/') ? s : '/$s'}';
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: Image.network(
        resolved,
        width: size,
        height: size,
        fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => Container(
          width: size,
          height: size,
          color: AppTheme.primary.withOpacity(0.08),
          child: Icon(Icons.image_outlined, size: size * 0.48, color: AppTheme.primary),
        ),
      ),
    );
  }

  List<String> _parseOrderImagesList(dynamic raw) {
    if (raw == null) return [];
    if (raw is List) {
      return raw.map((e) => e.toString().trim()).where((s) => s.isNotEmpty).toList();
    }
    if (raw is String && raw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          return decoded.map((e) => e.toString().trim()).where((s) => s.isNotEmpty).toList();
        }
      } catch (_) {}
    }
    return [];
  }

  Future<void> _pickOrderImages(ImageSource source) async {
    try {
      final picker = ImagePicker();
      if (source == ImageSource.gallery) {
        final pickedList = await picker.pickMultiImage(
          maxWidth: 1000,
          maxHeight: 1000,
          imageQuality: 75,
        );
        if (pickedList.isEmpty) return;
        final added = <String>[];
        for (final xf in pickedList) {
          if (_orderImages.length + added.length >= 10) break;
          final bytes = await xf.readAsBytes();
          if (bytes.isNotEmpty) {
            added.add('data:image/jpeg;base64,${base64Encode(bytes)}');
          }
        }
        if (added.isNotEmpty && mounted) {
          setState(() => _orderImages.addAll(added));
          _scheduleAutoDraft();
        }
      } else {
        final picked = await picker.pickImage(
          source: ImageSource.camera,
          maxWidth: 1000,
          maxHeight: 1000,
          imageQuality: 75,
        );
        if (picked == null) return;
        final bytes = await picked.readAsBytes();
        if (bytes.isNotEmpty && mounted) {
          if (_orderImages.length >= 10) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('الحد الأقصى 10 صور لكل طلب'), backgroundColor: AppTheme.warning),
            );
            return;
          }
          setState(() => _orderImages.add('data:image/jpeg;base64,${base64Encode(bytes)}'));
          _scheduleAutoDraft();
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('تعذر إضافة الصورة: $e'), backgroundColor: AppTheme.danger),
        );
      }
    }
  }

  Future<void> _annotateOrderImage(int index) async {
    if (index < 0 || index >= _orderImages.length) return;
    final annotated = await ImageAnnotatorDialog.open(context, _orderImages[index]);
    if (annotated != null && annotated.isNotEmpty && mounted && index < _orderImages.length) {
      setState(() => _orderImages[index] = annotated);
      _scheduleAutoDraft();
    }
  }

  void _openImagePreviewDialog(String rawImg, {int? orderImageIndex}) {
    final s = rawImg.trim();
    if (s.isEmpty) return;
    Widget imgWidget;
    if (s.startsWith('data:image')) {
      final bytes = _decodeDataUriBytes(s);
      imgWidget = bytes != null
          ? Image.memory(bytes, fit: BoxFit.contain)
          : const Icon(Icons.broken_image, color: Colors.white, size: 64);
    } else {
      final url = (s.startsWith('http://') || s.startsWith('https://'))
          ? s
          : '${ApiClient.instance.activeBaseUrl}${s.startsWith('/') ? s : '/$s'}';
      imgWidget = Image.network(url, fit: BoxFit.contain);
    }
    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.black,
        insetPadding: const EdgeInsets.all(14),
        child: Stack(
          children: [
            InteractiveViewer(
              child: Center(child: imgWidget),
            ),
            Positioned(
              top: 8,
              left: 8,
              child: CircleAvatar(
                backgroundColor: Colors.black54,
                child: IconButton(
                  icon: const Icon(Icons.close, color: Colors.white),
                  onPressed: () => Navigator.pop(ctx),
                ),
              ),
            ),
            if (orderImageIndex != null)
              Positioned(
                top: 8,
                right: 8,
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppTheme.primary,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  ),
                  icon: const Icon(Icons.edit, size: 16),
                  label: const Text('رسم وتحديد', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                  onPressed: () {
                    Navigator.pop(ctx);
                    _annotateOrderImage(orderImageIndex);
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _updateExistingProductImage(Map<String, dynamic> prod) async {
    final prodId = Fmt.toInt(prod['id']);
    if (prodId <= 0) return;
    final src = await showModalBottomSheet<ImageSource>(
      context: context,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(18))),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.camera_alt_outlined, color: AppTheme.primary),
              title: const Text('التقاط صورة بالكاميرا'),
              onTap: () => Navigator.pop(ctx, ImageSource.camera),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined, color: AppTheme.success),
              title: const Text('اختيار صورة من المعرض'),
              onTap: () => Navigator.pop(ctx, ImageSource.gallery),
            ),
          ],
        ),
      ),
    );
    if (src == null) return;
    final dataUri = await _pickProductImageDataUri(src);
    if (dataUri == null) return;
    try {
      await ApiClient.instance.put('/products/$prodId', {
        'image_url': dataUri,
        'image': dataUri,
      });
      if (!mounted) return;
      setState(() {
        prod['image_url'] = dataUri;
        prod['image'] = dataUri;
      });
      unawaited(ApiClient.instance.saveCache(
        _prefShowArchived ? 'products_catalog_all' : 'products_catalog',
        _products,
      ));
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('تم تحديث صورة "${prod['name']}" بنجاح'), backgroundColor: AppTheme.success),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('فشل رفع الصورة: $e'), backgroundColor: AppTheme.danger),
      );
    }
  }

  Future<void> _loadData({bool forceSettings = false}) async {
    final api = ApiClient.instance;
    if (_products.isEmpty && mounted) setState(() => _loading = true);

    // 1. Hydrate metadata immediately from local phone cache (zero delay + works offline)
    try {
      final cachedMeta = await Future.wait([
        api.loadCache('drivers_catalog'),
        api.loadCache('wallets_catalog'),
        api.loadCache('currencies_catalog'),
        api.loadCache('categories_catalog'),
      ]);
      if (mounted) {
        final cDrv = ApiClient.extractList(cachedMeta[0]).where((d) => d['is_active'] != 0 && d['is_active'] != false).toList();
        final cWal = ApiClient.extractList(cachedMeta[1]);
        final cCur = ApiClient.extractList(cachedMeta[2]);
        final cCat = ApiClient.extractList(cachedMeta[3]);
        int? baseCurrId = _currencyId;
        if (baseCurrId == null && cCur.isNotEmpty) {
          final base = cCur.where((c) => c['is_base'] == 1 || c['is_base'] == true).toList();
          baseCurrId = Fmt.toInt((base.isNotEmpty ? base.first : cCur.first)['id']);
        }
        if (cDrv.isNotEmpty || cWal.isNotEmpty || cCur.isNotEmpty || cCat.isNotEmpty) {
          setState(() {
            if (cDrv.isNotEmpty) {
              _drivers = cDrv;
              if (_driverId == null && _editingOrderId == null && _editingOfflineLocalId == null && widget.initialEditOrderId == null) {
                _driverId = _resolvedDefaultDriverId(cDrv);
              }
            }
            if (cWal.isNotEmpty) _wallets = cWal;
            if (cCur.isNotEmpty) _currencies = cCur;
            if (cCat.isNotEmpty) _categories = cCat;
            _currencyId = baseCurrId;
            if (_walletId == null && cWal.isNotEmpty) _walletId = Fmt.toInt(cWal.first['id']);
          });
        }
      }
    } catch (_) {}

    // 2. Refresh live metadata from active route (LAN or Cloud) and persist back to local cache
    Future<void> loadMeta() async {
      try {
        await api.loadShopSettings(force: forceSettings);
        final res = await Future.wait([
          api.get('/drivers', retries: 1).catchError((_) => null),
          api.get('/wallets', retries: 1).catchError((_) => null),
          api.get('/currencies', retries: 1).catchError((_) => null),
          api.get('/categories', query: {'flat': 1}, retries: 1).catchError((_) => null),
        ]);
        if (!mounted) return;
        final drvs = res[0] != null
            ? ApiClient.extractList(res[0]).where((d) => d['is_active'] != 0 && d['is_active'] != false).toList()
            : _drivers;
        final walls = res[1] != null ? ApiClient.extractList(res[1]) : _wallets;
        final currs = res[2] != null ? ApiClient.extractList(res[2]) : _currencies;
        final cats = res[3] != null ? ApiClient.extractList(res[3]) : _categories;

        if (res[0] != null && drvs.isNotEmpty) unawaited(api.saveCache('drivers_catalog', drvs));
        if (res[1] != null && walls.isNotEmpty) unawaited(api.saveCache('wallets_catalog', walls));
        if (res[2] != null && currs.isNotEmpty) unawaited(api.saveCache('currencies_catalog', currs));
        if (res[3] != null && cats.isNotEmpty) unawaited(api.saveCache('categories_catalog', cats));

        int? baseCurrId = _currencyId;
        if (baseCurrId == null && currs.isNotEmpty) {
          final base = currs.where((c) => c['is_base'] == 1 || c['is_base'] == true).toList();
          baseCurrId = Fmt.toInt((base.isNotEmpty ? base.first : currs.first)['id']);
        }
        setState(() {
          _drivers = drvs;
          if (_driverId == null && _editingOrderId == null && _editingOfflineLocalId == null && widget.initialEditOrderId == null) {
            _driverId = _resolvedDefaultDriverId(drvs);
          }
          _wallets = walls;
          _currencies = currs;
          _categories = cats;
          _currencyId = baseCurrId;
          if (_walletId == null && walls.isNotEmpty) _walletId = Fmt.toInt(walls.first['id']);
        });
      } catch (_) {}
    }

    await loadMeta();
    if (widget.initialEditOrderId != null && _editingOrderId == null) {
      await _loadOrderForEdit(widget.initialEditOrderId!);
    }
    if (widget.initialStoreOrderId != null && _activeStoreOrderId == null) {
      await _loadStoreOrderForApproval(widget.initialStoreOrderId!);
    }
    await _loadProducts();
  }

  Future<void> _loadProducts() async {
    final api = ApiClient.instance;
    if (mounted) setState(() => _syncingProducts = true);
    try {
      await api.fetchProductsProgressive(
        includeArchived: _prefShowArchived,
        onUpdate: (items, isDone, fromCache) {
          if (!mounted) return;
          setState(() {
            _products = List<Map<String, dynamic>>.from(items);
            if (items.isNotEmpty || isDone) _loading = false;
            if (isDone) _syncingProducts = false;
          });
        },
      );
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _syncingProducts = false;
      });
    }
  }

  // ---- Currency Helpers ----
  double get _orderRate {
    if (_currencyId == null) return 1.0;
    final match = _currencies.where((c) => Fmt.toInt(c['id']) == _currencyId).toList();
    if (match.isEmpty) return 1.0;
    final r = Fmt.toDouble(match.first['rate_to_base'], 1.0);
    return r > 0 ? r : 1.0;
  }

  String get _orderCurrCode {
    if (_currencyId == null) return 'ر.ي';
    final match = _currencies.where((c) => Fmt.toInt(c['id']) == _currencyId).toList();
    if (match.isEmpty) return 'ر.ي';
    return (match.first['code'] ?? 'ر.ي').toString();
  }

  Map<String, dynamic> _currencyInfoById(int? currId) {
    if (currId != null) {
      final match = _currencies.where((c) => Fmt.toInt(c['id']) == currId).toList();
      if (match.isNotEmpty) {
        final r = Fmt.toDouble(match.first['rate_to_base'], 1.0);
        return {
          'rate': r > 0 ? r : 1.0,
          'code': (match.first['code'] ?? 'ر.ي').toString(),
        };
      }
    }
    return {'rate': 1.0, 'code': 'ر.ي'};
  }

  Future<void> _printOrderPdfConverted({
    required String title,
    required String refNumber,
    required String date,
    String? customerName,
    String? customerPhone,
    String? customerAddress,
    String? paymentMethod,
    String? deliveryType,
    String? deliveryFeePayment,
    String? driverName,
    String? status,
    required List<Map<String, dynamic>> rawItemsBase,
    required double grossSubtotalBase,
    required double orderDiscountBase,
    required double deliveryFeeBase,
    required double totalBase,
    double? paidBase,
    String? notes,
    String? driverNotes,
    int? currencyId,
    bool share = false,
    bool asImage = false,
    bool savePdf = false,
  }) async {
    final cInfo = _currencyInfoById(currencyId ?? _currencyId);
    final rate = cInfo['rate'] as double;
    final currCode = cInfo['code'] as String;

    // Convert every product price, discount and line total into the selected currency
    final convertedItems = rawItemsBase.map((it) {
      final qty = Fmt.toDouble(it['quantity'], 1.0);
      final rawUnitBase = Fmt.toDouble(it['unit_price'] ?? it['price']);
      final displayOrigBase = Fmt.toDouble(it['display_original_price']);
      final origBase = Fmt.toDouble(it['original_price'] ?? it['price_before_discount'] ?? it['list_price'] ?? it['base_price']);
      final expUnitDisc = Fmt.toDouble(it['discount'] ?? it['item_discount'] ?? it['unit_discount'] ?? it['discount_per_unit']);
      final expLineDisc = Fmt.toDouble(it['discount_amount'] ?? it['total_discount']);
      final expLineTotal = Fmt.toDouble(it['line_total'] ?? it['total'] ?? it['subtotal']);

      double unitBeforeBase = rawUnitBase;
      double discBase = 0.0;
      if (expUnitDisc > 0) {
        unitBeforeBase = origBase > rawUnitBase ? origBase : rawUnitBase;
        discBase = expUnitDisc;
      } else if (expLineDisc > 0 && qty > 0) {
        unitBeforeBase = origBase > rawUnitBase ? origBase : rawUnitBase;
        discBase = expLineDisc / qty;
      } else if (displayOrigBase > rawUnitBase + 0.001) {
        unitBeforeBase = displayOrigBase;
        discBase = displayOrigBase - rawUnitBase;
      } else if (origBase > rawUnitBase && origBase > 0) {
        unitBeforeBase = origBase;
        discBase = origBase - rawUnitBase;
      } else if (expLineTotal > 0 && qty > 0 && (rawUnitBase * qty - expLineTotal) > 0.01) {
        unitBeforeBase = rawUnitBase;
        discBase = (rawUnitBase * qty - expLineTotal) / qty;
      }

      final unitConv = unitBeforeBase / rate;
      final discConv = discBase / rate;
      final lineConv = (unitConv - discConv).clamp(0.0, double.infinity) * qty;
      return {
        ...it,
        'unit_price': unitConv,
        'price': unitConv,
        'original_price': unitConv,
        'discount': discConv,
        'item_discount': discConv,
        'line_total': lineConv,
      };
    }).toList();

    final bytes = await PdfInvoiceService.buildInvoicePdf(
      title: title,
      refNumber: refNumber,
      date: date,
      customerName: customerName,
      customerPhone: customerPhone,
      customerAddress: customerAddress,
      paymentMethod: paymentMethod,
      deliveryType: deliveryType,
      deliveryFeePayment: deliveryFeePayment,
      driverName: driverName,
      status: status,
      items: convertedItems,
      subtotal: grossSubtotalBase / rate,
      discount: orderDiscountBase / rate,
      deliveryFee: deliveryFeeBase / rate,
      total: totalBase / rate,
      paid: (paidBase != null && paidBase > 0) ? (paidBase / rate) : null,
      notes: notes,
      driverNotes: driverNotes,
      currency: currCode,
      exchangeRate: rate,
      isOnlineOrder: true,
    );
    final safeFile = 'order_${refNumber.replaceAll(RegExp(r'[^a-zA-Z0-9_]'), '')}';
    if (asImage) {
      await PdfInvoiceService.saveAndShareAsImage(bytes, safeFile, share: share);
      if (!share && mounted) {
        QuickToast.show(context, 'تم حفظ الفاتورة كصورة في المعرض');
      }
    } else if (savePdf) {
      await PdfInvoiceService.savePdfToDevice(bytes, safeFile);
      if (mounted) {
        QuickToast.show(context, 'تم حفظ الفاتورة كملف PDF في الملفات');
      }
    } else if (share) {
      await PdfInvoiceService.sharePdf(bytes, '$safeFile.pdf');
    } else {
      await PdfInvoiceService.printPdf(bytes, safeFile);
    }
  }

  Future<void> _printDraft(Map<String, dynamic> d, {bool share = false, bool asImage = false}) async {
    final cust = d['customer'] is Map ? Map<String, dynamic>.from(d['customer']) : null;
    final currId = d['currency_id'] != null ? Fmt.toInt(d['currency_id']) : _currencyId;
    final cInfo = _currencyInfoById(currId);
    final rate = cInfo['rate'] as double;

    final draftPromoEnabled = d['promo_display_enabled'] == true ||
        d['promo_display_enabled'] == 1 ||
        (d['promo_display_enabled'] == null && _promoDisplayEnabled);
    final rawList = (d['items'] is List) ? (d['items'] as List) : [];
    final rawItemsBase = <Map<String, dynamic>>[];
    double grossBase = 0.0;
    double netAfterItemDiscBase = 0.0;
    for (final e in rawList) {
      if (e is! Map) continue;
      final line = _OrderLine.fromJson(Map<String, dynamic>.from(e));
      grossBase += line.unitPrice * line.quantity;
      netAfterItemDiscBase += line.netTotal;
      final dop = SmartPromoPricing.computeDisplayOriginalPrice(
        unitPrice: line.unitPrice,
        manualDiscount: line.discount,
        enabled: draftPromoEnabled,
        level: _promoLevel,
      );
      rawItemsBase.add({
        'product_id': line.productId,
        'product_name': line.name,
        if (line.variantId != null) 'variant_id': line.variantId,
        if (line.variantLabel != null && line.variantLabel!.isNotEmpty) 'variant_label': line.variantLabel,
        if (line.saleMode != null && line.saleMode!.isNotEmpty) 'sale_mode': line.saleMode,
        'quantity': line.quantity,
        'unit_price': line.unitPrice,
        'discount': line.discount,
        if (dop != null) 'display_original_price': dop,
        'note': line.note,
        'notes': line.note,
        'line_total': line.netTotal,
      });
    }

    final discType = (d['discount_type'] ?? 'fixed').toString();
    final discVal = Fmt.toDouble(d['discount']);
    final orderDiscBase = discType == 'percentage'
        ? (netAfterItemDiscBase * (discVal.clamp(0.0, 100.0) / 100.0))
        : (discVal * rate);
    final delFeePayment = (d['delivery_fee_payment'] ?? 'مع الطلب').toString();
    final delFeeBase = Fmt.toDouble(d['delivery_fee']) * rate;
    final feeIncluded = delFeePayment == 'مع الطلب' ? delFeeBase : 0.0;
    final totalBase = (netAfterItemDiscBase - orderDiscBase + feeIncluded).clamp(0.0, double.infinity);

    String? drvName;
    if (d['driver_id'] != null) {
      final did = Fmt.toInt(d['driver_id']);
      final match = _drivers.where((dr) => Fmt.toInt(dr['id']) == did).toList();
      if (match.isNotEmpty) drvName = (match.first['name'] ?? '').toString();
    }

    final phones = <String>[];
    if (cust != null) {
      final mainP = (cust['mainPhone'] ?? '').toString().trim();
      if (mainP.isNotEmpty) phones.add(mainP);
      if (cust['extraPhones'] is List) {
        for (final ep in (cust['extraPhones'] as List)) {
          final s = ep.toString().trim();
          if (s.isNotEmpty) phones.add(s);
        }
      }
    }
    final gov = (cust?['governorate'] ?? '').toString().trim();
    final addr = (cust?['address'] ?? '').toString().trim();
    final fullAddr = [gov, addr].where((s) => s.isNotEmpty).join(' - ');

    await _printOrderPdfConverted(
      title: 'مسودة طلب إنترنت',
      refNumber: 'مسودة-${d['id']?.toString().substring((d['id'].toString().length - 4).clamp(0, d['id'].toString().length)) ?? ''}',
      date: (d['date'] ?? Fmt.todayIso()).toString(),
      customerName: (cust?['name'] ?? 'عميل غير محدد').toString(),
      customerPhone: phones.join(' - '),
      customerAddress: fullAddr,
      paymentMethod: (d['payment_method'] ?? 'عند الاستلام').toString(),
      deliveryType: (cust?['deliveryType'] ?? '').toString(),
      deliveryFeePayment: delFeePayment,
      driverName: drvName,
      status: 'مسودة',
      rawItemsBase: rawItemsBase,
      grossSubtotalBase: grossBase,
      orderDiscountBase: orderDiscBase,
      deliveryFeeBase: delFeeBase,
      totalBase: totalBase,
      notes: (d['notes'] ?? '').toString(),
      driverNotes: (d['driver_notes'] ?? '').toString(),
      currencyId: currId,
      share: share,
      asImage: asImage,
    );
  }

  // ---- Smart Phone Helpers ----
  static String _toWesternDigits(String input) {
    const ar = '٠١٢٣٤٥٦٧٨٩';
    const fa = '۰۱۲۳۴۵۶۷۸۹';
    final buf = StringBuffer();
    for (final ch in input.runes) {
      final s = String.fromCharCode(ch);
      final ai = ar.indexOf(s);
      if (ai >= 0) {
        buf.write(ai);
        continue;
      }
      final fi = fa.indexOf(s);
      if (fi >= 0) {
        buf.write(fi);
        continue;
      }
      buf.write(s);
    }
    return buf.toString();
  }

  static String _normalizeYemeniPhone(String raw) {
    var d = _toWesternDigits(raw).replaceAll(RegExp(r'[^0-9]'), '');
    if (d.startsWith('00967') && d.length >= 14) {
      d = d.substring(5);
    } else if (d.startsWith('967') && d.length >= 12) {
      d = d.substring(3);
    }
    if (d.startsWith('0') && d.length == 10 && d[1] == '7') {
      d = d.substring(1);
    }
    if (d.length > 9) {
      d = d.substring(d.length - 9);
    }
    return d;
  }

  static Map<String, String> _smartParsePhoneAndText(String rawText) {
    final western = _toWesternDigits(rawText).trim();
    if (western.isEmpty) return {'phone': '', 'rest': ''};
    final re = RegExp(r'(?:(?:\+|00)?\s*967[\s\-().]*)?0?(7[01378]\d(?:[\s\-().]*\d){6})');
    final m = re.firstMatch(western);
    if (m == null) {
      final digits = western.replaceAll(RegExp(r'[^0-9]'), '');
      if (digits.length >= 9 && !RegExp(r'[\u0600-\u06FFa-zA-Z]{2,}').hasMatch(western)) {
        return {'phone': _normalizeYemeniPhone(digits), 'rest': ''};
      }
      return {'phone': '', 'rest': western};
    }
    final phone = _normalizeYemeniPhone(m.group(1) ?? m.group(0) ?? '');
    final rest = (western.substring(0, m.start) + ' ' + western.substring(m.end))
        .replaceAll(RegExp(r'[\s\-_,،|\/]+'), ' ')
        .trim();
    return {'phone': phone, 'rest': rest};
  }

  // ---- Product Helpers ----
  static bool _isTruthyFlag(dynamic v) {
    if (v == true || v == 1) return true;
    final s = (v ?? '').toString().trim().toLowerCase();
    return s == '1' || s == 'true';
  }

  double _productStock(Map<String, dynamic> p) => effectiveProductStock(p);

  static String _normAr(String s) => s
      .toLowerCase()
      .replaceAll(RegExp(r'[\u064B-\u065F\u0670]'), '')
      .replaceAll(RegExp(r'[إأآا]'), 'ا')
      .replaceAll('ة', 'ه')
      .replaceAll('ى', 'ي')
      .trim();

  List<Map<String, dynamic>> get _searchMatches {
    final q = _searchCtrl.text.trim();
    if (q.isEmpty) return const [];
    final normQ = _normAr(q);
    final rawQ = q.toLowerCase();
    return _products.where((p) {
      if (!_prefShowArchived && _isTruthyFlag(p['is_archived'])) return false;
      if (!_prefShowInventoried && _isTruthyFlag(p['inventory_verified'] ?? p['is_stock_checked'])) return false;
      final name = _normAr((p['name'] ?? '').toString());
      final barcode = (p['barcode'] ?? '').toString().toLowerCase();
      final code = (p['product_code'] ?? p['sku'] ?? '').toString().toLowerCase();
      return name.contains(normQ) || barcode.contains(rawQ) || code.contains(rawQ);
    }).take(25).toList();
  }

  Future<void> _addProduct(Map<String, dynamic> p) async {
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
            exchangeRate: _orderRate,
            currencyCode: _orderCurrCode,
          );
          if (picked == null) return;
          final sMode = (picked['sale_mode'] ?? 'size').toString();
          final int? vid = picked['variant_id'] != null ? Fmt.toInt(picked['variant_id']) : null;
          final vLabel = (picked['variant_label'] ?? '').toString();
          final idx = _items.indexWhere(
            (e) => e.productId == id && e.variantId == vid && (e.saleMode ?? '') == sMode,
          );
          setState(() {
            if (idx >= 0) {
              _items[idx].quantity += 1;
            } else {
              _items.add(
                _OrderLine(
                  productId: id,
                  name: (p['name'] ?? '').toString(),
                  unitPrice: Fmt.toDouble(picked['unit_price']),
                  cost: Fmt.toDouble(picked['cost']),
                  isInventoried: _isTruthyFlag(p['inventory_verified'] ?? p['is_stock_checked']),
                  isBarcodeVerified: _isTruthyFlag(p['barcode_verified']),
                  isArchived: _isTruthyFlag(p['is_archived']),
                  variantId: vid,
                  variantLabel: vLabel,
                  saleMode: sMode,
                ),
              );
            }
            _searchCtrl.clear();
          });
          _recalcMixedFromWallet();
          _scheduleAutoDraft();
          return;
        }
        if (effectiveMode == 'variants') {
          if (mounted) {
            QuickToast.show(context, 'لا توجد أشكال متاحة لهذا الصنف — يتطلب اختيار شكل محدد', isError: true);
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

    final idx = _items.indexWhere((e) => e.productId == id && e.variantId == null && e.saleMode == null);
    setState(() {
      if (idx >= 0) {
        _items[idx].quantity += 1;
      } else {
        _items.add(
          _OrderLine(
            productId: id,
            name: (p['name'] ?? '').toString(),
            unitPrice: Fmt.toDouble(p['sell_price'] ?? p['price']),
            cost: Fmt.toDouble(p['cost_price'] ?? p['cost']),
            isInventoried: _isTruthyFlag(p['inventory_verified'] ?? p['is_stock_checked']),
            isBarcodeVerified: _isTruthyFlag(p['barcode_verified']),
            isArchived: _isTruthyFlag(p['is_archived']),
          ),
        );
      }
      _searchCtrl.clear();
    });
    _recalcMixedFromWallet();
    _scheduleAutoDraft();
  }

  Future<void> _removeItemAt(int index) async {
    if (_prefConfirmRemove) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('حذف الصنف'),
          content: Text('هل تريد حذف "${_items[index].name}" من السلة؟'),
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
    setState(() => _items.removeAt(index));
    _recalcMixedFromWallet();
    _scheduleAutoDraft();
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
      final q = raw.toLowerCase();
      Map<String, dynamic>? matched;
      for (final p in _products) {
        final bCode = (p['barcode'] ?? '').toString().trim().toLowerCase();
        final pCode = (p['product_code'] ?? p['sku'] ?? '').toString().trim().toLowerCase();
        if (bCode == q || pCode == q) {
          matched = p;
          break;
        }
      }
      if (matched == null) {
        final remote = await ApiClient.instance.searchProductsRemote(raw, includeArchived: _prefShowArchived);
        if (remote.isNotEmpty) matched = remote.first;
      }
      if (!mounted) return;
      if (matched != null) {
        HapticFeedback.mediumImpact();
        _addProduct(matched);
        final pName = (matched['name'] ?? '').toString();
        if (_prefCamAutoClose) {
          _closeInlineCamera();
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('تمت إضافة: $pName'), backgroundColor: AppTheme.success),
          );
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
            // Targeting Frame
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
            // Top Status Bar
            Positioned(
              top: 6,
              right: 8,
              left: 8,
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: Colors.black.withOpacity(0.62),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            color: _inlineCamPaused ? Colors.amber : const Color(0xFF22C55E),
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 5),
                        Text(
                          _prefCamAutoClose ? 'قارئ الباركود • يغلق بعد الإضافة' : 'قارئ الباركود • مسح مستمر',
                          style: const TextStyle(color: Colors.white, fontSize: 10.5, fontWeight: FontWeight.w700),
                        ),
                      ],
                    ),
                  ),
                  const Spacer(),
                  InkWell(
                    onTap: _closeInlineCamera,
                    child: Container(
                      padding: const EdgeInsets.all(5),
                      decoration: BoxDecoration(
                        color: Colors.black.withOpacity(0.62),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(Icons.close, color: Colors.white, size: 16),
                    ),
                  ),
                ],
              ),
            ),
            // Live Scan Feedback Pill
            if (_inlineCamFeedback != null)
              Positioned(
                bottom: 44,
                right: 12,
                left: 12,
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                    decoration: BoxDecoration(
                      color: _inlineCamFeedbackIsErr
                          ? Colors.red.shade700.withOpacity(0.92)
                          : const Color(0xFF15803D).withOpacity(0.92),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      _inlineCamFeedback!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.w800),
                    ),
                  ),
                ),
              ),
            // Bottom Controls Bar
            Positioned(
              bottom: 6,
              right: 8,
              left: 8,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  _inlineCamBtn(
                    icon: _inlineCamPaused ? Icons.play_arrow_rounded : Icons.pause_rounded,
                    label: _inlineCamPaused ? 'استئناف' : 'إيقاف مؤقت',
                    onTap: _toggleInlineCamPause,
                  ),
                  const SizedBox(width: 6),
                  _inlineCamBtn(
                    icon: _inlineCamTorch ? Icons.flash_on_rounded : Icons.flash_off_rounded,
                    label: 'فلاش',
                    active: _inlineCamTorch,
                    onTap: _toggleInlineCamTorch,
                  ),
                  const SizedBox(width: 6),
                  _inlineCamBtn(
                    icon: Icons.cameraswitch_rounded,
                    label: 'تبديل',
                    onTap: _switchInlineCamFacing,
                  ),
                  const SizedBox(width: 6),
                  _inlineCamBtn(
                    icon: Icons.close_rounded,
                    label: 'إغلاق',
                    danger: true,
                    onTap: _closeInlineCamera,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _inlineCamBtn({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    bool active = false,
    bool danger = false,
  }) {
    final bg = danger
        ? Colors.red.shade700.withOpacity(0.85)
        : active
            ? const Color(0xFFE07414).withOpacity(0.9)
            : Colors.black.withOpacity(0.65);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(18),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: Colors.white.withOpacity(0.22)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: Colors.white, size: 15),
            const SizedBox(width: 4),
            Text(label, style: const TextStyle(color: Colors.white, fontSize: 10.5, fontWeight: FontWeight.w700)),
          ],
        ),
      ),
    );
  }

  // ---- Financial Totals (base currency) ----
  double get _grossSubtotalBase => _items.fold(0.0, (s, e) => s + e.grossTotal);
  double get _totalItemDiscountsBase => _items.fold(0.0, (s, e) => s + e.totalDiscount);
  double get _netAfterItemDiscountsBase => _items.fold(0.0, (s, e) => s + e.netTotal);
  double get _totalCostBase => _items.fold(0.0, (s, e) => s + (e.cost * e.quantity));
  double get _deliveryFeeBase => Fmt.toDouble(_deliveryFeeCtrl.text) * _orderRate;

  double get _orderDiscountBase {
    final raw = Fmt.toDouble(_discountCtrl.text);
    if (raw <= 0) return 0;
    if (_orderDiscountType == 'percentage') {
      return (_netAfterItemDiscountsBase * raw.clamp(0, 100) / 100.0).clamp(0.0, _netAfterItemDiscountsBase);
    }
    return (raw * _orderRate).clamp(0.0, _netAfterItemDiscountsBase);
  }

  double get _totalAllDiscountsBase => _totalItemDiscountsBase + _orderDiscountBase;
  double get _feeIncludedBase => _deliveryFeePayment == 'مع الطلب' ? _deliveryFeeBase : 0.0;
  double get _grandTotalBase => (_netAfterItemDiscountsBase - _orderDiscountBase + _feeIncludedBase).clamp(0.0, double.infinity);
  double get _netRevenueBase => (_netAfterItemDiscountsBase - _orderDiscountBase).clamp(0.0, double.infinity);
  double get _expectedProfitBase => _netRevenueBase - _totalCostBase;
  int get _profitMarginPct => _netRevenueBase > 0.01 ? ((_expectedProfitBase / _netRevenueBase) * 100).round() : 0;

  void _recalcMixedFromWallet() {
    if (_syncingMixed || _paymentMethod != 'مدفوع مسبقاً (مختلط)') return;
    _syncingMixed = true;
    final wal = Fmt.toDouble(_prepaidWalletCtrl.text) * _orderRate;
    final rem = (_grandTotalBase - wal).clamp(0.0, double.infinity) / _orderRate;
    _remainingCashCtrl.text = rem.toStringAsFixed(2);
    _syncingMixed = false;
  }

  void _recalcMixedFromCash() {
    if (_syncingMixed || _paymentMethod != 'مدفوع مسبقاً (مختلط)') return;
    _syncingMixed = true;
    final cash = Fmt.toDouble(_remainingCashCtrl.text) * _orderRate;
    final wal = (_grandTotalBase - cash).clamp(0.0, double.infinity) / _orderRate;
    _prepaidWalletCtrl.text = wal.toStringAsFixed(2);
    _syncingMixed = false;
  }

  // ---- Local Drafts ----
  void _scheduleAutoDraft() {
    if (!_prefAutoDraft || _items.isEmpty || _editingOrderId != null) return;
    _autoDraftTimer?.cancel();
    _autoDraftTimer = Timer(const Duration(seconds: 2), () => _saveDraft(silent: true));
  }

  Future<void> _saveDraft({bool silent = false}) async {
    if (_items.isEmpty) {
      if (!silent && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('السلة فارغة، لا يمكن حفظ مسودة')));
      }
      return;
    }
    final id = _currentDraftId ?? DateTime.now().millisecondsSinceEpoch.toString();
    final draft = <String, dynamic>{
      'id': id,
      'date': Fmt.todayIso(),
      'customer': _customer?.toJson(),
      'items': _items.map((e) => e.toJson()).toList(),
      'discount': _discountCtrl.text,
      'discount_type': _orderDiscountType,
      'promo_display_enabled': _promoDisplayEnabled,
      'delivery_fee': _deliveryFeeCtrl.text,
      'delivery_fee_payment': _deliveryFeePayment,
      'payment_method': _paymentMethod,
      'wallet_id': _walletId,
      'driver_id': _driverId,
      'currency_id': _currencyId,
      'notes': _notesCtrl.text,
      'driver_notes': '',
      'order_images': List<String>.from(_orderImages),
      'total': _grandTotalBase,
    };

    final updated = List<Map<String, dynamic>>.from(_drafts);
    final idx = updated.indexWhere((d) => d['id'].toString() == id);
    if (idx >= 0) {
      updated[idx] = draft;
    } else {
      updated.insert(0, draft);
    }

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kDraftsKey, jsonEncode(updated));
    if (!mounted) return;
    setState(() {
      _currentDraftId = id;
      _drafts = updated;
    });
    if (!silent) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('تم حفظ المسودة محلياً بنجاح'),
          backgroundColor: AppTheme.success,
          duration: const Duration(seconds: 6),
          action: SnackBarAction(
            label: 'طباعة المسودة',
            textColor: Colors.white,
            onPressed: () => _printDraft(draft),
          ),
        ),
      );
    }
  }

  Future<void> _deleteDraftById(String id) async {
    final updated = _drafts.where((d) => d['id'].toString() != id).toList();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kDraftsKey, jsonEncode(updated));
    if (!mounted) return;
    setState(() {
      _drafts = updated;
      if (_currentDraftId == id) _currentDraftId = null;
    });
  }

  void _restoreDraft(Map<String, dynamic> d) {
    _resetForm(showToast: false);
    setState(() {
      _currentDraftId = d['id']?.toString();
      if (d['customer'] is Map) {
        _customer = _SelectedCustomer.fromJson(Map<String, dynamic>.from(d['customer']));
      }
      if (d['items'] is List) {
        for (final it in (d['items'] as List)) {
          if (it is Map) _items.add(_OrderLine.fromJson(Map<String, dynamic>.from(it)));
        }
      }
      _discountCtrl.text = Fmt.toDouble(d['discount']) > 0 ? (d['discount'] ?? '').toString() : '';
      _orderDiscountType = (d['discount_type'] ?? 'fixed').toString();
      if (d.containsKey('promo_display_enabled')) {
        _promoDisplayEnabled = d['promo_display_enabled'] == true || d['promo_display_enabled'] == 1;
      }
      _deliveryFeeCtrl.text = Fmt.toDouble(d['delivery_fee']) > 0 ? (d['delivery_fee'] ?? '').toString() : '';
      _deliveryFeePayment = (d['delivery_fee_payment'] ?? 'مع الطلب').toString();
      _paymentMethod = (d['payment_method'] ?? 'عند الاستلام').toString();
      _walletId = d['wallet_id'] != null ? Fmt.toInt(d['wallet_id']) : _walletId;
      _driverId = d['driver_id'] != null ? Fmt.toInt(d['driver_id']) : null;
      _currencyId = d['currency_id'] != null ? Fmt.toInt(d['currency_id']) : _currencyId;
      final dNote = (d['notes'] ?? '').toString().trim();
      final dDrv = (d['driver_notes'] ?? '').toString().trim();
      _notesCtrl.text = (dNote.isNotEmpty && dDrv.isNotEmpty) ? '$dNote\n$dDrv' : (dNote.isNotEmpty ? dNote : dDrv);
      _orderImages
        ..clear()
        ..addAll(_parseOrderImagesList(d['order_images']));
    });
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('تم استرجاع المسودة'), backgroundColor: AppTheme.primary),
    );
  }

  // ---- Customer Modal (Interactive Card -> Modal like add_order_ph.html) ----
  Future<void> _openCustomerModal() async {
    final phoneCtrl = TextEditingController(text: _customer?.mainPhone ?? '');
    final nameCtrl = TextEditingController(text: _customer?.name == 'عميل عام' ? '' : (_customer?.name ?? ''));
    final addressCtrl = TextEditingController(text: _customer?.address ?? '');
    final customGovCtrl = TextEditingController();
    final extraCtrls = <TextEditingController>[
      ...(_customer?.extraPhones ?? []).map((p) => TextEditingController(text: p)),
    ];

    String gov = _customer?.governorate ?? 'صنعاء';
    String delType = _customer?.deliveryType ?? (gov == 'صنعاء' ? 'داخل صنعاء' : 'محافظات أخرى');
    int? foundCustId = _customer?.id;
    bool addingCustomGov = false;
    bool searching = false;
    String statusMsg = '';
    Color statusColor = Colors.grey;
    String lastSearched = '';

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final allGovs = [..._baseGovernorates, ..._customGovernorates];
          if (!allGovs.contains(gov)) allGovs.add(gov);

          Future<void> doLookup(String phone) async {
            if (phone.length != 9 || phone == lastSearched) return;
            lastSearched = phone;
            setSheetState(() {
              searching = true;
              statusMsg = 'جاري البحث عن العميل...';
              statusColor = AppTheme.primary;
            });
            try {
              final api = ApiClient.instance;
              Map<String, dynamic>? matched;
              try {
                final r = await api.get('/online-customers/by-phone', query: {'phone': phone});
                if (r is Map && r['customer'] is Map) matched = Map<String, dynamic>.from(r['customer']);
              } catch (_) {}
              if (matched == null) {
                try {
                  final r2 = await api.get('/customers', query: {'search': phone, 'limit': 3});
                  final list = ApiClient.extractList(r2);
                  if (list.isNotEmpty) matched = list.first;
                } catch (_) {}
              }
              if (matched == null) {
                final localHit = OfflineOrderQueue.instance.findLocalCustomerByPhone(phone);
                if (localHit != null) {
                  matched = {
                    'id': localHit['id'],
                    'name': localHit['name'],
                    'address': localHit['address'],
                    'governorate': localHit['governorate'],
                    'delivery_type': localHit['deliveryType'],
                  };
                }
              } else {
                unawaited(OfflineOrderQueue.instance.saveLocalCustomer({
                  'id': matched['id'],
                  'mainPhone': phone,
                  'name': (matched['name'] ?? '').toString().trim(),
                  'address': (matched['address'] ?? matched['default_address'] ?? '').toString().trim(),
                  'governorate': (matched['governorate'] ?? 'صنعاء').toString().trim(),
                  'deliveryType': (matched['delivery_type'] ?? 'داخل صنعاء').toString().trim(),
                }));
              }
              if (!ctx.mounted) return;
              if (matched != null) {
                final mName = (matched['name'] ?? '').toString().trim();
                final mAddr = (matched['address'] ?? matched['default_address'] ?? '').toString().trim();
                final mGov = (matched['governorate'] ?? '').toString().trim();
                final mDel = (matched['delivery_type'] ?? '').toString().trim();
                setSheetState(() {
                  foundCustId = Fmt.toInt(matched!['id']) > 0 ? Fmt.toInt(matched['id']) : null;
                  if (mName.isNotEmpty) nameCtrl.text = mName;
                  if (mAddr.isNotEmpty) addressCtrl.text = mAddr;
                  if (mGov.isNotEmpty) gov = mGov;
                  if (mDel.isNotEmpty) delType = mDel;
                  searching = false;
                  statusMsg = 'تم العثور على العميل: ${mName.isNotEmpty ? mName : phone}';
                  statusColor = AppTheme.success;
                });
              } else {
                setSheetState(() {
                  foundCustId = null;
                  searching = false;
                  statusMsg = 'عميل جديد - سيتم حفظه تلقائياً عند التأكيد';
                  statusColor = Colors.orange.shade800;
                });
              }
            } catch (_) {
              if (!ctx.mounted) return;
              setSheetState(() {
                searching = false;
                statusMsg = 'تعذر البحث - يمكنك المتابعة بالإدخال اليدوي';
                statusColor = AppTheme.danger;
              });
            }
          }

          void onPhoneInput(String raw) {
            final parsed = _smartParsePhoneAndText(raw);
            final cleaned = parsed['phone']!.isNotEmpty ? parsed['phone']! : _normalizeYemeniPhone(raw);
            final rest = parsed['rest']!;
            if (rest.length >= 3 && RegExp(r'[\u0600-\u06FFa-zA-Z]').hasMatch(rest)) {
              if (addressCtrl.text.trim().isEmpty) addressCtrl.text = rest;
            }
            if (cleaned != phoneCtrl.text) {
              phoneCtrl.value = TextEditingValue(
                text: cleaned,
                selection: TextSelection.collapsed(offset: cleaned.length),
              );
            }
            if (cleaned.length == 9) {
              doLookup(cleaned);
            } else {
              setSheetState(() {
                statusMsg = cleaned.isEmpty ? '' : '${cleaned.length} من 9 أرقام...';
                statusColor = Colors.grey;
              });
            }
          }

          return Padding(
            padding: EdgeInsets.fromLTRB(16, 16, 16, MediaQuery.of(ctx).viewInsets.bottom + 20),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.person_pin, color: AppTheme.primary),
                      const SizedBox(width: 8),
                      const Text('بيانات العميل والتوصيل', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 16)),
                      const Spacer(),
                      IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(ctx)),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: phoneCtrl,
                    keyboardType: TextInputType.phone,
                    onChanged: onPhoneInput,
                    decoration: InputDecoration(
                      labelText: 'رقم الهاتف (9 أرقام - يدعم اللصق الذكي) *',
                      prefixIcon: const Icon(Icons.phone_outlined),
                      suffixIcon: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (searching)
                            const Padding(
                              padding: EdgeInsets.all(10),
                              child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                            ),
                          IconButton(
                            tooltip: 'لصق',
                            icon: const Icon(Icons.content_paste),
                            onPressed: () async {
                              final data = await Clipboard.getData('text/plain');
                              if (data?.text != null && data!.text!.isNotEmpty) onPhoneInput(data.text!);
                            },
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (statusMsg.isNotEmpty)
                    Container(
                      width: double.infinity,
                      margin: const EdgeInsets.only(top: 6),
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: statusColor.withOpacity(0.1),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(statusMsg, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: statusColor)),
                    ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: nameCtrl,
                    decoration: const InputDecoration(
                      labelText: 'اسم العميل (اختياري)',
                      prefixIcon: Icon(Icons.badge_outlined),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          value: addingCustomGov ? '__add_new__' : (allGovs.contains(gov) ? gov : allGovs.first),
                          decoration: const InputDecoration(labelText: 'المحافظة'),
                          items: [
                            ...allGovs.toSet().map((g) => DropdownMenuItem(value: g, child: Text(g))),
                            const DropdownMenuItem(value: '__add_new__', child: Text('+ إضافة محافظة جديدة')),
                          ],
                          onChanged: (v) {
                            if (v == null) return;
                            setSheetState(() {
                              if (v == '__add_new__') {
                                addingCustomGov = true;
                              } else {
                                addingCustomGov = false;
                                gov = v;
                                if (v == 'صنعاء') {
                                  delType = 'داخل صنعاء';
                                  if (_baseGovernorates.contains(addressCtrl.text.trim())) {
                                    addressCtrl.clear();
                                  }
                                } else {
                                  delType = 'محافظات أخرى';
                                  if (addressCtrl.text.trim().isEmpty || _baseGovernorates.contains(addressCtrl.text.trim())) {
                                    addressCtrl.text = v;
                                  }
                                }
                              }
                            });
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          value: const ['داخل صنعاء', 'محافظات أخرى', 'استلام من المحل'].contains(delType) ? delType : 'داخل صنعاء',
                          decoration: const InputDecoration(labelText: 'نوع التوصيل'),
                          items: const [
                            DropdownMenuItem(value: 'داخل صنعاء', child: Text('داخل صنعاء')),
                            DropdownMenuItem(value: 'محافظات أخرى', child: Text('محافظات أخرى')),
                            DropdownMenuItem(value: 'استلام من المحل', child: Text('استلام من المحل')),
                          ],
                          onChanged: (v) {
                            if (v != null) setSheetState(() => delType = v);
                          },
                        ),
                      ),
                    ],
                  ),
                  if (addingCustomGov) ...[
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: customGovCtrl,
                            decoration: const InputDecoration(labelText: 'اكتب اسم المحافظة الجديدة'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        ElevatedButton(
                          onPressed: () async {
                            final g = customGovCtrl.text.trim();
                            if (g.isEmpty) return;
                            if (!_baseGovernorates.contains(g) && !_customGovernorates.contains(g)) {
                              final prefs = await SharedPreferences.getInstance();
                              final next = [..._customGovernorates, g];
                              await prefs.setStringList(_kCustomGovsKey, next);
                              if (mounted) setState(() => _customGovernorates = next);
                            }
                            setSheetState(() {
                              gov = g;
                              delType = g == 'صنعاء' ? 'داخل صنعاء' : 'محافظات أخرى';
                              if (addressCtrl.text.trim().isEmpty && g != 'صنعاء') addressCtrl.text = g;
                              addingCustomGov = false;
                              customGovCtrl.clear();
                            });
                          },
                          child: const Text('حفظ'),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 10),
                  TextField(
                    controller: addressCtrl,
                    decoration: const InputDecoration(
                      labelText: 'العنوان التفصيلي *',
                      prefixIcon: Icon(Icons.location_on_outlined),
                    ),
                  ),
                  const SizedBox(height: 10),
                  // Extra Phones
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('أرقام إضافية (اختياري)', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                      TextButton.icon(
                        icon: const Icon(Icons.add, size: 17),
                        label: const Text('إضافة رقم'),
                        onPressed: () => setSheetState(() => extraCtrls.add(TextEditingController())),
                      ),
                    ],
                  ),
                  ...extraCtrls.asMap().entries.map((entry) => Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: entry.value,
                                keyboardType: TextInputType.phone,
                                decoration: InputDecoration(
                                  hintText: 'رقم إضافي (9 أرقام)',
                                  isDense: true,
                                  prefixIcon: const Icon(Icons.phone_android, size: 18),
                                ),
                              ),
                            ),
                            IconButton(
                              icon: const Icon(Icons.close, color: AppTheme.danger, size: 20),
                              onPressed: () => setSheetState(() => extraCtrls.removeAt(entry.key)),
                            ),
                          ],
                        ),
                      )),
                  const SizedBox(height: 14),
                  SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: ElevatedButton.icon(
                      icon: const Icon(Icons.check_circle_outline),
                      label: const Text('تأكيد وحفظ بيانات العميل', style: TextStyle(fontWeight: FontWeight.w800)),
                      onPressed: () {
                        final cleanPhone = _normalizeYemeniPhone(phoneCtrl.text);
                        if (cleanPhone.length != 9) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('رقم الهاتف يجب أن يكون 9 أرقام'), backgroundColor: AppTheme.danger),
                          );
                          return;
                        }
                        var addr = addressCtrl.text.trim();
                        if (addr.isEmpty && gov != 'صنعاء') addr = gov;
                        if (addr.isEmpty) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('أدخل العنوان التفصيلي'), backgroundColor: AppTheme.danger),
                          );
                          return;
                        }
                        final extras = extraCtrls
                            .map((c) => _normalizeYemeniPhone(c.text))
                            .where((p) => p.length == 9 && p != cleanPhone)
                            .toSet()
                            .toList();
                        final custName = nameCtrl.text.trim().isNotEmpty ? nameCtrl.text.trim() : 'عميل عام';
                        setState(() {
                          _customer = _SelectedCustomer(
                            id: foundCustId,
                            mainPhone: cleanPhone,
                            name: custName,
                            governorate: gov,
                            address: addr,
                            deliveryType: delType,
                            extraPhones: extras,
                          );
                          // Auto-sync payment method for other governorates like add_order_ph.html
                          if (gov != 'صنعاء' && _paymentMethod == 'عند الاستلام') {
                            _paymentMethod = 'مدفوع مسبقاً (محفظة)';
                          } else if (gov == 'صنعاء' && _editingOrderId == null) {
                            _paymentMethod = 'عند الاستلام';
                          }
                        });
                        Navigator.pop(ctx);
                        // Silently upsert customer in DB
                        ApiClient.instance.post('/online-customers/upsert', {
                          'name': custName,
                          'phone': cleanPhone,
                          'phones': [cleanPhone, ...extras],
                          'address': addr,
                          'governorate': gov,
                          'delivery_type': delType,
                        }).then((res) {
                          if (res is Map && res['customer'] is Map && mounted && _customer != null) {
                            _customer!.id = Fmt.toInt(res['customer']['id']);
                          }
                        }).catchError((_) {});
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

  // ---- Quick Add New Product Modal (like add_order_ph.html) ----
  Future<void> _openQuickAddProductModal() async {
    final nameCtrl = TextEditingController();
    final priceCtrl = TextEditingController();
    final costCtrl = TextEditingController();
    final barcodeCtrl = TextEditingController();
    int? catId;
    String? pickedImageDataUri;
    bool saving = false;

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) => Padding(
          padding: EdgeInsets.fromLTRB(16, 16, 16, MediaQuery.of(ctx).viewInsets.bottom + 20),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.add_box_outlined, color: AppTheme.success),
                    const SizedBox(width: 8),
                    const Text('إضافة منتج جديد للنظام والسلة', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 16)),
                    const Spacer(),
                    IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(ctx)),
                  ],
                ),
                const SizedBox(height: 10),
                TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: 'اسم المنتج *')),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: priceCtrl,
                        textDirection: TextDirection.ltr,
                        textAlign: TextAlign.right,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: const InputDecoration(labelText: 'سعر البيع *'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: costCtrl,
                        textDirection: TextDirection.ltr,
                        textAlign: TextAlign.right,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: const InputDecoration(labelText: 'سعر التكلفة'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                TextField(controller: barcodeCtrl, decoration: const InputDecoration(labelText: 'الباركود (اختياري - يولد تلقائياً)')),
                if (_categories.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  DropdownButtonFormField<int?>(
                    value: catId,
                    decoration: const InputDecoration(labelText: 'التصنيف'),
                    items: [
                      const DropdownMenuItem<int?>(value: null, child: Text('بدون تصنيف')),
                      ..._categories.map((c) => DropdownMenuItem<int?>(
                            value: Fmt.toInt(c['id']),
                            child: Text((c['name'] ?? '').toString(), overflow: TextOverflow.ellipsis),
                          )),
                    ],
                    onChanged: (v) => setSheetState(() => catId = v),
                  ),
                ],
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppTheme.primary.withOpacity(0.05),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: AppTheme.primary.withOpacity(0.2)),
                  ),
                  child: Row(
                    children: [
                      _buildProductImageWidget(pickedImageDataUri, size: 54),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('صورة المنتج (اختياري)', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                            const SizedBox(height: 6),
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: [
                                OutlinedButton.icon(
                                  style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6), visualDensity: VisualDensity.compact),
                                  icon: const Icon(Icons.camera_alt_outlined, size: 16),
                                  label: const Text('كاميرا', style: TextStyle(fontSize: 12)),
                                  onPressed: saving
                                      ? null
                                      : () async {
                                          final uri = await _pickProductImageDataUri(ImageSource.camera);
                                          if (uri != null) setSheetState(() => pickedImageDataUri = uri);
                                        },
                                ),
                                OutlinedButton.icon(
                                  style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6), visualDensity: VisualDensity.compact),
                                  icon: const Icon(Icons.photo_library_outlined, size: 16),
                                  label: const Text('المعرض', style: TextStyle(fontSize: 12)),
                                  onPressed: saving
                                      ? null
                                      : () async {
                                          final uri = await _pickProductImageDataUri(ImageSource.gallery);
                                          if (uri != null) setSheetState(() => pickedImageDataUri = uri);
                                        },
                                ),
                                if (pickedImageDataUri != null)
                                  IconButton(
                                    tooltip: 'إزالة الصورة',
                                    icon: const Icon(Icons.delete_outline, color: AppTheme.danger, size: 20),
                                    onPressed: saving ? null : () => setSheetState(() => pickedImageDataUri = null),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                SizedBox(
                  width: double.infinity,
                  height: 46,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(backgroundColor: AppTheme.success),
                    icon: saving
                        ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                        : const Icon(Icons.save),
                    label: Text(saving ? 'جاري الحفظ...' : 'حفظ وإضافة للسلة'),
                    onPressed: saving
                        ? null
                        : () async {
                            final nm = nameCtrl.text.trim();
                            final pr = Fmt.toDouble(priceCtrl.text, -1);
                            if (nm.isEmpty || pr < 0) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(content: Text('أدخل اسم المنتج وسعر البيع'), backgroundColor: AppTheme.danger),
                              );
                              return;
                            }
                            setSheetState(() => saving = true);
                            try {
                              final bc = barcodeCtrl.text.trim().isNotEmpty
                                  ? barcodeCtrl.text.trim()
                                  : DateTime.now().millisecondsSinceEpoch.toString().substring(1);
                              final cost = Fmt.toDouble(costCtrl.text);
                              final opId = 'quick_prod_${DateTime.now().millisecondsSinceEpoch}';
                              final res = await ApiClient.instance.post(
                                '/products',
                                {
                                  'name': nm,
                                  'price': pr,
                                  'cost': cost,
                                  'barcode': bc,
                                  if (catId != null) 'category_id': catId,
                                  if (pickedImageDataUri != null) 'image_url': pickedImageDataUri,
                                  if (pickedImageDataUri != null) 'image': pickedImageDataUri,
                                },
                                operationId: opId,
                                bypassCircuit: true,
                              );
                              dynamic rawId;
                              if (res is Map) {
                                rawId = res['id'] ??
                                    (res['product'] is Map ? res['product']['id'] : null) ??
                                    (res['data'] is Map ? res['data']['id'] : null);
                              }
                              final newId = Fmt.toInt(rawId ?? 0);
                              final newProd = <String, dynamic>{
                                'id': newId,
                                'name': nm,
                                'price': pr,
                                'sale_price': pr,
                                'sell_price': pr,
                                'cost': cost,
                                'cost_price': cost,
                                'barcode': bc,
                                'stock_quantity': 0,
                                'quantity': 0,
                                if (catId != null) 'category_id': catId,
                                if (pickedImageDataUri != null) 'image_url': pickedImageDataUri,
                                if (pickedImageDataUri != null) 'image': pickedImageDataUri,
                              };
                              unawaited(LocalDataStore.instance.mergeSyncDelta(
                                productsDelta: [newProd],
                                customersDelta: const [],
                                categoriesDelta: const [],
                              ));
                              if (!mounted) return;
                              setState(() => _products = [newProd, ..._products]);
                              if (ctx.mounted) Navigator.pop(ctx);
                              if (newId > 0) {
                                unawaited(_addProduct(newProd));
                              }
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text('تم إضافة "$nm" وإدراجه في السلة'), backgroundColor: AppTheme.success),
                              );
                            } catch (e) {
                              if (ctx.mounted) setSheetState(() => saving = false);
                              if (mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(content: Text('فشل الإضافة: $e'), backgroundColor: AppTheme.danger),
                                );
                              }
                            }
                          },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ---- Cart Item Editor Modal (Price, Per-Item Fixed Discount, Per-Item Note, Qty) ----
  Future<void> _openEditCartItemSheet(int index) async {
    final item = _items[index];
    final priceCtrl = TextEditingController(text: Fmt.qty(item.unitPrice / _orderRate));
    final discCtrl = TextEditingController(text: item.discount > 0 ? Fmt.qty(item.discount / _orderRate) : '');
    final qtyCtrl = TextEditingController(text: Fmt.qty(item.quantity));
    final noteCtrl = TextEditingController(text: item.note);

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final q = Fmt.toDouble(qtyCtrl.text, item.quantity).clamp(0.1, 99999.0);
          final prDisp = Fmt.toDouble(priceCtrl.text, item.unitPrice / _orderRate).clamp(0.0, 999999999.0);
          final dsDisp = Fmt.toDouble(discCtrl.text, 0).clamp(0.0, prDisp);
          final lineNetDisp = ((prDisp - dsDisp) * q).clamp(0.0, double.infinity);

          return Padding(
            padding: EdgeInsets.fromLTRB(16, 16, 16, MediaQuery.of(ctx).viewInsets.bottom + 20),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(child: Text(item.name, style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 16))),
                      IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(ctx)),
                    ],
                  ),
                  if (item.cost > 0)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text('التكلفة: ${Fmt.money(item.cost)}', style: const TextStyle(fontSize: 12, color: Colors.grey)),
                    ),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: qtyCtrl,
                          textDirection: TextDirection.ltr,
                          textAlign: TextAlign.right,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          decoration: const InputDecoration(labelText: 'الكمية', prefixIcon: Icon(Icons.numbers)),
                          onChanged: (_) => setSheetState(() {}),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          controller: priceCtrl,
                          textDirection: TextDirection.ltr,
                          textAlign: TextAlign.right,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          decoration: InputDecoration(labelText: 'سعر الوحدة ($_orderCurrCode)', prefixIcon: const Icon(Icons.sell_outlined)),
                          onChanged: (_) => setSheetState(() {}),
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
                    decoration: InputDecoration(
                      labelText: 'خصم ثابت على القطعة ($_orderCurrCode)',
                      hintText: 'مثال: 500',
                      prefixIcon: const Icon(Icons.discount_outlined, color: AppTheme.danger),
                    ),
                    onChanged: (_) => setSheetState(() {}),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: noteCtrl,
                    maxLines: 2,
                    decoration: const InputDecoration(
                      labelText: 'ملاحظة على الصنف (تظهر في الفاتورة)',
                      hintText: 'مثال: اللون أبيض، مقاس كبير، تغليف هدية...',
                      prefixIcon: Icon(Icons.sticky_note_2_outlined, color: Colors.amber),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppTheme.primary.withOpacity(0.07),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('خصم الصنف الكلي: ${Fmt.money(dsDisp * q, symbol: '')} $_orderCurrCode',
                                style: const TextStyle(fontSize: 12, color: AppTheme.danger, fontWeight: FontWeight.w700)),
                            const Text('صافي إجمالي الصنف:', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                          ],
                        ),
                        Text('${Fmt.money(lineNetDisp, symbol: '')} $_orderCurrCode',
                            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w900, color: AppTheme.primary)),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(foregroundColor: AppTheme.danger),
                          icon: const Icon(Icons.close),
                          label: const Text('حذف'),
                          onPressed: () {
                            Navigator.pop(ctx);
                            _removeItemAt(index);
                          },
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        flex: 2,
                        child: ElevatedButton.icon(
                          icon: const Icon(Icons.check),
                          label: const Text('حفظ التعديلات'),
                          onPressed: () {
                            setState(() {
                              item.quantity = q;
                              item.unitPrice = prDisp * _orderRate;
                              item.discount = dsDisp * _orderRate;
                              item.note = noteCtrl.text.trim();
                            });
                            _recalcMixedFromWallet();
                            _scheduleAutoDraft();
                            Navigator.pop(ctx);
                          },
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  // ---- Drafts Modal ----
  Future<void> _openDraftsModal() async {
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) => DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.65,
          maxChildSize: 0.9,
          builder: (_, scrollCtrl) => Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
            child: Column(
              children: [
                Row(
                  children: [
                    const Icon(Icons.folder_open, color: AppTheme.primary),
                    const SizedBox(width: 8),
                    Text('المسودات المحفوظة (${_drafts.length})', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 16)),
                    const Spacer(),
                    IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(ctx)),
                  ],
                ),
                const Divider(),
                Expanded(
                  child: _drafts.isEmpty
                      ? const Center(child: Text('لا توجد مسودات محفوظة محلياً', style: TextStyle(color: Colors.grey)))
                      : ListView.separated(
                          controller: scrollCtrl,
                          itemCount: _drafts.length,
                          separatorBuilder: (_, __) => const SizedBox(height: 8),
                          itemBuilder: (_, i) {
                            final d = _drafts[i];
                            final cust = d['customer'] is Map ? d['customer'] as Map : null;
                            final custName = cust != null ? (cust['name'] ?? cust['mainPhone'] ?? 'عميل').toString() : 'عميل غير محدد';
                            final itemCount = (d['items'] is List) ? (d['items'] as List).length : 0;
                            final tot = Fmt.toDouble(d['total']);
                            final dCurrId = d['currency_id'] != null ? Fmt.toInt(d['currency_id']) : null;
                            final dCurr = _currencyInfoById(dCurrId);
                            final dRate = dCurr['rate'] as double;
                            final dCode = dCurr['code'] as String;
                            return Card(
                              child: ListTile(
                                title: Text(custName, style: const TextStyle(fontWeight: FontWeight.w800)),
                                subtitle: Text('${d['date'] ?? ''} | الأصناف: $itemCount | الإجمالي: ${Fmt.money(tot / dRate, currency: dCode)}'),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    IconButton(
                                      tooltip: 'طباعة المسودة',
                                      icon: const Icon(Icons.print, color: AppTheme.primary),
                                      onPressed: () => _printDraft(d),
                                    ),
                                    IconButton(
                                      tooltip: 'حفظ كصورة',
                                      icon: const Icon(Icons.image_outlined, color: AppTheme.success),
                                      onPressed: () => _printDraft(d, asImage: true),
                                    ),
                                    ElevatedButton(
                                      style: ElevatedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 10)),
                                      onPressed: () {
                                        Navigator.pop(ctx);
                                        _restoreDraft(d);
                                      },
                                      child: const Text('استرجاع', style: TextStyle(fontSize: 12)),
                                    ),
                                    IconButton(
                                      icon: const Icon(Icons.delete_outline, color: AppTheme.danger),
                                      onPressed: () async {
                                        await _deleteDraftById(d['id'].toString());
                                        setSheetState(() {});
                                      },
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
        ),
      ),
    );
  }

  // ---- Recent Orders Modal (Print / Edit / Assign Driver like add_order_ph.html) ----
  Future<void> _loadStoreOrderForApproval(int storeOrderId) async {
    try {
      final res = await ApiClient.instance.get('/api/store-orders/$storeOrderId');
      if (res is! Map) return;
      final ord = res['order'] is Map ? Map<String, dynamic>.from(res['order']) : <String, dynamic>{};
      final sett = res['settings'] is Map ? Map<String, dynamic>.from(res['settings']) : <String, dynamic>{};
      final rawItems = (ord['items'] is List)
          ? (ord['items'] as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
          : <Map<String, dynamic>>[];

      final mainPhone = _normalizeYemeniPhone((ord['phone'] ?? ord['whatsapp'] ?? '').toString());
      final waPhone = _normalizeYemeniPhone((ord['whatsapp'] ?? '').toString());
      final extraPhones = <String>[];
      if (waPhone.isNotEmpty && waPhone != mainPhone) extraPhones.add(waPhone);

      final region = (ord['region'] ?? ord['governorate'] ?? 'صنعاء').toString().trim();
      final gov = region.isEmpty ? 'صنعاء' : region;
      final addr = (ord['address'] ?? '').toString().trim();
      final matchedCust = ord['matched_customer'] is Map ? Map<String, dynamic>.from(ord['matched_customer']) : null;
      final storeRef = (ord['store_order_id'] ?? storeOrderId).toString();
      final defDrv = sett['default_driver_id'] != null ? Fmt.toInt(sett['default_driver_id']) : null;

      final loadedLines = <_OrderLine>[];
      final unmatched = <Map<String, dynamic>>[];
      final links = <Map<String, dynamic>>[];

      for (final it in rawItems) {
        final matched = it['matched'] == true || Fmt.toInt(it['local_product_id']) > 0;
        final qty = Fmt.toDouble(it['quantity'], 1);
        final unitPrice = Fmt.toDouble(it['unit_price'] ?? it['store_price'] ?? it['local_price']);
        if (matched && Fmt.toInt(it['local_product_id']) > 0) {
          final pid = Fmt.toInt(it['local_product_id']);
          loadedLines.add(
            _OrderLine(
              productId: pid,
              name: (it['local_product_name'] ?? it['store_name'] ?? 'صنف').toString(),
              unitPrice: unitPrice,
              cost: Fmt.toDouble(it['local_cost']),
              quantity: qty,
              variantId: it['variant_id'] != null ? Fmt.toInt(it['variant_id']) : null,
              variantLabel: (it['variant_label'] ?? it['variant_name'])?.toString(),
              saleMode: it['sale_mode']?.toString(),
            ),
          );
          if (it['store_product_id'] != null) {
            links.add({
              'store_product_id': it['store_product_id'],
              'local_product_id': pid,
              if (it['variant_id'] != null) 'local_variant_id': Fmt.toInt(it['variant_id']),
            });
          }
        } else {
          unmatched.add(it);
        }
      }

      final pmRaw = (ord['payment_method'] ?? '').toString().toLowerCase();
      final resolvedPm = (pmRaw.contains('transfer') || pmRaw.contains('wallet') || pmRaw.contains('حوال') || pmRaw.contains('محفظ'))
          ? 'مدفوع مسبقاً (محفظة)'
          : 'عند الاستلام';

      if (!mounted) return;
      setState(() {
        _editingOrderId = null;
        _editingOrderStatus = null;
        _editingOfflineLocalId = null;
        _activeStoreOrderId = storeOrderId;
        _activeStoreOrderRef = storeRef;
        _storePaymentProofUrl = (ord['payment_proof_url'] ?? '').toString().trim();
        _unmatchedStoreItems = unmatched;
        _storeProductLinks = links;
        _customer = _SelectedCustomer(
          id: matchedCust != null ? Fmt.toInt(matchedCust['id']) : null,
          mainPhone: mainPhone,
          name: (ord['customer_name'] ?? 'عميل متجر').toString(),
          governorate: gov,
          address: addr,
          deliveryType: gov == 'صنعاء' ? 'داخل صنعاء' : 'محافظات',
          extraPhones: extraPhones,
        );
        _items
          ..clear()
          ..addAll(loadedLines);
        _orderDiscountType = 'fixed';
        final infDisc = Fmt.toDouble(ord['inferred_discount']);
        _discountCtrl.text = infDisc > 0 ? infDisc.toStringAsFixed(0) : '';
        _notesCtrl.text = '[طلب متجر #$storeRef]';
        _paymentMethod = resolvedPm;
        if (defDrv != null && defDrv > 0 && _drivers.any((d) => Fmt.toInt(d['id']) == defDrv)) {
          _driverId = defDrv;
        }
      });
      _recalcMixedFromWallet();
      QuickToast.show(
        context,
        unmatched.isEmpty
            ? 'تم تحميل طلب المتجر #$storeRef للتعديل ✓'
            : 'تم تحميل طلب المتجر #$storeRef (${unmatched.length} أصناف تحتاج ربط)',
      );
    } catch (e) {
      if (mounted) QuickToast.show(context, 'تعذر تحميل طلب المتجر: $e', isError: true);
    }
  }

  Future<void> _linkUnmatchedStoreItem(int idx, Map<String, dynamic> storeItem, Map<String, dynamic> localProd) async {
    final storeOrderId = _activeStoreOrderId;
    if (storeOrderId == null) return;
    final localPid = Fmt.toInt(localProd['id']);
    final qty = Fmt.toDouble(storeItem['quantity'], 1);
    final storePrice = Fmt.toDouble(storeItem['unit_price'] ?? storeItem['store_price'] ?? localProd['sale_price'] ?? localProd['price']);
    try {
      await ApiClient.instance.post('/api/store-orders/$storeOrderId/link-product', {
        'store_product_id': storeItem['store_product_id'],
        'local_product_id': localPid,
        'save_to_store': true,
      });
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _items.add(
        _OrderLine(
          productId: localPid,
          name: (localProd['name'] ?? storeItem['store_name'] ?? 'صنف').toString(),
          unitPrice: storePrice,
          cost: Fmt.toDouble(localProd['cost_price'] ?? localProd['cost']),
          quantity: qty,
        ),
      );
      _storeProductLinks.add({
        'store_product_id': storeItem['store_product_id'],
        'local_product_id': localPid,
      });
      if (idx >= 0 && idx < _unmatchedStoreItems.length) {
        _unmatchedStoreItems.removeAt(idx);
      }
    });
    _recalcMixedFromWallet();
    QuickToast.show(context, 'تم ربط وإضافة الصنف للسلة ✓');
  }

  Widget _buildActiveStoreOrderSection() {
    if (_activeStoreOrderId == null) return const SizedBox.shrink();
    final proof = (_storePaymentProofUrl ?? '').trim();
    return Column(
      children: [
        Container(
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: const Color(0xFFEA580C).withOpacity(0.1),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: const Color(0xFFEA580C).withOpacity(0.5)),
          ),
          child: Row(
            children: [
              const Icon(Icons.shopping_bag_rounded, color: Color(0xFFEA580C), size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'تعديل واعتماد طلب متجر #${_activeStoreOrderRef ?? _activeStoreOrderId}',
                  style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 13, color: Color(0xFF9A3412)),
                ),
              ),
              if (proof.isNotEmpty)
                TextButton.icon(
                  style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                  icon: const Icon(Icons.receipt_long, size: 16),
                  label: const Text('الإيصال', style: TextStyle(fontSize: 11.5)),
                  onPressed: () => showPaymentProofViewer(context, proof),
                ),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: 'إلغاء ربط طلب المتجر',
                icon: const Icon(Icons.close, size: 18, color: AppTheme.danger),
                onPressed: () => setState(() {
                  _activeStoreOrderId = null;
                  _activeStoreOrderRef = null;
                  _storePaymentProofUrl = null;
                  _unmatchedStoreItems.clear();
                  _storeProductLinks.clear();
                }),
              ),
            ],
          ),
        ),
        if (_unmatchedStoreItems.isNotEmpty)
          Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: const Color(0xFFFFF7ED),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: const Color(0xFFEA580C), width: 1.3),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '⚠ أصناف غير مربوطة من المتجر (${_unmatchedStoreItems.length})',
                  style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 13, color: Color(0xFFEA580C)),
                ),
                const SizedBox(height: 6),
                ..._unmatchedStoreItems.asMap().entries.map((entry) {
                  final idx = entry.key;
                  final it = entry.value;
                  final suggestions = (it['suggestions'] is List)
                      ? (it['suggestions'] as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
                      : <Map<String, dynamic>>[];
                  final qty = Fmt.toDouble(it['quantity'], 1);
                  final price = Fmt.toDouble(it['unit_price'] ?? it['store_price']);
                  return Container(
                    margin: const EdgeInsets.only(bottom: 6),
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: Colors.orange.shade200),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                '${it['store_name'] ?? 'صنف'} × ${Fmt.qty(qty)} (${Fmt.money(price)})',
                                style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5),
                              ),
                            ),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              tooltip: 'تجاهل الصنف',
                              icon: const Icon(Icons.close, size: 17, color: AppTheme.danger),
                              onPressed: () => setState(() => _unmatchedStoreItems.removeAt(idx)),
                            ),
                          ],
                        ),
                        if (suggestions.isNotEmpty)
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            children: suggestions.take(3).map((sug) {
                              return ActionChip(
                                visualDensity: VisualDensity.compact,
                                avatar: const Icon(Icons.link, size: 14, color: AppTheme.primary),
                                label: Text('${sug['name']}', style: const TextStyle(fontSize: 11)),
                                onPressed: () => _linkUnmatchedStoreItem(idx, it, sug),
                              );
                            }).toList(),
                          ),
                        const SizedBox(height: 4),
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
                                icon: const Icon(Icons.search, size: 15),
                                label: const Text('بحث وربط', style: TextStyle(fontSize: 11)),
                                onPressed: () async {
                                  final picked = await StoreOrderActions.pickLocalProduct(
                                    context,
                                    initialQuery: (it['store_name'] ?? '').toString(),
                                  );
                                  if (picked != null) {
                                    await _linkUnmatchedStoreItem(idx, it, picked);
                                  }
                                },
                              ),
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: FilledButton.tonalIcon(
                                style: FilledButton.styleFrom(visualDensity: VisualDensity.compact),
                                icon: const Icon(Icons.add, size: 15),
                                label: const Text('إنشاء سريع', style: TextStyle(fontSize: 11)),
                                onPressed: () async {
                                  final created = await StoreOrderActions.quickCreateProduct(
                                    context,
                                    storeOrderId: _activeStoreOrderId!,
                                    storeProductId: it['store_product_id'],
                                    defaultName: (it['store_name'] ?? '').toString(),
                                    defaultPrice: price,
                                  );
                                  if (created != null) {
                                    final prodMap = created['product'] is Map
                                        ? Map<String, dynamic>.from(created['product'])
                                        : {
                                            'id': created['product_id'] ?? created['id'],
                                            'name': it['store_name'],
                                            'price': price,
                                          };
                                    await _linkUnmatchedStoreItem(idx, it, prodMap);
                                  }
                                },
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  );
                }),
              ],
            ),
          ),
      ],
    );
  }

  Future<void> _openRecentOrdersModal() async {
    final searchCtrl = TextEditingController();
    Timer? modalSearchDebounce;
    List<Map<String, dynamic>> orders = [];
    List<Map<String, dynamic>> storeOrders = [];
    int modalSection = 0; // 0 = recent online orders, 1 = pending store orders
    bool loading = true;
    bool fetchStarted = false;
    String? errorMsg;

    String normModalQ(String s) {
      const arDigits = '٠١٢٣٤٥٦٧٨٩';
      const faDigits = '۰۱۲۳۴۵۶۷۸۹';
      final buf = StringBuffer();
      for (final ch in s.trim().toLowerCase().replaceAll('#', '').split('')) {
        final ai = arDigits.indexOf(ch);
        if (ai >= 0) {
          buf.write(ai);
        } else {
          final fi = faDigits.indexOf(ch);
          if (fi >= 0) {
            buf.write(fi);
          } else if (ch == 'أ' || ch == 'إ' || ch == 'آ') {
            buf.write('ا');
          } else if (ch == 'ة') {
            buf.write('ه');
          } else if (ch == 'ى') {
            buf.write('ي');
          } else {
            buf.write(ch);
          }
        }
      }
      return buf.toString();
    }

    List<Map<String, dynamic>> filterOrdersList(List<Map<String, dynamic>> base, String queryRaw) {
      final q = normModalQ(queryRaw);
      if (q.isEmpty) return base.take(40).toList();
      return base.where((o) {
        final hay = normModalQ(
          '${o['id'] ?? ''} ${o['order_number'] ?? ''} ${o['customer_name'] ?? ''} '
          '${o['customer_phone'] ?? ''} ${o['phone'] ?? ''} ${o['customer_address'] ?? ''} '
          '${o['address'] ?? ''} ${o['driver_name'] ?? ''} ${o['notes'] ?? ''}',
        );
        return hay.contains(q);
      }).take(40).toList();
    }

    Future<void> fetchOrders(BuildContext sheetCtx, StateSetter setSheetState) async {
      final api = ApiClient.instance;
      final store = LocalDataStore.instance;
      final rawQ = searchCtrl.text.trim();
      final cached = !api.isCloudPosActive ? filterOrdersList(store.recentOrders, rawQ) : <Map<String, dynamic>>[];
      if (cached.isNotEmpty && sheetCtx.mounted) {
        setSheetState(() {
          orders = cached;
          loading = false;
          errorMsg = null;
        });
      } else if (sheetCtx.mounted) {
        setSheetState(() {
          if (rawQ.isNotEmpty || api.isCloudPosActive) orders = [];
          loading = true;
          errorMsg = null;
        });
      }

      try {
        final res = await api.get(
          '/online-orders',
          query: {
            'page': 1,
            'limit': rawQ.isNotEmpty ? 150 : 40,
            if (rawQ.isNotEmpty) 'search': rawQ,
            if (rawQ.isNotEmpty) 'q': rawQ,
          },
          bypassCircuit: true,
        );
        final fresh = ApiClient.extractList(res, ['orders', 'data', 'rows', 'items']);
        orders = rawQ.isEmpty ? fresh : filterOrdersList(fresh, rawQ);
        if (!api.isCloudPosActive && rawQ.isEmpty && fresh.isNotEmpty) {
          unawaited(store.saveRecentOrders(fresh));
        }
        errorMsg = null;
      } catch (e) {
        if (orders.isEmpty) errorMsg = e.toString();
      }
      try {
        final sRes = await ApiClient.instance.get('/api/store-orders', query: {'status': 'pending', 'limit': 50});
        if (sRes is Map) {
          storeOrders = ApiClient.extractList(sRes['orders']);
          StoreInboxController.instance.setPendingCount(storeOrders.length);
        }
      } catch (_) {}
      if (sheetCtx.mounted) {
        setSheetState(() => loading = false);
      }
    }

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          if (!fetchStarted) {
            fetchStarted = true;
            Future.microtask(() => fetchOrders(ctx, setSheetState));
          }
          return DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.8,
            maxChildSize: 0.94,
            builder: (_, scrollCtrl) => Padding(
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 16),
              child: Column(
                children: [
                  Row(
                    children: [
                      const Icon(Icons.receipt_long, color: AppTheme.primary),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('آخر فواتير وطلبات الإنترنت', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w900, fontSize: 15)),
                            Text(
                              'الخادم النشط: ${ApiClient.instance.activeRouteLabel}',
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                                color: ServerRouteChipButton.routeSolidColor(ApiClient.instance.activeRoute),
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(icon: const Icon(Icons.refresh), onPressed: () => fetchOrders(ctx, setSheetState)),
                      IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(ctx)),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: ChoiceChip(
                          label: Center(child: Text('آخر الطلبات (${orders.length})', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12))),
                          selected: modalSection == 0,
                          onSelected: (_) => setSheetState(() => modalSection = 0),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: ChoiceChip(
                          selectedColor: const Color(0xFFEA580C).withOpacity(0.18),
                          label: Center(
                            child: Text(
                              '🛍️ وارد المتجر (${storeOrders.length})',
                              style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 12, color: Color(0xFFEA580C)),
                            ),
                          ),
                          selected: modalSection == 1,
                          onSelected: (_) => setSheetState(() => modalSection = 1),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  if (modalSection == 0)
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: searchCtrl,
                          onChanged: (val) {
                            final localHits = filterOrdersList(LocalDataStore.instance.recentOrders, val);
                            setSheetState(() {
                              orders = localHits;
                            });
                            modalSearchDebounce?.cancel();
                            modalSearchDebounce = Timer(const Duration(milliseconds: 350), () {
                              if (ctx.mounted) fetchOrders(ctx, setSheetState);
                            });
                          },
                          onSubmitted: (_) {
                            modalSearchDebounce?.cancel();
                            fetchOrders(ctx, setSheetState);
                          },
                          decoration: InputDecoration(
                            hintText: 'بحث برقم الطلب أو اسم العميل أو الهاتف...',
                            prefixIcon: const Icon(Icons.search),
                            suffixIcon: searchCtrl.text.isNotEmpty
                                ? IconButton(
                                    icon: const Icon(Icons.close, size: 18),
                                    onPressed: () {
                                      searchCtrl.clear();
                                      modalSearchDebounce?.cancel();
                                      fetchOrders(ctx, setSheetState);
                                    },
                                  )
                                : null,
                            isDense: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      ElevatedButton(
                        onPressed: () {
                          modalSearchDebounce?.cancel();
                          fetchOrders(ctx, setSheetState);
                        },
                        child: const Text('بحث'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Expanded(
                    child: modalSection == 1
                        ? (storeOrders.isEmpty
                            ? const Center(child: Text('لا توجد طلبات متجر بانتظار الاعتماد'))
                            : ListView.builder(
                                controller: scrollCtrl,
                                itemCount: storeOrders.length,
                                itemBuilder: (_, i) {
                                  final so = storeOrders[i];
                                  final sid = Fmt.toInt(so['id']);
                                  final sref = (so['store_order_id'] ?? sid).toString();
                                  final unm = Fmt.toInt(so['unmatched_count']);
                                  return Card(
                                    margin: const EdgeInsets.only(bottom: 8),
                                    child: Padding(
                                      padding: const EdgeInsets.all(10),
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Row(
                                            children: [
                                              Text('🛍️ #$sref', style: const TextStyle(fontWeight: FontWeight.w900, color: Color(0xFFEA580C))),
                                              const SizedBox(width: 8),
                                              Expanded(
                                                child: Text((so['customer_name'] ?? '').toString(),
                                                    style: const TextStyle(fontWeight: FontWeight.w800)),
                                              ),
                                              Text(Fmt.money(so['total_amount']),
                                                  style: const TextStyle(fontWeight: FontWeight.w900, color: AppTheme.primary)),
                                            ],
                                          ),
                                          const SizedBox(height: 3),
                                          Text(
                                            '${so['phone'] ?? ''} • ${so['region'] ?? ''} ${so['address'] ?? ''}${unm > 0 ? ' • ⚠ غير مربوط: $unm' : ''}',
                                            style: TextStyle(fontSize: 11.5, color: Colors.grey.shade700),
                                          ),
                                          const SizedBox(height: 8),
                                          Row(
                                            children: [
                                              Expanded(
                                                child: FilledButton.icon(
                                                  style: FilledButton.styleFrom(
                                                    backgroundColor: AppTheme.primary,
                                                    visualDensity: VisualDensity.compact,
                                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                                                  ),
                                                  icon: const Icon(Icons.edit_note, size: 15),
                                                  label: const Text('تحميل وتعديل', style: TextStyle(fontSize: 11.5)),
                                                  onPressed: () {
                                                    Navigator.pop(ctx);
                                                    _loadStoreOrderForApproval(sid);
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
                                                  icon: const Icon(Icons.check_circle_outline, size: 15, color: AppTheme.success),
                                                  label: const Text('اعتماد سريع', style: TextStyle(fontSize: 11.5)),
                                                  onPressed: () async {
                                                    final ok = await StoreOrderActions.openQuickReviewSheet(
                                                      context,
                                                      storeOrderId: sid,
                                                      onEditFull: (id) {
                                                        Navigator.pop(ctx);
                                                        _loadStoreOrderForApproval(id);
                                                      },
                                                    );
                                                    if (ok) fetchOrders(ctx, setSheetState);
                                                  },
                                                ),
                                              ),
                                              const SizedBox(width: 4),
                                              IconButton(
                                                visualDensity: VisualDensity.compact,
                                                tooltip: 'رفض',
                                                icon: const Icon(Icons.cancel_outlined, color: AppTheme.danger, size: 19),
                                                onPressed: () async {
                                                  final rej = await StoreOrderActions.rejectOrder(context, sid, storeRef: sref);
                                                  if (rej) fetchOrders(ctx, setSheetState);
                                                },
                                              ),
                                            ],
                                          ),
                                        ],
                                      ),
                                    ),
                                  );
                                },
                              ))
                        : loading
                        ? const Center(child: CircularProgressIndicator())
                        : errorMsg != null
                            ? Center(
                                child: Padding(
                                  padding: const EdgeInsets.all(16),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text('تعذر تحميل الفواتير: $errorMsg', textAlign: TextAlign.center, style: const TextStyle(color: AppTheme.danger)),
                                      const SizedBox(height: 10),
                                      ElevatedButton.icon(
                                        icon: const Icon(Icons.refresh),
                                        label: const Text('إعادة المحاولة'),
                                        onPressed: () => fetchOrders(ctx, setSheetState),
                                      ),
                                    ],
                                  ),
                                ),
                              )
                            : orders.isEmpty
                                ? const Center(child: Text('لا توجد طلبات مطابقة', style: TextStyle(color: Colors.grey)))
                            : ListView.separated(
                                controller: scrollCtrl,
                                itemCount: orders.length,
                                separatorBuilder: (_, __) => const SizedBox(height: 6),
                                itemBuilder: (_, i) {
                                  final dupMap = OrderUiHelpers.findDuplicateOrderIds(orders);
                                  final o = orders[i];
                                  final oid = Fmt.toInt(o['id']);
                                  final status = (o['status'] ?? 'جديد').toString().trim();
                                  final isDelivered = OrderUiHelpers.isDeliveredStatus(status);
                                  final stCol = OrderUiHelpers.statusColor(status);
                                  final dupIds = dupMap[oid] ?? const <int>[];
                                  final isDup = dupIds.isNotEmpty;
                                  final pay = OrderUiHelpers.resolvePaymentDetails(o, _wallets);
                                  final blockedEdit = OrderUiHelpers.isFinalizedStatus(status);
                                  final isDark = Theme.of(ctx).brightness == Brightness.dark;

                                  void openDetails() {
                                    showProfessionalOrderDetailsSheet(
                                      context,
                                      order: o,
                                      wallets: _wallets,
                                      drivers: _drivers,
                                      duplicateOfIds: dupIds,
                                      showOperationalControls: false,
                                      onEditOrder: blockedEdit
                                          ? null
                                          : () {
                                              if (ctx.mounted) Navigator.pop(ctx);
                                              _loadOrderForEdit(oid);
                                            },
                                    );
                                  }

                                  return Card(
                                    color: isDelivered
                                        ? (isDark ? AppTheme.success.withOpacity(0.14) : const Color(0xFFF0FDF4))
                                        : (isDup ? (isDark ? AppTheme.danger.withOpacity(0.1) : const Color(0xFFFFF7ED)) : null),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(14),
                                      side: BorderSide(
                                        color: isDelivered
                                            ? AppTheme.success.withOpacity(0.55)
                                            : (isDup ? AppTheme.danger.withOpacity(0.55) : Colors.grey.withOpacity(0.18)),
                                        width: (isDelivered || isDup) ? 1.3 : 1,
                                      ),
                                    ),
                                    child: InkWell(
                                      borderRadius: BorderRadius.circular(14),
                                      onTap: openDetails,
                                      child: Padding(
                                        padding: const EdgeInsets.all(10),
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Row(
                                              children: [
                                                Text(
                                                  '#$oid',
                                                  style: TextStyle(
                                                    fontWeight: FontWeight.w900,
                                                    color: isDelivered ? AppTheme.success : AppTheme.primary,
                                                  ),
                                                ),
                                                if (isDup) ...[
                                                  const SizedBox(width: 5),
                                                  Container(
                                                    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                                                    decoration: BoxDecoration(
                                                      color: AppTheme.danger,
                                                      borderRadius: BorderRadius.circular(6),
                                                    ),
                                                    child: const Text(
                                                      '⚠ مكرر',
                                                      style: TextStyle(color: Colors.white, fontSize: 9.5, fontWeight: FontWeight.w900),
                                                    ),
                                                  ),
                                                ],
                                                const SizedBox(width: 6),
                                                Expanded(
                                                  child: Text(
                                                    (o['customer_name'] ?? 'عميل').toString(),
                                                    style: const TextStyle(fontWeight: FontWeight.w800),
                                                    overflow: TextOverflow.ellipsis,
                                                  ),
                                                ),
                                                Container(
                                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
                                                  decoration: BoxDecoration(
                                                    color: isDelivered ? AppTheme.success : stCol.withOpacity(0.12),
                                                    borderRadius: BorderRadius.circular(12),
                                                  ),
                                                  child: Text(
                                                    isDelivered ? '✓ $status' : status,
                                                    style: TextStyle(
                                                      fontSize: 10.5,
                                                      fontWeight: FontWeight.w800,
                                                      color: isDelivered ? Colors.white : stCol,
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                            const SizedBox(height: 4),
                                            Row(
                                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                              children: [
                                                Expanded(
                                                  child: Text(
                                                    '${o['customer_phone'] ?? ''} | ${Fmt.dateShort(o['order_date'] ?? o['created_at'])}',
                                                    maxLines: 1,
                                                    overflow: TextOverflow.ellipsis,
                                                    style: const TextStyle(fontSize: 11.5, color: Colors.grey),
                                                  ),
                                                ),
                                                const SizedBox(width: 6),
                                                Text(
                                                  Fmt.money(o['total_amount']),
                                                  style: const TextStyle(fontWeight: FontWeight.w900, color: AppTheme.success),
                                                ),
                                              ],
                                            ),
                                            const SizedBox(height: 4),
                                            Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                              decoration: BoxDecoration(
                                                color: (pay.isPrepaid || pay.isMixed ? AppTheme.purple : Colors.blueGrey).withOpacity(0.11),
                                                borderRadius: BorderRadius.circular(6),
                                              ),
                                              child: Text(
                                                pay.shortBadgeText,
                                                style: TextStyle(
                                                  fontSize: 10.5,
                                                  fontWeight: FontWeight.w800,
                                                  color: pay.isPrepaid || pay.isMixed ? AppTheme.purple : Colors.blueGrey,
                                                ),
                                              ),
                                            ),
                                            const SizedBox(height: 8),
                                            Wrap(
                                              spacing: 6,
                                              runSpacing: 6,
                                              children: [
                                                OutlinedButton.icon(
                                                  style: OutlinedButton.styleFrom(
                                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                                    foregroundColor: AppTheme.purple,
                                                  ),
                                                  icon: const Icon(Icons.visibility_outlined, size: 16),
                                                  label: const Text('تفاصيل', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800)),
                                                  onPressed: openDetails,
                                                ),
                                                OutlinedButton.icon(
                                                  style: OutlinedButton.styleFrom(
                                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                                    foregroundColor: const Color(0xFFE07414),
                                                  ),
                                                  icon: const Icon(Icons.image_outlined, size: 16),
                                                  label: const Text('صورة', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
                                                  onPressed: () => _printExistingOrderById(oid, asImage: true),
                                                ),
                                                OutlinedButton.icon(
                                                  style: OutlinedButton.styleFrom(
                                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                                    foregroundColor: const Color(0xFF0F3B7A),
                                                  ),
                                                  icon: const Icon(Icons.picture_as_pdf_outlined, size: 16),
                                                  label: const Text('PDF', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
                                                  onPressed: () => _printExistingOrderById(oid, savePdf: true),
                                                ),
                                                if (!blockedEdit) ...[
                                                  ElevatedButton.icon(
                                                    style: ElevatedButton.styleFrom(
                                                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                                    ),
                                                    icon: const Icon(Icons.edit, size: 16),
                                                    label: const Text('تعديل', style: TextStyle(fontSize: 11.5)),
                                                    onPressed: () {
                                                      Navigator.pop(ctx);
                                                      _loadOrderForEdit(oid);
                                                    },
                                                  ),
                                                  OutlinedButton.icon(
                                                    style: OutlinedButton.styleFrom(
                                                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                                    ),
                                                    icon: const Icon(Icons.delivery_dining, size: 16),
                                                    label: const Text('إسناد', style: TextStyle(fontSize: 11.5)),
                                                    onPressed: () => _assignDriverQuick(oid, () => fetchOrders(ctx, setSheetState)),
                                                  ),
                                                ],
                                              ],
                                            ),
                                          ],
                                        ),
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

  Future<void> _printExistingOrderById(int orderId, {bool asImage = false, bool savePdf = false}) async {
    try {
      final res = await ApiClient.instance.get('/online-orders/$orderId', query: {'no_filter': 1});
      final ord = (res is Map && res['order'] is Map) ? Map<String, dynamic>.from(res['order']) : Map<String, dynamic>.from(res as Map);
      final rawItems = ApiClient.extractList(ord['items'] ?? res, ['items', 'order_items', 'data']);
      final ordPromoEnabled = SmartPromoPricing.isPromoEnabledFromRecord(ord, rawItems);
      final items = rawItems.map((it) {
        final copy = Map<String, dynamic>.from(it);
        final existingDop = Fmt.toDouble(copy['display_original_price']);
        if (ordPromoEnabled && existingDop <= 0) {
          final up = Fmt.toDouble(copy['unit_price'] ?? copy['price']);
          final disc = Fmt.toDouble(copy['discount'] ?? copy['item_discount']);
          final dop = SmartPromoPricing.computeDisplayOriginalPrice(
            unitPrice: up,
            manualDiscount: disc,
            enabled: true,
            level: _promoLevel,
          );
          if (dop != null) copy['display_original_price'] = dop;
        }
        return copy;
      }).toList();
      final split = PdfInvoiceService.splitOrderAndDriverNotes((ord['notes'] ?? '').toString(), null);
      final ordCurrId = ord['currency_id'] != null ? Fmt.toInt(ord['currency_id']) : null;
      await _printOrderPdfConverted(
        title: 'فاتورة طلب إنترنت',
        refNumber: '#$orderId',
        date: Fmt.dateShort(ord['order_date'] ?? ord['created_at']),
        customerName: (ord['customer_name'] ?? '').toString(),
        customerPhone: (ord['customer_phone'] ?? '').toString(),
        customerAddress: '${ord['governorate'] ?? ''} - ${ord['customer_address'] ?? ''}',
        paymentMethod: (ord['payment_method'] ?? '').toString(),
        deliveryType: (ord['delivery_type'] ?? '').toString(),
        deliveryFeePayment: (ord['delivery_fee_payment'] ?? '').toString(),
        driverName: (ord['driver_name'] ?? '').toString(),
        status: (ord['status'] ?? '').toString(),
        rawItemsBase: items,
        grossSubtotalBase: Fmt.toDouble(ord['subtotal'] ?? ord['total_amount']),
        orderDiscountBase: Fmt.toDouble(ord['discount_amount'] ?? ord['discount']),
        deliveryFeeBase: Fmt.toDouble(ord['delivery_fee']),
        totalBase: Fmt.toDouble(ord['total_amount']),
        paidBase: Fmt.toDouble(ord['paid_amount'] ?? ord['prepaid_wallet_amount']),
        notes: split['order'],
        driverNotes: split['driver'],
        currencyId: ordCurrId,
        asImage: asImage,
        savePdf: savePdf,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('فشل طباعة الطلب: $e'), backgroundColor: AppTheme.danger));
      }
    }
  }

  Future<void> _assignDriverQuick(int orderId, VoidCallback onDone) async {
    int? chosenDriverId = _drivers.isNotEmpty ? Fmt.toInt(_drivers.first['id']) : null;
    await showDialog(
      context: context,
      builder: (dCtx) => StatefulBuilder(
        builder: (dCtx, setDState) => AlertDialog(
          title: Text('إسناد الطلب #$orderId لمندوب'),
          content: DropdownButtonFormField<int?>(
            value: chosenDriverId,
            decoration: const InputDecoration(labelText: 'اختر المندوب'),
            items: _drivers
                .map((d) => DropdownMenuItem<int?>(
                      value: Fmt.toInt(d['id']),
                      child: Text((d['name'] ?? '').toString()),
                    ))
                .toList(),
            onChanged: (v) => setDState(() => chosenDriverId = v),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dCtx), child: const Text('إلغاء')),
            ElevatedButton(
              onPressed: chosenDriverId == null
                  ? null
                  : () async {
                      try {
                        await ApiClient.instance.post('/online-orders/assign-driver', {
                          'order_id': orderId,
                          'driver_id': chosenDriverId,
                        });
                        if (!mounted) return;
                        Navigator.pop(dCtx);
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('تم إسناد الطلب للمندوب بنجاح'), backgroundColor: AppTheme.success),
                        );
                        onDone();
                      } catch (e) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text('فشل الإسناد: $e'), backgroundColor: AppTheme.danger),
                        );
                      }
                    },
              child: const Text('إسناد'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _loadOrderForEdit(int orderId) async {
    try {
      if (_wallets.isEmpty) {
        try {
          final wRes = await ApiClient.instance.get('/wallets', bypassCircuit: true);
          _wallets = ApiClient.extractList(wRes);
        } catch (_) {}
      }
      final res = await ApiClient.instance.get('/online-orders/$orderId', query: {'no_filter': 1}, bypassCircuit: true);
      final ord = (res is Map && res['order'] is Map) ? Map<String, dynamic>.from(res['order']) : Map<String, dynamic>.from(res as Map);
      final split = PdfInvoiceService.splitOrderAndDriverNotes((ord['notes'] ?? '').toString(), null);
      final rawItems = ApiClient.extractList(ord['items'] ?? res, ['items', 'order_items', 'data']);

      // Parse extra phones without losing any secondary phone numbers
      final mainPh = _normalizeYemeniPhone((ord['customer_phone'] ?? '').toString());
      final extraPhones = <String>[];
      final rawPhones = ord['customer_phones'];
      List<dynamic> phoneList = [];
      if (rawPhones is List) {
        phoneList = rawPhones;
      } else if (rawPhones is String && rawPhones.trim().startsWith('[')) {
        try {
          final parsed = jsonDecode(rawPhones);
          if (parsed is List) phoneList = parsed;
        } catch (_) {}
      }
      for (final p in phoneList) {
        final np = _normalizeYemeniPhone(p.toString());
        if (np.length == 9 && np != mainPh && !extraPhones.contains(np)) {
          extraPhones.add(np);
        }
      }

      // Restore currency & exchange rate first so fee/discount/mixed display accurately
      final ordCurrId = ord['currency_id'] != null ? Fmt.toInt(ord['currency_id']) : _currencyId;
      final cInfo = _currencyInfoById(ordCurrId);
      final rate = (cInfo['rate'] as double) > 0 ? (cInfo['rate'] as double) : 1.0;

      // Restore payment method, wallet ID, prepaid & remaining amounts
      final pmRaw = (ord['payment_method'] ?? 'عند الاستلام').toString();
      String pmNorm = 'عند الاستلام';
      if (pmRaw.contains('مختلط') || pmRaw.toLowerCase().contains('mixed')) {
        pmNorm = 'مدفوع مسبقاً (مختلط)';
      } else if (pmRaw.contains('مسبق') || pmRaw.contains('محفظة') || pmRaw.toLowerCase().contains('wallet') || pmRaw.toLowerCase().contains('prepaid')) {
        pmNorm = 'مدفوع مسبقاً (محفظة)';
      }
      final rawWalletId = ord['prepaid_wallet_id'] ?? ord['wallet_id'];
      final rawPrepaidWal = Fmt.toDouble(ord['prepaid_wallet_amount'] ?? ord['paid_amount']);
      final rawPrepaidCash = Fmt.toDouble(ord['prepaid_cash_amount']);

      _resetForm(showToast: false);
      setState(() {
        _editingOrderId = orderId;
        _editingOrderStatus = (ord['status'] ?? 'جديد').toString();
        _promoDisplayEnabled = SmartPromoPricing.isPromoEnabledFromRecord(ord, rawItems);
        _currencyId = ordCurrId;
        _customer = _SelectedCustomer(
          id: ord['customer_id'] != null ? Fmt.toInt(ord['customer_id']) : null,
          mainPhone: mainPh,
          extraPhones: extraPhones,
          name: (ord['customer_name'] ?? 'عميل عام').toString(),
          governorate: (ord['governorate'] ?? 'صنعاء').toString(),
          address: (ord['customer_address'] ?? '').toString(),
          deliveryType: (ord['delivery_type'] ?? 'داخل صنعاء').toString(),
        );
        for (final it in rawItems) {
          final pid = Fmt.toInt(it['product_id']);
          final prod = _products.where((p) => Fmt.toInt(p['id']) == pid).toList();
          _items.add(_OrderLine(
            productId: pid,
            name: (it['product_name'] ?? it['name'] ?? 'صنف').toString(),
            unitPrice: Fmt.toDouble(it['unit_price'] ?? it['price']),
            cost: prod.isNotEmpty
                ? Fmt.toDouble(prod.first['cost_price'] ?? prod.first['cost'])
                : Fmt.toDouble(it['cost_price'] ?? it['cost']),
            quantity: Fmt.toDouble(it['quantity'], 1),
            discount: Fmt.toDouble(it['discount']),
            note: (it['note'] ?? it['notes'] ?? '').toString(),
            variantId: it['variant_id'] != null ? Fmt.toInt(it['variant_id']) : null,
            variantLabel: (it['variant_label'] ?? it['variant_name'])?.toString(),
            saleMode: it['sale_mode']?.toString(),
          ));
        }
        final delFeeBase = Fmt.toDouble(ord['delivery_fee']);
        _deliveryFeeCtrl.text = delFeeBase > 0 ? Fmt.qty(delFeeBase / rate) : '';
        _deliveryFeePayment = (ord['delivery_fee_payment'] ?? 'مع الطلب').toString();

        _orderDiscountType = (ord['discount_type'] ?? 'fixed').toString();
        final rawDisc = Fmt.toDouble(ord['discount'] ?? ord['discount_amount']);
        _discountCtrl.text = _orderDiscountType == 'percentage'
            ? Fmt.qty(rawDisc)
            : Fmt.qty(Fmt.toDouble(ord['discount_amount'] ?? rawDisc) / rate);

        _paymentMethod = pmNorm;
        if (rawWalletId != null) {
          _walletId = Fmt.toInt(rawWalletId);
        }
        if (pmNorm == 'مدفوع مسبقاً (مختلط)') {
          _prepaidWalletCtrl.text = rawPrepaidWal > 0 ? rawPrepaidWal.toStringAsFixed(2) : '0';
          _remainingCashCtrl.text = rawPrepaidCash > 0 ? rawPrepaidCash.toStringAsFixed(2) : '0';
          if (rawPrepaidCash <= 0 && rawPrepaidWal > 0) {
            _recalcMixedFromWallet();
          }
        } else if (pmNorm == 'مدفوع مسبقاً (محفظة)' && rawPrepaidWal > 0) {
          _prepaidWalletCtrl.text = rawPrepaidWal.toStringAsFixed(2);
        }

        final drvRaw = ord['assigned_driver_id'] ?? ord['driver_id'];
        _driverId = drvRaw != null ? Fmt.toInt(drvRaw) : null;
        final oNote = (split['order'] ?? '').trim();
        final dNote = (split['driver'] ?? '').trim();
        _notesCtrl.text = (oNote.isNotEmpty && dNote.isNotEmpty) ? '$oNote\n$dNote' : (oNote.isNotEmpty ? oNote : dNote);
        _orderImages
          ..clear()
          ..addAll(_parseOrderImagesList(ord['order_images']));
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('تم تحميل الطلب #$orderId للتعديل'), backgroundColor: AppTheme.primary),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('تعذر تحميل الطلب: $e'), backgroundColor: AppTheme.danger));
      }
    }
  }

  // ---- Order Settings Sheet (like add_order_ph.html Settings Modal) ----
  Future<void> _openSettingsSheet() async {
    final api = ApiClient.instance;
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) => DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.78,
          maxChildSize: 0.92,
          builder: (_, scrollCtrl) => ListView(
            controller: scrollCtrl,
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
            children: [
              Row(
                children: [
                  const Icon(Icons.tune, color: AppTheme.primary),
                  const SizedBox(width: 8),
                  const Text('إعدادات شاشة إنشاء الطلب', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 16)),
                  const Spacer(),
                  IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(ctx)),
                ],
              ),
              const Divider(),
              // Server Policies Card
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('سياسات البيع (من الخادم)', style: TextStyle(fontWeight: FontWeight.w800)),
                      const SizedBox(height: 8),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text('البيع السالب للمخزون'),
                          _policyPill(api.allowNegativeStock),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text('البيع أقل من التكلفة'),
                          _policyPill(api.allowBelowCost),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              // Appearance
              Card(
                child: SwitchListTile(
                  title: const Text('الوضع الليلي', style: TextStyle(fontWeight: FontWeight.w700)),
                  secondary: Icon(ThemeController.instance.isDark ? Icons.dark_mode : Icons.light_mode, color: AppTheme.primary),
                  value: ThemeController.instance.isDark,
                  onChanged: (_) {
                    ThemeController.instance.toggle();
                    setSheetState(() {});
                  },
                ),
              ),
              const SizedBox(height: 8),
              // Product & Order UI Toggles
              Card(
                child: Column(
                  children: [
                    SwitchListTile(
                      title: const Text('إظهار المنتجات المؤرشفة في البحث'),
                      value: _prefShowArchived,
                      onChanged: (v) async {
                        await _savePref(_kPrefShowArchived, v);
                        setState(() => _prefShowArchived = v);
                        setSheetState(() {});
                        _loadProducts();
                      },
                    ),
                    const Divider(height: 1),
                    SwitchListTile(
                      title: const Text('إظهار المنتجات المجرودة في البحث'),
                      value: _prefShowInventoried,
                      onChanged: (v) async {
                        await _savePref(_kPrefShowInventoried, v);
                        setState(() => _prefShowInventoried = v);
                        setSheetState(() {});
                      },
                    ),
                    const Divider(height: 1),
                    SwitchListTile(
                      title: const Text('إظهار حقل الخصم الإجمالي'),
                      value: _prefShowDiscount,
                      onChanged: (v) async {
                        await _savePref(_kPrefShowDiscount, v);
                        setState(() => _prefShowDiscount = v);
                        setSheetState(() {});
                      },
                    ),
                    const Divider(height: 1),
                    SwitchListTile(
                      title: const Text('إظهار الربح المتوقع للفاتورة'),
                      value: _prefShowProfit,
                      onChanged: (v) async {
                        await _savePref(_kPrefShowProfit, v);
                        setState(() => _prefShowProfit = v);
                        setSheetState(() {});
                      },
                    ),
                    const Divider(height: 1),
                    SwitchListTile(
                      title: const Text('تأكيد قبل حذف صنف من السلة'),
                      value: _prefConfirmRemove,
                      onChanged: (v) async {
                        await _savePref(_kPrefConfirmRemove, v);
                        setState(() => _prefConfirmRemove = v);
                        setSheetState(() {});
                      },
                    ),
                    const Divider(height: 1),
                    SwitchListTile(
                      title: const Text('الحفظ التلقائي للمسودة'),
                      value: _prefAutoDraft,
                      onChanged: (v) async {
                        await _savePref(_kPrefAutoDraft, v);
                        setState(() => _prefAutoDraft = v);
                        setSheetState(() {});
                      },
                    ),
                    const Divider(height: 1),
                    SwitchListTile(
                      title: const Text('تذكر آخر مندوب تلقائياً'),
                      subtitle: const Text('يبقي المندوب الأخير محدداً عند فتح التطبيق أو إنشاء طلب جديد', style: TextStyle(fontSize: 11.5)),
                      value: _prefRememberDriver,
                      onChanged: (v) async {
                        await _savePref(_kPrefRememberDriver, v);
                        setState(() => _prefRememberDriver = v);
                        if (v) {
                          if (_driverId != null) {
                            await _saveLastDriver(_driverId);
                          } else {
                            setState(() => _driverId = _resolvedDefaultDriverId());
                          }
                        } else {
                          await _saveLastDriver(null);
                        }
                        setSheetState(() {});
                      },
                    ),
                    const Divider(height: 1),
                    SwitchListTile(
                      title: const Text('إظهار الملاحظات في الفاتورة'),
                      subtitle: Text(
                        _prefShowNotesInInvoice
                            ? 'الحالة الحالية: ظاهرة في الـ PDF وصورة الفاتورة'
                            : 'الحالة الحالية: مخفية في الفاتورة (الافتراضي)',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: _prefShowNotesInInvoice ? AppTheme.success : Colors.grey,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      value: _prefShowNotesInInvoice,
                      onChanged: (v) async {
                        await PdfInvoiceService.setShowNotesInInvoice(v);
                        setState(() => _prefShowNotesInInvoice = v);
                        setSheetState(() {});
                      },
                    ),
                    const Divider(height: 1),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
                      child: Row(
                        children: const [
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
                    ),
                    SwitchListTile(
                      title: const Text('تفعيل «عرض التوفير» افتراضياً في شاشة إنشاء الطلب'),
                      subtitle: const Text(
                        'طبقة عرض وطباعة للزبون فقط — لا تغيّر السعر الحقيقي أو التوصيل أو الحسابات',
                        style: TextStyle(fontSize: 11.5),
                      ),
                      value: _prefSmartPromoDefault,
                      onChanged: (v) async {
                        await SmartPromoPricing.saveOrderEnabled(v);
                        setState(() {
                          _prefSmartPromoDefault = v;
                          if (_editingOrderId == null && _editingOfflineLocalId == null) {
                            _promoDisplayEnabled = v;
                          }
                        });
                        setSheetState(() {});
                      },
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('مستوى التوفير الترويجي', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12)),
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
                                onSelected: (_) async {
                                  await SmartPromoPricing.saveLevel(opt.$1);
                                  setState(() => _promoLevel = opt.$1);
                                  setSheetState(() {});
                                },
                              );
                            }).toList(),
                          ),
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                    SwitchListTile(
                      title: const Text('إغلاق قارئ الباركود تلقائياً بعد الإضافة'),
                      subtitle: Text(
                        _prefCamAutoClose
                            ? 'الحالة الحالية: يغلق فور مسح وإضافة المنتج (الافتراضي)'
                            : 'الحالة الحالية: يبقى مفتوحاً للمسح المستمر حتى تغلقه',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: _prefCamAutoClose ? AppTheme.primary : const Color(0xFFE07414),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      value: _prefCamAutoClose,
                      onChanged: (v) async {
                        await _savePref(_kPrefCamAutoClose, v);
                        setState(() => _prefCamAutoClose = v);
                        setSheetState(() {});
                      },
                    ),
                    const Divider(height: 1),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'الحفظ التلقائي للفاتورة بعد حفظ الطلب',
                            style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            _prefAutoSaveInvoice == 'image'
                                ? 'يحفظ صورة الفاتورة تلقائياً في المعرض فور حفظ كل طلب'
                                : _prefAutoSaveInvoice == 'pdf'
                                    ? 'يحفظ ملف PDF تلقائياً في التنزيلات فور حفظ كل طلب'
                                    : 'متوقف — يمكنك الحفظ يدوياً من نافذة حفظ الطلب',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: _prefAutoSaveInvoice == 'off' ? Colors.grey : AppTheme.success,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            children: [
                              ChoiceChip(
                                label: const Text('إيقاف'),
                                selected: _prefAutoSaveInvoice == 'off',
                                onSelected: (_) async {
                                  await _saveStringPref(_kPrefAutoSaveInvoice, 'off');
                                  setState(() => _prefAutoSaveInvoice = 'off');
                                  setSheetState(() {});
                                },
                              ),
                              ChoiceChip(
                                avatar: const Icon(Icons.image_outlined, size: 16),
                                label: const Text('صورة تلقائياً'),
                                selected: _prefAutoSaveInvoice == 'image',
                                onSelected: (_) async {
                                  await _saveStringPref(_kPrefAutoSaveInvoice, 'image');
                                  setState(() => _prefAutoSaveInvoice = 'image');
                                  setSheetState(() {});
                                },
                              ),
                              ChoiceChip(
                                avatar: const Icon(Icons.picture_as_pdf_outlined, size: 16),
                                label: const Text('PDF تلقائياً'),
                                selected: _prefAutoSaveInvoice == 'pdf',
                                onSelected: (_) async {
                                  await _saveStringPref(_kPrefAutoSaveInvoice, 'pdf');
                                  setState(() => _prefAutoSaveInvoice = 'pdf');
                                  setSheetState(() {});
                                },
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                icon: const Icon(Icons.dns_outlined),
                label: const Text('إعدادات الاتصال بالخادم والتبديل بين الخوادم'),
                onPressed: () {
                  Navigator.pop(ctx);
                  Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ServerSettingsScreen()));
                },
              ),
              const SizedBox(height: 8),
              ElevatedButton.icon(
                icon: const Icon(Icons.sync),
                label: const Text('تنظيف الكاش وتحديث جميع البيانات'),
                onPressed: () {
                  Navigator.pop(ctx);
                  _loadData(forceSettings: true);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _policyPill(bool enabled) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
        decoration: BoxDecoration(
          color: (enabled ? AppTheme.success : AppTheme.danger).withOpacity(0.12),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text(
          enabled ? 'مفعل' : 'غير مفعل',
          style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: enabled ? AppTheme.success : AppTheme.danger),
        ),
      );

  // ---- Submit Order (Normal with Warnings vs Quick Save) ----
  String _composeCombinedNotes() {
    return _notesCtrl.text.trim();
  }

  void _resetForm({bool showToast = true}) {
    _autoDraftTimer?.cancel();
    setState(() {
      _customer = null;
      _editingOrderId = null;
      _editingOrderStatus = null;
      _editingOfflineLocalId = null;
      _currentDraftId = null;
      _deliveryFeeCtrl.text = '';
      _discountCtrl.text = '';
      _prepaidWalletCtrl.text = '0';
      _remainingCashCtrl.text = '0';
      _notesCtrl.clear();
      _searchCtrl.clear();
      _paymentMethod = 'عند الاستلام';
      _deliveryFeePayment = 'مع الطلب';
      _orderDiscountType = 'fixed';
      _driverId = _resolvedDefaultDriverId();
      _items.clear();
      _orderImages.clear();
      _promoDisplayEnabled = _prefSmartPromoDefault;
    });
    if (showToast && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('تم تجهيز طلب جديد')));
    }
  }

  Future<void> _submitOrder({bool skipWarnings = false}) async {
    if (_submitting) return;
    if (_items.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('أضف منتجاً واحداً على الأقل للسلة'), backgroundColor: AppTheme.danger));
      return;
    }
    if (_customer == null || _customer!.mainPhone.length != 9) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('حدد بيانات العميل أولاً'), backgroundColor: AppTheme.danger));
      await _openCustomerModal();
      return;
    }

    if (!skipWarnings) {
      final missing = <String>[];
      if (_driverId == null) missing.add('لم تحدد مندوباً');
      if (_deliveryFeeBase <= 0) missing.add('لم تحدد رسوم التوصيل');
      if (missing.isNotEmpty) {
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('تنبيه قبل الحفظ'),
            content: Text('${missing.join('\n')}\n\nهل تريد المتابعة وحفظ الطلب على أي حال؟'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('رجوع')),
              ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('متابعة الحفظ')),
            ],
          ),
        );
        if (ok != true) return;
      }
    }

    final isWalletPrepaid = _paymentMethod == 'مدفوع مسبقاً (محفظة)';
    final isMixedPrepaid = _paymentMethod == 'مدفوع مسبقاً (مختلط)';
    if ((isWalletPrepaid || isMixedPrepaid) && _walletId == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('اختر المحفظة أولاً'), backgroundColor: AppTheme.danger));
      return;
    }

    setState(() => _submitting = true);
    try {
      final cust = _customer!;
      final allPhones = [cust.mainPhone, ...cust.extraPhones];
      final combinedNotes = _composeCombinedNotes();
      final itemsPayload = _items
          .map((e) {
            final dop = SmartPromoPricing.computeDisplayOriginalPrice(
              unitPrice: e.unitPrice,
              manualDiscount: e.discount,
              enabled: _promoDisplayEnabled,
              level: _promoLevel,
            );
            return {
              'product_id': e.productId,
              'product_name': e.name,
              if (e.variantId != null) 'variant_id': e.variantId,
              if (e.variantLabel != null && e.variantLabel!.isNotEmpty) 'variant_label': e.variantLabel,
              if (e.saleMode != null && e.saleMode!.isNotEmpty) 'sale_mode': e.saleMode,
              'quantity': e.quantity,
              'unit_price': e.unitPrice,
              'original_price': e.unitPrice,
              'discount': e.discount,
              'item_discount': e.discount,
              'display_original_price': dop,
              'note': e.note,
              'notes': e.note,
              'line_total': e.netTotal,
            };
          })
          .toList();
      final offlineItemsWithPromo = _items.map((e) {
        final m = e.toJson();
        final dop = SmartPromoPricing.computeDisplayOriginalPrice(
          unitPrice: e.unitPrice,
          manualDiscount: e.discount,
          enabled: _promoDisplayEnabled,
          level: _promoLevel,
        );
        if (dop != null) m['display_original_price'] = dop;
        return m;
      }).toList();

      final apiPaymentMethod = isMixedPrepaid ? 'مختلط' : _paymentMethod;
      final walAmt = isWalletPrepaid
          ? (_grandTotalBase / _orderRate)
          : (isMixedPrepaid ? Fmt.toDouble(_prepaidWalletCtrl.text) : 0.0);
      final cashAmt = isMixedPrepaid ? Fmt.toDouble(_remainingCashCtrl.text) : 0.0;

      String? resolvedDriverName;
      if (_driverId != null) {
        final drv = _drivers.where((d) => Fmt.toInt(d['id']) == _driverId).toList();
        if (drv.isNotEmpty) resolvedDriverName = (drv.first['name'] ?? '').toString();
      }
      final snapPaidForQueue = isWalletPrepaid ? _grandTotalBase : (isMixedPrepaid ? walAmt * _orderRate : 0.0);

      // If editing an existing pending offline order, update it in place without duplicating
      if (_editingOfflineLocalId != null) {
        final localId = _editingOfflineLocalId!;
        await OfflineOrderQueue.instance.updatePending(
          localId,
          customer: cust.toJson(),
          items: offlineItemsWithPromo,
          discountText: _discountCtrl.text,
          discountType: _orderDiscountType,
          promoDisplayEnabled: _promoDisplayEnabled,
          deliveryFeeText: _deliveryFeeCtrl.text,
          deliveryFeePayment: _deliveryFeePayment,
          paymentMethod: _paymentMethod,
          walletId: _walletId,
          prepaidWalletAmount: walAmt,
          prepaidCashAmount: cashAmt,
          driverId: _driverId,
          driverName: resolvedDriverName ?? '',
          currencyId: _currencyId,
          currencyCode: _orderCurrCode,
          exchangeRate: _orderRate,
          notes: _notesCtrl.text.trim(),
          driverNotes: '',
          orderImages: List<String>.from(_orderImages),
          grossSubtotalBase: _grossSubtotalBase,
          orderDiscountBase: _orderDiscountBase,
          deliveryFeeBase: _deliveryFeeBase,
          totalBase: _grandTotalBase,
          paidBase: snapPaidForQueue,
        );
        if (!mounted) return;
        setState(() => _submitting = false);
        _resetForm(showToast: false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('تم تحديث الطلب المحلي بنجاح'), backgroundColor: AppTheme.success),
        );
        unawaited(OfflineOrderQueue.instance.syncAll());
        return;
      }

      final clientReqId = OfflineOrderQueue.instance.generateClientRequestId();
      final payload = <String, dynamic>{
        if (cust.id != null) 'customer_id': cust.id,
        'customer_name': cust.name,
        'customer_phone': cust.mainPhone,
        'customer_phones': allPhones,
        'customer_address': cust.address,
        'governorate': cust.governorate,
        'delivery_type': cust.deliveryType,
        'delivery_fee': _deliveryFeeBase,
        'delivery_fee_payment': _deliveryFeePayment,
        'payment_method': apiPaymentMethod,
        if (isWalletPrepaid) 'prepaid_payment_method': 'wallet',
        if (isWalletPrepaid || isMixedPrepaid) ...{
          'prepaid_wallet_id': _walletId,
          'prepaid_wallet_amount': walAmt,
          'prepaid_cash_amount': cashAmt,
        },
        if (_currencyId != null) 'currency_id': _currencyId,
        'discount': _orderDiscountType == 'percentage' ? Fmt.toDouble(_discountCtrl.text) : _orderDiscountBase,
        'discount_amount': _orderDiscountBase,
        'discount_type': _orderDiscountType,
        'promo_display_enabled': _promoDisplayEnabled ? 1 : 0,
        'total_amount': _grandTotalBase,
        'notes': combinedNotes,
        if (_driverId != null) 'driver_id': _driverId,
        if (_editingOrderId == null) 'client_request_id': clientReqId,
        'items': itemsPayload,
        if (_orderImages.isNotEmpty || _editingOrderId != null) 'order_images': List<String>.from(_orderImages),
      };

      final isEdit = _editingOrderId != null;
      dynamic res;
      try {
        res = isEdit
            ? await ApiClient.instance.put('/online-orders/$_editingOrderId', payload, bypassCircuit: true)
            : await ApiClient.instance.post('/online-orders', payload, operationId: clientReqId, bypassCircuit: true);
      } catch (netErr) {
        if (!isEdit && OfflineOrderQueue.isNetworkError(netErr)) {
          final queued = await OfflineOrderQueue.instance.enqueue(
            clientRequestId: clientReqId,
            customer: cust.toJson(),
            items: offlineItemsWithPromo,
            discountText: _discountCtrl.text,
            discountType: _orderDiscountType,
            promoDisplayEnabled: _promoDisplayEnabled,
            deliveryFeeText: _deliveryFeeCtrl.text,
            deliveryFeePayment: _deliveryFeePayment,
            paymentMethod: _paymentMethod,
            walletId: _walletId,
            prepaidWalletAmount: walAmt,
            prepaidCashAmount: cashAmt,
            driverId: _driverId,
            driverName: resolvedDriverName ?? '',
            currencyId: _currencyId,
            currencyCode: _orderCurrCode,
            exchangeRate: _orderRate,
            notes: _notesCtrl.text.trim(),
            driverNotes: '',
            orderImages: List<String>.from(_orderImages),
            grossSubtotalBase: _grossSubtotalBase,
            orderDiscountBase: _orderDiscountBase,
            deliveryFeeBase: _deliveryFeeBase,
            totalBase: _grandTotalBase,
            paidBase: snapPaidForQueue,
          );
          if (_currentDraftId != null) {
            await _deleteDraftById(_currentDraftId!);
          }
          if (!mounted) return;
          setState(() => _submitting = false);
          if (_prefAutoSaveInvoice == 'image') {
            unawaited(_printOfflineOrder(queued, asImage: true));
          } else if (_prefAutoSaveInvoice == 'pdf') {
            unawaited(_printOfflineOrder(queued, savePdf: true));
          }
          await showDialog(
            context: context,
            barrierDismissible: false,
            builder: (dCtx) => AlertDialog(
              title: const Row(
                children: [
                  Icon(Icons.cloud_off, color: AppTheme.warning),
                  SizedBox(width: 8),
                  Expanded(child: Text('تم الحفظ محلياً (غير مزامن)')),
                ],
              ),
              content: Text(
                'الخادم غير متصل حالياً، تم حفظ الطلب في طابور المزامنة برقم مرجعي فريد لمنع التكرار وسيُرفع تلقائياً فور عودة الاتصال.\n\n'
                'العميل: ${queued.customerName}\n'
                'الإجمالي: ${Fmt.money(queued.totalBase / queued.exchangeRate, currency: queued.currencyCode)}',
              ),
              actions: [
                OutlinedButton.icon(
                  icon: const Icon(Icons.print),
                  label: const Text('طباعة'),
                  onPressed: () => _printOfflineOrder(queued),
                ),
                OutlinedButton.icon(
                  icon: const Icon(Icons.picture_as_pdf_outlined),
                  label: const Text('حفظ PDF'),
                  onPressed: () => _printOfflineOrder(queued, savePdf: true),
                ),
                OutlinedButton.icon(
                  icon: const Icon(Icons.image_outlined),
                  label: const Text('صورة'),
                  onPressed: () => _printOfflineOrder(queued, asImage: true),
                ),
                OutlinedButton(
                  onPressed: () {
                    Navigator.pop(dCtx);
                    _resetForm(showToast: false);
                    _openOfflineOrdersModal();
                  },
                  child: const Text('طابور المزامنة'),
                ),
                ElevatedButton(
                  onPressed: () {
                    Navigator.pop(dCtx);
                    _resetForm(showToast: false);
                  },
                  child: const Text('طلب جديد'),
                ),
              ],
            ),
          );
          return;
        }
        rethrow;
      }

      if (!mounted) return;
      final orderNum = (res is Map ? (res['order_id'] ?? res['id'] ?? (res['order'] is Map ? res['order']['id'] : null)) : null)?.toString() ?? (_editingOrderId?.toString() ?? '');

      if (!isEdit && _activeStoreOrderId != null) {
        final soId = _activeStoreOrderId!;
        try {
          await ApiClient.instance.post('/api/store-orders/$soId/mark-approved', {
            'local_online_order_id': Fmt.toInt(orderNum),
            if (_driverId != null) 'assigned_driver_id': _driverId,
            'notes': _notesCtrl.text.trim(),
            'product_links': List<Map<String, dynamic>>.from(_storeProductLinks),
          });
          unawaited(StoreInboxController.instance.refreshPendingCount());
        } catch (_) {}
        _activeStoreOrderId = null;
        _activeStoreOrderRef = null;
        _storePaymentProofUrl = null;
        _unmatchedStoreItems.clear();
        _storeProductLinks.clear();
      }

      if (_currentDraftId != null) {
        await _deleteDraftById(_currentDraftId!);
      }

      // Snapshot for instant PDF
      final snapItems = List<Map<String, dynamic>>.from(itemsPayload);
      final snapGross = _grossSubtotalBase;
      final snapOrderDisc = _orderDiscountBase;
      final snapDelivery = _deliveryFeeBase;
      final snapTotal = _grandTotalBase;
      final snapOrderNote = _notesCtrl.text.trim();
      const snapDriverNote = '';
      final snapAddr = '${cust.governorate} - ${cust.address}';
      final snapPay = _paymentMethod;
      final snapDelType = cust.deliveryType;
      String? snapDriverName;
      if (_driverId != null) {
        final drv = _drivers.where((d) => Fmt.toInt(d['id']) == _driverId).toList();
        if (drv.isNotEmpty) snapDriverName = (drv.first['name'] ?? '').toString();
      }
      final snapPaid = isWalletPrepaid ? snapTotal : (isMixedPrepaid ? walAmt * _orderRate : 0.0);
      final snapCurrId = _currencyId;
      final snapRate = _orderRate;
      final snapCurrCode = _orderCurrCode;
      final snapDelFeePayment = _deliveryFeePayment;

      setState(() => _submitting = false);

      Future<void> runInvoiceAction({bool share = false, bool asImage = false, bool savePdf = false}) => _printOrderPdfConverted(
            title: 'فاتورة طلب إنترنت',
            refNumber: orderNum.isNotEmpty ? '#$orderNum' : 'جديد',
            date: Fmt.todayIso(),
            customerName: cust.name,
            customerPhone: allPhones.join(' - '),
            customerAddress: snapAddr,
            paymentMethod: snapPay,
            deliveryType: snapDelType,
            deliveryFeePayment: snapDelFeePayment,
            driverName: snapDriverName,
            status: _editingOrderStatus ?? 'جديد',
            rawItemsBase: snapItems,
            grossSubtotalBase: snapGross,
            orderDiscountBase: snapOrderDisc,
            deliveryFeeBase: snapDelivery,
            totalBase: snapTotal,
            paidBase: snapPaid > 0 ? snapPaid : null,
            notes: snapOrderNote,
            driverNotes: snapDriverNote,
            currencyId: snapCurrId,
            share: share,
            asImage: asImage,
            savePdf: savePdf,
          );

      // Auto-save invoice immediately if enabled in Settings
      if (_prefAutoSaveInvoice == 'image') {
        unawaited(runInvoiceAction(asImage: true, share: false));
      } else if (_prefAutoSaveInvoice == 'pdf') {
        unawaited(runInvoiceAction(savePdf: true));
      }

      await showDialog(
        context: context,
        barrierDismissible: false,
        builder: (dCtx) => Dialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 20, 18, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 54,
                    height: 54,
                    decoration: BoxDecoration(
                      color: AppTheme.success.withOpacity(0.12),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(Icons.check_circle_rounded, color: AppTheme.success, size: 36),
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  '${isEdit ? 'تم تحديث' : 'تم حفظ'} الطلب ${orderNum.isNotEmpty ? '#$orderNum' : ''}',
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w900),
                ),
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: AppTheme.primary.withOpacity(0.06),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: AppTheme.primary.withOpacity(0.18)),
                  ),
                  child: Column(
                    children: [
                      Text(
                        cust.name,
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'الإجمالي النهائي: ${Fmt.money(snapTotal / snapRate, currency: snapCurrCode)}',
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14.5, color: AppTheme.primary),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                if (_prefAutoSaveInvoice != 'off')
                  Container(
                    margin: const EdgeInsets.only(bottom: 10),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: AppTheme.success.withOpacity(0.1),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(Icons.check_circle_outline, size: 15, color: AppTheme.success),
                        const SizedBox(width: 6),
                        Text(
                          _prefAutoSaveInvoice == 'image'
                              ? 'جارٍ الحفظ التلقائي للفاتورة كصورة في المعرض...'
                              : 'جارٍ الحفظ التلقائي للفاتورة كملف PDF في التنزيلات...',
                          style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: AppTheme.success),
                        ),
                      ],
                    ),
                  ),
                Row(
                  children: [
                    Expanded(
                      child: ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFFE07414),
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 11),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11)),
                        ),
                        icon: const Icon(Icons.save_alt_rounded, size: 18),
                        label: const Text('حفظ كصورة', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800)),
                        onPressed: () => runInvoiceAction(asImage: true, share: false),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF0F3B7A),
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 11),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11)),
                        ),
                        icon: const Icon(Icons.picture_as_pdf_rounded, size: 18),
                        label: const Text('حفظ PDF', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800)),
                        onPressed: () => runInvoiceAction(savePdf: true),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11)),
                        ),
                        icon: const Icon(Icons.print_outlined, size: 17),
                        label: const Text('طباعة', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                        onPressed: () => runInvoiceAction(),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11)),
                        ),
                        icon: const Icon(Icons.share_outlined, size: 17),
                        label: const Text('مشاركة صورة', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                        onPressed: () => runInvoiceAction(asImage: true, share: true),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                const Divider(height: 1),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF0F3B7A),
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11)),
                        ),
                        onPressed: () {
                          Navigator.pop(dCtx);
                          if (!widget.embedded && widget.initialEditOrderId != null) {
                            Navigator.of(context).pop(true);
                            return;
                          }
                          _resetForm(showToast: false);
                          if (widget.onOrderCreated != null) widget.onOrderCreated!();
                        },
                        child: Text(
                          !widget.embedded && widget.initialEditOrderId != null ? 'العودة للطلبات' : 'عرض الطلبات',
                          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11)),
                        ),
                        onPressed: () {
                          Navigator.pop(dCtx);
                          _resetForm(showToast: false);
                        },
                        child: const Text('طلب جديد', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _submitting = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('فشل حفظ الطلب: $e'), backgroundColor: AppTheme.danger));
    }
  }

  Future<void> _printOfflineOrder(OfflineOrderItem item, {bool share = false, bool asImage = false, bool savePdf = false}) async {
    final cust = item.customer;
    final phones = <String>[];
    final mp = (cust['mainPhone'] ?? '').toString().trim();
    if (mp.isNotEmpty) phones.add(mp);
    if (cust['extraPhones'] is List) {
      for (final ep in (cust['extraPhones'] as List)) {
        final s = ep.toString().trim();
        if (s.isNotEmpty) phones.add(s);
      }
    }
    final gov = (cust['governorate'] ?? '').toString().trim();
    final addr = (cust['address'] ?? '').toString().trim();
    final fullAddr = [gov, addr].where((s) => s.isNotEmpty).join(' - ');
    final rawItemsBase = item.items.map((e) {
      final qty = Fmt.toDouble(e['quantity'], 1.0);
      final unit = Fmt.toDouble(e['unitPrice'] ?? e['unit_price']);
      final disc = Fmt.toDouble(e['discount']);
      final existingDop = Fmt.toDouble(e['display_original_price'] ?? e['displayOriginalPrice']);
      final dop = existingDop > unit + 0.001
          ? existingDop
          : SmartPromoPricing.computeDisplayOriginalPrice(
              unitPrice: unit,
              manualDiscount: disc,
              enabled: item.promoDisplayEnabled,
              level: _promoLevel,
            );
      return {
        'product_id': Fmt.toInt(e['productId'] ?? e['product_id']),
        'product_name': (e['name'] ?? e['product_name'] ?? 'صنف').toString(),
        if (e['variant_id'] != null) 'variant_id': Fmt.toInt(e['variant_id']),
        if ((e['variant_label'] ?? e['variant_name'] ?? '').toString().isNotEmpty)
          'variant_label': (e['variant_label'] ?? e['variant_name']).toString(),
        if ((e['sale_mode'] ?? '').toString().isNotEmpty) 'sale_mode': e['sale_mode'].toString(),
        'quantity': qty,
        'unit_price': unit,
        'discount': disc,
        if (dop != null) 'display_original_price': dop,
        'note': (e['note'] ?? '').toString(),
        'line_total': ((unit - disc).clamp(0.0, double.infinity)) * qty,
      };
    }).toList();

    final ref = item.serverOrderId != null
        ? '#${item.serverOrderId}'
        : 'محلي-${item.localId.substring((item.localId.length - 4).clamp(0, item.localId.length))}';
    await _printOrderPdfConverted(
      title: item.status == 'synced' ? 'فاتورة طلب إنترنت' : 'فاتورة طلب (غير مزامن)',
      refNumber: ref,
      date: Fmt.dateShort(item.createdAt),
      customerName: item.customerName,
      customerPhone: phones.join(' - '),
      customerAddress: fullAddr,
      paymentMethod: item.paymentMethod,
      deliveryType: (cust['deliveryType'] ?? '').toString(),
      deliveryFeePayment: item.deliveryFeePayment,
      driverName: item.driverName,
      status: item.status == 'synced' ? 'تمت المزامنة' : 'غير مزامن',
      rawItemsBase: rawItemsBase,
      grossSubtotalBase: item.grossSubtotalBase,
      orderDiscountBase: item.orderDiscountBase,
      deliveryFeeBase: item.deliveryFeeBase,
      totalBase: item.totalBase,
      paidBase: item.paidBase > 0 ? item.paidBase : null,
      notes: item.notes,
      driverNotes: item.driverNotes,
      currencyId: item.currencyId,
      share: share,
      asImage: asImage,
      savePdf: savePdf,
    );
  }

  void _loadOfflineOrderForEdit(OfflineOrderItem item) {
    _resetForm(showToast: false);
    setState(() {
      _editingOfflineLocalId = item.localId;
      _currencyId = item.currencyId ?? _currencyId;
      _customer = _SelectedCustomer.fromJson(item.customer);
      for (final e in item.items) {
        _items.add(_OrderLine.fromJson(e));
      }
      _discountCtrl.text = item.discountText;
      _orderDiscountType = item.discountType;
      _promoDisplayEnabled = item.promoDisplayEnabled || SmartPromoPricing.isPromoEnabledFromRecord(null, item.items);
      _deliveryFeeCtrl.text = item.deliveryFeeText;
      _deliveryFeePayment = item.deliveryFeePayment;
      _paymentMethod = item.paymentMethod;
      _walletId = item.walletId ?? _walletId;
      _prepaidWalletCtrl.text = item.prepaidWalletAmount > 0 ? item.prepaidWalletAmount.toStringAsFixed(2) : '0';
      _remainingCashCtrl.text = item.prepaidCashAmount > 0 ? item.prepaidCashAmount.toStringAsFixed(2) : '0';
      _driverId = item.driverId;
      final qNote = item.notes.trim();
      final qDrv = item.driverNotes.trim();
      _notesCtrl.text = (qNote.isNotEmpty && qDrv.isNotEmpty) ? '$qNote\n$qDrv' : (qNote.isNotEmpty ? qNote : qDrv);
      _orderImages
        ..clear()
        ..addAll(item.orderImages);
    });
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('تم تحميل الطلب المحلي للتعديل'), backgroundColor: AppTheme.warning),
    );
  }

  Future<void> _openOfflineOrdersModal() async {
    final queue = OfflineOrderQueue.instance;
    final api = ApiClient.instance;
    final cacheAge = await api.cacheAgeLabel(_prefShowArchived ? 'products_catalog_all' : 'products_catalog');
    if (!mounted) return;
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) => ListenableBuilder(
        listenable: Listenable.merge([queue, api]),
        builder: (ctx, _) {
          final all = queue.allItems;
          final routeColor = ServerRouteChipButton.routeSolidColor(api.activeRoute);
          return DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.78,
            maxChildSize: 0.94,
            builder: (_, scrollCtrl) => Padding(
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 16),
              child: Column(
                children: [
                  Row(
                    children: [
                      const Icon(Icons.cloud_sync_outlined, color: AppTheme.primary),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'طابور المزامنة والاتصال (${queue.pendingCount} بانتظار الرفع)',
                          style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 15),
                        ),
                      ),
                      IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(ctx)),
                    ],
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    decoration: BoxDecoration(
                      color: routeColor.withOpacity(0.1),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: routeColor.withOpacity(0.4)),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          ServerRouteChipButton.routeIcon(api.activeRoute),
                          size: 18,
                          color: routeColor,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(api.activeRouteLabel, style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5, color: routeColor)),
                              if (cacheAge != null)
                                Text('نسخة المنتجات المحلية: $cacheAge (${_products.length} منتج)', style: const TextStyle(fontSize: 11, color: Colors.grey)),
                            ],
                          ),
                        ),
                        TextButton(
                          onPressed: api.isResolvingRoute
                              ? null
                              : () async {
                                  await api.resolveBestConnection(allowSubnetScan: true, silent: false);
                                },
                          child: Text(api.isResolvingRoute ? 'فحص...' : 'فحص الشبكة', style: const TextStyle(fontSize: 11.5)),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: ElevatedButton.icon(
                          icon: queue.isSyncing
                              ? const SizedBox(width: 15, height: 15, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                              : const Icon(Icons.sync, size: 18),
                          label: Text(queue.isSyncing ? 'جاري المزامنة...' : 'مزامنة الكل الآن'),
                          onPressed: (queue.isSyncing || queue.pendingCount == 0)
                              ? null
                              : () async {
                                  final r = await queue.syncAll(includeFailed: true);
                                  if (mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text('تمت مزامنة ${r.syncedCount} طلب — المتبقي: ${r.remainingCount}'),
                                        backgroundColor: r.syncedCount > 0 ? AppTheme.success : AppTheme.warning,
                                      ),
                                    );
                                  }
                                },
                        ),
                      ),
                      if (queue.syncedItems.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        OutlinedButton(
                          onPressed: () => queue.clearSynced(),
                          child: const Text('مسح المكتمل'),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 8),
                  Expanded(
                    child: all.isEmpty
                        ? const Center(child: Text('لا توجد طلبات في الطابور المحلي حالياً', style: TextStyle(color: Colors.grey)))
                        : ListView.separated(
                            controller: scrollCtrl,
                            itemCount: all.length,
                            separatorBuilder: (_, __) => const SizedBox(height: 6),
                            itemBuilder: (_, i) {
                              final item = all[i];
                              final isSynced = item.status == 'synced';
                              final isFailed = item.status == 'failed';
                              final isSyncingItem = item.status == 'syncing';
                              final stColor = isSynced
                                  ? AppTheme.success
                                  : (isFailed ? AppTheme.danger : (isSyncingItem ? AppTheme.primary : AppTheme.warning));
                              final stText = isSynced
                                  ? 'تمت المزامنة ${item.serverOrderId != null ? '#${item.serverOrderId}' : ''}'
                                  : (isFailed ? 'فشل' : (isSyncingItem ? 'جاري الرفع...' : 'غير مزامن'));
                              return Card(
                                child: Padding(
                                  padding: const EdgeInsets.all(10),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Expanded(
                                            child: Text(
                                              item.customerName,
                                              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5),
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                          Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                            decoration: BoxDecoration(
                                              color: stColor.withOpacity(0.12),
                                              borderRadius: BorderRadius.circular(10),
                                            ),
                                            child: Text(stText, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: stColor)),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 3),
                                      Row(
                                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                        children: [
                                          Text('${item.customerPhone} | الأصناف: ${item.items.length}',
                                              style: const TextStyle(fontSize: 11.5, color: Colors.grey)),
                                          Text(
                                            Fmt.money(item.totalBase / item.exchangeRate, currency: item.currencyCode),
                                            style: const TextStyle(fontWeight: FontWeight.w900, color: AppTheme.primary),
                                          ),
                                        ],
                                      ),
                                      if (item.lastError != null && item.lastError!.isNotEmpty && !isSynced) ...[
                                        const SizedBox(height: 4),
                                        Text(item.lastError!, style: const TextStyle(fontSize: 11, color: AppTheme.danger)),
                                      ],
                                      const SizedBox(height: 6),
                                      Row(
                                        children: [
                                          OutlinedButton.icon(
                                            icon: const Icon(Icons.print, size: 15),
                                            label: const Text('طباعة', style: TextStyle(fontSize: 11.5)),
                                            onPressed: () => _printOfflineOrder(item),
                                          ),
                                          const SizedBox(width: 6),
                                          if (!isSynced && !isSyncingItem) ...[
                                            ElevatedButton.icon(
                                              icon: const Icon(Icons.edit, size: 15),
                                              label: const Text('تعديل', style: TextStyle(fontSize: 11.5)),
                                              onPressed: () {
                                                Navigator.pop(ctx);
                                                _loadOfflineOrderForEdit(item);
                                              },
                                            ),
                                            const SizedBox(width: 6),
                                            IconButton(
                                              tooltip: 'حذف',
                                              icon: const Icon(Icons.delete_outline, color: AppTheme.danger),
                                              onPressed: () => queue.remove(item.localId),
                                            ),
                                          ],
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

  Widget _statusBadge(String text, Color color, IconData icon) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: color.withOpacity(0.12),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: color.withOpacity(0.35), width: 0.7),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 11, color: color),
            const SizedBox(width: 3),
            Text(text, style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: color)),
          ],
        ),
      );

  String _walletBalanceSummary(int? walletId) {
    if (walletId == null) return '';
    final match = _wallets.where((w) => Fmt.toInt(w['id']) == walletId).toList();
    if (match.isEmpty) return '';
    final w = match.first;
    if (w['balances'] is List && (w['balances'] as List).isNotEmpty) {
      return (w['balances'] as List).map((b) => '${b['code'] ?? ''}: ${Fmt.money(b['balance'], symbol: '')}').join(' | ');
    }
    return Fmt.money(w['balance']);
  }

  @override
  Widget build(BuildContext context) {
    final matches = _searchMatches;
    final safeDriverId = _drivers.any((d) => Fmt.toInt(d['id']) == _driverId) ? _driverId : null;
    final safeWalletId = _wallets.any((w) => Fmt.toInt(w['id']) == _walletId) ? _walletId : null;
    final safeCurrId = _currencies.any((c) => Fmt.toInt(c['id']) == _currencyId) ? _currencyId : null;
    final rate = _orderRate;

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        leading: widget.embedded && widget.onOpenDrawer != null
            ? IconButton(
                tooltip: 'القائمة الجانبية',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.menu),
                onPressed: widget.onOpenDrawer,
              )
            : null,
        title: Text(
          _editingOfflineLocalId != null
              ? 'تعديل محلي'
              : (_editingOrderId != null ? 'تعديل #$_editingOrderId' : 'إنشاء طلب'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
        ),
        actions: [
          ListenableBuilder(
            listenable: OfflineOrderQueue.instance,
            builder: (_, __) => ServerRouteChipButton(
              compact: true,
              pendingOfflineCount: OfflineOrderQueue.instance.pendingCount,
              onOpenOfflineQueue: _openOfflineOrdersModal,
              onServerChanged: () => _loadData(forceSettings: true),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 2),
            child: InkWell(
              borderRadius: BorderRadius.circular(18),
              onTap: () {
                setState(() => _promoDisplayEnabled = !_promoDisplayEnabled);
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    duration: const Duration(seconds: 2),
                    content: Text(
                      _promoDisplayEnabled
                          ? 'تم تفعيل «عرض التوفير» لهذا الطلب'
                          : 'تم إيقاف «عرض التوفير» لهذا الطلب',
                    ),
                    backgroundColor: _promoDisplayEnabled ? const Color(0xFF16A34A) : Colors.blueGrey,
                  ),
                );
              },
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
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
                      size: 12,
                      color: Colors.white,
                    ),
                    const SizedBox(width: 3),
                    const Text(
                      'التوفير',
                      style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: Colors.white),
                    ),
                  ],
                ),
              ),
            ),
          ),
          IconButton(
            tooltip: 'إعدادات شاشة الطلب',
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.all(4),
            constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
            icon: const Icon(Icons.tune, size: 21),
            onPressed: _openSettingsSheet,
          ),
          IconButton(
            tooltip: 'تحديث',
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.all(4),
            constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
            icon: const Icon(Icons.refresh, size: 21),
            onPressed: () => _loadData(forceSettings: true),
          ),
          const NotificationBellButton(),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                // ---- Inline Live Barcode Camera (above search bar) ----
                if (_inlineCamOpen) _buildInlineCameraBox(),

                // ---- Top Clean Search Bar + Camera + Quick Add Product ----
                Container(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
                  decoration: BoxDecoration(
                    color: Theme.of(context).cardColor,
                    boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.04), blurRadius: 6, offset: const Offset(0, 2))],
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _searchCtrl,
                          onChanged: (_) => setState(() {}),
                          decoration: InputDecoration(
                            hintText: 'ابحث عن منتج أو باركود...',
                            prefixIcon: const Icon(Icons.search, size: 20),
                            isDense: true,
                            contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                            suffixIcon: _searchCtrl.text.isNotEmpty
                                ? IconButton(
                                    icon: const Icon(Icons.clear, size: 18),
                                    onPressed: () {
                                      _searchCtrl.clear();
                                      setState(() {});
                                    },
                                  )
                                : null,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      IconButton.filled(
                        style: _inlineCamOpen
                            ? IconButton.styleFrom(backgroundColor: Colors.red.shade600, foregroundColor: Colors.white)
                            : null,
                        tooltip: _inlineCamOpen ? 'إغلاق قارئ الباركود' : 'مسح باركود',
                        onPressed: _toggleInlineCamera,
                        icon: Icon(_inlineCamOpen ? Icons.videocam_off_rounded : Icons.qr_code_scanner, size: 20),
                      ),
                      const SizedBox(width: 6),
                      FilledButton.tonalIcon(
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                          backgroundColor: AppTheme.success.withOpacity(0.14),
                          foregroundColor: AppTheme.success,
                        ),
                        onPressed: _openQuickAddProductModal,
                        icon: const Icon(Icons.add, size: 18),
                        label: const Text('صنف', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5)),
                      ),
                    ],
                  ),
                ),

                // ---- Scrollable Body ----
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(12, 10, 12, 16),
                    children: [
                      // Editing Mode Banner
                      if (_editingOrderId != null)
                        Container(
                          margin: const EdgeInsets.only(bottom: 10),
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                          decoration: BoxDecoration(
                            color: Colors.amber.withOpacity(0.16),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: Colors.amber.shade700),
                          ),
                          child: Row(
                            children: [
                              const Icon(Icons.edit_note, color: Colors.amber),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'وضع تعديل الطلب #$_editingOrderId (${_editingOrderStatus ?? ''})',
                                  style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13),
                                ),
                              ),
                              TextButton(onPressed: _resetForm, child: const Text('إلغاء التعديل')),
                            ],
                          ),
                        ),

                      // Live Search Dropdown Card (ONLY shown when typing -> zero crowding!)
                      if (_searchCtrl.text.trim().isNotEmpty)
                        Card(
                          margin: const EdgeInsets.only(bottom: 10),
                          elevation: 3,
                          child: matches.isEmpty
                              ? const Padding(
                                  padding: EdgeInsets.all(16),
                                  child: Center(child: Text('لا توجد منتجات مطابقة', style: TextStyle(color: Colors.grey))),
                                )
                              : ConstrainedBox(
                                  constraints: const BoxConstraints(maxHeight: 260),
                                  child: ListView.separated(
                                    shrinkWrap: true,
                                    itemCount: matches.length,
                                    separatorBuilder: (_, __) => const Divider(height: 1),
                                    itemBuilder: (_, i) {
                                      final p = matches[i];
                                      final stock = _productStock(p);
                                      final priceDisp = Fmt.toDouble(p['sell_price'] ?? p['price']) / rate;
                                      final isInv = _isTruthyFlag(p['inventory_verified'] ?? p['is_stock_checked']);
                                      final isBar = _isTruthyFlag(p['barcode_verified']);
                                      final isArch = _isTruthyFlag(p['is_archived']);
                                      return InkWell(
                                        onTap: () => _addProduct(p),
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                                          child: Row(
                                            children: [
                                              InkWell(
                                                borderRadius: BorderRadius.circular(8),
                                                onTap: () => _updateExistingProductImage(p),
                                                child: Tooltip(
                                                  message: 'إضافة / تغيير صورة المنتج',
                                                  child: _buildProductImageWidget(
                                                    (p['image_url'] ?? p['image'] ?? '').toString(),
                                                    size: 42,
                                                  ),
                                                ),
                                              ),
                                              const SizedBox(width: 10),
                                              Expanded(
                                                child: Column(
                                                  crossAxisAlignment: CrossAxisAlignment.start,
                                                  children: [
                                                    Row(
                                                      children: [
                                                        Flexible(
                                                          child: Text(
                                                            (p['name'] ?? '').toString(),
                                                            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
                                                            maxLines: 1,
                                                            overflow: TextOverflow.ellipsis,
                                                          ),
                                                        ),
                                                        if (isTruthyFlag(p['is_set']) || isBundleProduct(p)) ...[
                                                          const SizedBox(width: 6),
                                                          ProductTypeBadge(product: p, compact: true),
                                                        ],
                                                      ],
                                                    ),
                                                    const SizedBox(height: 3),
                                                    Wrap(
                                                      spacing: 5,
                                                      runSpacing: 3,
                                                      children: [
                                                        Text(
                                                          'المخزون: ${Fmt.qty(stock)}',
                                                          style: TextStyle(
                                                            fontSize: 11,
                                                            fontWeight: FontWeight.w700,
                                                            color: stock > 0 ? AppTheme.success : AppTheme.danger,
                                                          ),
                                                        ),
                                                        if (isInv) _statusBadge('مجرود', AppTheme.success, Icons.fact_check),
                                                        if (isBar) _statusBadge('موثق', AppTheme.primary, Icons.verified),
                                                        if (isArch) _statusBadge('مؤرشف', Colors.deepOrange, Icons.archive),
                                                      ],
                                                    ),
                                                  ],
                                                ),
                                              ),
                                              Text(
                                                '${Fmt.money(priceDisp, symbol: '')} $_orderCurrCode',
                                                style: const TextStyle(fontWeight: FontWeight.w900, color: AppTheme.primary),
                                              ),
                                            ],
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                                ),
                        ),

                      _buildActiveStoreOrderSection(),

                      // ---- Interactive Customer Card (Opens Modal on Tap!) ----
                      InkWell(
                        borderRadius: BorderRadius.circular(14),
                        onTap: _openCustomerModal,
                        child: Container(
                          padding: const EdgeInsets.all(12),
                          margin: const EdgeInsets.only(bottom: 10),
                          decoration: BoxDecoration(
                            color: _customer != null ? AppTheme.success.withOpacity(0.08) : Theme.of(context).cardColor,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: _customer != null ? AppTheme.success : Colors.grey.withOpacity(0.35),
                              width: _customer != null ? 1.5 : 1.1,
                            ),
                          ),
                          child: _customer == null
                              ? Row(
                                  children: [
                                    CircleAvatar(
                                      backgroundColor: AppTheme.primary.withOpacity(0.1),
                                      child: const Icon(Icons.person_add_alt_1, color: AppTheme.primary),
                                    ),
                                    const SizedBox(width: 12),
                                    const Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text('تحديد عميل للطلب', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14.5)),
                                          Text('اضغط لاختيار عميل مسجل أو لصق رقم جديد', style: TextStyle(fontSize: 11.5, color: Colors.grey)),
                                        ],
                                      ),
                                    ),
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                      decoration: BoxDecoration(color: AppTheme.primary, borderRadius: BorderRadius.circular(8)),
                                      child: const Text('+ اختيار', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 12)),
                                    ),
                                  ],
                                )
                              : Row(
                                  children: [
                                    const CircleAvatar(
                                      backgroundColor: AppTheme.success,
                                      child: Icon(Icons.person_outline, color: Colors.white),
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Row(
                                            children: [
                                              Flexible(
                                                child: Text(
                                                  _customer!.name,
                                                  style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14.5),
                                                  overflow: TextOverflow.ellipsis,
                                                ),
                                              ),
                                              const SizedBox(width: 6),
                                              Container(
                                                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                                decoration: BoxDecoration(
                                                  color: AppTheme.success.withOpacity(0.18),
                                                  borderRadius: BorderRadius.circular(6),
                                                ),
                                                child: Text(_customer!.deliveryType,
                                                    style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: AppTheme.success)),
                                              ),
                                            ],
                                          ),
                                          const SizedBox(height: 3),
                                          Text(
                                            '${_customer!.mainPhone}  |  ${_customer!.governorate} - ${_customer!.address}',
                                            style: const TextStyle(fontSize: 12, color: Colors.grey),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ],
                                      ),
                                    ),
                                    IconButton(
                                      tooltip: 'تعديل العميل',
                                      icon: const Icon(Icons.edit_outlined, size: 20, color: AppTheme.success),
                                      onPressed: _openCustomerModal,
                                    ),
                                    IconButton(
                                      tooltip: 'إزالة العميل',
                                      icon: const Icon(Icons.close, size: 20, color: AppTheme.danger),
                                      onPressed: () => setState(() => _customer = null),
                                    ),
                                  ],
                                ),
                        ),
                      ),

                      // ---- Cart Section ----
                      Card(
                        margin: const EdgeInsets.only(bottom: 10),
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  const Icon(Icons.shopping_basket_outlined, color: AppTheme.primary, size: 20),
                                  const SizedBox(width: 6),
                                  Text('السلة (${_items.length})', style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 15)),
                                  const Spacer(),
                                  if (_syncingProducts)
                                    const Text('جاري مزامنة الأصناف...', style: TextStyle(fontSize: 10.5, color: AppTheme.primary))
                                  else if (_items.isNotEmpty)
                                    const Text('اضغط على الصنف للخصم والملاحظة', style: TextStyle(fontSize: 10.5, color: Colors.grey)),
                                ],
                              ),
                              const SizedBox(height: 8),
                              if (_items.isEmpty)
                                Padding(
                                  padding: const EdgeInsets.symmetric(vertical: 20),
                                  child: Center(
                                    child: Column(
                                      children: [
                                        Icon(Icons.shopping_bag_outlined, size: 36, color: Colors.grey.shade400),
                                        const SizedBox(height: 6),
                                        const Text('السلة فارغة - ابحث بالأعلى أو امسح باركود', style: TextStyle(color: Colors.grey, fontSize: 13)),
                                      ],
                                    ),
                                  ),
                                )
                              else
                                ListView.separated(
                                  shrinkWrap: true,
                                  physics: const NeverScrollableScrollPhysics(),
                                  itemCount: _items.length,
                                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                                  itemBuilder: (_, idx) {
                                    final it = _items[idx];
                                    return InkWell(
                                      borderRadius: BorderRadius.circular(10),
                                      onTap: () => _openEditCartItemSheet(idx),
                                      child: Container(
                                        padding: const EdgeInsets.all(9),
                                        decoration: BoxDecoration(
                                          color: Theme.of(context).colorScheme.surfaceContainerHighest.withOpacity(0.28),
                                          borderRadius: BorderRadius.circular(10),
                                        ),
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Row(
                                              crossAxisAlignment: CrossAxisAlignment.start,
                                              children: [
                                                Expanded(
                                                  child: Column(
                                                    crossAxisAlignment: CrossAxisAlignment.start,
                                                    children: [
                                                      Text(it.name, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5)),
                                                      VariantChipBadge(variantLabel: it.variantLabel, saleMode: it.saleMode),
                                                      if (it.isInventoried || it.isBarcodeVerified || it.isArchived) ...[
                                                        const SizedBox(height: 3),
                                                        Wrap(
                                                          spacing: 4,
                                                          children: [
                                                            if (it.isInventoried) _statusBadge('مجرود', AppTheme.success, Icons.fact_check),
                                                            if (it.isBarcodeVerified) _statusBadge('موثق', AppTheme.primary, Icons.verified),
                                                            if (it.isArchived) _statusBadge('مؤرشف', Colors.deepOrange, Icons.archive),
                                                          ],
                                                        ),
                                                      ],
                                                    ],
                                                  ),
                                                ),
                                                InkWell(
                                                  borderRadius: BorderRadius.circular(20),
                                                  onTap: () => _removeItemAt(idx),
                                                  child: Container(
                                                    padding: const EdgeInsets.all(4),
                                                    decoration: BoxDecoration(color: AppTheme.danger.withOpacity(0.12), shape: BoxShape.circle),
                                                    child: const Icon(Icons.close, size: 16, color: AppTheme.danger),
                                                  ),
                                                ),
                                              ],
                                            ),
                                            const SizedBox(height: 8),
                                            Row(
                                              children: [
                                                Expanded(
                                                  child: Column(
                                                    crossAxisAlignment: CrossAxisAlignment.start,
                                                    children: [
                                                      Text('${Fmt.money(it.unitPrice / rate, symbol: '')} $_orderCurrCode',
                                                          style: const TextStyle(fontSize: 11.5, color: Colors.grey)),
                                                      if (it.discount > 0)
                                                        Text(
                                                          'خصم: -${Fmt.money(it.totalDiscount / rate, symbol: '')}',
                                                          style: const TextStyle(fontSize: 11, color: AppTheme.danger, fontWeight: FontWeight.w700),
                                                        )
                                                      else if (_promoDisplayEnabled)
                                                        Builder(builder: (_) {
                                                          final dop = SmartPromoPricing.computeDisplayOriginalPrice(
                                                            unitPrice: it.unitPrice,
                                                            manualDiscount: it.discount,
                                                            enabled: _promoDisplayEnabled,
                                                            level: _promoLevel,
                                                          );
                                                          if (dop == null) return const SizedBox.shrink();
                                                          return Text(
                                                            'للزبون: ${Fmt.money(dop / rate, symbol: '')} ← توفير ${Fmt.money((dop - it.unitPrice) / rate, symbol: '')}',
                                                            style: const TextStyle(
                                                              fontSize: 10.8,
                                                              color: Color(0xFF15803D),
                                                              fontWeight: FontWeight.w700,
                                                            ),
                                                          );
                                                        }),
                                                    ],
                                                  ),
                                                ),
                                                // Centered standalone quantity control
                                                Container(
                                                  decoration: BoxDecoration(
                                                    color: Theme.of(context).cardColor,
                                                    borderRadius: BorderRadius.circular(22),
                                                    border: Border.all(color: AppTheme.primary.withOpacity(0.3)),
                                                  ),
                                                  child: Row(
                                                    mainAxisSize: MainAxisSize.min,
                                                    children: [
                                                      InkWell(
                                                        onTap: () {
                                                          if (it.quantity > 1) {
                                                            setState(() => it.quantity -= 1);
                                                            _recalcMixedFromWallet();
                                                            _scheduleAutoDraft();
                                                          } else {
                                                            _removeItemAt(idx);
                                                          }
                                                        },
                                                        child: const Padding(
                                                          padding: EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                                          child: Icon(Icons.remove, size: 16, color: AppTheme.danger),
                                                        ),
                                                      ),
                                                      InkWell(
                                                        onTap: () => _openEditCartItemSheet(idx),
                                                        child: Padding(
                                                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                                                          child: Text(Fmt.qty(it.quantity), style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14)),
                                                        ),
                                                      ),
                                                      InkWell(
                                                        onTap: () {
                                                          setState(() => it.quantity += 1);
                                                          _recalcMixedFromWallet();
                                                          _scheduleAutoDraft();
                                                        },
                                                        child: const Padding(
                                                          padding: EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                                          child: Icon(Icons.add, size: 16, color: AppTheme.success),
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                                Expanded(
                                                  child: Column(
                                                    crossAxisAlignment: CrossAxisAlignment.end,
                                                    children: [
                                                      Text(
                                                        '${Fmt.money(it.netTotal / rate, symbol: '')} $_orderCurrCode',
                                                        style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 13.5, color: AppTheme.primary),
                                                      ),
                                                      const Text('تعديل / خصم', style: TextStyle(fontSize: 10, color: AppTheme.primary)),
                                                    ],
                                                  ),
                                                ),
                                              ],
                                            ),
                                            if (it.note.isNotEmpty) ...[
                                              const SizedBox(height: 6),
                                              Container(
                                                width: double.infinity,
                                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                                decoration: BoxDecoration(
                                                  color: Colors.amber.withOpacity(0.14),
                                                  borderRadius: BorderRadius.circular(6),
                                                ),
                                                child: Text(
                                                  'ملاحظة الصنف: ${it.note}',
                                                  style: TextStyle(fontSize: 11.5, color: Colors.amber.shade900, fontWeight: FontWeight.w600),
                                                ),
                                              ),
                                            ],
                                          ],
                                        ),
                                      ),
                                    );
                                  },
                                ),
                            ],
                          ),
                        ),
                      ),

                      // ---- Payment, Currency, Discounts, Delivery & Notes Card ----
                      Card(
                        margin: const EdgeInsets.only(bottom: 10),
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            children: [
                              // Currency & Driver Row
                              Row(
                                children: [
                                  if (_currencies.isNotEmpty) ...[
                                    Expanded(
                                      child: DropdownButtonFormField<int?>(
                                        value: safeCurrId,
                                        decoration: const InputDecoration(labelText: 'العملة', isDense: true),
                                        items: _currencies
                                            .map((c) => DropdownMenuItem<int?>(
                                                  value: Fmt.toInt(c['id']),
                                                  child: Text('${c['code'] ?? ''} (${Fmt.qty(c['rate_to_base'])})', overflow: TextOverflow.ellipsis),
                                                ))
                                            .toList(),
                                        onChanged: (v) {
                                          setState(() => _currencyId = v);
                                          _recalcMixedFromWallet();
                                        },
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                  ],
                                  Expanded(
                                    child: DropdownButtonFormField<int?>(
                                      value: safeDriverId,
                                      decoration: const InputDecoration(labelText: 'المندوب (اختياري)', isDense: true),
                                      items: [
                                        const DropdownMenuItem<int?>(value: null, child: Text('بدون مندوب')),
                                        ..._drivers.map((d) => DropdownMenuItem<int?>(
                                              value: Fmt.toInt(d['id']),
                                              child: Text((d['name'] ?? '').toString(), overflow: TextOverflow.ellipsis),
                                            )),
                                      ],
                                      onChanged: (v) {
                                        setState(() => _driverId = v);
                                        if (_prefRememberDriver) {
                                          unawaited(_saveLastDriver(v));
                                        }
                                      },
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              // Delivery Fee + Payment Mode
                              Row(
                                children: [
                                  Expanded(
                                    child: TextField(
                                      controller: _deliveryFeeCtrl,
                                      textDirection: TextDirection.ltr,
                                      textAlign: TextAlign.right,
                                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                      onChanged: (_) {
                                        setState(() {});
                                        _recalcMixedFromWallet();
                                      },
                                      decoration: InputDecoration(labelText: 'رسوم التوصيل ($_orderCurrCode)', hintText: '0', isDense: true),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: DropdownButtonFormField<String>(
                                      value: const ['مع الطلب', 'عند الاستلام'].contains(_deliveryFeePayment) ? _deliveryFeePayment : 'مع الطلب',
                                      decoration: const InputDecoration(labelText: 'دفع الرسوم', isDense: true),
                                      items: const [
                                        DropdownMenuItem(value: 'مع الطلب', child: Text('مع الطلب')),
                                        DropdownMenuItem(value: 'عند الاستلام', child: Text('عند الاستلام')),
                                      ],
                                      onChanged: (v) {
                                        if (v != null) {
                                          setState(() => _deliveryFeePayment = v);
                                          _recalcMixedFromWallet();
                                        }
                                      },
                                    ),
                                  ),
                                ],
                              ),
                              // Order-Level Discount
                              if (_prefShowDiscount) ...[
                                const SizedBox(height: 8),
                                Row(
                                  children: [
                                    Expanded(
                                      flex: 2,
                                      child: TextField(
                                        controller: _discountCtrl,
                                        textDirection: TextDirection.ltr,
                                        textAlign: TextAlign.right,
                                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                        onChanged: (_) {
                                          setState(() {});
                                          _recalcMixedFromWallet();
                                        },
                                        decoration: InputDecoration(
                                          labelText: _orderDiscountType == 'fixed' ? 'خصم إجمالي ثابت ($_orderCurrCode)' : 'خصم إجمالي نسبة (%)',
                                          hintText: '0',
                                          isDense: true,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: DropdownButtonFormField<String>(
                                        value: _orderDiscountType,
                                        decoration: const InputDecoration(labelText: 'النوع', isDense: true),
                                        items: const [
                                          DropdownMenuItem(value: 'fixed', child: Text('ثابت')),
                                          DropdownMenuItem(value: 'percentage', child: Text('نسبة %')),
                                        ],
                                        onChanged: (v) {
                                          if (v != null) {
                                            setState(() => _orderDiscountType = v);
                                            _recalcMixedFromWallet();
                                          }
                                        },
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                              const SizedBox(height: 8),
                              DropdownButtonFormField<String>(
                                value: const ['عند الاستلام', 'مدفوع مسبقاً (محفظة)', 'مدفوع مسبقاً (مختلط)'].contains(_paymentMethod) ? _paymentMethod : 'عند الاستلام',
                                decoration: const InputDecoration(labelText: 'طريقة الدفع', isDense: true),
                                items: const [
                                  DropdownMenuItem(value: 'عند الاستلام', child: Text('الدفع عند الاستلام')),
                                  DropdownMenuItem(value: 'مدفوع مسبقاً (محفظة)', child: Text('مدفوع مسبقاً (محفظة)')),
                                  DropdownMenuItem(value: 'مدفوع مسبقاً (مختلط)', child: Text('مختلط (محفظة مسبق + باقي عند الموصل)')),
                                ],
                                onChanged: (v) {
                                  if (v != null) {
                                    setState(() => _paymentMethod = v);
                                    _recalcMixedFromWallet();
                                  }
                                },
                              ),
                              if (_paymentMethod != 'عند الاستلام') ...[
                                const SizedBox(height: 8),
                                DropdownButtonFormField<int?>(
                                  value: safeWalletId,
                                  decoration: const InputDecoration(labelText: 'المحفظة *', isDense: true),
                                  items: _wallets
                                      .map((w) => DropdownMenuItem<int?>(
                                            value: Fmt.toInt(w['id']),
                                            child: Text((w['name'] ?? '').toString()),
                                          ))
                                      .toList(),
                                  onChanged: (v) => setState(() => _walletId = v),
                                ),
                                if (safeWalletId != null)
                                  Align(
                                    alignment: Alignment.centerRight,
                                    child: Padding(
                                      padding: const EdgeInsets.only(top: 4),
                                      child: Text(
                                        'أرصدة المحفظة: ${_walletBalanceSummary(safeWalletId)}',
                                        style: const TextStyle(fontSize: 11, color: Colors.grey),
                                      ),
                                    ),
                                  ),
                                if (_paymentMethod == 'مدفوع مسبقاً (مختلط)') ...[
                                  const SizedBox(height: 8),
                                  Row(
                                    children: [
                                      Expanded(
                                        child: TextField(
                                          controller: _prepaidWalletCtrl,
                                          textDirection: TextDirection.ltr,
                                          textAlign: TextAlign.right,
                                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                          onChanged: (_) => setState(() => _recalcMixedFromWallet()),
                                          decoration: InputDecoration(labelText: 'مدفوع محفظة ($_orderCurrCode)', isDense: true),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: TextField(
                                          controller: _remainingCashCtrl,
                                          textDirection: TextDirection.ltr,
                                          textAlign: TextAlign.right,
                                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                          onChanged: (_) => setState(() => _recalcMixedFromCash()),
                                          decoration: InputDecoration(labelText: 'الباقي عند الموصل ($_orderCurrCode)', isDense: true),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ],
                              const SizedBox(height: 8),
                              TextField(
                                controller: _notesCtrl,
                                maxLines: 3,
                                minLines: 2,
                                decoration: const InputDecoration(
                                  labelText: 'ملاحظات الطلب',
                                  hintText: 'اكتب أي ملاحظة على الطلب أو التوصيل...',
                                  isDense: true,
                                  prefixIcon: Icon(Icons.notes_rounded, size: 19, color: AppTheme.primary),
                                ),
                              ),
                              const SizedBox(height: 10),
                              // ---- Order Photos (Colors / Models / Notes) ----
                              Container(
                                width: double.infinity,
                                padding: const EdgeInsets.all(10),
                                decoration: BoxDecoration(
                                  color: AppTheme.primary.withOpacity(0.05),
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(color: AppTheme.primary.withOpacity(0.22)),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        const Icon(Icons.photo_camera_back_outlined, size: 18, color: AppTheme.primary),
                                        const SizedBox(width: 6),
                                        Expanded(
                                          child: Text(
                                            'صور الألوان والملاحظات (${_orderImages.length})',
                                            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5),
                                          ),
                                        ),
                                        OutlinedButton.icon(
                                          style: OutlinedButton.styleFrom(
                                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                            visualDensity: VisualDensity.compact,
                                          ),
                                          icon: const Icon(Icons.camera_alt_outlined, size: 15),
                                          label: const Text('كاميرا', style: TextStyle(fontSize: 11.5)),
                                          onPressed: () => _pickOrderImages(ImageSource.camera),
                                        ),
                                        const SizedBox(width: 6),
                                        OutlinedButton.icon(
                                          style: OutlinedButton.styleFrom(
                                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                            visualDensity: VisualDensity.compact,
                                          ),
                                          icon: const Icon(Icons.photo_library_outlined, size: 15),
                                          label: const Text('المعرض', style: TextStyle(fontSize: 11.5)),
                                          onPressed: () => _pickOrderImages(ImageSource.gallery),
                                        ),
                                      ],
                                    ),
                                    if (_orderImages.isEmpty)
                                      const Padding(
                                        padding: EdgeInsets.only(top: 4),
                                        child: Text(
                                          'أرفق صور الألوان أو الموديلات المطلوبة لتظهر للمندوب وفي تفاصيل الطلب.',
                                          style: TextStyle(fontSize: 11, color: Colors.grey),
                                        ),
                                      )
                                    else ...[
                                      const SizedBox(height: 8),
                                      SizedBox(
                                        height: 76,
                                        child: ListView.separated(
                                          scrollDirection: Axis.horizontal,
                                          itemCount: _orderImages.length,
                                          separatorBuilder: (_, __) => const SizedBox(width: 8),
                                          itemBuilder: (_, idx) {
                                            final img = _orderImages[idx];
                                            return Stack(
                                              clipBehavior: Clip.none,
                                              children: [
                                                InkWell(
                                                  borderRadius: BorderRadius.circular(10),
                                                  onTap: () => _openImagePreviewDialog(img, orderImageIndex: idx),
                                                  child: _buildProductImageWidget(img, size: 70),
                                                ),
                                                Positioned(
                                                  top: -4,
                                                  left: -4,
                                                  child: InkWell(
                                                    onTap: () {
                                                      setState(() => _orderImages.removeAt(idx));
                                                      _scheduleAutoDraft();
                                                    },
                                                    child: Container(
                                                      padding: const EdgeInsets.all(2),
                                                      decoration: const BoxDecoration(
                                                        color: AppTheme.danger,
                                                        shape: BoxShape.circle,
                                                      ),
                                                      child: const Icon(Icons.close, size: 14, color: Colors.white),
                                                    ),
                                                  ),
                                                ),
                                                Positioned(
                                                  bottom: -2,
                                                  right: -2,
                                                  child: InkWell(
                                                    onTap: () => _annotateOrderImage(idx),
                                                    child: Container(
                                                      padding: const EdgeInsets.all(4),
                                                      decoration: BoxDecoration(
                                                        color: AppTheme.primary,
                                                        shape: BoxShape.circle,
                                                        border: Border.all(color: Colors.white, width: 1.5),
                                                      ),
                                                      child: const Icon(Icons.edit, size: 12, color: Colors.white),
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            );
                                          },
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),

                      // ---- Totals & Expected Profit Summary Card ----
                      Card(
                        color: AppTheme.primary.withOpacity(0.05),
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            children: [
                              _sumRow('المجموع قبل الخصم', '${Fmt.money(_grossSubtotalBase / rate, symbol: '')} $_orderCurrCode'),
                              if (_totalItemDiscountsBase > 0)
                                _sumRow('إجمالي خصم المنتجات', '- ${Fmt.money(_totalItemDiscountsBase / rate, symbol: '')} $_orderCurrCode', color: AppTheme.danger),
                              if (_orderDiscountBase > 0)
                                _sumRow('الخصم الإجمالي على الطلب', '- ${Fmt.money(_orderDiscountBase / rate, symbol: '')} $_orderCurrCode', color: AppTheme.danger),
                              if (_totalItemDiscountsBase > 0 && _orderDiscountBase > 0)
                                _sumRow('إجمالي الخصم الكلي', '- ${Fmt.money(_totalAllDiscountsBase / rate, symbol: '')} $_orderCurrCode', color: AppTheme.danger, bold: true),
                              _sumRow(
                                _deliveryFeePayment == 'مع الطلب' ? 'رسوم التوصيل (مع الطلب)' : 'رسوم التوصيل (عند الاستلام)',
                                '${Fmt.money(_deliveryFeeBase / rate, symbol: '')} $_orderCurrCode',
                              ),
                              const Divider(height: 14),
                              _sumRow(
                                'الإجمالي المستحق',
                                '${Fmt.money(_grandTotalBase / rate, symbol: '')} $_orderCurrCode',
                                bold: true,
                                fontSize: 16.5,
                                color: AppTheme.primary,
                              ),
                              if (_prefShowProfit && _items.isNotEmpty) ...[
                                const SizedBox(height: 8),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                                  decoration: BoxDecoration(
                                    color: (_expectedProfitBase >= 0 ? AppTheme.success : AppTheme.danger).withOpacity(0.1),
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(
                                      color: (_expectedProfitBase >= 0 ? AppTheme.success : AppTheme.danger).withOpacity(0.3),
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                    children: [
                                      Text(
                                        'الربح المتوقع (التكلفة: ${Fmt.money(_totalCostBase / rate, symbol: '')})',
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w700,
                                          color: _expectedProfitBase >= 0 ? AppTheme.success : AppTheme.danger,
                                        ),
                                      ),
                                      Text(
                                        '${_expectedProfitBase >= 0 ? '+' : ''}${Fmt.money(_expectedProfitBase / rate, symbol: '')} $_orderCurrCode ($_profitMarginPct%)',
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w900,
                                          color: _expectedProfitBase >= 0 ? AppTheme.success : AppTheme.danger,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                // ---- Clean Native Bottom Action Bar (Save / Quick / Draft / Drafts / Recent Orders / Reset) ----
                Container(
                  padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                  decoration: BoxDecoration(
                    color: Theme.of(context).cardColor,
                    border: Border(top: BorderSide(color: Colors.grey.withOpacity(0.2))),
                    boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.06), blurRadius: 8, offset: const Offset(0, -2))],
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        flex: 3,
                        child: ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppTheme.success,
                            padding: const EdgeInsets.symmetric(vertical: 11),
                          ),
                          onPressed: _submitting ? null : () => _submitOrder(skipWarnings: false),
                          icon: _submitting
                              ? const SizedBox(width: 15, height: 15, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                              : const Icon(Icons.check_circle_outline, size: 18),
                          label: Text(_editingOrderId != null ? 'تحديث' : 'حفظ', style: const TextStyle(fontWeight: FontWeight.w800)),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        flex: 2,
                        child: ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.amber.shade700,
                            padding: const EdgeInsets.symmetric(vertical: 11),
                          ),
                          onPressed: _submitting ? null : () => _submitOrder(skipWarnings: true),
                          icon: const Icon(Icons.bolt, size: 17),
                          label: const Text('سريع', style: TextStyle(fontWeight: FontWeight.w800)),
                        ),
                      ),
                      const SizedBox(width: 6),
                      OutlinedButton(
                        style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 11)),
                        onPressed: () => _saveDraft(silent: false),
                        child: const Text('مسودة', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                      ),
                      const SizedBox(width: 4),
                      Stack(
                        children: [
                          IconButton(
                            tooltip: 'المسودات المحفوظة',
                            icon: const Icon(Icons.folder_open_outlined, size: 22),
                            onPressed: _openDraftsModal,
                          ),
                          if (_drafts.isNotEmpty)
                            Positioned(
                              top: 4,
                              right: 4,
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                                decoration: const BoxDecoration(color: AppTheme.primary, shape: BoxShape.circle),
                                child: Text('${_drafts.length}', style: const TextStyle(color: Colors.white, fontSize: 9.5, fontWeight: FontWeight.w800)),
                              ),
                            ),
                        ],
                      ),
                      IconButton(
                        tooltip: 'آخر الفواتير والتعديل',
                        icon: const Icon(Icons.history, size: 22, color: AppTheme.primary),
                        onPressed: _openRecentOrdersModal,
                      ),
                      IconButton(
                        tooltip: 'طلب جديد',
                        icon: const Icon(Icons.restart_alt, size: 22),
                        onPressed: _resetForm,
                      ),
                    ],
                  ),
                ),
              ],
            ),
    );
  }

  Widget _sumRow(String label, String value, {bool bold = false, double fontSize = 13, Color? color}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2.5),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label, style: TextStyle(fontSize: fontSize, fontWeight: bold ? FontWeight.w800 : FontWeight.w500)),
            Text(value, style: TextStyle(fontSize: fontSize, fontWeight: bold ? FontWeight.w900 : FontWeight.w700, color: color)),
          ],
        ),
      );
}
