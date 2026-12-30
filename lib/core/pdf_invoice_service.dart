import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'api_client.dart';
import 'formatters.dart';

class PdfInvoiceService {
  static pw.Font? _regularFont;
  static pw.Font? _boldFont;
  static pw.MemoryImage? _logoImage;

  static const String kPrefShowNotesInInvoice = 'pos_show_notes_in_invoice';
  static const MethodChannel _galleryChannel = MethodChannel('com.ibnalmukhtar.pos/gallery');

  // Brand Identity Colors extracted from Lamasat Logo (Navy Blue #0F3B7A + Warm Amber/Orange #E07414)
  static final PdfColor _brandNavy = PdfColor.fromHex('#0F3B7A');
  static final PdfColor _brandNavyDark = PdfColor.fromHex('#0A2A59');
  static final PdfColor _brandOrange = PdfColor.fromHex('#E07414');
  static final PdfColor _brandNavySoft = PdfColor.fromHex('#F0F5FB');
  static final PdfColor _brandNavyBorder = PdfColor.fromHex('#C5D5EA');
  static final PdfColor _brandOrangeSoft = PdfColor.fromHex('#FFF7ED');
  static final PdfColor _brandOrangeBorder = PdfColor.fromHex('#FDBA74');

  static String _arabicCurrencyLabel(String? raw) {
    final c = cleanText(raw);
    final u = c.toUpperCase();
    if (c.isEmpty ||
        u == 'YER' ||
        u == 'YE' ||
        u == 'RY' ||
        c == 'ر.ي' ||
        c == 'ر.ي.' ||
        c == 'ريال يمني' ||
        c == 'ريال') {
      return 'ريال';
    }
    if (u == 'SAR' || c == 'ر.س' || c == 'ر.س.') return 'ريال سعودي';
    if (u == 'USD' || c == r'$') return 'دولار';
    return c;
  }

  static Future<bool> getShowNotesInInvoice() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(kPrefShowNotesInInvoice) ?? false;
  }

  static Future<void> setShowNotesInInvoice(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(kPrefShowNotesInInvoice, value);
  }

  static Future<void> _ensureAssets() async {
    await ApiClient.instance.loadShopSettings();
    if (_regularFont == null) {
      final regData = await rootBundle.load('assets/fonts/NotoSansArabic-Regular.ttf');
      _regularFont = pw.Font.ttf(regData);
    }
    if (_boldFont == null) {
      final boldData = await rootBundle.load('assets/fonts/NotoSansArabic-Bold.ttf');
      _boldFont = pw.Font.ttf(boldData);
    }
    if (_logoImage == null) {
      for (final assetPath in ['assets/images/logo.png', 'assets/icon.png']) {
        try {
          final logoData = await rootBundle.load(assetPath);
          _logoImage = pw.MemoryImage(logoData.buffer.asUint8List());
          break;
        } catch (_) {}
      }
    }
  }

  /// Strips Unicode glyphs missing from NotoSansArabic so no broken square boxes appear.
  static String cleanText(dynamic input) {
    var s = (input ?? '').toString().trim();
    if (s.isEmpty) return '';
    s = s
        .replaceAll('—', ' - ')
        .replaceAll('–', ' - ')
        .replaceAll('•', ' - ')
        .replaceAll('●', ' - ')
        .replaceAll('✓', '')
        .replaceAll('✔', '')
        .replaceAll('✗', '')
        .replaceAll('×', 'x')
        .replaceAll('→', '->')
        .replaceAll('←', '<-')
        .replaceAll('…', '...')
        .replaceAll('«', '"')
        .replaceAll('»', '"')
        .replaceAll('|', ' - ')
        .replaceAll('،', ',')
        .replaceAll('؛', ';')
        .replaceAll('؟', '?')
        .replaceAll(RegExp(r'[\u200B-\u200F\u202A-\u202E\u2066-\u2069\uFE00-\uFE0F\uFEFF\u00AD]'), '')
        .replaceAll(RegExp(r'[\u{1F000}-\u{1FFFF}\u{2300}-\u{23FF}\u{2600}-\u{27BF}\u{2B00}-\u{2BFF}]', unicode: true), '');
    return s.replaceAll(RegExp(r'\s{2,}'), ' ').trim();
  }

  /// Translates common English backend values to clean Arabic for PDF display.
  static String translateTerm(String? raw) {
    final v = (raw ?? '').trim();
    if (v.isEmpty) return '';
    switch (v.toLowerCase()) {
      case 'cash':
        return 'نقدي';
      case 'wallet':
        return 'محفظة إلكترونية';
      case 'mixed':
        return 'مختلط (نقدي + محفظة)';
      case 'credit':
        return 'آجل';
      case 'cod':
      case 'cash_on_delivery':
        return 'الدفع عند الاستلام';
      case 'prepaid':
        return 'مدفوع مسبقاً';
      case 'partial':
      case 'partially_paid':
        return 'مدفوع جزئياً';
      case 'paid':
        return 'مدفوع';
      case 'unpaid':
        return 'غير مدفوع';
      case 'completed':
        return 'مكتمل';
      case 'cancelled':
      case 'canceled':
        return 'ملغي';
      case 'pending':
        return 'قيد الانتظار';
      case 'confirmed':
        return 'مؤكد';
      case 'shipped':
      case 'in_delivery':
        return 'قيد التوصيل';
      case 'delivered':
        return 'تم التسليم';
      case 'returned':
        return 'مرتجع';
      case 'purchase':
        return 'فاتورة شراء';
      case 'payment':
        return 'سند صرف';
      case 'receipt':
        return 'سند قبض';
      case 'return':
        return 'مرتجع مشتريات';
      case 'operating':
        return 'مصروف تشغيلي';
      case 'ga':
      case 'general':
        return 'مصروف عام وإداري';
      case 'inside_sanaa':
        return 'داخل صنعاء';
      case 'governorates':
      case 'outside_sanaa':
        return 'المحافظات';
      case 'pickup':
        return 'استلام من المحل';
      case 'percent':
      case 'percentage':
        return 'نسبة مئوية';
      case 'fixed':
      case 'amount':
        return 'مبلغ ثابت';
      default:
        return cleanText(v);
    }
  }

  /// Splits combined notes that contain a [ملاحظة المندوب] marker into orderNote and driverNote.
  static Map<String, String> splitOrderAndDriverNotes(String? rawNotes, String? explicitDriverNote) {
    var orderNote = cleanText(rawNotes);
    var driverNote = cleanText(explicitDriverNote);
    const marker = '[ملاحظة المندوب]:';
    if (orderNote.contains(marker)) {
      final parts = orderNote.split(marker);
      orderNote = parts[0].trim();
      final extracted = parts.sublist(1).join(' ').trim();
      if (driverNote.isEmpty) {
        driverNote = extracted;
      }
    }
    return {'order': orderNote, 'driver': driverNote};
  }

  static pw.Widget _buildHeader({
    required String title,
    String? refNumber,
    String? date,
    String? badgeText,
  }) {
    final shopName = cleanText(ApiClient.instance.shopName).isNotEmpty
        ? cleanText(ApiClient.instance.shopName)
        : 'لمسات منزلية';
    final shopPhone = cleanText(ApiClient.instance.shopPhone);
    final shopAddress = cleanText(ApiClient.instance.shopAddress);
    final subParts = <String>[
      if (shopAddress.isNotEmpty) shopAddress,
      if (shopPhone.isNotEmpty) 'هاتف: $shopPhone',
    ];

    return pw.Container(
      decoration: pw.BoxDecoration(
        color: _brandNavySoft,
        borderRadius: pw.BorderRadius.circular(10),
        border: pw.Border.all(color: _brandNavyBorder, width: 1.0),
      ),
      child: pw.Column(
        children: [
          pw.Container(
            height: 4,
            decoration: pw.BoxDecoration(
              color: _brandOrange,
              borderRadius: const pw.BorderRadius.only(
                topLeft: pw.Radius.circular(9),
                topRight: pw.Radius.circular(9),
              ),
            ),
          ),
          pw.Padding(
            padding: const pw.EdgeInsets.all(13),
            child: pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              crossAxisAlignment: pw.CrossAxisAlignment.center,
              children: [
                pw.Expanded(
                  child: pw.Row(
                    crossAxisAlignment: pw.CrossAxisAlignment.center,
                    children: [
                      if (_logoImage != null) ...[
                        pw.Container(
                          width: 50,
                          height: 50,
                          decoration: pw.BoxDecoration(
                            color: PdfColors.white,
                            borderRadius: pw.BorderRadius.circular(8),
                            border: pw.Border.all(color: _brandOrangeBorder, width: 1.0),
                          ),
                          child: pw.ClipRRect(
                            horizontalRadius: 7,
                            verticalRadius: 7,
                            child: pw.Image(_logoImage!, fit: pw.BoxFit.cover),
                          ),
                        ),
                        pw.SizedBox(width: 10),
                      ],
                      pw.Expanded(
                        child: pw.Column(
                          crossAxisAlignment: pw.CrossAxisAlignment.start,
                          children: [
                            pw.Text(
                              shopName,
                              textAlign: pw.TextAlign.right,
                              style: pw.TextStyle(
                                fontSize: 16.5,
                                fontWeight: pw.FontWeight.bold,
                                color: _brandNavyDark,
                              ),
                            ),
                            if (subParts.isNotEmpty)
                              pw.Padding(
                                padding: const pw.EdgeInsets.only(top: 2),
                                child: pw.Text(
                                  subParts.join(' - '),
                                  textAlign: pw.TextAlign.right,
                                  style: pw.TextStyle(fontSize: 9, color: PdfColor.fromHex('#475569')),
                                ),
                              ),
                            pw.SizedBox(height: 5),
                            pw.Container(
                              padding: const pw.EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                              decoration: pw.BoxDecoration(
                                color: _brandNavy,
                                borderRadius: pw.BorderRadius.circular(5),
                              ),
                              child: pw.Text(
                                cleanText(title),
                                style: pw.TextStyle(
                                  fontSize: 10,
                                  fontWeight: pw.FontWeight.bold,
                                  color: PdfColors.white,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                pw.SizedBox(width: 10),
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.end,
                  children: [
                    if (refNumber != null && refNumber.trim().isNotEmpty)
                      pw.Text(
                        'الرقم: ${cleanText(refNumber)}',
                        style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold, color: _brandNavyDark),
                      ),
                    pw.SizedBox(height: 2),
                    pw.Text(
                      'التاريخ: ${cleanText(date?.isNotEmpty == true ? date : Fmt.todayIso())}',
                      style: pw.TextStyle(fontSize: 9.5, color: PdfColor.fromHex('#475569')),
                    ),
                    if (badgeText != null && badgeText.trim().isNotEmpty) ...[
                      pw.SizedBox(height: 4),
                      pw.Container(
                        padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
                        decoration: pw.BoxDecoration(
                          color: _brandOrangeSoft,
                          borderRadius: pw.BorderRadius.circular(4),
                          border: pw.Border.all(color: _brandOrangeBorder, width: 0.7),
                        ),
                        child: pw.Text(
                          translateTerm(badgeText),
                          style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold, color: _brandOrange),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static pw.Widget _buildFooter({int? pageNumber, int? pagesCount}) {
    final customFooter = cleanText(ApiClient.instance.invoiceFooter);
    final shopName = cleanText(ApiClient.instance.shopName).isNotEmpty
        ? cleanText(ApiClient.instance.shopName)
        : 'لمسات منزلية';
    final footerText = customFooter.isNotEmpty ? customFooter : 'شكراً لتعاملكم مع $shopName';
    final isMulti = pageNumber != null && pagesCount != null && pagesCount > 1;
    final hasNext = isMulti && pageNumber < pagesCount;

    return pw.Column(
      mainAxisSize: pw.MainAxisSize.min,
      children: [
        pw.SizedBox(height: 6),
        pw.Divider(color: PdfColor.fromHex('#CBD5E1'), thickness: 0.7, height: 8),
        if (isMulti)
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text(
                footerText,
                style: pw.TextStyle(fontSize: 8.8, color: PdfColor.fromHex('#64748B')),
              ),
              pw.Container(
                padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: pw.BoxDecoration(
                  color: _brandNavySoft,
                  borderRadius: pw.BorderRadius.circular(4),
                  border: pw.Border.all(color: _brandNavyBorder, width: 0.6),
                ),
                child: pw.Text(
                  hasNext
                      ? 'صفحة $pageNumber من $pagesCount  •  يتبع في الصفحة التالية'
                      : 'صفحة $pageNumber من $pagesCount',
                  style: pw.TextStyle(
                    fontSize: 8.5,
                    fontWeight: pw.FontWeight.bold,
                    color: _brandNavyDark,
                  ),
                ),
              ),
            ],
          )
        else
          pw.Center(
            child: pw.Text(
              footerText,
              style: pw.TextStyle(fontSize: 9.2, color: PdfColor.fromHex('#64748B')),
            ),
          ),
      ],
    );
  }

  static Future<Uint8List> buildInvoicePdf({
    required String title,
    String? refNumber,
    String? invoiceNumber,
    String? date,
    String? dateStr,
    String? customerName,
    String? customerPhone,
    String? customerAddress,
    String? paymentMethod,
    String? status,
    String? statusText,
    String? driverName,
    String? deliveryType,
    required List<Map<String, dynamic>> items,
    double? subtotal,
    double? subTotal,
    double discount = 0,
    double deliveryFee = 0,
    double? total,
    double? grandTotal,
    double? paid,
    double? paidAmount,
    String? notes,
    String? driverNotes,
    List<Map<String, dynamic>>? activityLog,
    List<Map<String, dynamic>>? statusLog,
    bool isOnlineOrder = false,
    String? currency,
    double exchangeRate = 1.0,
    String? deliveryFeePayment,
    bool? showNotes,
  }) async {
    final effectiveShowNotes = showNotes ?? await getShowNotesInInvoice();
    final resolvedRef = refNumber ?? invoiceNumber ?? '';
    final resolvedDate = date ?? dateStr ?? Fmt.todayIso();
    final resolvedStatus = status ?? statusText;
    final resolvedSubtotal = subtotal ?? subTotal ?? 0.0;
    final resolvedTotal = total ?? grandTotal ?? 0.0;
    final resolvedPaid = paid ?? paidAmount;
    final resolvedIsOnline = isOnlineOrder || title.contains('إنترنت') || title.contains('طلب');
    final currLabel = _arabicCurrencyLabel(currency);
    await _ensureAssets();
    final doc = pw.Document();
    final theme = pw.ThemeData.withFont(
      base: _regularFont!,
      bold: _boldFont!,
      fontFallback: [pw.Font.helvetica(), pw.Font.helveticaBold()],
    );

    // Calculate item-level discounts and gross subtotal cleanly
    double sumItemDiscounts = 0;
    double grossItemsSubtotal = 0;
    bool hasAnyItemDiscount = false;

    final normalizedItems = <Map<String, dynamic>>[];
    for (final it in items) {
      final qty = Fmt.toDouble(it['quantity'] ?? it['qty'], 1);
      final rawUnit = Fmt.toDouble(it['unit_price'] ?? it['price']);
      final displayOrigPrice = Fmt.toDouble(it['display_original_price']);
      final origPrice = Fmt.toDouble(it['original_price'] ?? it['price_before_discount'] ?? it['list_price'] ?? it['base_price']);
      final explicitUnitDisc = Fmt.toDouble(it['discount'] ?? it['item_discount'] ?? it['unit_discount'] ?? it['discount_per_unit']);
      final explicitLineDisc = Fmt.toDouble(it['discount_amount'] ?? it['total_discount']);
      final explicitTotal = Fmt.toDouble(it['line_total'] ?? it['total'] ?? it['subtotal']);

      double priceBefore = rawUnit;
      double itemDiscPerUnit = 0.0;
      if (explicitUnitDisc > 0) {
        priceBefore = origPrice > rawUnit ? origPrice : rawUnit;
        itemDiscPerUnit = explicitUnitDisc;
      } else if (explicitLineDisc > 0 && qty > 0) {
        priceBefore = origPrice > rawUnit ? origPrice : rawUnit;
        itemDiscPerUnit = explicitLineDisc / qty;
      } else if (displayOrigPrice > rawUnit + 0.001) {
        priceBefore = displayOrigPrice;
        itemDiscPerUnit = displayOrigPrice - rawUnit;
      } else if (origPrice > rawUnit && origPrice > 0) {
        priceBefore = origPrice;
        itemDiscPerUnit = origPrice - rawUnit;
      } else if (explicitTotal > 0 && qty > 0 && (rawUnit * qty - explicitTotal) > 0.01) {
        priceBefore = rawUnit;
        itemDiscPerUnit = (rawUnit * qty - explicitTotal) / qty;
      }

      final netUnit = (priceBefore - itemDiscPerUnit).clamp(0.0, double.infinity);
      final itemDiscTotal = itemDiscPerUnit * qty;
      if (itemDiscPerUnit > 0) {
        hasAnyItemDiscount = true;
        sumItemDiscounts += itemDiscTotal;
      }
      final grossLine = qty * priceBefore;
      grossItemsSubtotal += grossLine;
      final lineTotal = explicitTotal > 0 ? explicitTotal : (netUnit * qty).clamp(0.0, double.infinity);

      final rawName = cleanText(it['product_name'] ?? it['name'] ?? 'صنف');
      final variant = cleanText(it['variant_label'] ?? it['variant_name'] ?? '');
      final saleMode = (it['sale_mode'] ?? '').toString().trim().toLowerCase();
      final displaySuffix = variant.isNotEmpty
          ? variant
          : (saleMode == 'full_set' ? 'طقم كامل' : '');
      final itemNote = cleanText(it['note'] ?? it['notes'] ?? it['product_note'] ?? '');

      normalizedItems.add({
        'name': displaySuffix.isNotEmpty ? '$rawName ($displaySuffix)' : rawName,
        'note': itemNote,
        'qty': qty,
        'unit_price': priceBefore,
        'item_disc_unit': itemDiscPerUnit,
        'item_disc_total': itemDiscTotal,
        'net_unit_price': netUnit,
        'line_total': lineTotal,
      });
    }

    final displayGrossSubtotal = grossItemsSubtotal > 0 ? grossItemsSubtotal : resolvedSubtotal;
    final totalAllDiscounts = sumItemDiscounts + discount;
    final splitNotes = splitOrderAndDriverNotes(notes, driverNotes);
    final orderNoteText = splitNotes['order'] ?? '';
    final driverNoteText = splitNotes['driver'] ?? '';

    final infoRows = <Map<String, String>>[
      if (cleanText(customerName).isNotEmpty) {'k': 'العميل', 'v': cleanText(customerName)},
      if (cleanText(customerPhone).isNotEmpty) {'k': 'رقم الهاتف', 'v': cleanText(customerPhone)},
      if (cleanText(customerAddress).isNotEmpty) {'k': 'العنوان', 'v': cleanText(customerAddress)},
      if (cleanText(deliveryType).isNotEmpty) {'k': 'نوع التوصيل', 'v': translateTerm(deliveryType)},
      if (cleanText(driverName).isNotEmpty) {'k': 'المندوب', 'v': cleanText(driverName)},
      if (cleanText(paymentMethod).isNotEmpty) {'k': 'طريقة الدفع', 'v': translateTerm(paymentMethod)},
    ];

    doc.addPage(
      pw.MultiPage(
        pageTheme: pw.PageTheme(
          pageFormat: PdfPageFormat.a4,
          margin: const pw.EdgeInsets.fromLTRB(20, 18, 20, 18),
          textDirection: pw.TextDirection.rtl,
          theme: theme,
          buildBackground: (_) => pw.FullPage(
            ignoreMargins: true,
            child: pw.Container(color: PdfColors.white),
          ),
        ),
        header: (ctx) => pw.Column(
          mainAxisSize: pw.MainAxisSize.min,
          children: [
            _buildHeader(
              title: ctx.pageNumber > 1 ? '$title (تابع - صفحة ${ctx.pageNumber})' : title,
              refNumber: resolvedRef,
              date: resolvedDate,
              badgeText: resolvedStatus,
            ),
            pw.SizedBox(height: 8),
          ],
        ),
        footer: (ctx) => _buildFooter(
          pageNumber: ctx.pageNumber,
          pagesCount: ctx.pagesCount,
        ),
        build: (ctx) => [

          // Customer & Order Info Box
          if (infoRows.isNotEmpty) ...[
            pw.Container(
              width: double.infinity,
              padding: const pw.EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              decoration: pw.BoxDecoration(
                color: PdfColors.white,
                borderRadius: pw.BorderRadius.circular(8),
                border: pw.Border.all(color: _brandNavyBorder, width: 0.8),
              ),
              child: pw.Wrap(
                spacing: 18,
                runSpacing: 6,
                alignment: pw.WrapAlignment.start,
                children: infoRows
                    .map(
                      (r) => pw.Container(
                        width: 240,
                        alignment: pw.Alignment.centerRight,
                        child: pw.RichText(
                          textAlign: pw.TextAlign.right,
                          text: pw.TextSpan(
                            children: [
                              pw.TextSpan(
                                text: '${r['k']}: ',
                                style: pw.TextStyle(
                                  fontSize: 9.5,
                                  fontWeight: pw.FontWeight.bold,
                                  color: PdfColor.fromHex('#475569'),
                                ),
                              ),
                              pw.TextSpan(
                                text: r['v'] ?? '',
                                style: pw.TextStyle(
                                  fontSize: 9.5,
                                  color: PdfColor.fromHex('#0F172A'),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    )
                    .toList(),
              ),
            ),
            pw.SizedBox(height: 8),
          ],

          // Items Table (pw.Table lays out columns L->R, so reversed order renders RTL:
          // Without item discount: # | الصنف والتفاصيل | الكمية | السعر | الإجمالي
          // With item discount:    # | الصنف والتفاصيل | الكمية | السعر قبل الخصم | الخصم | السعر بعد الخصم | الإجمالي)
          pw.Table(
            border: pw.TableBorder.all(color: _brandNavyBorder, width: 0.7),
            columnWidths: hasAnyItemDiscount
                ? const {
                    0: pw.FixedColumnWidth(66),
                    1: pw.FixedColumnWidth(58),
                    2: pw.FixedColumnWidth(52),
                    3: pw.FixedColumnWidth(58),
                    4: pw.FixedColumnWidth(38),
                    5: pw.FlexColumnWidth(3.2),
                    6: pw.FixedColumnWidth(22),
                  }
                : const {
                    0: pw.FixedColumnWidth(84),
                    1: pw.FixedColumnWidth(72),
                    2: pw.FixedColumnWidth(54),
                    3: pw.FlexColumnWidth(4),
                    4: pw.FixedColumnWidth(28),
                  },
            children: [
              pw.TableRow(
                repeat: true,
                decoration: pw.BoxDecoration(
                  color: _brandNavy,
                  border: pw.Border(bottom: pw.BorderSide(color: _brandOrange, width: 2.0)),
                ),
                children: [
                  _th('الإجمالي'),
                  if (hasAnyItemDiscount) _th('السعر بعد الخصم'),
                  if (hasAnyItemDiscount) _th('الخصم'),
                  _th(hasAnyItemDiscount ? 'السعر قبل الخصم' : 'السعر'),
                  _th('الكمية'),
                  _th('الصنف والتفاصيل'),
                  _th('#'),
                ],
              ),
              if (normalizedItems.isEmpty)
                pw.TableRow(
                  children: [
                    _td('-', align: pw.TextAlign.center),
                    if (hasAnyItemDiscount) _td('-', align: pw.TextAlign.center),
                    if (hasAnyItemDiscount) _td('-', align: pw.TextAlign.center),
                    _td('-', align: pw.TextAlign.center),
                    _td('-', align: pw.TextAlign.center),
                    _td('لا توجد أصناف مسجلة في هذه الفاتورة', align: pw.TextAlign.right),
                    _td('-', align: pw.TextAlign.center),
                  ],
                )
              else
                ...normalizedItems.asMap().entries.map((entry) {
                  final idx = entry.key + 1;
                  final it = entry.value;
                  final isEven = idx % 2 == 0;
                  final note = (it['note'] ?? '').toString();
                  final discUnit = (it['item_disc_unit'] as double);
                  final netUnit = (it['net_unit_price'] as double);
                  return pw.TableRow(
                    decoration: isEven ? pw.BoxDecoration(color: _brandNavySoft) : const pw.BoxDecoration(color: PdfColors.white),
                    children: [
                      _td(Fmt.money(it['line_total'], symbol: ''), align: pw.TextAlign.center, bold: true, color: _brandNavyDark),
                      if (hasAnyItemDiscount)
                        _td(
                          Fmt.money(netUnit, symbol: ''),
                          align: pw.TextAlign.center,
                          bold: true,
                          color: discUnit > 0 ? PdfColor.fromHex('#15803D') : _brandNavyDark,
                        ),
                      if (hasAnyItemDiscount)
                        _td(
                          discUnit > 0 ? '-${Fmt.money(discUnit, symbol: '')}' : '-',
                          align: pw.TextAlign.center,
                          color: discUnit > 0 ? PdfColor.fromHex('#B91C1C') : null,
                        ),
                      _td(
                        Fmt.money(it['unit_price'], symbol: ''),
                        align: pw.TextAlign.center,
                        color: (hasAnyItemDiscount && discUnit > 0) ? PdfColor.fromHex('#64748B') : null,
                      ),
                      _td(Fmt.qty(it['qty']), align: pw.TextAlign.center),
                      pw.Container(
                        alignment: pw.Alignment.centerRight,
                        padding: const pw.EdgeInsets.symmetric(horizontal: 7, vertical: 4.5),
                        child: pw.Column(
                          crossAxisAlignment: pw.CrossAxisAlignment.start,
                          mainAxisSize: pw.MainAxisSize.min,
                          children: [
                            pw.Align(
                              alignment: pw.Alignment.centerRight,
                              child: pw.Text(
                                (it['name'] ?? '').toString(),
                                textAlign: pw.TextAlign.right,
                                style: pw.TextStyle(fontSize: 9.5, fontWeight: pw.FontWeight.bold, color: PdfColor.fromHex('#0F172A')),
                              ),
                            ),
                            if (effectiveShowNotes && note.isNotEmpty)
                              pw.Padding(
                                padding: const pw.EdgeInsets.only(top: 2),
                                child: pw.Align(
                                  alignment: pw.Alignment.centerRight,
                                  child: pw.Text(
                                    'ملاحظة: $note',
                                    textAlign: pw.TextAlign.right,
                                    style: pw.TextStyle(fontSize: 8.2, color: PdfColor.fromHex('#475569')),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      _td('$idx', align: pw.TextAlign.center),
                    ],
                  );
                }),
            ],
          ),
          pw.SizedBox(height: 10),

          // Totals Card (wrapped in pw.Row so it NEVER splits vertically across two pages)
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.end,
            children: [
              pw.Container(
                width: 270,
                padding: const pw.EdgeInsets.all(10),
                decoration: pw.BoxDecoration(
                  color: _brandNavySoft,
                  borderRadius: pw.BorderRadius.circular(8),
                  border: pw.Border.all(color: _brandNavyBorder, width: 1.0),
                ),
                child: pw.Column(
                  mainAxisSize: pw.MainAxisSize.min,
                  children: [
                  _sumRow(
                    totalAllDiscounts > 0 ? 'المجموع قبل الخصومات' : 'المجموع',
                    Fmt.money(displayGrossSubtotal, currency: currLabel),
                  ),
                  if (sumItemDiscounts > 0)
                    _sumRow('خصم المنتجات', '- ${Fmt.money(sumItemDiscounts, currency: currLabel)}', valueColor: PdfColor.fromHex('#B91C1C')),
                  if (discount > 0)
                    _sumRow('خصم الإجمالي', '- ${Fmt.money(discount, currency: currLabel)}', valueColor: PdfColor.fromHex('#B91C1C')),
                  if (deliveryFee > 0 || resolvedIsOnline)
                    _sumRow(
                      'رسوم التوصيل',
                      Fmt.money(deliveryFee, currency: currLabel),
                    ),
                  pw.Divider(color: _brandOrange, thickness: 1.0, height: 10),
                  _sumRow('الإجمالي النهائي', Fmt.money(resolvedTotal, currency: currLabel), bold: true, fontSize: 12.5, valueColor: _brandNavy),
                  if (resolvedPaid != null && resolvedPaid > 0) ...[
                    pw.SizedBox(height: 4),
                    _sumRow('المدفوع', Fmt.money(resolvedPaid, currency: currLabel), valueColor: PdfColor.fromHex('#15803D')),
                    _sumRow('المتبقي', Fmt.money((resolvedTotal - resolvedPaid).clamp(0, double.infinity), currency: currLabel), bold: true),
                  ],
                  ],
                ),
              ),
            ],
          ),

          // Order Notes Box (hidden by default unless enabled in settings)
          if (effectiveShowNotes && orderNoteText.isNotEmpty) ...[
            pw.SizedBox(height: 12),
            pw.Container(
              width: double.infinity,
              padding: const pw.EdgeInsets.all(10),
              decoration: pw.BoxDecoration(
                color: PdfColor.fromHex('#FFFBEB'),
                borderRadius: pw.BorderRadius.circular(6),
                border: pw.Border.all(color: PdfColor.fromHex('#FDE68A'), width: 0.8),
              ),
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Text(
                    'ملاحظات الطلب:',
                    style: pw.TextStyle(fontSize: 9.5, fontWeight: pw.FontWeight.bold, color: PdfColor.fromHex('#92400E')),
                  ),
                  pw.SizedBox(height: 2),
                  pw.Text(orderNoteText, style: pw.TextStyle(fontSize: 9.5, color: PdfColor.fromHex('#78350F'))),
                ],
              ),
            ),
          ],

          // Driver Notes Box (hidden by default unless enabled in settings)
          if (effectiveShowNotes && driverNoteText.isNotEmpty) ...[
            pw.SizedBox(height: 8),
            pw.Container(
              width: double.infinity,
              padding: const pw.EdgeInsets.all(10),
              decoration: pw.BoxDecoration(
                color: PdfColor.fromHex('#EFF6FF'),
                borderRadius: pw.BorderRadius.circular(6),
                border: pw.Border.all(color: PdfColor.fromHex('#BFDBFE'), width: 0.8),
              ),
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Text(
                    'ملاحظة للمندوب:',
                    style: pw.TextStyle(fontSize: 9.5, fontWeight: pw.FontWeight.bold, color: PdfColor.fromHex('#1E40AF')),
                  ),
                  pw.SizedBox(height: 2),
                  pw.Text(driverNoteText, style: pw.TextStyle(fontSize: 9.5, color: PdfColor.fromHex('#1E3A8A'))),
                ],
              ),
            ),
          ],

        ],
      ),
    );

    return doc.save();
  }

  static Future<Uint8List> buildSupplierStatementPdf({
    required String supplierName,
    String? supplierPhone,
    required double currentBalance,
    required List<Map<String, dynamic>> rows,
    Map<String, dynamic>? summary,
  }) async {
    await _ensureAssets();
    final doc = pw.Document();
    final theme = pw.ThemeData.withFont(
      base: _regularFont!,
      bold: _boldFont!,
      fontFallback: [pw.Font.helvetica(), pw.Font.helveticaBold()],
    );

    final openingBal = summary != null ? Fmt.toDouble(summary['opening_balance'] ?? summary['previous_balance']) : 0.0;
    final totalDebit = summary != null ? Fmt.toDouble(summary['total_debit']) : 0.0;
    final totalCredit = summary != null ? Fmt.toDouble(summary['total_credit']) : 0.0;
    final closingBal = summary != null
        ? Fmt.toDouble(summary['final_balance'] ?? summary['closing_balance'], currentBalance)
        : currentBalance;

    doc.addPage(
      pw.MultiPage(
        pageTheme: pw.PageTheme(
          pageFormat: PdfPageFormat.a4,
          margin: const pw.EdgeInsets.all(22),
          textDirection: pw.TextDirection.rtl,
          theme: theme,
          buildBackground: (_) => pw.FullPage(
            ignoreMargins: true,
            child: pw.Container(color: PdfColors.white),
          ),
        ),
        build: (ctx) => [
          _buildHeader(
            title: 'كشف حساب مورد',
            refNumber: cleanText(supplierName),
            date: Fmt.todayIso(),
          ),
          pw.SizedBox(height: 10),
          pw.Container(
            padding: const pw.EdgeInsets.all(10),
            decoration: pw.BoxDecoration(
              color: PdfColor.fromHex('#F8FAFC'),
              borderRadius: pw.BorderRadius.circular(8),
              border: pw.Border.all(color: PdfColor.fromHex('#CBD5E1'), width: 0.7),
            ),
            child: pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text('المورد: ${cleanText(supplierName)}', style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold)),
                    if (cleanText(supplierPhone).isNotEmpty)
                      pw.Text('الهاتف: ${cleanText(supplierPhone)}', style: const pw.TextStyle(fontSize: 9.5)),
                  ],
                ),
                pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.end,
                  children: [
                    pw.Text('الرصيد المستحق للمورد:', style: pw.TextStyle(fontSize: 9, color: PdfColor.fromHex('#475569'))),
                    pw.Text(
                      Fmt.money(closingBal),
                      style: pw.TextStyle(
                        fontSize: 13,
                        fontWeight: pw.FontWeight.bold,
                        color: closingBal > 0 ? PdfColor.fromHex('#B91C1C') : PdfColor.fromHex('#15803D'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (summary != null) ...[
            pw.SizedBox(height: 8),
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceAround,
              children: [
                _miniStat('رصيد افتتاحي', Fmt.money(openingBal)),
                _miniStat('إجمالي المشتريات/له', Fmt.money(totalCredit)),
                _miniStat('إجمالي المسدد/عليه', Fmt.money(totalDebit)),
                _miniStat('الرصيد النهائي', Fmt.money(closingBal)),
              ],
            ),
          ],
          pw.SizedBox(height: 12),
          pw.Table(
            border: pw.TableBorder.all(color: PdfColor.fromHex('#CBD5E1'), width: 0.6),
            columnWidths: const {
              0: pw.FixedColumnWidth(72),
              1: pw.FixedColumnWidth(68),
              2: pw.FixedColumnWidth(68),
              3: pw.FlexColumnWidth(2.6),
              4: pw.FixedColumnWidth(70),
              5: pw.FixedColumnWidth(68),
            },
            children: [
              pw.TableRow(
                decoration: pw.BoxDecoration(color: PdfColor.fromHex('#1E293B')),
                children: [
                  _th('الرصيد'),
                  _th('عليه (مدين)'),
                  _th('له (دائن)'),
                  _th('البيان'),
                  _th('النوع'),
                  _th('التاريخ'),
                ],
              ),
              if (rows.isEmpty)
                pw.TableRow(
                  children: [
                    _td(Fmt.money(closingBal, symbol: ''), align: pw.TextAlign.center),
                    _td('-', align: pw.TextAlign.center),
                    _td('-', align: pw.TextAlign.center),
                    _td('لا توجد حركات مسجلة لهذا المورد', align: pw.TextAlign.right),
                    _td('-', align: pw.TextAlign.center),
                    _td('-', align: pw.TextAlign.center),
                  ],
                )
              else
                ...rows.asMap().entries.map((entry) {
                  final idx = entry.key;
                  final r = entry.value;
                  final rawType = (r['type'] ?? '').toString().toLowerCase();
                  final isCredit = rawType == 'purchase' || rawType == 'receipt';
                  final amt = Fmt.toDouble(r['amount']);
                  final creditAmt = isCredit ? amt : Fmt.toDouble(r['credit']);
                  final debitAmt = !isCredit ? amt : Fmt.toDouble(r['debit']);
                  final balAfter = Fmt.toDouble(r['balance_after'] ?? r['running_balance'] ?? r['balance']);
                  final dt = cleanText((r['created_at'] ?? r['date'] ?? '').toString()).split(' ').first;
                  final desc = cleanText(r['description'] ?? r['note'] ?? r['reference'] ?? translateTerm(rawType));
                  return pw.TableRow(
                    decoration: idx % 2 == 1 ? pw.BoxDecoration(color: PdfColor.fromHex('#F8FAFC')) : null,
                    children: [
                      _td(Fmt.money(balAfter, symbol: ''), align: pw.TextAlign.center, bold: true),
                      _td(debitAmt > 0 ? Fmt.money(debitAmt, symbol: '') : '-', align: pw.TextAlign.center),
                      _td(creditAmt > 0 ? Fmt.money(creditAmt, symbol: '') : '-', align: pw.TextAlign.center),
                      _td(desc, align: pw.TextAlign.right),
                      _td(translateTerm(rawType), align: pw.TextAlign.center),
                      _td(dt, align: pw.TextAlign.center),
                    ],
                  );
                }),
            ],
          ),
          pw.SizedBox(height: 14),
          _buildFooter(),
        ],
      ),
    );
    return doc.save();
  }

  static Future<Uint8List> buildCashMovementsPdf({
    required String filterSummary,
    required List<Map<String, dynamic>> rows,
    required double totalIn,
    required double totalOut,
    double? cashBaseTotal,
    double? walletsBaseTotal,
  }) async {
    await _ensureAssets();
    final doc = pw.Document();
    final theme = pw.ThemeData.withFont(
      base: _regularFont!,
      bold: _boldFont!,
      fontFallback: [pw.Font.helvetica(), pw.Font.helveticaBold()],
    );

    final netFlow = totalIn - totalOut;
    String arType(String raw) {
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
        case 'wallet_exchange':
        case 'exchange':
          return 'مصارفة عملات';
        default:
          return translateTerm(raw);
      }
    }

    doc.addPage(
      pw.MultiPage(
        pageTheme: pw.PageTheme(
          pageFormat: PdfPageFormat.a4,
          margin: const pw.EdgeInsets.all(22),
          textDirection: pw.TextDirection.rtl,
          theme: theme,
          buildBackground: (_) => pw.FullPage(
            ignoreMargins: true,
            child: pw.Container(color: PdfColors.white),
          ),
        ),
        build: (ctx) => [
          _buildHeader(
            title: 'كشف حركات الصندوق والمحافظ',
            refNumber: '${rows.length} حركة',
            date: Fmt.todayIso(),
          ),
          pw.SizedBox(height: 10),
          pw.Container(
            width: double.infinity,
            padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: pw.BoxDecoration(
              color: _brandNavySoft,
              borderRadius: pw.BorderRadius.circular(8),
              border: pw.Border.all(color: _brandNavyBorder, width: 0.8),
            ),
            child: pw.Text(
              'نطاق التقرير: ${cleanText(filterSummary)}',
              textAlign: pw.TextAlign.right,
              style: pw.TextStyle(fontSize: 9.5, fontWeight: pw.FontWeight.bold, color: _brandNavyDark),
            ),
          ),
          pw.SizedBox(height: 8),
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceAround,
            children: [
              _miniStat('عدد الحركات', '${rows.length}'),
              _miniStat('إجمالي الوارد (+)', Fmt.money(totalIn, currency: 'ريال')),
              _miniStat('إجمالي الصادر (-)', Fmt.money(totalOut, currency: 'ريال')),
              _miniStat('صافي الحركة', '${netFlow >= 0 ? '+' : '-'}${Fmt.money(netFlow.abs(), currency: 'ريال')}'),
            ],
          ),
          if (cashBaseTotal != null || walletsBaseTotal != null) ...[
            pw.SizedBox(height: 6),
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceAround,
              children: [
                if (cashBaseTotal != null)
                  _miniStat('رصيد الصندوق الحالي', Fmt.money(cashBaseTotal, currency: 'ريال')),
                if (walletsBaseTotal != null)
                  _miniStat('رصيد المحافظ الحالي', Fmt.money(walletsBaseTotal, currency: 'ريال')),
              ],
            ),
          ],
          pw.SizedBox(height: 12),
          pw.Table(
            border: pw.TableBorder.all(color: _brandNavyBorder, width: 0.65),
            columnWidths: const {
              0: pw.FixedColumnWidth(84),
              1: pw.FlexColumnWidth(2.6),
              2: pw.FixedColumnWidth(76),
              3: pw.FixedColumnWidth(76),
              4: pw.FixedColumnWidth(66),
              5: pw.FixedColumnWidth(24),
            },
            children: [
              pw.TableRow(
                decoration: pw.BoxDecoration(
                  color: _brandNavy,
                  border: pw.Border(bottom: pw.BorderSide(color: _brandOrange, width: 2.0)),
                ),
                children: [
                  _th('المبلغ'),
                  _th('البيان / الملاحظة'),
                  _th('نوع العملية'),
                  _th('الحساب'),
                  _th('التاريخ'),
                  _th('#'),
                ],
              ),
              if (rows.isEmpty)
                pw.TableRow(
                  children: [
                    _td('-', align: pw.TextAlign.center),
                    _td('لا توجد حركات مطابقة لمعايير التصفية', align: pw.TextAlign.right),
                    _td('-', align: pw.TextAlign.center),
                    _td('-', align: pw.TextAlign.center),
                    _td('-', align: pw.TextAlign.center),
                    _td('-', align: pw.TextAlign.center),
                  ],
                )
              else
                ...rows.asMap().entries.map((entry) {
                  final idx = entry.key + 1;
                  final tx = entry.value;
                  final rawType = (tx['type'] ?? '').toString();
                  final isIn = ['deposit', 'open', 'in', 'credit', 'cash_in'].contains(rawType.toLowerCase());
                  final amt = Fmt.toDouble(tx['amount']);
                  final cLabel = _arabicCurrencyLabel((tx['currency_code'] ?? tx['currency'] ?? '').toString());
                  final desc = cleanText(tx['description'] ?? tx['note'] ?? arType(rawType));
                  final src = cleanText(tx['_src'] ?? (tx['_isCash'] == true ? 'صندوق' : (tx['wallet_name'] ?? 'محفظة')));
                  final dt = cleanText((tx['created_at'] ?? tx['date'] ?? '').toString()).split('T').first.split(' ').first;
                  return pw.TableRow(
                    decoration: idx % 2 == 0 ? pw.BoxDecoration(color: _brandNavySoft) : const pw.BoxDecoration(color: PdfColors.white),
                    children: [
                      _td(
                        '${isIn ? '+' : '-'}${Fmt.money(amt, symbol: '')} $cLabel',
                        align: pw.TextAlign.center,
                        bold: true,
                        color: isIn ? PdfColor.fromHex('#15803D') : PdfColor.fromHex('#B91C1C'),
                      ),
                      _td(desc.isEmpty ? arType(rawType) : desc, align: pw.TextAlign.right),
                      _td(arType(rawType), align: pw.TextAlign.center),
                      _td(src, align: pw.TextAlign.center),
                      _td(dt, align: pw.TextAlign.center),
                      _td('$idx', align: pw.TextAlign.center),
                    ],
                  );
                }),
            ],
          ),
          pw.SizedBox(height: 14),
          _buildFooter(),
        ],
      ),
    );
    return doc.save();
  }

  static Future<Uint8List> buildVoucherPdf({
    required String title,
    String? refNumber,
    required String partyLabel,
    required String partyName,
    String? partyPhone,
    required double amount,
    String? currency,
    String? currencyCode,
    String? paymentMethod,
    String? walletSummary,
    String? date,
    String? dateStr,
    String? note,
    String? notes,
    double? fee,
    double? transferFee,
    bool feeDeducted = false,
    double? balanceBefore,
    double? balanceAfter,
  }) async {
    final resolvedCurr = (currencyCode != null && currencyCode.trim().isNotEmpty)
        ? currencyCode.trim()
        : ((currency != null && currency.trim().isNotEmpty) ? currency.trim() : 'ر.ي');
    final resolvedDate = (date != null && date.trim().isNotEmpty)
        ? date.trim()
        : ((dateStr != null && dateStr.trim().isNotEmpty) ? dateStr.trim() : Fmt.todayIso());
    final resolvedNote = cleanText(note ?? notes);
    final resolvedFee = fee ?? transferFee;
    await _ensureAssets();
    final doc = pw.Document();
    final theme = pw.ThemeData.withFont(
      base: _regularFont!,
      bold: _boldFont!,
      fontFallback: [pw.Font.helvetica(), pw.Font.helveticaBold()],
    );

    doc.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a5,
        margin: const pw.EdgeInsets.all(20),
        textDirection: pw.TextDirection.rtl,
        theme: theme,
        build: (ctx) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            _buildHeader(
              title: title,
              refNumber: refNumber,
              date: resolvedDate,
            ),
            pw.SizedBox(height: 14),
            pw.Container(
              padding: const pw.EdgeInsets.all(12),
              decoration: pw.BoxDecoration(
                color: _brandNavySoft,
                borderRadius: pw.BorderRadius.circular(8),
                border: pw.Border.all(color: _brandNavyBorder, width: 1.0),
              ),
              child: pw.Column(
                children: [
                  _sumRow(cleanText(partyLabel), cleanText(partyName), bold: true),
                  if (cleanText(partyPhone).isNotEmpty) _sumRow('رقم الهاتف', cleanText(partyPhone)),
                  if (cleanText(paymentMethod).isNotEmpty) _sumRow('طريقة الدفع', translateTerm(paymentMethod)),
                  if (cleanText(walletSummary).isNotEmpty) _sumRow('تفاصيل المحافظ', cleanText(walletSummary)),
                  pw.Divider(color: PdfColor.fromHex('#CBD5E1'), height: 12),
                  _sumRow(
                    'المبلغ',
                    '${Fmt.money(amount, symbol: '')} ${cleanText(resolvedCurr)}',
                    bold: true,
                    fontSize: 13,
                    valueColor: PdfColor.fromHex('#1D4ED8'),
                  ),
                  if (resolvedFee != null && resolvedFee > 0)
                    _sumRow(feeDeducted ? 'رسوم التحويل (مخصومة من المبلغ)' : 'رسوم التحويل', '${Fmt.money(resolvedFee, symbol: '')} ${cleanText(resolvedCurr)}'),
                  if (balanceBefore != null)
                    _sumRow('الرصيد قبل السند', Fmt.money(balanceBefore)),
                  if (balanceAfter != null)
                    _sumRow('الرصيد بعد السند', Fmt.money(balanceAfter), bold: true),
                ],
              ),
            ),
            if (resolvedNote.isNotEmpty) ...[
              pw.SizedBox(height: 10),
              pw.Container(
                padding: const pw.EdgeInsets.all(10),
                decoration: pw.BoxDecoration(
                  color: PdfColor.fromHex('#FFFBEB'),
                  borderRadius: pw.BorderRadius.circular(6),
                  border: pw.Border.all(color: PdfColor.fromHex('#FDE68A'), width: 0.8),
                ),
                child: pw.Text('ملاحظة: $resolvedNote', style: const pw.TextStyle(fontSize: 9.5)),
              ),
            ],
            pw.Spacer(),
            _buildFooter(),
          ],
        ),
      ),
    );
    return doc.save();
  }

  static pw.Widget _miniStat(String label, String val) => pw.Container(
        padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: pw.BoxDecoration(
          color: PdfColors.white,
          borderRadius: pw.BorderRadius.circular(6),
          border: pw.Border.all(color: PdfColor.fromHex('#E2E8F0'), width: 0.7),
        ),
        child: pw.Column(
          children: [
            pw.Text(label, style: pw.TextStyle(fontSize: 8, color: PdfColor.fromHex('#64748B'))),
            pw.SizedBox(height: 2),
            pw.Text(val, style: pw.TextStyle(fontSize: 9.5, fontWeight: pw.FontWeight.bold)),
          ],
        ),
      );

  static pw.Widget _th(String text) => pw.Padding(
        padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 7),
        child: pw.Text(
          text,
          textAlign: pw.TextAlign.center,
          style: pw.TextStyle(fontSize: 9.5, fontWeight: pw.FontWeight.bold, color: PdfColors.white),
        ),
      );

  static pw.Widget _td(String text, {pw.TextAlign align = pw.TextAlign.right, bool bold = false, PdfColor? color}) {
    final boxAlign = align == pw.TextAlign.center
        ? pw.Alignment.center
        : (align == pw.TextAlign.left ? pw.Alignment.centerLeft : pw.Alignment.centerRight);
    return pw.Container(
      alignment: boxAlign,
      padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 6),
      child: pw.Text(
        cleanText(text),
        textAlign: align,
        style: pw.TextStyle(
          fontSize: 9,
          fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
          color: color ?? PdfColor.fromHex('#0F172A'),
        ),
      ),
    );
  }

  static pw.Widget _sumRow(String label, String value, {bool bold = false, double fontSize = 9.5, PdfColor? valueColor}) =>
      pw.Padding(
        padding: const pw.EdgeInsets.symmetric(vertical: 2.5),
        child: pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.Text(
              label,
              style: pw.TextStyle(
                fontSize: fontSize,
                fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
                color: PdfColor.fromHex('#334155'),
              ),
            ),
            pw.Text(
              value,
              style: pw.TextStyle(
                fontSize: fontSize,
                fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
                color: valueColor ?? PdfColor.fromHex('#0F172A'),
              ),
            ),
          ],
        ),
      );

  static Future<void> printPdf(Uint8List bytes, String jobName) async {
    await Printing.layoutPdf(name: cleanText(jobName), onLayout: (_) async => bytes);
  }

  static Future<void> sharePdf(Uint8List bytes, String fileName) async {
    await Printing.sharePdf(bytes: bytes, filename: fileName);
  }

  /// Saves a PDF invoice directly to the phone's Downloads folder (Download/LamasatInvoices)
  /// via native Android MediaStore without opening the share sheet.
  static Future<String?> savePdfToDevice(Uint8List pdfBytes, String baseName) async {
    final cleanedBase = baseName.replaceAll(RegExp(r'\.pdf$', caseSensitive: false), '');
    final safeBase = cleanedBase.replaceAll(RegExp(r'[^a-zA-Z0-9_\-]'), '_');
    final stamp = DateTime.now().millisecondsSinceEpoch % 100000;
    final fname = '${safeBase}_$stamp.pdf';

    try {
      final res = await _galleryChannel.invokeMethod<String>('savePdf', {
        'bytes': pdfBytes,
        'name': fname,
        'folder': 'LamasatInvoices',
      });
      if (res != null && res.isNotEmpty) return res;
    } catch (_) {}

    for (final dirPath in [
      '/storage/emulated/0/Download/LamasatInvoices',
      '/storage/emulated/0/Downloads/LamasatInvoices',
    ]) {
      try {
        final dir = Directory(dirPath);
        if (!await dir.exists()) await dir.create(recursive: true);
        final outFile = File('${dir.path}/$fname');
        await outFile.writeAsBytes(pdfBytes, flush: true);
        return outFile.path;
      } catch (_) {}
    }

    try {
      final tmpFile = File('${Directory.systemTemp.path}/$fname');
      await tmpFile.writeAsBytes(pdfBytes, flush: true);
      return tmpFile.path;
    } catch (_) {}
    return null;
  }

  /// Composites a rasterized PDF PNG onto a solid opaque white background
  /// so it never displays with a black background in Gallery or dark mode.
  static Future<Uint8List> _flattenPngOnWhite(Uint8List rawPng) async {
    try {
      final codec = await ui.instantiateImageCodec(rawPng);
      final frame = await codec.getNextFrame();
      final img = frame.image;
      final w = img.width;
      final h = img.height;

      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder, ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()));
      canvas.drawRect(
        ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
        ui.Paint()..color = const ui.Color(0xFFFFFFFF),
      );
      canvas.drawImage(img, ui.Offset.zero, ui.Paint());
      final picture = recorder.endRecording();
      final outImg = await picture.toImage(w, h);
      final data = await outImg.toByteData(format: ui.ImageByteFormat.png);
      img.dispose();
      outImg.dispose();
      if (data != null) return data.buffer.asUint8List();
    } catch (_) {}
    return rawPng;
  }

  /// Rasterizes the PDF invoice to crisp opaque white-background PNG image(s) at 220 DPI.
  /// By default (`share: false`), saves directly to the phone's Gallery (Pictures/LamasatInvoices)
  /// without opening the share sheet. Set `share: true` to open the share sheet instead.
  static Future<String?> saveAndShareAsImage(
    Uint8List pdfBytes,
    String baseName, {
    bool share = false,
  }) async {
    final safeBase = baseName.replaceAll(RegExp(r'[^a-zA-Z0-9_\-]'), '_');
    final stamp = DateTime.now().millisecondsSinceEpoch % 100000;
    final List<XFile> files = [];
    String? savedPath;
    int pageNum = 0;

    await for (final page in Printing.raster(pdfBytes, dpi: 220)) {
      pageNum++;
      final rawPng = await page.toPng();
      final whitePng = await _flattenPngOnWhite(rawPng);
      final fname = pageNum == 1 ? '${safeBase}_$stamp.png' : '${safeBase}_${stamp}_p$pageNum.png';

      if (share) {
        final tmpFile = File('${Directory.systemTemp.path}/$fname');
        await tmpFile.writeAsBytes(whitePng, flush: true);
        savedPath ??= tmpFile.path;
        files.add(XFile(tmpFile.path, mimeType: 'image/png', name: fname));
        continue;
      }

      // Direct save to Android Gallery via native MediaStore channel (zero permissions needed on Android 10+)
      bool savedViaGallery = false;
      try {
        final res = await _galleryChannel.invokeMethod<String>('saveImage', {
          'bytes': whitePng,
          'name': fname,
          'album': 'LamasatInvoices',
        });
        if (res != null && res.isNotEmpty) {
          savedPath ??= res;
          savedViaGallery = true;
        }
      } catch (_) {}

      if (savedViaGallery) continue;

      // Fallback direct file write to Pictures/LamasatInvoices or Download/Lamasat_Invoices
      for (final dirPath in [
        '/storage/emulated/0/Pictures/LamasatInvoices',
        '/storage/emulated/0/Download/Lamasat_Invoices',
      ]) {
        try {
          final dir = Directory(dirPath);
          if (!await dir.exists()) await dir.create(recursive: true);
          final outFile = File('${dir.path}/$fname');
          await outFile.writeAsBytes(whitePng, flush: true);
          savedPath ??= outFile.path;
          savedViaGallery = true;
          break;
        } catch (_) {}
      }

      if (!savedViaGallery) {
        final tmpFile = File('${Directory.systemTemp.path}/$fname');
        await tmpFile.writeAsBytes(whitePng, flush: true);
        savedPath ??= tmpFile.path;
      }
    }

    if (share && files.isNotEmpty) {
      await Share.shareXFiles(files, text: 'فاتورة - $safeBase');
    }
    return savedPath;
  }
}
