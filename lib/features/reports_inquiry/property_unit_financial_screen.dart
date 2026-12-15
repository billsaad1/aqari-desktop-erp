import '../tenant_financial/voucher_history_screen.dart';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../core/print_utils.dart';
import '../../core/pdf_preview_dialog.dart';
import '../../core/permission_policy.dart';
import '../../database/database_helper.dart';
import '../../services/report_export_service.dart';

class PropertyUnitFinancialScreen extends StatefulWidget {
  const PropertyUnitFinancialScreen({super.key});
  @override
  State<PropertyUnitFinancialScreen> createState() =>
      _PropertyUnitFinancialScreenState();
}

class _PropertyUnitFinancialScreenState
    extends State<PropertyUnitFinancialScreen> {
  int? _propertyId;
  DateTime? _from;
  String? get _fromText => _from?.toIso8601String().substring(0, 10);
  String _contracts = 'الكل';
  DateTime _through = DateUtils.dateOnly(DateTime.now());
  String get _cutoff => _through.toIso8601String().substring(0, 10);
  String _search = '';
  bool _overdueOnly = false;
  int? _sortColumn;
  bool _ascending = true;

  void _sort(int column, bool ascending) => setState(() {
    _sortColumn = column;
    _ascending = ascending;
  });

  List<Map<String, dynamic>> get _visible {
    final rows = _rows.where((row) {
      if (_contracts == 'الحالية' && row['contract_status'] != 'Active') {
        return false;
      }
      if (_contracts == 'السابقة' &&
          (row['contract_id'] == null || row['contract_status'] == 'Active')) {
        return false;
      }
      if (_overdueOnly && _minor(row, 'overdue_minor') == 0) return false;
      return _search.isEmpty ||
          _labels.keys.any(
            (key) =>
                (row[key]?.toString() ?? '').toLowerCase().contains(_search),
          );
    }).toList();
    final column = _sortColumn;
    if (column != null) {
      final key = [..._labels.keys, ..._fields.keys][column];
      rows.sort((left, right) {
        final a = left[key];
        final b = right[key];
        final order = a is num && b is num
            ? a.compareTo(b)
            : (a?.toString() ?? '').compareTo(b?.toString() ?? '');
        return _ascending ? order : -order;
      });
    }
    return rows;
  }

  static const _labels = {
    'unit_number': 'الوحدة',
    'unit_status': 'حالة الوحدة',
    'tenant_name': 'المستأجر',
    'tenant_id': 'رقم المستأجر',
    'mobile': 'الهاتف',
    'contract_id': 'العقد',
    'contract_status': 'حالة العقد',
    'payment_status': 'حالة السداد',
  };

  Future<void> _period(String choice) async {
    final generation = _generation;
    DateTime? from;
    if (choice == 'شهر') from = DateTime(_through.year, _through.month);
    if (choice == 'سنة') from = DateTime(_through.year);
    if (choice == 'مخصص') {
      from = await showDatePicker(
        context: context,
        initialDate: _from ?? _through,
        firstDate: DateTime(1900),
        lastDate: _through,
      );
      if (from == null || !mounted || generation != _generation) return;
    }
    setState(() => _from = from);
    if (_propertyId != null) await _load(_propertyId!);
  }

  Future<void> _chooseDate() async {
    final generation = _generation;
    final date = await showDatePicker(
      context: context,
      initialDate: _through,
      firstDate: DateTime(1900),
      lastDate: DateTime(2200),
    );
    if (!mounted || generation != _generation || date == null) return;
    setState(() {
      _through = date;
      if (_from?.isAfter(date) == true) _from = null;
    });
    if (_propertyId != null) await _load(_propertyId!);
  }

  int _generation = 0;
  bool _loading = false;
  String? _error;
  List<Map<String, dynamic>> _properties = [];
  List<Map<String, dynamic>> _rows = [];
  final _format = NumberFormat('#,##0.00');

  @override
  void initState() {
    super.initState();
    PermissionRuntime.authorizationRevision.addListener(_authorizationChanged);
    _loadProperties();
  }

  @override
  void dispose() {
    PermissionRuntime.authorizationRevision.removeListener(
      _authorizationChanged,
    );
    super.dispose();
  }

  void _authorizationChanged() {
    if (!mounted) return;
    _generation++;
    setState(() {
      _propertyId = null;
      _rows = [];
      _properties = [];
      _search = '';
      _overdueOnly = false;
      _loading = false;
      _error = null;
    });
    if (PermissionRuntime.allows('reports', AppPermissionAction.view)) {
      _loadProperties();
    }
  }

  Future<void> _loadProperties() async {
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final properties = await DatabaseHelper.instance
          .getPropertyUnitInquiryProperties();
      if (!mounted || generation != _generation) return;
      PermissionRuntime.require('reports', AppPermissionAction.view);
      setState(() {
        _properties = properties;
        _loading = false;
      });
    } catch (error) {
      if (mounted && generation == _generation) {
        setState(() {
          _error = error.toString();
          _loading = false;
        });
      }
    }
  }

  Future<void> _load(int propertyId) async {
    final generation = ++_generation;
    setState(() {
      _propertyId = propertyId;
      _rows = [];
      _error = null;
      _loading = true;
    });
    try {
      final rows = await DatabaseHelper.instance.getPropertyUnitFinancialRows(
        propertyId,
        throughDate: _cutoff,
        fromDate: _fromText,
      );
      if (!mounted || generation != _generation) return;
      PermissionRuntime.require('reports', AppPermissionAction.view);
      setState(() {
        _rows = rows;
        _loading = false;
      });
    } catch (error) {
      if (mounted && generation == _generation) {
        setState(() {
          _error = error.toString();
          _loading = false;
        });
      }
    }
  }

  int _minor(Map<String, dynamic> row, String key) =>
      (row[key] as num?)?.toInt() ?? 0;
  String _money(int minor) => _format.format(minor / 100);
  static const _fields = <String, String>{
    'rent_minor': 'الإيجار',
    'opening_minor': 'رصيد سابق',
    'period_due_minor': 'صافي استحقاق الفترة',
    'period_credit_minor': 'إشعارات الفترة',
    'obligation_minor': 'صافي الالتزام',
    'period_refunded_minor': 'مردود الفترة',
    'period_cash_minor': 'نقداً',
    'period_bank_minor': 'حوالة',
    'period_check_minor': 'شيك',
    'period_unknown_minor': 'غير محدد',
    'period_paid_minor': 'صافي تحصيل الفترة',
    'due_balance_minor': 'رصيد مستحق صافٍ',
    'overdue_minor': 'متأخر',
    'today_minor': 'مستحق بتاريخ الكشف',
    'future_minor': 'مستقبلي',
    'excess_minor': 'سداد زائد',
    'balance_minor': 'المتبقي شامل المستقبل',
  };

  bool _exporting = false;

  Future<void> _export() async {
    if (_exporting) return;
    final generation = _generation;
    final search = _search;
    final contracts = _contracts;
    final overdueOnly = _overdueOnly;
    bool current() =>
        mounted &&
        generation == _generation &&
        search == _search &&
        contracts == _contracts &&
        overdueOnly == _overdueOnly &&
        PermissionRuntime.allows('reports', AppPermissionAction.view) &&
        PermissionRuntime.allows('reports', AppPermissionAction.print);
    if (!current()) return;
    setState(() => _exporting = true);
    try {
      final property = _properties.firstWhere((p) => p['id'] == _propertyId);
      final rows = _visible;
      final company = await DatabaseHelper.instance.getCompanyInfo();
      if (!current()) return;
      final result = await ReportExportService().exportReport(
        isAuthorized: current,
        format: ReportExportFormat.xlsx,
        data: ReportExportData(
          title: 'كشف حساب الوحدات',
          sheetName: 'الوحدات',
          fileName: 'كشف_الوحدات_${_propertyId}_$_cutoff',
          metadataRows: [
            [
              'العقار',
              property['name'],
              'من',
              _fromText ?? 'البداية',
              'حتى',
              _cutoff,
              'العقود',
              _contracts,
            ],
            ['العملة', company?['default_currency'] ?? 'غير محددة'],
            [
              'جدول الأقساط الحالي',
              overdueOnly ? 'المتأخرات فقط' : 'كل الحالات',
              'البحث',
              search,
            ],
          ],
          headers: [..._labels.values, ..._fields.values],
          rows: [
            for (final row in rows)
              [
                for (final key in _labels.keys) row[key]?.toString(),
                for (final key in _fields.keys)
                  row['contract_id'] == null ? null : _minor(row, key) / 100,
              ],
            [
              'الإجمالي',
              ...List.filled(_labels.length - 1, null),
              for (final key in _fields.keys)
                rows.fold<int>(0, (sum, r) => sum + _minor(r, key)) / 100,
            ],
          ],
        ),
      );
      if (!current() || result.status != ReportExportStatus.saved) return;
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('تم حفظ التقرير في ${result.path}')),
        );
      }
    } catch (error) {
      if (mounted && current()) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('تعذر تصدير الكشف: $error')));
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _details(Map<String, dynamic> row) async {
    final token = _generation;
    final cutoff = _cutoff;
    try {
      final records = await DatabaseHelper.instance.unitInstallmentHistory(
        propertyId: _propertyId!,
        contractId: row['contract_id'] as int,
        throughDate: cutoff,
      );
      if (!mounted || token != _generation) return;
      final revision = PermissionRuntime.authorizationRevision.value;
      final grouped = <int, List<Map<String, Object?>>>{};
      for (final r in records) {
        grouped.putIfAbsent(r['installment_id'] as int, () => []).add(r);
      }
      await showDialog<void>(
        context: context,
        builder: (ctx) => ValueListenableBuilder<int>(
          valueListenable: PermissionRuntime.authorizationRevision,
          builder: (_, value, child) => value != revision
              ? const AlertDialog(content: Text('تغيرت الجلسة'))
              : AlertDialog(
                  title: Text(
                    "وحدة ${row['unit_number']} • عقد ${row['contract_id']} • ${row['tenant_name']}",
                  ),
                  content: SizedBox(
                    width: 720,
                    height: 440,
                    child: ListView(
                      children: [
                        Text('الأقساط الحالية وحركاتها المرحلة حتى $cutoff'),
                        if (grouped.isEmpty)
                          const Text('لا توجد أقساط لهذا العقد'),
                        for (final group in grouped.values)
                          ExpansionTile(
                            title: Text(
                              "قسط ${group.first['installment_id']} • ${group.first['due_date']} • ${_format.format(group.first['amount'])}",
                            ),
                            subtitle: Text(
                              group.first['invoice_id'] == null
                                  ? 'لا توجد فاتورة مرحلة'
                                  : "فاتورة ${group.first['invoice_id']} • ${_format.format(group.first['invoice_total'])} • قيد ${group.first['invoice_journal']}",
                            ),
                            children: [
                              if (group.first['voucher_id'] == null)
                                const ListTile(
                                  title: Text('لا توجد تخصيصات مرحلة'),
                                ),
                              for (final m in group)
                                if (m['voucher_id'] != null)
                                  ListTile(
                                    title: Text(
                                      "${m['voucher_type']} رقم ${m['voucher_id']} • قيد ${m['journal_id']}",
                                    ),
                                    subtitle: Text(
                                      "${m['entry_date']} • المخصص ${_money(m['amount_minor'] as int)}",
                                    ),
                                    onTap:
                                        PermissionRuntime.allows(
                                          'voucher_history',
                                          AppPermissionAction.view,
                                        )
                                        ? () async {
                                            await VoucherHistoryScreen.showDetails(
                                              ctx,
                                              m['voucher_id'] as int,
                                            );
                                            if (ctx.mounted) Navigator.pop(ctx);
                                          }
                                        : null,
                                  ),
                            ],
                          ),
                      ],
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('إغلاق'),
                    ),
                  ],
                ),
        ),
      );
      if (mounted && token == _generation) await _load(_propertyId!);
    } catch (e) {
      if (mounted && token == _generation) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('تعذر تحميل التفاصيل: $e')));
      }
    }
  }

  Future<void> _preview() async {
    final generation = _generation;
    try {
      PermissionRuntime.require('reports', AppPermissionAction.view);
      PermissionRuntime.require('reports', AppPermissionAction.print);
      final property = _properties.firstWhere((p) => p['id'] == _propertyId);
      final rows = _visible;
      final cutoff = _cutoff;
      final filter = [
        'من ${_fromText ?? 'البداية'} • العقود: $_contracts',
        if (_overdueOnly) 'المتأخرات فقط',
        if (_search.isNotEmpty) 'بحث: $_search',
      ].join(' — ');
      final company = await DatabaseHelper.instance.getCompanyInfo();
      if (!mounted || generation != _generation) return;
      final bytes = await PropertyUnitFinancialPdf.build(
        rows: rows,
        cutoff: cutoff,
        filter: filter,
        company: company,
        propertyName: property['name'].toString(),
      );
      if (!mounted || generation != _generation) return;
      PermissionRuntime.require('reports', AppPermissionAction.view);
      PermissionRuntime.require('reports', AppPermissionAction.print);
      await PdfDocumentPreviewDialog.show(
        context: context,
        bytes: bytes,
        fileName: 'كشف_حساب_الوحدات',
        preferredIntent: PdfPreviewIntent.printDocument,
        permissionModule: 'reports',
      );
    } catch (error) {
      if (mounted && generation == _generation) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('تعذر إعداد الكشف: $error')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!PermissionRuntime.allows('reports', AppPermissionAction.view)) {
      return const Center(child: Text('لا تملك صلاحية عرض التقارير'));
    }
    final visible = _visible;
    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'كشف حساب الوحدات',
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
              ),
              if (PermissionRuntime.allows(
                'reports',
                AppPermissionAction.print,
              ))
                TextButton.icon(
                  onPressed:
                      _exporting ||
                          _loading ||
                          _propertyId == null ||
                          _error != null
                      ? null
                      : _export,
                  icon: const Icon(Icons.table_view),
                  label: const Text('Excel'),
                ),
              if (PermissionRuntime.allows(
                'reports',
                AppPermissionAction.print,
              ))
                OutlinedButton.icon(
                  onPressed: _loading || _propertyId == null || _error != null
                      ? null
                      : _preview,
                  icon: const Icon(Icons.picture_as_pdf),
                  label: const Text('معاينة / طباعة PDF'),
                ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: DropdownButtonFormField<int>(
                  key: ValueKey(_propertyId),
                  initialValue: _propertyId,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'العقار',
                    border: OutlineInputBorder(),
                  ),
                  items: _properties
                      .map(
                        (p) => DropdownMenuItem<int>(
                          value: (p['id'] as num).toInt(),
                          child: Text(p['name'].toString()),
                        ),
                      )
                      .toList(),
                  onChanged: _loading
                      ? null
                      : (id) {
                          if (id != null) _load(id);
                        },
                ),
              ),
              const SizedBox(width: 8),
              PopupMenuButton<String>(
                enabled: !_loading,
                onSelected: _period,
                itemBuilder: (_) => [
                  for (final item in ['تراكمي', 'شهر', 'سنة', 'مخصص'])
                    PopupMenuItem(value: item, child: Text(item)),
                ],
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: Text(
                    _fromText == null ? 'تراكمي ▾' : 'من $_fromText ▾',
                  ),
                ),
              ),
              OutlinedButton.icon(
                onPressed: _loading ? null : _chooseDate,
                icon: const Icon(Icons.date_range),
                label: Text('حتى $_cutoff'),
              ),
              IconButton(
                onPressed: _loading
                    ? null
                    : () {
                        final id = _propertyId;
                        if (id == null) {
                          _loadProperties();
                        } else {
                          _load(id);
                        }
                      },
                icon: const Icon(Icons.refresh),
                tooltip: 'تحديث',
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  key: ValueKey(_properties),
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search),
                    hintText: 'بحث بالوحدة أو العقد أو المستأجر أو الهاتف',
                  ),
                  onChanged: (value) =>
                      setState(() => _search = value.trim().toLowerCase()),
                ),
              ),
              DropdownButton<String>(
                value: _contracts,
                items: [
                  for (final item in ['الكل', 'الحالية', 'السابقة'])
                    DropdownMenuItem(value: item, child: Text('العقود: $item')),
                ],
                onChanged: (v) => setState(() => _contracts = v!),
              ),
              FilterChip(
                label: const Text('المتأخرات فقط'),
                selected: _overdueOnly,
                onSelected: (value) => setState(() => _overdueOnly = value),
              ),
            ],
          ),
          const Text(
            'اضغط رقم العقد لعرض الأقساط والسندات. التاريخ يحدد القيود المرحلة حسب جدول الأقساط الحالي. الرصيد السابق يساوي الاستحقاقات السابقة ناقص التحصيل المخصص بما فيه الدفعات المقدمة. طرق الدفع تخص الفترة المختارة. التحصيل حسب التخصيص الموثق وطريقة القبض الأصلية بعد الرد والعكس، وليس كشف حركة الصندوق الفعلية. المدفوعات القديمة غير المخصصة تحتاج مطابقة مستقلة.',
          ),
          if (_loading) const LinearProgressIndicator(),
          if (_error != null)
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          if (!_loading && _error == null && _propertyId != null) ...[
            const SizedBox(height: 12),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                spacing: 20,
                children: [
                  for (final field in _fields.entries)
                    Text(
                      '${field.value}: ${_money(visible.fold<int>(0, (sum, r) => sum + _minor(r, field.key)))}',
                    ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Expanded(
              child: SingleChildScrollView(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: DataTable(
                    sortColumnIndex: _sortColumn,
                    sortAscending: _ascending,
                    columns: [
                      for (final title in _labels.values)
                        DataColumn(label: Text(title), onSort: _sort),
                      for (final label in _fields.values)
                        DataColumn(
                          label: Text(label),
                          numeric: true,
                          onSort: _sort,
                        ),
                    ],
                    rows: visible
                        .map(
                          (r) => DataRow(
                            cells: [
                              for (final key in _labels.keys)
                                DataCell(
                                  Text(r[key]?.toString() ?? '—'),
                                  showEditIcon: false,
                                  onTap: key == 'contract_id' && r[key] != null
                                      ? () => _details(r)
                                      : null,
                                ),
                              for (final key in _fields.keys)
                                DataCell(
                                  Text(
                                    r['contract_id'] == null
                                        ? '—'
                                        : _money(_minor(r, key)),
                                  ),
                                ),
                            ],
                          ),
                        )
                        .toList(),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class PropertyUnitFinancialPdf {
  static Future<Uint8List> build({
    required List<Map<String, dynamic>> rows,
    required String cutoff,
    required String propertyName,
    required Map<String, dynamic>? company,
    String filter = '',
  }) async {
    const labels = _PropertyUnitFinancialScreenState._labels;
    const fields = _PropertyUnitFinancialScreenState._fields;
    final format = NumberFormat('#,##0.00');
    String money(int minor) => format.format(minor / 100);
    int minor(Map<String, dynamic> row, String key) =>
        (row[key] as num?)?.toInt() ?? 0;
    final theme = await PrintUtils.loadArabicTheme();
    final pdf = pw.Document();
    pdf.addPage(
      pw.MultiPage(
        maxPages: rows.length + 20,
        pageTheme: PrintUtils.pageTheme(
          theme: theme,
          companyInfo: company,
          pageFormat: PdfPageFormat.a3.landscape,
          margin: const pw.EdgeInsets.all(24),
        ),
        header: (_) => PrintUtils.buildHeader(company, true),
        footer: (context) => PrintUtils.buildPageFooter(context, company),
        build: (_) => [
          pw.Text(
            'كشف حساب الوحدات — $propertyName حتى $cutoff',
            textDirection: pw.TextDirection.rtl,
          ),
          pw.Text(
            'حسب جدول الأقساط الحالي والتخصيصات الموثقة بعد الرد والعكس. لا يمثل كشف حركة الصندوق. العملة: ${company?['default_currency'] ?? 'غير محددة'}',
            textDirection: pw.TextDirection.rtl,
          ),
          if (filter.isNotEmpty)
            pw.Text(filter, textDirection: pw.TextDirection.rtl),
          pw.SizedBox(height: 8),
          pw.TableHelper.fromTextArray(
            headers: [...labels.values, ...fields.values],
            data: [
              for (final r in rows)
                [
                  for (final key in labels.keys) r[key]?.toString() ?? '—',
                  for (final key in fields.keys)
                    r['contract_id'] == null ? '—' : money(minor(r, key)),
                ],
              [
                'الإجمالي',
                ...List.filled(labels.length - 1, ''),
                for (final key in fields.keys)
                  money(rows.fold<int>(0, (sum, r) => sum + minor(r, key))),
              ],
            ],
            tableDirection: pw.TextDirection.rtl,
            headerDirection: pw.TextDirection.rtl,
            headerStyle: pw.TextStyle(
              fontSize: 7,
              fontWeight: pw.FontWeight.bold,
            ),
            cellStyle: const pw.TextStyle(fontSize: 7),
          ),
        ],
      ),
    );
    return pdf.save();
  }
}
