import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import '../../core/pdf_preview_dialog.dart';
import '../../core/permission_policy.dart';
import '../../core/print_utils.dart';
import '../../database/database_helper.dart';
import '../../services/report_export_service.dart';

class TreasuryScreen extends StatefulWidget {
  const TreasuryScreen({super.key});
  @override
  State<TreasuryScreen> createState() => _TreasuryScreenState();
}

class _TreasuryScreenState extends State<TreasuryScreen> {
  final db = DatabaseHelper.instance;
  final format = DateFormat('yyyy-MM-dd', 'en');
  final money = NumberFormat('#,##0.00');
  String cash(int n) => money.format(n / 100);
  DateTime start = DateUtils.dateOnly(DateTime.now()).copyWith(day: 1),
      end = DateUtils.dateOnly(DateTime.now());
  int? account;
  int generation = 0;
  bool busy = false, unmatched = false;
  String search = '';
  final criteria = <String, String>{};
  static const facets = [
    'tenant',
    'location',
    'operation',
    'payment_bank_name',
  ];
  String subtotal(List<TreasuryRow> rows) {
    int total(String k) =>
        rows.fold<int>(0, (sum, row) => sum + (row[k] as int));
    final incoming = total('incoming'), outgoing = total('outgoing');
    return 'المعروض (${rows.length}) • وارد ${cash(incoming)} • صادر ${cash(outgoing)} • صافي ${cash(incoming - outgoing)}';
  }

  Widget facet(String key, List<TreasuryRow> rows) {
    final options =
        rows
            .map((row) => row[key])
            .whereType<String>()
            .where((v) => v.trim().isNotEmpty)
            .toSet()
            .toList()
          ..sort();
    return SizedBox(
      width: 190,
      child: DropdownButton<String>(
        isExpanded: true,
        value: criteria[key] ?? '',
        items: [
          DropdownMenuItem(value: '', child: Text('الكل • ${columns[key]}')),
          for (final value in options)
            DropdownMenuItem(
              value: value,
              child: Text(value, overflow: TextOverflow.ellipsis),
            ),
        ],
        onChanged: busy
            ? null
            : (value) => setState(() {
                if (value == null || value.isEmpty) {
                  criteria.remove(key);
                } else {
                  criteria[key] = value;
                }
              }),
      ),
    );
  }

  List<TreasuryRow> accounts = [];
  TreasuryStatement? report;
  String? error;
  bool can(AppPermissionAction a) => PermissionRuntime.allows('accounting', a);
  @override
  void initState() {
    super.initState();
    PermissionRuntime.authorizationRevision.addListener(reset);
    reset();
  }

  @override
  void dispose() {
    PermissionRuntime.authorizationRevision.removeListener(reset);
    super.dispose();
  }

  void reset() {
    generation++;
    setState(() {
      accounts = [];
      report = null;
      account = null;
      busy = false;
      search = '';
      unmatched = false;
      criteria.clear();
      error = null;
    });
    if (can(AppPermissionAction.view)) load();
  }

  Future<void> load() async {
    final token = ++generation;
    setState(() {
      busy = true;
      report = null;
      error = null;
    });
    try {
      final options = await db.getOwnerSettlementCashAccounts();
      if (!mounted || token != generation) return;
      final result = await db.treasuryStatement(
        format.format(start),
        format.format(end),
        account: account,
      );
      if (mounted && token == generation) {
        setState(() {
          accounts = options;
          criteria.removeWhere(
            (k, v) => !result.lines.any((row) => row[k] == v),
          );
          report = result;
        });
      }
    } catch (e) {
      if (mounted && token == generation) setState(() => error = e.toString());
    } finally {
      if (mounted && token == generation) setState(() => busy = false);
    }
  }

  Future<void> run(Future<void> Function(int token) action) async {
    if (busy) return;
    final token = generation;
    setState(() => busy = true);
    try {
      await action(token);
    } catch (e) {
      if (mounted && token == generation) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('تعذر التنفيذ: $e')));
      }
    } finally {
      if (mounted && token == generation) setState(() => busy = false);
    }
  }

  Future<void> date(bool from) async {
    final token = generation;
    final selected = await showDatePicker(
      context: context,
      initialDate: from ? start : end,
      firstDate: DateTime(1900),
      lastDate: DateTime(2200),
    );
    if (selected == null || !mounted || token != generation) return;
    if (from) {
      start = selected;
      if (end.isBefore(start)) end = start;
    } else {
      end = selected;
      if (start.isAfter(end)) start = end;
    }
    await load();
  }

  String name(TreasuryRow a) => "${a['code']} • ${a['name']}";
  static const actions = {
    'transfer': 'تحويل داخلي',
    'bank': 'إدخال حركة بنك',
    'count': 'جرد صندوق',
  };
  Future<void> create(String kind) => run((token) async {
    final source = account!;
    final form = GlobalKey<FormState>();
    int? target;
    var reference = '';
    var amount = 0;
    var day = end;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          title: Text(actions[kind]!),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Form(
                key: form,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(name(accounts.firstWhere((a) => a['id'] == source))),
                    TextButton(
                      onPressed: () async {
                        final value = await showDatePicker(
                          context: ctx,
                          initialDate: day,
                          firstDate: start,
                          lastDate: end,
                        );
                        if (value != null && ctx.mounted) {
                          update(() => day = value);
                        }
                      },
                      child: Text(format.format(day)),
                    ),
                    if (kind == 'transfer')
                      DropdownButtonFormField<int>(
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'إلى حساب',
                        ),
                        items: [
                          for (final a in accounts)
                            if (a['id'] != source)
                              DropdownMenuItem(
                                value: a['id'] as int,
                                child: Text(name(a)),
                              ),
                        ],
                        onChanged: (v) => target = v,
                        validator: (v) =>
                            v == null ? 'اختر الحساب المستلم' : null,
                      ),
                    TextFormField(
                      maxLength: 120,
                      decoration: const InputDecoration(
                        labelText: 'مرجع فريد للحساب',
                      ),
                      onChanged: (v) => reference = v,
                      validator: (v) =>
                          reference.trim().isEmpty ? 'أدخل المرجع' : null,
                    ),
                    TextFormField(
                      decoration: InputDecoration(
                        labelText: kind == 'bank'
                            ? 'المبلغ (الوارد موجب والصادر سالب)'
                            : kind == 'count'
                            ? 'النقد الفعلي في نهاية اليوم'
                            : 'مبلغ التحويل',
                      ),
                      validator: (v) {
                        final value = v?.trim() ?? '';
                        if (!RegExp(
                          r'^-?[0-9]{1,12}([.][0-9]{1,2})?$',
                        ).hasMatch(value)) {
                          return 'أدخل مبلغًا صحيحًا بمنزلتين عشريتين كحد أقصى';
                        }
                        amount = (double.parse(value) * 100).round();
                        return (kind != 'bank' && amount < 0) ||
                                (kind != 'count' && amount == 0)
                            ? 'راجع المبلغ'
                            : null;
                      },
                    ),
                    const SizedBox(height: 12),
                    Text(
                      kind == 'transfer'
                          ? 'سيُرحّل قيد مدين للحساب المستلم ودائن للحساب المصدر.'
                          : 'للمطابقة والاعتماد من مستخدم آخر. لا يُنشأ قيد مالي.',
                    ),
                  ],
                ),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () {
                if (form.currentState!.validate()) Navigator.pop(ctx, true);
              },
              child: Text(kind == 'transfer' ? 'ترحيل التحويل' : 'حفظ'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || token != generation || accepted != true) return;
    await db.recordTreasuryEvent(
      kind: kind,
      account: source,
      destination: target,
      date: format.format(day),
      reference: reference,
      amountMinor: amount,
    );
    if (mounted && token == generation) await load();
  });

  Future<void> approve(TreasuryRow event) => run((token) async {
    final bank = event['kind'] == 'bank';
    final options = report!.lines
        .where(
          (r) =>
              r['account_id'] == event['account_id'] &&
              r['matched'] == null &&
              r['day'] == event['event_date'] &&
              (r['incoming'] as int) - (r['outgoing'] as int) ==
                  event['amount_minor'],
        )
        .toList();
    final diff = bank
        ? 0
        : (event['amount_minor'] as int) - (event['book_minor'] as int);
    final offsets = diff == 0
        ? <TreasuryRow>[]
        : await db.countOffsets(diff > 0);
    if (!mounted || token != generation) return;
    final selected = await showDialog<int>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(
          bank
              ? 'اختر حركة الأستاذ المطابقة'
              : 'اعتماد الجرد • فرق ${cash(diff)}',
        ),
        children: [
          if (bank && options.isEmpty)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                'لا توجد حركة متاحة بنفس الحساب والتاريخ والمبلغ والاتجاه.',
              ),
            ),
          if (bank)
            for (final r in options)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, r['id'] as int),
                child: Text(
                  "قيد ${r['journal_id']} • سطر ${r['id']} • ${r['description']} • ${r['reference'] ?? ''}",
                ),
              )
          else
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, 0),
              child: Text(
                "اعتماد دون ترحيل • الفرق ${cash((event['amount_minor'] as int) - (event['book_minor'] as int))}",
              ),
            ),
          if (offsets.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.all(14),
              child: Text(
                diff > 0
                    ? 'ترحيل الزيادة كإيراد فقط إذا كانت مستحقة للمكتب'
                    : 'ترحيل العجز كمصروف فقط إذا تحمله المكتب',
              ),
            ),
            for (final a in offsets)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, a['id'] as int),
                child: Text(
                  "تسوية ${cash(diff.abs())} • ${a['code']} — ${a['name']}",
                ),
              ),
          ],
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('إلغاء'),
          ),
        ],
      ),
    );
    if (selected == null || !mounted || token != generation) return;
    if (!bank && selected != 0) {
      final offset = offsets.singleWhere((a) => a['id'] == selected);
      final confirm = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('تأكيد اعتماد الجرد وترحيل الفرق'),
          content: Text(
            "${event['account']} • ${cash(diff)} • ${offset['code']} — ${offset['name']}",
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('اعتماد وترحيل'),
            ),
          ],
        ),
      );
      if (confirm != true || !mounted || token != generation) return;
    }
    await db.approveTreasuryEvent(
      event['id'] as int,
      line: bank ? selected : null,
      offset: !bank && selected != 0 ? selected : null,
    );
    if (mounted && token == generation) await load();
  });

  static const columns = {
    'day': 'التاريخ',
    'account': 'الحساب',
    'journal_id': 'القيد',
    'voucher': 'السند',
    'operation': 'العملية',
    'tenant': 'المستأجر',
    'location': 'العقار / الوحدة',
    'party_name': 'الطرف',
    'description': 'البيان',
    'payment_bank_name': 'البنك',
    'reference': 'المرجع',
    'actor': 'المستخدم',
    'incoming': 'وارد',
    'outgoing': 'صادر',
    'matched': 'رقم المطابقة',
  };
  List<TreasuryRow> get visible => report!.lines
      .where(
        (r) =>
            criteria.entries.every((e) => r[e.key] == e.value) &&
            (!unmatched || r['matched'] == null) &&
            columns.keys.any(
              (k) => (r[k]?.toString() ?? '').toLowerCase().contains(search),
            ),
      )
      .toList();
  List<Object?> cells(TreasuryRow row) => [
    for (final k in columns.keys)
      if (k == 'incoming' || k == 'outgoing')
        (row[k] as int) / 100
      else
        row[k]?.toString() ?? '—',
  ];

  Future<void> export(bool excel) => run((token) async {
    final r = report!;
    final rows = visible;
    final title =
        "حركة النقد والبنوك • ${format.format(start)} — ${format.format(end)} • ${account == null ? 'كل الحسابات' : name(accounts.firstWhere((a) => a['id'] == account))}";
    final filter =
        "${subtotal(rows)} • ${criteria.entries.map((e) => '${columns[e.key]}: ${e.value}').join(' • ')} • ${unmatched ? 'غير المطابقة فقط' : 'كل الحالات'} • بحث: $search";
    final totals =
        "كامل الفترة قبل التصفية • افتتاحي ${cash(r.opening)} • وارد ${cash(r.incoming)} • صادر ${cash(r.outgoing)} • صافي ${cash(r.incoming - r.outgoing)} • ختامي ${cash(r.closing)}";
    bool current() =>
        mounted &&
        token == generation &&
        can(AppPermissionAction.view) &&
        can(AppPermissionAction.print);
    if (!current()) return;
    if (excel) {
      final result = await ReportExportService().exportReport(
        format: ReportExportFormat.xlsx,
        isAuthorized: current,
        data: ReportExportData(
          title: title,
          sheetName: 'حركة النقد',
          fileName: 'حركة_النقد_${format.format(end)}',
          metadataRows: [
            [title],
            [filter],
            [totals],
          ],
          headers: columns.values.toList(),
          rows: rows.map(cells).toList(),
        ),
      );
      if (mounted && current() && result.status == ReportExportStatus.saved) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('تم الحفظ في ${result.path}')));
      }
      return;
    }
    final company = await db.getCompanyInfo();
    final theme = await PrintUtils.loadArabicTheme();
    final pdf = pw.Document();
    pdf.addPage(
      pw.MultiPage(
        maxPages: rows.length + 20,
        pageTheme: PrintUtils.pageTheme(
          theme: theme,
          companyInfo: company,
          pageFormat: PdfPageFormat.a3.landscape,
        ),
        footer: (ctx) => PrintUtils.buildPageFooter(ctx, company),
        build: (_) => [
          for (final line in [title, filter, totals])
            pw.Text(line, textDirection: pw.TextDirection.rtl),
          pw.TableHelper.fromTextArray(
            headers: columns.values.toList(),
            data: [
              for (final row in rows)
                [
                  for (final cell in cells(row))
                    cell is double ? money.format(cell) : cell.toString(),
                ],
            ],
            tableDirection: pw.TextDirection.rtl,
            headerDirection: pw.TextDirection.rtl,
            cellStyle: const pw.TextStyle(fontSize: 8),
          ),
        ],
      ),
    );
    final bytes = await pdf.save();
    if (mounted && current()) {
      await PdfDocumentPreviewDialog.show(
        context: context,
        bytes: bytes,
        fileName: 'حركة_النقد',
        preferredIntent: PdfPreviewIntent.printDocument,
        permissionModule: 'accounting',
      );
    }
  });

  @override
  Widget build(BuildContext context) {
    if (!can(AppPermissionAction.view)) {
      return const Center(child: Text('لا تملك صلاحية الحسابات'));
    }
    final r = report;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Wrap(
          spacing: 10,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SizedBox(
              width: 280,
              child: DropdownButtonFormField<int>(
                key: ValueKey(account),
                initialValue: account ?? 0,
                isExpanded: true,
                items: [
                  const DropdownMenuItem(
                    value: 0,
                    child: Text('كل الصناديق والبنوك'),
                  ),
                  for (final a in accounts)
                    DropdownMenuItem(
                      value: a['id'] as int,
                      child: Text(name(a)),
                    ),
                ],
                onChanged: busy
                    ? null
                    : (id) {
                        account = id == 0 ? null : id;
                        load();
                      },
              ),
            ),
            for (final from in [true, false])
              OutlinedButton(
                onPressed: busy ? null : () => date(from),
                child: Text(
                  "${from ? 'من' : 'حتى'} ${format.format(from ? start : end)}",
                ),
              ),
            IconButton(
              onPressed: busy ? null : load,
              icon: const Icon(Icons.refresh),
              tooltip: 'تحديث',
            ),
            if (can(AppPermissionAction.print))
              for (final excel in [true, false])
                TextButton(
                  onPressed: busy || r == null ? null : () => export(excel),
                  child: Text(excel ? 'Excel' : 'PDF'),
                ),
          ],
        ),
        if (busy) const LinearProgressIndicator(),
        if (error != null) Text(error!),
        if (r != null) ...[
          const SizedBox(height: 12),
          Text(
            'افتتاحي ${cash(r.opening)}   |   وارد ${cash(r.incoming)}   |   صادر ${cash(r.outgoing)}   |   صافي الحركة ${cash(r.incoming - r.outgoing)}   |   ختامي ${cash(r.closing)}',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const Text(
            'الأرصدة لكامل الفترة. التحويل الداخلي يظهر في الجانبين عند اختيار كل الحسابات. اختر حسابًا لإدخال حركة أو جرد.',
          ),
          Wrap(
            spacing: 8,
            children: [
              for (final e in actions.entries)
                if (can(
                  e.key == 'transfer'
                      ? AppPermissionAction.post
                      : AppPermissionAction.add,
                ))
                  OutlinedButton(
                    onPressed: busy || account == null
                        ? null
                        : () => create(e.key),
                    child: Text(e.value),
                  ),
            ],
          ),
          for (final e in r.events)
            ListTile(
              title: Text(
                "${actions[e['kind']]} • ${e['account']} • ${e['event_date']} • ${e['reference']} • ${cash(e['amount_minor'] as int)}",
              ),
              subtitle: Text(
                e['kind'] == 'count'
                    ? "الدفتر ${cash(e['book_minor'] as int)} • الفرق ${cash((e['amount_minor'] as int) - (e['book_minor'] as int))}"
                    : e['matched_line_id'] == null
                    ? 'غير مطابق'
                    : "سطر الأستاذ ${e['matched_line_id']}",
              ),
              trailing: e['approved_by'] != null
                  ? const Text('معتمد')
                  : TextButton(
                      onPressed:
                          busy ||
                              !can(AppPermissionAction.post) ||
                              e['created_by'] == PermissionRuntime.userId
                          ? null
                          : () => approve(e),
                      child: const Text('مراجعة واعتماد'),
                    ),
            ),
          Wrap(
            spacing: 12,
            children: [for (final key in facets) facet(key, r.lines)],
          ),
          Text(subtotal(visible)),
          Row(
            children: [
              Expanded(
                child: TextField(
                  key: ValueKey(PermissionRuntime.authorizationRevision.value),
                  enabled: !busy,
                  decoration: const InputDecoration(
                    hintText:
                        'بحث بالعقار أو الوحدة أو المستأجر أو الطرف أو البنك أو العملية أو المرجع',
                  ),
                  onChanged: (s) =>
                      setState(() => search = s.trim().toLowerCase()),
                ),
              ),
              FilterChip(
                label: const Text('غير المطابق فقط'),
                selected: unmatched,
                onSelected: busy ? null : (v) => setState(() => unmatched = v),
              ),
            ],
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: DataTable(
              columns: [
                for (final label in columns.values)
                  DataColumn(label: Text(label)),
              ],
              rows: [
                for (final row in visible)
                  DataRow(
                    cells: [
                      for (final value in cells(row))
                        DataCell(
                          Text(
                            value is double
                                ? money.format(value)
                                : value.toString(),
                          ),
                        ),
                    ],
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
