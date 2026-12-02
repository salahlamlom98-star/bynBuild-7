
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

const green = Color(0xFF147D55);
final money = NumberFormat.currency(locale: 'ar_EG', symbol: ' ج.م', decimalDigits: 2);
final dateFmt = DateFormat('yyyy/MM/dd  hh:mm a', 'ar');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initializeDateFormatting('ar');
  await initializeDateFormatting('ar_EG');
  Intl.defaultLocale = 'ar';
  runApp(const CashierApp());
}

class StoreDb {
  static Database? _db;
  static Future<Database> get db async {
    if (_db != null) return _db!;
    final dir = await getDatabasesPath();
    _db = await openDatabase(p.join(dir, 'supermarket_cashier.db'),
      version: 1, onCreate: (d, v) async {
        await d.execute('''CREATE TABLE products(
          id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL,
          barcode TEXT NOT NULL DEFAULT '', category TEXT NOT NULL DEFAULT 'عام',
          price REAL NOT NULL, cost REAL NOT NULL DEFAULT 0,
          stock INTEGER NOT NULL DEFAULT 0, created_at TEXT NOT NULL)''');
        await d.execute('''CREATE TABLE sales(
          id INTEGER PRIMARY KEY AUTOINCREMENT, total REAL NOT NULL,
          paid REAL NOT NULL, change_amount REAL NOT NULL,
          items TEXT NOT NULL, created_at TEXT NOT NULL)''');
      });
    return _db!;
  }

  static Future<List<Map<String, Object?>>> products() async =>
      (await db).query('products', orderBy: 'name COLLATE NOCASE');
  static Future<void> saveProduct(Map<String, Object?> values, {int? id}) async {
    final d = await db;
    if (id == null) {
      await d.insert('products', {...values, 'created_at': DateTime.now().toIso8601String()});
    } else {
      await d.update('products', values, where: 'id=?', whereArgs: [id]);
    }
  }
  static Future<void> deleteProduct(int id) async =>
      (await db).delete('products', where: 'id=?', whereArgs: [id]);

  static Future<int> checkout(List<Map<String, dynamic>> cart, double paid) async {
    final d = await db;
    return d.transaction((txn) async {
      double total = 0;
      for (final item in cart) {
        final rows = await txn.query('products', where: 'id=?', whereArgs: [item['id']], limit: 1);
        if (rows.isEmpty) throw Exception('المنتج ${item['name']} غير موجود');
        final stock = rows.first['stock'] as int;
        final qty = item['qty'] as int;
        if (stock < qty) throw Exception('الكمية المتاحة من ${item['name']} هي $stock فقط');
        total += (item['price'] as num).toDouble() * qty;
      }
      if (paid < total) throw Exception('المبلغ المدفوع أقل من إجمالي الفاتورة');
      for (final item in cart) {
        await txn.rawUpdate('UPDATE products SET stock=stock-? WHERE id=?',
            [item['qty'], item['id']]);
      }
      final id = await txn.insert('sales', {
        'total': total, 'paid': paid, 'change_amount': paid-total,
        'items': jsonEncode(cart), 'created_at': DateTime.now().toIso8601String()
      });
      return id;
    });
  }
  static Future<List<Map<String, Object?>>> sales() async =>
      (await db).query('sales', orderBy: 'id DESC');
  static Future<Map<String, Object?>> summary() async {
    final d = await db;
    final now = DateTime.now();
    final start = DateTime(now.year, now.month, now.day).toIso8601String();
    final rows = await d.rawQuery(
      'SELECT COUNT(*) count, COALESCE(SUM(total),0) total FROM sales WHERE created_at>=?', [start]);
    final low = await d.rawQuery('SELECT COUNT(*) count FROM products WHERE stock<=5');
    final count = await d.rawQuery('SELECT COUNT(*) count FROM products');
    return {'salesCount': rows.first['count'], 'total': rows.first['total'],
      'low': low.first['count'], 'products': count.first['count']};
  }
}

class CashierApp extends StatelessWidget {
  const CashierApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false, title: 'كاشير السوبر ماركت',
    theme: ThemeData(colorScheme: ColorScheme.fromSeed(seedColor: green),
      useMaterial3: true, scaffoldBackgroundColor: const Color(0xFFF5F7F6),
      appBarTheme: const AppBarTheme(backgroundColor: Colors.white, foregroundColor: Color(0xFF17352A))),
    home: const HomePage());
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  int tab = 0;
  bool loading = true;
  List<Map<String, Object?>> products = [];
  List<Map<String, Object?>> sales = [];
  Map<String, Object?> stats = {};
  final cart = <Map<String, dynamic>>[];
  final search = TextEditingController();
  String query = '';

  @override void initState() { super.initState(); refresh(); }
  @override void dispose() { search.dispose(); super.dispose(); }

  Future<void> refresh() async {
    try {
      final result = await Future.wait([StoreDb.products(), StoreDb.sales()]);
      final s = await StoreDb.summary();
      if (!mounted) return;
      setState(() { products = result[0]; sales = result[1]; stats = s; loading = false; });
    } catch (e) {
      if (!mounted) return;
      setState(() => loading = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('تعذر تحميل البيانات: $e')));
    }
  }

  List<Map<String, Object?>> get filtered {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return products;
    return products.where((x) => '${x['name']} ${x['barcode']} ${x['category']}'.toLowerCase().contains(q)).toList();
  }

  void addToCart(Map<String, Object?> product) {
    final id = product['id'] as int;
    final stock = product['stock'] as int;
    final index = cart.indexWhere((x) => x['id'] == id);
    final qty = index < 0 ? 0 : cart[index]['qty'] as int;
    if (stock <= qty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('لا توجد كمية كافية في المخزون')));
      return;
    }
    setState(() {
      if (index < 0) {
        cart.add({'id': id, 'name': product['name'], 'price': (product['price'] as num).toDouble(), 'cost': (product['cost'] as num).toDouble(), 'qty': 1});
      } else { cart[index]['qty'] = qty + 1; }
    });
  }

  double get cartTotal => cart.fold(0, (v, x) => v + x['price'] * x['qty']);

  Future<void> productDialog({Map<String, Object?>? product}) async {
    final name = TextEditingController(text: product?['name']?.toString() ?? '');
    final barcode = TextEditingController(text: product?['barcode']?.toString() ?? '');
    final category = TextEditingController(text: product?['category']?.toString() ?? 'عام');
    final price = TextEditingController(text: product?['price']?.toString() ?? '');
    final cost = TextEditingController(text: product?['cost']?.toString() ?? '0');
    final stock = TextEditingController(text: product?['stock']?.toString() ?? '0');
    final key = GlobalKey<FormState>();
    final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: Text(product == null ? 'إضافة منتج' : 'تعديل المنتج'),
      content: SizedBox(width: 440, child: Form(key: key, child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
        _field(name, 'اسم المنتج', required: true),
        _field(barcode, 'الباركود (اختياري)'),
        _field(category, 'القسم'),
        _field(price, 'سعر البيع', number: true, required: true),
        _field(cost, 'سعر التكلفة', number: true),
        _field(stock, 'الكمية بالمخزون', number: true, integer: true),
      ])))),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('إلغاء')),
        FilledButton(onPressed: () { if (key.currentState!.validate()) Navigator.pop(ctx, true); }, child: const Text('حفظ'))],
    ));
    if (ok == true) {
      await StoreDb.saveProduct({
        'name': name.text.trim(), 'barcode': barcode.text.trim(),
        'category': category.text.trim().isEmpty ? 'عام' : category.text.trim(),
        'price': double.parse(price.text), 'cost': double.tryParse(cost.text) ?? 0,
        'stock': int.tryParse(stock.text) ?? 0,
      }, id: product?['id'] as int?);
      await refresh();
    }
    for (final c in [name, barcode, category, price, cost, stock]) { c.dispose(); }
  }

  Widget _field(TextEditingController c, String label, {bool number = false, bool integer = false, bool required = false}) =>
    Padding(padding: const EdgeInsets.only(bottom: 12), child: TextFormField(controller: c,
      keyboardType: number ? const TextInputType.numberWithOptions(decimal: true) : TextInputType.text,
      inputFormatters: number ? [FilteringTextInputFormatter.allow(RegExp(integer ? r'[0-9]' : r'[0-9.]'))] : [],
      decoration: InputDecoration(labelText: label, border: const OutlineInputBorder(), isDense: true),
      validator: (v) {
        if (required && (v == null || v.trim().isEmpty)) return 'هذا الحقل مطلوب';
        if (number && (v == null || double.tryParse(v) == null || double.parse(v) < 0)) return 'أدخل رقمًا صحيحًا';
        return null;
      }));

  Future<void> checkoutDialog() async {
    if (cart.isEmpty) return;
    final paid = TextEditingController(text: cartTotal.toStringAsFixed(2));
    final amount = await showDialog<double>(context: context, builder: (ctx) => StatefulBuilder(builder: (ctx, setD) =>
      AlertDialog(title: const Text('إتمام البيع'), content: Column(mainAxisSize: MainAxisSize.min, children: [
        Text('الإجمالي: ${money.format(cartTotal)}', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: green)),
        const SizedBox(height: 14),
        TextField(controller: paid, autofocus: true, keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(labelText: 'المبلغ المدفوع', border: OutlineInputBorder()),
          onChanged: (_) => setD(() {})),
        const SizedBox(height: 10),
        Text('الباقي: ${money.format((double.tryParse(paid.text) ?? 0) - cartTotal)}'),
      ]), actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء')),
        FilledButton(onPressed: () { final v = double.tryParse(paid.text); if (v != null && v >= cartTotal) Navigator.pop(ctx, v); },
          child: const Text('تأكيد البيع')),
      ])));
    if (amount == null) { paid.dispose(); return; }
    try {
      final total = cartTotal;
      final items = cart.map((e) => Map<String, dynamic>.from(e)).toList();
      final id = await StoreDb.checkout(items, amount);
      setState(() => cart.clear());
      await refresh();
      if (!mounted) return;
      paid.dispose();
      await showDialog<void>(context: context, builder: (ctx) => AlertDialog(
        title: const Row(children: [Icon(Icons.check_circle, color: green), SizedBox(width: 8), Text('تم البيع بنجاح')]),
        content: SizedBox(width: 340, child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Center(child: Text('فاتورة رقم #$id', style: const TextStyle(fontWeight: FontWeight.bold))),
          const Divider(),
          ...items.map((x) => Padding(padding: const EdgeInsets.symmetric(vertical: 3), child: Row(children: [
            Expanded(child: Text('${x['name']} × ${x['qty']}')), Text(money.format(x['price'] * x['qty']))]))),
          const Divider(),
          _receiptLine('الإجمالي', money.format(total)),
          _receiptLine('المدفوع', money.format(amount)),
          _receiptLine('الباقي', money.format(amount-total)),
        ])),
        actions: [FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('تم'))],
      ));
    } catch (e) {
      paid.dispose();
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('لم يتم البيع: $e')));
      await refresh();
    }
  }

  Widget _receiptLine(String a, String b) => Padding(padding: const EdgeInsets.symmetric(vertical: 3), child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [Text(a), Text(b, style: const TextStyle(fontWeight: FontWeight.bold))]));

  Future<void> deleteProduct(Map<String, Object?> product) async {
    final yes = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('حذف المنتج؟'), content: Text('سيتم حذف ${product['name']} من قائمة المنتجات.'),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('إلغاء')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('حذف'))]));
    if (yes == true) { await StoreDb.deleteProduct(product['id'] as int); await refresh(); }
  }

  @override Widget build(BuildContext context) {
    final pages = [_cashier(), _inventory(), _history(), _reports()];
    return Directionality(textDirection: TextDirection.rtl, child: Scaffold(
      appBar: AppBar(title: const Row(children: [Icon(Icons.storefront, color: green), SizedBox(width: 8), Text('كاشير السوبر ماركت', style: TextStyle(fontWeight: FontWeight.bold))]),
        actions: [IconButton(tooltip: 'تحديث', onPressed: refresh, icon: const Icon(Icons.refresh))]),
      body: loading ? const Center(child: CircularProgressIndicator()) : IndexedStack(index: tab, children: pages),
      floatingActionButton: tab == 1 ? FloatingActionButton.extended(onPressed: () => productDialog(), icon: const Icon(Icons.add), label: const Text('إضافة منتج')) : null,
      bottomNavigationBar: NavigationBar(selectedIndex: tab, onDestinationSelected: (v) => setState(() => tab = v),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.point_of_sale), label: 'الكاشير'),
          NavigationDestination(icon: Icon(Icons.inventory_2_outlined), label: 'المخزون'),
          NavigationDestination(icon: Icon(Icons.receipt_long), label: 'الفواتير'),
          NavigationDestination(icon: Icon(Icons.analytics_outlined), label: 'التقارير'),
        ]),
    ));
  }

  Widget _cashier() => Column(children: [
    Padding(padding: const EdgeInsets.fromLTRB(12, 12, 12, 8), child: TextField(controller: search,
      onChanged: (v) => setState(() => query = v), decoration: InputDecoration(
        hintText: 'ابحث باسم المنتج أو الباركود...', prefixIcon: const Icon(Icons.search),
        suffixIcon: query.isNotEmpty ? IconButton(onPressed: () { search.clear(); setState(() => query = ''); }, icon: const Icon(Icons.close)) : null,
        filled: true, fillColor: Colors.white, border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none)))),
    Expanded(child: filtered.isEmpty ? _empty('لا توجد منتجات. أضف منتجات من صفحة المخزون.') :
      LayoutBuilder(builder: (ctx, c) => GridView.builder(padding: const EdgeInsets.all(10),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: c.maxWidth > 850 ? 5 : c.maxWidth > 560 ? 4 : 2,
          childAspectRatio: 1.3, crossAxisSpacing: 9, mainAxisSpacing: 9),
        itemCount: filtered.length, itemBuilder: (ctx, i) {
          final x = filtered[i]; final stock = x['stock'] as int;
          return Card(child: InkWell(borderRadius: BorderRadius.circular(12), onTap: stock > 0 ? () => addToCart(x) : null,
            child: Padding(padding: const EdgeInsets.all(11), child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
              Text(x['name'].toString(), maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.bold)),
              Text(x['category'].toString(), style: TextStyle(color: Colors.grey.shade600, fontSize: 12)),
              Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                Flexible(child: Text(money.format(x['price']), style: const TextStyle(color: green, fontWeight: FontWeight.bold))),
                Text('مخزون $stock', style: TextStyle(fontSize: 11, color: stock <= 5 ? Colors.red : Colors.grey)),
              ])
            ]))));
        })),
    Container(color: Colors.white, padding: const EdgeInsets.fromLTRB(14, 10, 14, 12), child: Column(children: [
      Row(children: [const Icon(Icons.shopping_cart_outlined, color: green), const SizedBox(width: 7),
        Text('السلة (${cart.fold<int>(0, (s, x) => s + (x['qty'] as int))})', style: const TextStyle(fontWeight: FontWeight.bold)),
        const Spacer(), Text(money.format(cartTotal), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18, color: green))]),
      if (cart.isNotEmpty) SizedBox(height: 88, child: ListView.builder(scrollDirection: Axis.horizontal, itemCount: cart.length,
        itemBuilder: (ctx, i) => Container(width: 190, margin: const EdgeInsets.only(left: 8, top: 8),
          decoration: BoxDecoration(color: const Color(0xFFF3F7F5), borderRadius: BorderRadius.circular(10)),
          child: Padding(padding: const EdgeInsets.all(8), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(cart[i]['name'], maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
            const Spacer(), Row(children: [
              _qtyButton(Icons.remove, () => setState(() { cart[i]['qty']--; if (cart[i]['qty'] <= 0) cart.removeAt(i); })),
              Padding(padding: const EdgeInsets.symmetric(horizontal: 8), child: Text('${cart[i]['qty']}')),
              _qtyButton(Icons.add, () {
                final prod = products.firstWhere((x) => x['id'] == cart[i]['id']);
                if (cart[i]['qty'] < (prod['stock'] as int)) setState(() => cart[i]['qty']++);
              }),
              const Spacer(), Text(money.format(cart[i]['price'] * cart[i]['qty']), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold))
            ])
          ])))),
      const SizedBox(height: 8),
      SizedBox(width: double.infinity, child: FilledButton.icon(onPressed: cart.isEmpty ? null : checkoutDialog,
        icon: const Icon(Icons.payment), label: const Text('تحصيل وإتمام البيع'), style: FilledButton.styleFrom(padding: const EdgeInsets.all(13))))
    ]))
  ]);

  Widget _qtyButton(IconData icon, VoidCallback onTap) => InkWell(onTap: onTap, child: Container(
    padding: const EdgeInsets.all(3), decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(5)), child: Icon(icon, size: 17)));

  Widget _inventory() => Column(children: [
    Padding(padding: const EdgeInsets.all(12), child: Row(children: [
      Expanded(child: _stat('عدد المنتجات', '${products.length}', Icons.inventory_2, green)),
      const SizedBox(width: 8), Expanded(child: _stat('نواقص المخزون', '${products.where((x) => (x['stock'] as int) <= 5).length}', Icons.warning_amber, Colors.orange)),
    ])),
    Expanded(child: products.isEmpty ? _empty('لم تتم إضافة منتجات بعد') : ListView.separated(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 12), itemCount: products.length,
      separatorBuilder: (_, __) => const SizedBox(height: 6), itemBuilder: (ctx, i) {
        final x = products[i]; final low = (x['stock'] as int) <= 5;
        return Card(child: ListTile(leading: CircleAvatar(backgroundColor: low ? Colors.orange.shade50 : Colors.green.shade50,
          child: Icon(Icons.inventory_2_outlined, color: low ? Colors.orange : green)),
          title: Text(x['name'].toString(), style: const TextStyle(fontWeight: FontWeight.bold)),
          subtitle: Text('${x['category']} • ${x['barcode'].toString().isEmpty ? 'بدون باركود' : x['barcode']}\nالكمية: ${x['stock']}  |  التكلفة: ${money.format(x['cost'])}'),
          isThreeLine: true, trailing: SizedBox(width: 92, child: Row(children: [
            IconButton(tooltip: 'تعديل', onPressed: () => productDialog(product: x), icon: const Icon(Icons.edit_outlined, size: 20)),
            IconButton(tooltip: 'حذف', onPressed: () => deleteProduct(x), icon: const Icon(Icons.delete_outline, size: 20, color: Colors.red)),
          ]))));
      })),
  ]);

  Widget _history() => sales.isEmpty ? _empty('لا توجد فواتير مبيعات حتى الآن') : ListView.builder(
    padding: const EdgeInsets.all(12), itemCount: sales.length, itemBuilder: (ctx, i) {
      final s = sales[i]; final items = (jsonDecode(s['items'] as String) as List).cast<Map<String, dynamic>>();
      return Card(child: ExpansionTile(title: Text('فاتورة #${s['id']}  •  ${money.format(s['total'])}', style: const TextStyle(fontWeight: FontWeight.bold)),
        subtitle: Text(dateFmt.format(DateTime.parse(s['created_at'] as String))),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        children: [...items.map((x) => _receiptLine('${x['name']} × ${x['qty']}', money.format(x['price'] * x['qty']))),
          const Divider(), _receiptLine('المدفوع', money.format(s['paid'])), _receiptLine('الباقي', money.format(s['change_amount']))]));
    });

  Widget _reports() {
    final total = (stats['total'] as num? ?? 0).toDouble();
    final count = stats['salesCount'] ?? 0;
    final profit = sales.fold<double>(0, (sum, s) {
      final items = (jsonDecode(s['items'] as String) as List).cast<Map<String, dynamic>>();
      double cost = 0;
      for (final item in items) {
        if (item['cost'] != null) cost += (item['cost'] as num).toDouble() * (item['qty'] as int);
      }
      return sum + ((s['total'] as num).toDouble() - cost);
    });
    return ListView(padding: const EdgeInsets.all(14), children: [
      const Text('ملخص اليوم', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
      const SizedBox(height: 12),
      Row(children: [Expanded(child: _stat('مبيعات اليوم', money.format(total), Icons.payments, green)),
        const SizedBox(width: 8), Expanded(child: _stat('عدد الفواتير', '$count', Icons.receipt_long, Colors.blue))]),
      const SizedBox(height: 8),
      Row(children: [Expanded(child: _stat('منتجات المخزون', '${stats['products'] ?? 0}', Icons.inventory, Colors.teal)),
        const SizedBox(width: 8), Expanded(child: _stat('منتجات منخفضة', '${stats['low'] ?? 0}', Icons.warning_amber, Colors.orange))]),
      const SizedBox(height: 18),
      Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('تقدير الربح من الفواتير المحفوظة', style: TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 8), Text(money.format(profit), style: const TextStyle(fontSize: 23, color: green, fontWeight: FontWeight.bold)),
        const SizedBox(height: 4), Text('حُسب من سعر التكلفة المحفوظ وقت تسجيل الفاتورة.', style: TextStyle(fontSize: 12, color: Colors.grey.shade600))
      ]))),
      const SizedBox(height: 10),
      OutlinedButton.icon(onPressed: refresh, icon: const Icon(Icons.refresh), label: const Text('تحديث التقارير')),
    ]);
  }

  Widget _stat(String label, String value, IconData icon, Color color) => Card(child: Padding(padding: const EdgeInsets.all(13), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
    Icon(icon, color: color), const SizedBox(height: 8), Text(value, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
    Text(label, style: TextStyle(color: Colors.grey.shade600, fontSize: 12))
  ])));

  Widget _empty(String text) => Center(child: Padding(padding: const EdgeInsets.all(24), child: Column(mainAxisSize: MainAxisSize.min, children: [
    Icon(Icons.inbox_outlined, size: 52, color: Colors.grey.shade400), const SizedBox(height: 10),
    Text(text, textAlign: TextAlign.center, style: TextStyle(color: Colors.grey.shade600))
  ])));
}
