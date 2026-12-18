import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:pdf/widgets.dart' as pw;
import '../../core/permission_policy.dart';
import '../../core/pdf_preview_dialog.dart';
import '../../database/database_helper.dart';

class OperationsScreen extends StatelessWidget {
  const OperationsScreen({super.key, required this.archive});
  final bool archive;
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
    valueListenable: PermissionRuntime.authorizationRevision,
    builder: (_, revision, child) =>
        PermissionRuntime.allows('properties', AppPermissionAction.view)
        ? _Operations(
            key: ValueKey(revision),
            archive: archive,
            revision: revision,
          )
        : const Center(child: Text('لا تملك صلاحية العقارات')),
  );
}

class _Operations extends StatefulWidget {
  const _Operations({super.key, required this.archive, required this.revision});
  final bool archive;
  final int revision;
  @override
  State<_Operations> createState() => _OperationsState();
}

class _OperationsState extends State<_Operations> {
  final db = DatabaseHelper.instance;
  DocumentTarget target = DocumentTarget.property;
  final record = TextEditingController();
  List<Map<String, Object?>> rows = [];
  String query = '';
  bool more = false;
  bool busy = false;
  String? error;
  bool get current =>
      mounted &&
      widget.revision == PermissionRuntime.authorizationRevision.value;
  bool can(String module, AppPermissionAction action) =>
      PermissionRuntime.allows(module, action);
  int get id => int.tryParse(record.text.trim()) ?? 0;
  @override
  void initState() {
    super.initState();
    if (!widget.archive) run(refresh);
  }

  @override
  void dispose() {
    record.dispose();
    super.dispose();
  }

  Future<void> run(Future<void> Function() action) async {
    if (busy || !current) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await action();
    } catch (e) {
      if (current) setState(() => error = e.toString());
    } finally {
      if (current) setState(() => busy = false);
    }
  }

  Future<void> searchArchive({bool append = false}) async {
    final data = await db.searchDocuments(
      target,
      query,
      beforeId: append ? rows.last['id'] as int : null,
    );
    if (current) {
      setState(() {
        more = data.length > 100;
        rows = [if (append) ...rows, ...data.take(100)];
      });
    }
  }

  Future<void> refresh() async {
    if (widget.archive && record.text.trim().isEmpty) {
      await searchArchive();
      return;
    }
    more = false;
    if (widget.archive && id < 1) throw ArgumentError('أدخل رقم السجل');
    final data = widget.archive
        ? await db.documents(target, id)
        : await db.maintenanceJobs();
    if (current) setState(() => rows = data);
  }

  Future<Map<String, String>?> form(
    String title,
    Map<String, String> labels, {
    Set<String> optional = const {},
    Map<String, List<String>> choices = const {},
  }) async {
    final key = GlobalKey<FormState>();
    final values = <String, String>{};
    return showDialog<Map<String, String>>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: 470,
          child: SingleChildScrollView(
            child: Form(
              key: key,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final item in labels.entries)
                    if (choices.containsKey(item.key))
                      DropdownButtonFormField<String>(
                        isExpanded: true,
                        decoration: InputDecoration(labelText: item.value),
                        items: [
                          for (final v in choices[item.key]!)
                            DropdownMenuItem(value: v, child: Text(v)),
                        ],
                        onChanged: (v) => values[item.key] = v ?? '',
                        validator: (v) => v == null ? 'اختر قيمة' : null,
                      )
                    else
                      TextFormField(
                        decoration: InputDecoration(labelText: item.value),
                        onChanged: (v) => values[item.key] = v.trim(),
                        validator: (v) {
                          final text = v?.trim() ?? '';
                          if (text.isEmpty) {
                            return optional.contains(item.key)
                                ? null
                                : 'حقل مطلوب';
                          }
                          if (item.key.endsWith('_id') &&
                              (int.tryParse(text) ?? 0) <= 0) {
                            return 'رقم سجل غير صالح';
                          }
                          if (item.key == 'amount' &&
                              !RegExp(
                                r'^[0-9]{1,12}([.][0-9]{1,2})?$',
                              ).hasMatch(text)) {
                            return 'أدخل مبلغًا بمنزلتين عشريتين كحد أقصى';
                          }
                          return null;
                        },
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
              if (key.currentState!.validate()) Navigator.pop(ctx, values);
            },
            child: const Text('تأكيد'),
          ),
        ],
      ),
    );
  }

  Future<void> openJob() async {
    final props = await db.getProperties();
    if (!current) return;
    if (props.isEmpty) throw StateError('أضف عقارًا أولًا');
    final values = await form(
      'بلاغ صيانة',
      {
        'property': 'العقار',
        'unit_id': 'رقم سجل الوحدة (اختياري)',
        'tenant_id': 'رقم المستأجر المبلّغ (اختياري)',
        'problem': 'نوع المشكلة ووصفها',
        'priority': 'الأولوية',
        'contractor': 'الفني أو المقاول',
        'responsible': 'الطرف المسؤول عن التكلفة',
        'parts': 'قطع الغيار (اختياري)',
        'amount': 'التكلفة التقديرية',
      },
      optional: {'unit_id', 'tenant_id', 'parts'},
      choices: {
        'property': [for (final p in props) "${p['id']} • ${p['name']}"],
        'priority': ['عادية', 'مرتفعة', 'عاجلة'],
        'responsible': ['المالك', 'المستأجر', 'المكتب'],
      },
    );
    if (values == null || !current) return;
    await db.openMaintenance(
      property: int.parse(values['property']!.split(' • ').first),
      unit: int.tryParse(values['unit_id'] ?? ''),
      tenant: int.tryParse(values['tenant_id'] ?? ''),
      problem: values['problem']!,
      priority: values['priority']!,
      contractor: values['contractor']!,
      responsible: values['responsible']!,
      parts: values['parts'] ?? '',
      estimateMinor: (double.parse(values['amount']!) * 100).round(),
    );
    if (current) await refresh();
  }

  Future<void> advance(Map<String, Object?> row) async {
    final approve = row['status'] == 'open';
    final result = await form(
      approve ? 'اعتماد بلاغ رقم ${row['id']}؟' : 'إغلاق البلاغ وربطه بالمصروف',
      approve
          ? {}
          : {
              'amount': 'التكلفة الفعلية',
              'voucher_id': 'رقم سند الصرف المرحّل (مطلوب لمصروف المكتب)',
            },
      optional: {'voucher_id'},
    );
    if (!current || result == null) return;
    await db.advanceMaintenance(
      row['id'] as int,
      actualMinor: approve
          ? null
          : (double.parse(result['amount']!) * 100).round(),
      expenseVoucher: int.tryParse(result['voucher_id'] ?? ''),
    );
    if (current) await refresh();
  }

  Future<void> upload() async {
    if (id <= 0) throw ArgumentError('أدخل رقم السجل أولًا');
    final f = await openFile(
      acceptedTypeGroups: [
        const XTypeGroup(
          label: 'مستندات وصور',
          extensions: ['pdf', 'png', 'jpg', 'jpeg'],
        ),
      ],
    );
    if (!current || f == null) return;
    if (await f.length() > 8388608) {
      throw ArgumentError('الحد الأقصى 8 ميجابايت');
    }
    if (!current) return;
    final values = await form('أرشفة ملف • ${target.label} رقم $id', {
      'title': 'عنوان المرفق',
      'category': 'التصنيف',
    });
    if (!current || values == null) return;
    final bytes = await f.readAsBytes();
    if (!current) return;
    await db.archiveDocument(
      target,
      id,
      title: values['title']!,
      category: values['category']!,
      bytes: bytes,
    );
    if (current) await refresh();
  }

  Future<void> preview(Map<String, Object?> row) async {
    var bytes = await db.documentContent(
      target,
      row['record_id'] as int,
      row['id'] as int,
    );
    if (!current) return;
    if (row['format'] != 'pdf') {
      final image = pw.MemoryImage(bytes);
      final pdf = pw.Document()
        ..addPage(
          pw.Page(
            build: (_) =>
                pw.Center(child: pw.Image(image, fit: pw.BoxFit.contain)),
          ),
        );
      bytes = await pdf.save();
    }
    if (!mounted || !current) return;
    await PdfDocumentPreviewDialog.show(
      context: context,
      bytes: bytes,
      fileName: "document_${row['id']}",
      preferredIntent: PdfPreviewIntent.save,
      permissionModule: target.module,
    );
  }

  static const statuses = {
    'open': 'بانتظار الاعتماد',
    'approved': 'معتمد',
    'closed': 'مغلق',
  };
  String amount(Object? minor) =>
      minor == null ? '—' : ((minor as int) / 100).toStringAsFixed(2);
  @override
  Widget build(BuildContext context) {
    final visible = widget.archive && record.text.trim().isEmpty
        ? rows
        : rows
              .where(
                (r) => r.values.any(
                  (v) =>
                      v != null && v.toString().toLowerCase().contains(query),
                ),
              )
              .toList();
    int total(String key) =>
        visible.fold(0, (sum, r) => sum + ((r[key] as int?) ?? 0));
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (widget.archive) ...[
                DropdownButton<DocumentTarget>(
                  value: target,
                  items: [
                    for (final t in DocumentTarget.values)
                      if (can(t.module, AppPermissionAction.view))
                        DropdownMenuItem(value: t, child: Text(t.label)),
                  ],
                  onChanged: busy
                      ? null
                      : (v) => setState(() {
                          target = v!;
                          rows = [];
                          record.clear();
                        }),
                ),
                SizedBox(
                  width: 145,
                  child: TextField(
                    controller: record,
                    enabled: !busy,
                    decoration: const InputDecoration(
                      labelText: 'رقم السجل (اختياري)',
                    ),
                    onChanged: (_) => setState(() => rows = []),
                    onSubmitted: (_) => run(refresh),
                  ),
                ),
                if (can(target.module, AppPermissionAction.add))
                  FilledButton.icon(
                    onPressed: busy || id < 1 ? null : () => run(upload),
                    icon: const Icon(Icons.attach_file),
                    label: const Text('إضافة مرفق'),
                  ),
              ] else if (can('properties', AppPermissionAction.add))
                FilledButton.icon(
                  onPressed: busy ? null : () => run(openJob),
                  icon: const Icon(Icons.add),
                  label: const Text('بلاغ جديد'),
                ),
              OutlinedButton(
                onPressed: busy ? null : () => run(refresh),
                child: Text(widget.archive ? 'عرض المرفقات' : 'تحديث'),
              ),
              SizedBox(
                width: 235,
                child: TextField(
                  enabled: !busy,
                  onSubmitted: (_) => run(refresh),
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search),
                    hintText: widget.archive
                        ? 'عنوان أو تصنيف أو مستخدم'
                        : 'بحث في النتائج',
                  ),
                  onChanged: (v) => setState(() {
                    query = v.trim().toLowerCase();
                    if (widget.archive && record.text.trim().isEmpty) {
                      rows = [];
                      more = false;
                    }
                  }),
                ),
              ),
            ],
          ),
          if (widget.archive && more && rows.isNotEmpty)
            TextButton(
              onPressed: busy
                  ? null
                  : () => run(() => searchArchive(append: true)),
              child: const Text('عرض المزيد'),
            ),
          if (busy) const LinearProgressIndicator(),
          if (error != null)
            Text(
              error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          const SizedBox(height: 10),
          Text(
            widget.archive
                ? 'PDF أو JPEG أو PNG حتى 8 ميجابايت • المرفقات محفوظة داخل قاعدة البيانات ولا يمكن استبدالها.'
                : "البلاغات ${visible.length} • إجمالي التقديرات ${amount(total('estimated_minor'))} • التكلفة الفعلية للمغلق ${amount(total('actual_minor'))}",
          ),
          Expanded(
            child: ListView.builder(
              itemCount: visible.length,
              itemBuilder: (ctx, i) {
                final r = visible[i];
                if (widget.archive) {
                  return ListTile(
                    leading: const Icon(Icons.description_outlined),
                    title: Text("${r['title']} • ${r['category']}"),
                    subtitle: Text(
                      "${target.label} #${r['record_id']} • ${r['full_name']} • ${r['created_at']} UTC • ${r['format']}",
                    ),
                    onTap: busy ? null : () => run(() => preview(r)),
                  );
                }
                return Card(
                  child: ListTile(
                    title: Text(
                      "#${r['id']} • ${r['property']} • وحدة ${r['unit_number'] ?? '—'} • ${r['problem']}",
                    ),
                    subtitle: Text(
                      "${statuses[r['status']]} • ${r['priority']} • ${r['contractor']} • ${r['responsible']} • قطع الغيار: ${r['parts']}\nتقديري ${amount(r['estimated_minor'])} • فعلي ${amount(r['actual_minor'])} • سند ${r['expense_voucher_id'] ?? '—'}",
                    ),
                    trailing:
                        r['status'] == 'closed' ||
                            !can('properties', AppPermissionAction.edit)
                        ? null
                        : TextButton(
                            onPressed:
                                busy ||
                                    (r['status'] == 'open' &&
                                        r['created_by'] ==
                                            PermissionRuntime.userId)
                                ? null
                                : () => run(() => advance(r)),
                            child: Text(
                              r['status'] == 'open' ? 'اعتماد' : 'إغلاق',
                            ),
                          ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
