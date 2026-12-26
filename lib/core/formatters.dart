import 'package:intl/intl.dart';

class Fmt {
  static final NumberFormat _numFmt = NumberFormat('#,##0.##', 'en_US');

  static String money(dynamic value, {String currency = '', String? symbol}) {
    final n = toDouble(value);
    final formatted = _numFmt.format(n);
    final curr = symbol ?? currency;
    return curr.isEmpty ? formatted : '$formatted $curr';
  }

  static String qty(dynamic value) {
    final n = toDouble(value);
    if (n == n.roundToDouble()) return n.toInt().toString();
    return _numFmt.format(n);
  }

  static double toDouble(dynamic v, [double fallback = 0.0]) {
    if (v == null) return fallback;
    if (v is num) return v.toDouble();
    return double.tryParse(v.toString().replaceAll(',', '').trim()) ?? fallback;
  }

  static int toInt(dynamic v, [int fallback = 0]) {
    if (v == null) return fallback;
    if (v is int) return v;
    if (v is num) return v.toInt();
    return int.tryParse(v.toString().trim()) ?? fallback;
  }

  static String dateShort(dynamic raw) {
    if (raw == null) return '';
    final s = raw.toString().trim();
    if (s.isEmpty) return '';
    try {
      final dt = DateTime.parse(s).toLocal();
      return DateFormat('yyyy-MM-dd HH:mm').format(dt);
    } catch (_) {
      return s.length > 16 ? s.substring(0, 16) : s;
    }
  }

  static String todayIso() => DateFormat('yyyy-MM-dd').format(DateTime.now());

  static String daysAgoIso(int days) =>
      DateFormat('yyyy-MM-dd').format(DateTime.now().subtract(Duration(days: days)));

  static String normalizeDigits(String raw) {
    const arabicDigits = '٠١٢٣٤٥٦٧٨٩';
    const persianDigits = '۰۱۲۳۴۵۶۷۸۹';
    final buf = StringBuffer();
    for (final ch in raw.split('')) {
      final a = arabicDigits.indexOf(ch);
      final p = persianDigits.indexOf(ch);
      if (a >= 0) {
        buf.write(a);
      } else if (p >= 0) {
        buf.write(p);
      } else {
        buf.write(ch);
      }
    }
    return buf.toString();
  }

  static String normalizePhone(String raw) {
    return normalizeDigits(raw).replaceAll(RegExp(r'[^0-9]'), '');
  }
}
