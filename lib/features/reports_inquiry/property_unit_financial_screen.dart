import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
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

  @override
  Widget build(BuildContext context) {
    if (!PermissionRuntime.allows('reports', AppPermissionAction.view)) {
      return const Center(child: Text('لا تملك صلاحية عرض التقارير'));
    }
    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('كشف حساب الوحدات', style: Theme.of(context).textTheme.headlineSmall),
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
