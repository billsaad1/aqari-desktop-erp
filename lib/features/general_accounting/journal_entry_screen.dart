import 'dart:typed_data';
import '../../database/database_helper.dart';
import 'package:flutter/material.dart';
import '../../core/app_theme.dart';
import 'package:provider/provider.dart';
import '../../providers/accounting_provider.dart';
import 'package:intl/intl.dart';
import '../../core/print_utils.dart';
import '../../core/pdf_preview_dialog.dart';
import '../../core/permission_policy.dart';

class JournalEntryScreen extends StatefulWidget {
  const JournalEntryScreen({super.key});

  @override
  State<JournalEntryScreen> createState() => _JournalEntryScreenState();
}

class _JournalEntryScreenState extends State<JournalEntryScreen> {
  final _formKey = GlobalKey<FormState>();
  final _dateController = TextEditingController(
    text: DateFormat('yyyy-MM-dd').format(DateTime.now()),
  );
  final _descController = TextEditingController();

  List<JournalLine> lines = [];
  Uint8List? _lastPdf;
  String? _lastPdfName;
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      Provider.of<AccountingProvider>(context, listen: false).loadAccounts();
      Provider.of<AccountingProvider>(context, listen: false).loadCostCenters();
    });
    // Add two initial lines
    lines.add(JournalLine());
    lines.add(JournalLine());
  }

  double get totalDebit =>
      lines.fold(0, (sum, line) => sum + (line.debit ?? 0));
  double get totalCredit =>
      lines.fold(0, (sum, line) => sum + (line.credit ?? 0));
  double get difference => totalDebit - totalCredit;
  bool get isValidEntry =>
      (totalDebit * 100).round() == (totalCredit * 100).round() &&
      totalDebit > 0 &&
      _formKey.currentState?.validate() == true;

  @override
  void dispose() {
    for (var line in lines) {
      line.debitController.dispose();
      line.creditController.dispose();
    }
    _dateController.dispose();
    _descController.dispose();
    super.dispose();
  }

  void _addLine() {
    setState(() {
      lines.add(JournalLine());
    });
  }

  void _removeLine(int index) {
    if (lines.length > 2) {
      setState(() {
        final removed = lines.removeAt(index);
        removed.debitController.dispose();
        removed.creditController.dispose();
      });
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('يجب أن يحتوي القيد على سطرين على الأقل')),
      );
    }
  }

  Future<void> _correct() async {
    final revision = PermissionRuntime.authorizationRevision.value;
    String number = '', reason = '';
    final proceed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('استخدام القيد الحالي بديلاً'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              onChanged: (v) => number = v,
              decoration: const InputDecoration(
                labelText: 'رقم القيد اليدوي الأصلي',
              ),
            ),
            TextField(
              onChanged: (v) => reason = v,
              decoration: const InputDecoration(labelText: 'سبب التصحيح'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('مراجعة'),
          ),
        ],
      ),
    );
    if (!mounted || proceed != true) return;
    try {
      final id = int.tryParse(number.trim());
      if (id == null || reason.trim().isEmpty) {
        throw ArgumentError('أدخل رقم القيد والسبب');
      }
      final original = await DatabaseHelper.instance.manualCorrectionPreview(
        id,
      );
      if (!mounted || revision != PermissionRuntime.authorizationRevision.value) {
        return;
      }
      final confirm = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('عكس القيد #$id وترحيل البديل؟'),
          content: Text(
            "${original['day']} • ${original['description']} • ${((original['amount_minor'] as int) / 100).toStringAsFixed(2)}\nالبديل: ${_descController.text} • ${totalDebit.toStringAsFixed(2)}",
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('تأكيد التصحيح'),
            ),
          ],
        ),
      );
      if (mounted &&
          confirm == true &&
          revision == PermissionRuntime.authorizationRevision.value) {
        await _saveEntry(corrects: id, reason: reason);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('$e')));
      }
    }
  }

  Future<void> _saveEntry({int? corrects, String? reason}) async {
    if (_isSaving || !isValidEntry) return;
    if (lines.any((line) => line.accountId == null)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('الرجاء اختيار الحساب لجميع الأسطر')),
      );
      return;
    }

    final savedDate = _dateController.text;
    final savedDescription = _descController.text;
    final savedLines = lines
        .map(
          (line) => <String, dynamic>{
            'account_id': line.accountId,
            'debit': line.debit ?? 0.0,
            'credit': line.credit ?? 0.0,
            'cost_center_id': line.costCenterId,
            'description': line.description,
          },
        )
        .toList();
    final header = {
      if (corrects != null) ...{"corrects": corrects, "reason": reason},
      'entry_date': savedDate,
      'description': savedDescription,
      'is_posted': 1,
    };
    final linesData = savedLines;

    setState(() {
      _isSaving = true;
      _lastPdf = null;
      _lastPdfName = null;
    });
    try {
      final journalId = await Provider.of<AccountingProvider>(
        context,
        listen: false,
      ).saveJournalEntry(header, linesData);
      if (!mounted) return;
      final accounts = Provider.of<AccountingProvider>(
        context,
        listen: false,
      ).accounts;
      final pdfLines = savedLines.map((line) {
        final account = accounts.firstWhere(
          (item) => item['id'] == line['account_id'],
          orElse: () => <String, dynamic>{},
        );
        return {
          'account_name': '${account['code'] ?? ''} ${account['name'] ?? ''}'
              .trim(),
          'description': line['description'] ?? savedDescription,
          'debit': line['debit'],
          'credit': line['credit'],
        };
      }).toList();
      try {
        final bytes = await PrintUtils.buildJournalEntryPdf(
          journalNo: journalId,
          date: savedDate,
          description: savedDescription,
          lines: pdfLines,
        );
        if (!mounted) return;
        setState(() {
          _lastPdf = bytes;
          _lastPdfName = 'قيد_يومية_$journalId';
        });
      } catch (error) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'حُفظ القيد رقم $journalId، لكن تعذر تجهيز PDF: $error',
              ),
            ),
          );
        }
      }
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('تم حفظ القيد رقم $journalId')));
      for (final line in lines) {
        line.debitController.dispose();
        line.creditController.dispose();
      }
      setState(() {
        _descController.clear();
        lines = [JournalLine(), JournalLine()];
      });
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('خطأ: $error')));
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _printLastPdf() async {
    final bytes = _lastPdf;
    final name = _lastPdfName;
    if (bytes == null || name == null) return;
    try {
      if (mounted) {
        await PdfDocumentPreviewDialog.show(
          context: context,
          bytes: bytes,
          fileName: name,
          preferredIntent: PdfPreviewIntent.printDocument,
          permissionModule: 'accounting',
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('تعذرت الطباعة: $e')));
      }
    }
  }

  Future<void> _saveLastPdf() async {
    final bytes = _lastPdf;
    final name = _lastPdfName;
    if (bytes == null || name == null) return;
    try {
      if (mounted) {
        await PdfDocumentPreviewDialog.show(
          context: context,
          bytes: bytes,
          fileName: name,
          preferredIntent: PdfPreviewIntent.save,
          permissionModule: 'accounting',
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('تعذر حفظ PDF: $e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Consumer<AccountingProvider>(
      builder: (context, provider, child) {
        if (provider.isLoading) {
          return const Center(child: CircularProgressIndicator());
        }

        return Padding(
          padding: const EdgeInsets.all(24.0),
          child: Form(
            key: _formKey,
            child: AbsorbPointer(
              absorbing: _isSaving,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'قيد يومية يدوي',
                          style: TextStyle(
                            fontSize: 24,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      if (PermissionRuntime.allows(
                            'accounting',
                            AppPermissionAction.edit,
                          ) &&
                          PermissionRuntime.allows(
                            'accounting',
                            AppPermissionAction.post,
                          ))
                        TextButton(
                          onPressed: isValidEntry && !_isSaving
                              ? _correct
                              : null,
                          child: const Text('تصحيح قيد سابق'),
                        ),
                    ],
                  ),
                  const SizedBox(height: 24),
                  // Header
                  Row(
                    children: [
                      Expanded(
                        flex: 1,
                        child: TextFormField(
                          controller: _dateController,
                          decoration: const InputDecoration(
                            labelText: 'التاريخ',
                            border: OutlineInputBorder(),
                          ),
                          readOnly: true,
                          onTap: () async {
                            final date = await showDatePicker(
                              context: context,
                              initialDate: DateTime.now(),
                              firstDate: DateTime(2000),
                              lastDate: DateTime(2100),
                            );
                            if (date != null) {
                              setState(() {
                                _dateController.text = DateFormat(
                                  'yyyy-MM-dd',
                                ).format(date);
                              });
                            }
                          },
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        flex: 3,
                        child: TextFormField(
                          controller: _descController,
                          decoration: const InputDecoration(
                            labelText: 'البيان العام',
                            border: OutlineInputBorder(),
                          ),
                          validator: (v) => v!.isEmpty ? 'مطلوب' : null,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 24),
                  // Lines
                  Expanded(
                    child: Container(
                      decoration: BoxDecoration(
                        border: Border.all(color: Colors.grey.shade300),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: ListView.builder(
                        itemCount: lines.length,
                        itemBuilder: (context, index) {
                          return _buildLineRow(
                            index,
                            provider.detailAccounts,
                            provider.costCenters,
                          );
                        },
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  // Footer & Totals
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      TextButton.icon(
                        onPressed:
                            PermissionRuntime.allows(
                              'accounting',
                              AppPermissionAction.add,
                            )
                            ? _addLine
                            : null,
                        icon: const Icon(Icons.add),
                        label: const Text('إضافة سطر'),
                      ),
                      Row(
                        children: [
                          _buildTotalBox(
                            'إجمالي المدين',
                            totalDebit,
                            AppPalette.navy,
                          ),
                          const SizedBox(width: 16),
                          _buildTotalBox(
                            'إجمالي الدائن',
                            totalCredit,
                            Colors.green,
                          ),
                          const SizedBox(width: 16),
                          _buildTotalBox(
                            'الفرق',
                            difference,
                            difference == 0 ? Colors.grey : Colors.red,
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 24),
                  Row(
                    children: [
                      Expanded(
                        child: ElevatedButton(
                          onPressed:
                              !_isSaving &&
                                  isValidEntry &&
                                  PermissionRuntime.allows(
                                    'accounting',
                                    AppPermissionAction.post,
                                  )
                              ? _saveEntry
                              : null,
                          style: ElevatedButton.styleFrom(
                            padding: const EdgeInsets.all(16),
                            backgroundColor: isValidEntry
                                ? AppPalette.navy
                                : Colors.grey,
                          ),
                          child: _isSaving
                              ? const SizedBox(
                                  width: 22,
                                  height: 22,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Text(
                                  'حفظ وترحيل القيد',
                                  style: TextStyle(fontSize: 18),
                                ),
                        ),
                      ),
                      if (_lastPdf != null) ...[
                        const SizedBox(width: 12),
                        OutlinedButton.icon(
                          onPressed:
                              PermissionRuntime.allows(
                                'accounting',
                                AppPermissionAction.print,
                              )
                              ? _printLastPdf
                              : null,
                          icon: const Icon(Icons.print),
                          label: const Text('طباعة آخر قيد'),
                        ),
                        const SizedBox(width: 8),
                        OutlinedButton.icon(
                          onPressed:
                              PermissionRuntime.allows(
                                'accounting',
                                AppPermissionAction.print,
                              )
                              ? _saveLastPdf
                              : null,
                          icon: const Icon(Icons.picture_as_pdf),
                          label: const Text('حفظ PDF'),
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
    );
  }

  Widget _buildTotalBox(String label, double value, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        border: Border.all(color: color),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        children: [
          Text(
            label,
            style: TextStyle(color: color, fontWeight: FontWeight.bold),
          ),
          Text(
            value.toStringAsFixed(2),
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
        ],
      ),
    );
  }

  Widget _buildLineRow(
    int index,
    List<Map<String, dynamic>> accounts,
    List<Map<String, dynamic>> costCenters,
  ) {
    final line = lines[index];
    return Padding(
      padding: const EdgeInsets.all(8.0),
      child: Row(
        children: [
          Expanded(
            flex: 3,
            child: DropdownButtonFormField<int>(
              initialValue: line.accountId,
              items: accounts
                  .map(
                    (a) => DropdownMenuItem<int>(
                      value: a['id'],
                      child: Text('${a['code']} - ${a['name']}'),
                    ),
                  )
                  .toList(),
              onChanged: (val) {
                setState(() {
                  line.accountId = val;
                });
              },
              decoration: const InputDecoration(
                labelText: 'الحساب',
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 1,
            child: TextFormField(
              controller: line.debitController,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'مدين',
                isDense: true,
                border: OutlineInputBorder(),
              ),
              onChanged: (val) {
                setState(() {
                  line.debit = double.tryParse(val);
                  if (line.debit != null && line.debit! > 0) {
                    line.credit = 0;
                    line.creditController.text = '';
                  }
                });
              },
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 1,
            child: TextFormField(
              controller: line.creditController,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'دائن',
                isDense: true,
                border: OutlineInputBorder(),
              ),
              onChanged: (val) {
                setState(() {
                  line.credit = double.tryParse(val);
                  if (line.credit != null && line.credit! > 0) {
                    line.debit = 0;
                    line.debitController.text = '';
                  }
                });
              },
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 2,
            child: DropdownButtonFormField<int>(
              initialValue: line.costCenterId,
              items: costCenters
                  .map(
                    (c) => DropdownMenuItem<int>(
                      value: c['id'],
                      child: Text(c['name']),
                    ),
                  )
                  .toList(),
              onChanged: (val) {
                setState(() {
                  line.costCenterId = val;
                });
              },
              decoration: const InputDecoration(
                labelText: 'مركز التكلفة',
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 2,
            child: TextFormField(
              initialValue: line.description ?? '',
              decoration: const InputDecoration(
                labelText: 'بيان السطر',
                isDense: true,
                border: OutlineInputBorder(),
              ),
              onChanged: (val) {
                setState(() {
                  line.description = val;
                });
              },
            ),
          ),
          IconButton(
            icon: const Icon(Icons.delete, color: Colors.red),
            onPressed: () => _removeLine(index),
          ),
        ],
      ),
    );
  }
}

class JournalLine {
  final TextEditingController debitController = TextEditingController();
  final TextEditingController creditController = TextEditingController();
  int? accountId;
  double? debit;
  double? credit;
  int? costCenterId;
  String? description;
}
