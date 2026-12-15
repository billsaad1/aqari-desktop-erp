import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import '../../core/print_utils.dart';
import '../../core/pdf_preview_dialog.dart';
import '../../core/permission_policy.dart';
import '../../database/database_helper.dart';

class PropertyUnitFinancialScreen extends StatefulWidget {
  const PropertyUnitFinancialScreen({super.key});
  @override
  State<PropertyUnitFinancialScreen> createState() => _PropertyUnitFinancialScreenState();
}

class _PropertyUnitFinancialScreenState extends State<PropertyUnitFinancialScreen> {
  int? _propertyId;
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
    PermissionRuntime.authorizationRevision.removeListener(_authorizationChanged);
    super.dispose();
  }

  void _authorizationChanged() {
    if (!mounted) return;
    _generation++;
    setState(() {
      _propertyId = null;
      _rows = [];
      _properties = [];
      _loading = false;
      _error = null;
    });
    if (PermissionRuntime.allows('reports', AppPermissionAction.view)) {
      _loadProperties();
    }
  }

  Future<void> _loadProperties() async {
    final generation = ++_generation;
    setState(() { _loading = true; _error = null; });
    try {
      final properties = await DatabaseHelper.instance.getPropertyUnitInquiryProperties();
      if (!mounted || generation != _generation) return;
      PermissionRuntime.require('reports', AppPermissionAction.view);
      setState(() { _properties = properties; _loading = false; });
    } catch (error) {
      if (mounted && generation == _generation) {
        setState(() { _error = error.toString(); _loading = false; });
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
      final rows = await DatabaseHelper.instance.getPropertyUnitFinancialRows(propertyId);
      if (!mounted || generation != _generation) return;
      PermissionRuntime.require('reports', AppPermissionAction.view);
      setState(() { _rows = rows; _loading = false; });
    } catch (error) {
      if (mounted && generation == _generation) {
        setState(() { _error = error.toString(); _loading = false; });
      }
    }
  }

  int _minor(Map<String, dynamic> row, String key) => (row[key] as num?)?.toInt() ?? 0;
  String _money(int minor) => _format.format(minor / 100);
  static const _fields = <String, String>{
    'obligation_minor': 'إجمالي الالتزام',
    'cash_minor': 'نقداً',
    'bank_minor': 'حوالة',
    'check_minor': 'شيك',
    'unknown_minor': 'غير محدد',
    'paid_minor': 'صافي المخصص',
    'balance_minor': 'المتبقي',
  };

  Future<void> _preview() async {
    final generation = _generation;
    try {
      PermissionRuntime.require('reports', AppPermissionAction.view);
      PermissionRuntime.require('reports', AppPermissionAction.print);
      final property = _properties.firstWhere((p) => p['id'] == _propertyId);
      final rows = List<Map<String, dynamic>>.of(_rows);
      final company = await DatabaseHelper.instance.getCompanyInfo();
      final theme = await PrintUtils.loadArabicTheme();
      final pdf = pw.Document();
      pdf.addPage(pw.MultiPage(
        pageTheme: PrintUtils.pageTheme(theme: theme, companyInfo: company,
          pageFormat: PdfPageFormat.a4.landscape,
          margin: const pw.EdgeInsets.all(24)),
        header: (_) => PrintUtils.buildHeader(company, true),
        footer: (context) => PrintUtils.buildPageFooter(context, company),
        build: (_) => [
          pw.Text('كشف حساب الوحدات — ${property['name']}',
            textDirection: pw.TextDirection.rtl),
          pw.Text('كشف تراكمي للأقساط المجدولة والتخصيصات الموثقة بعد الرد والعكس. لا يمثل كشف حركة الصندوق. العملة: ${company?['default_currency'] ?? 'غير محددة'}',
            textDirection: pw.TextDirection.rtl),
          pw.SizedBox(height: 8),
          pw.TableHelper.fromTextArray(
            headers: ['الوحدة', 'المستأجر', 'رقم المستأجر', 'الهاتف', 'العقد', 'حالة العقد', ..._fields.values],
            data: [
              for (final r in rows) [
                for (final key in ['unit_number','tenant_name','tenant_id','mobile','contract_id','contract_status'])
                  r[key]?.toString() ?? '—',
                for (final key in _fields.keys)
                  r['contract_id'] == null ? '—' : _money(_minor(r, key)),
              ],
              ['الإجمالي', '', '', '', '', '',
                for (final key in _fields.keys)
                  _money(rows.fold<int>(0, (sum, r) => sum + _minor(r, key)))],
            ],
            tableDirection: pw.TextDirection.rtl,
            headerDirection: pw.TextDirection.rtl,
            headerStyle: pw.TextStyle(fontSize: 7, fontWeight: pw.FontWeight.bold),
            cellStyle: const pw.TextStyle(fontSize: 7),
          ),
        ],
      ));
      final bytes = await pdf.save();
      if (!mounted || generation != _generation) return;
      PermissionRuntime.require('reports', AppPermissionAction.view);
      PermissionRuntime.require('reports', AppPermissionAction.print);
      await PdfDocumentPreviewDialog.show(context: context, bytes: bytes,
        fileName: 'كشف_حساب_الوحدات',
        preferredIntent: PdfPreviewIntent.printDocument, permissionModule: 'reports');
    } catch (error) {
      if (mounted && generation == _generation) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('تعذر إعداد الكشف: $error')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!PermissionRuntime.allows('reports', AppPermissionAction.view)) {
      return const Center(child: Text('لا تملك صلاحية عرض التقارير'));
    }
    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(child: Text('كشف حساب الوحدات', style: Theme.of(context).textTheme.headlineSmall)),
          if (PermissionRuntime.allows('reports', AppPermissionAction.print))
            OutlinedButton.icon(onPressed: _loading || _propertyId == null || _error != null ? null : _preview,
              icon: const Icon(Icons.picture_as_pdf), label: const Text('معاينة / طباعة PDF')),
        ]),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(child: DropdownButtonFormField<int>(
            key: ValueKey(_propertyId),
            initialValue: _propertyId,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'العقار', border: OutlineInputBorder()),
            items: _properties.map((p) => DropdownMenuItem<int>(
              value: (p['id'] as num).toInt(), child: Text(p['name'].toString()),
            )).toList(),
            onChanged: _loading ? null : (id) { if (id != null) _load(id); },
          )),
          IconButton(onPressed: _loading ? null : () {
            final id = _propertyId;
            if (id == null) { _loadProperties(); } else { _load(id); }
          }, icon: const Icon(Icons.refresh), tooltip: 'تحديث'),
        ]),
        const SizedBox(height: 8),
        const Text('كشف تراكمي للعقود الحالية والسابقة والأقساط المجدولة غير الملغاة، بما فيها غير المستحقة. التحصيل حسب التخصيص الموثق وطريقة القبض الأصلية بعد الرد والعكس، وليس كشف حركة الصندوق الفعلية. المدفوعات القديمة غير المخصصة تحتاج مطابقة مستقلة.'),
        if (_loading) const LinearProgressIndicator(),
        if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        if (!_loading && _error == null && _propertyId != null) ...[
          const SizedBox(height: 12),
          Wrap(spacing: 20, runSpacing: 8, children: [
            for (final field in _fields.entries)
              Text('${field.value}: ${_money(_rows.fold<int>(0, (sum, r) => sum + _minor(r, field.key)))}'),
          ]),
          const SizedBox(height: 12),
          Expanded(child: SingleChildScrollView(
            child: SingleChildScrollView(scrollDirection: Axis.horizontal,
              child: DataTable(columns: [
                for (final title in ['الوحدة', 'المستأجر', 'رقم المستأجر', 'الهاتف', 'العقد', 'حالة العقد'])
                  DataColumn(label: Text(title)),
                for (final label in _fields.values) DataColumn(label: Text(label), numeric: true),
              ], rows: _rows.map((r) => DataRow(cells: [
                for (final key in ['unit_number','tenant_name','tenant_id','mobile','contract_id','contract_status'])
                  DataCell(Text(r[key]?.toString() ?? '—')),
                for (final key in _fields.keys) DataCell(Text(r['contract_id'] == null ? '—' : _money(_minor(r, key)))),
              ])).toList()),
            ),
          )),
        ],
      ]),
    );
  }
}
