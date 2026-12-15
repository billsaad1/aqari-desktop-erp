import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../core/permission_policy.dart';
import '../../core/pdf_preview_dialog.dart';
import '../../core/print_utils.dart';
import '../../core/tenant_collection_report_pdf.dart';
import '../../database/database_helper.dart';
import '../../models/tenant_collection_report_model.dart';
import '../../providers/reports_provider.dart';

class TenantCollectionReportScreen extends StatefulWidget {
  const TenantCollectionReportScreen({super.key});

  @override
  State<TenantCollectionReportScreen> createState() =>
      _TenantCollectionReportScreenState();
}

class _TenantCollectionReportScreenState
    extends State<TenantCollectionReportScreen> {
  final _startDateController = TextEditingController(
    text: DateFormat(
      'yyyy-MM-dd',
    ).format(DateTime.now().subtract(const Duration(days: 30))),
  );
  final _endDateController = TextEditingController(
    text: DateFormat('yyyy-MM-dd').format(DateTime.now()),
  );
  final List<Map<String, dynamic>> _tenantOptions = [];
  final ScrollController _tableScrollController = ScrollController();
  int _selectedTenantFilter = -1;

  @override
  void initState() {
    super.initState();
    PermissionRuntime.authorizationRevision.addListener(
      _onAuthorizationChanged,
    );
    _loadTenantOptions();
  }

  Future<void> _loadTenantOptions() async {
    if (!PermissionRuntime.allows('reports', AppPermissionAction.view)) return;
    try {
      final tenants = await Provider.of<ReportsProvider>(
        context,
        listen: false,
      ).loadTenantCollectionReportTenants();
      if (!mounted) return;
      setState(() {
        _tenantOptions
          ..clear()
          ..addAll(tenants);
      });
    } catch (_) {
      // The date-based report remains available if the tenant list cannot load.
    }
  }

  void _onAuthorizationChanged() {
    if (!mounted) return;
    if (!PermissionRuntime.allows('reports', AppPermissionAction.view)) {
      Provider.of<ReportsProvider>(
        context,
        listen: false,
      ).clearTenantCollectionReport();
    } else {
      _loadTenantOptions();
    }
    setState(() {});
  }

  @override
  void dispose() {
    PermissionRuntime.authorizationRevision.removeListener(
      _onAuthorizationChanged,
    );
    _startDateController.dispose();
    _endDateController.dispose();
    _tableScrollController.dispose();
    super.dispose();
  }

  Future<void> _selectDate(TextEditingController controller) async {
    final initialDate = DateTime.tryParse(controller.text) ?? DateTime.now();
    final selected = await showDatePicker(
      context: context,
      initialDate: initialDate,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (selected != null && mounted) {
      setState(() {
        controller.text = DateFormat('yyyy-MM-dd').format(selected);
      });
      Provider.of<ReportsProvider>(
        context,
        listen: false,
      ).clearTenantCollectionReport();
    }
  }

  Future<void> _loadReport() async {
    final start = DateTime.tryParse(_startDateController.text);
    final end = DateTime.tryParse(_endDateController.text);
    if (start == null || end == null || start.isAfter(end)) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('تحقق من صحة فترة التقرير')));
      return;
    }
    await Provider.of<ReportsProvider>(
      context,
      listen: false,
    ).loadTenantCollectionReport(
      _startDateController.text,
      _endDateController.text,
      tenantId: _selectedTenantFilter > 0 ? _selectedTenantFilter : null,
    );
  }

  void _onTenantFilterChanged(int? value) {
    if (value == null) return;
    setState(() => _selectedTenantFilter = value);
    Provider.of<ReportsProvider>(
      context,
      listen: false,
    ).clearTenantCollectionReport();
  }

  String? get _selectedTenantName {
    if (_selectedTenantFilter <= 0) return null;
    for (final tenant in _tenantOptions) {
      if ((tenant['id'] as num?)?.toInt() == _selectedTenantFilter) {
        return tenant['name']?.toString();
      }
    }
    return null;
  }

  Future<void> _preview(TenantCollectionReport report) async {
    if (!PermissionRuntime.allows('reports', AppPermissionAction.view)) return;
    try {
      final authorizationUserId = PermissionRuntime.userId;
      final authorizationRole = PermissionRuntime.role;
      final reports = Provider.of<ReportsProvider>(context, listen: false);
      bool canContinue() =>
          mounted &&
          _startDateController.text == report.startDate &&
          _endDateController.text == report.endDate &&
          report.tenantId ==
              (_selectedTenantFilter > 0 ? _selectedTenantFilter : null) &&
          identical(reports.tenantCollectionReport, report) &&
          PermissionRuntime.userId == authorizationUserId &&
          PermissionRuntime.role == authorizationRole &&
          PermissionRuntime.allows('reports', AppPermissionAction.view);

      if (!canContinue()) return;
      final companyInfo = await DatabaseHelper.instance.getCompanyInfo();
      if (!canContinue()) return;
      final bytes = await TenantCollectionReportPdf.build(
        report: report,
        companyInfo: companyInfo,
        currency: PrintUtils.currencyInArabic(report.currency),
        tenantName: _selectedTenantName,
      );
      if (!canContinue()) return;
      if (!mounted) return;
      await PdfDocumentPreviewDialog.show(
        context: context,
        bytes: bytes,
        fileName: 'تحصيل_المستأجرين_${report.startDate}_${report.endDate}',
        preferredIntent: PdfPreviewIntent.printDocument,
        permissionModule: 'reports',
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('تعذر تجهيز تقرير تحصيل المستأجرين: $error')),
        );
      }
    }
  }

  String _amount(int minor) =>
      NumberFormat('#,##0.00;-#,##0.00', 'en_US').format(minor / 100);

  @override
  Widget build(BuildContext context) {
    return Consumer<ReportsProvider>(
      builder: (context, reports, child) {
        if (!PermissionRuntime.allows('reports', AppPermissionAction.view)) {
          return const Center(
            child: Text('لا تملك صلاحية عرض التقارير والاستعلامات.'),
          );
        }
        final report = reports.tenantCollectionReport;
        final isCurrentReport =
            report != null &&
            report.startDate == _startDateController.text &&
            report.endDate == _endDateController.text &&
            report.tenantId ==
                (_selectedTenantFilter > 0 ? _selectedTenantFilter : null);

        return Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Card(
                elevation: 1,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'تحصيل المستأجرين',
                        style: Theme.of(context).textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 4),
                      const Text(
                        'يعرض سندات القبض المرحلة مرة واحدة، ويقارن سجل التخصيص التفصيلي بالسجلات التاريخية للقسط والفاتورة. لا يخصم الاسترداد إلا إذا طابق السند والمصدر وبقي ضمن سقف التخصيص الأصلي.',
                      ),
                      const SizedBox(height: 16),
                      Wrap(
                        spacing: 12,
                        runSpacing: 12,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          _dateField('من تاريخ', _startDateController),
                          _dateField('إلى تاريخ', _endDateController),
                          SizedBox(
                            width: 260,
                            child: DropdownButtonFormField<int>(
                              isExpanded: true,
                              initialValue: _selectedTenantFilter,
                              items: [
                                const DropdownMenuItem<int>(
                                  value: -1,
                                  child: Text('جميع المستأجرين'),
                                ),
                                ..._tenantOptions.map((tenant) {
                                  final id = (tenant['id'] as num).toInt();
                                  return DropdownMenuItem<int>(
                                    value: id,
                                    child: Text(
                                      tenant['name']?.toString() ?? 'غير معروف',
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  );
                                }),
                              ],
                              onChanged: _onTenantFilterChanged,
                              decoration: const InputDecoration(
                                labelText: 'المستأجر',
                                border: OutlineInputBorder(),
                                isDense: true,
                              ),
                            ),
                          ),
                          FilledButton.icon(
                            onPressed: reports.isTenantCollectionReportLoading
                                ? null
                                : _loadReport,
                            icon: reports.isTenantCollectionReportLoading
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.payments_outlined),
                            label: const Text('عرض التقرير'),
                          ),
                          OutlinedButton.icon(
                            onPressed: isCurrentReport
                                ? () => _preview(report)
                                : null,
                            icon: const Icon(Icons.picture_as_pdf_outlined),
                            label: const Text('معاينة التقرير'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              if (reports.tenantCollectionErrorMessage != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: _errorBox(reports.tenantCollectionErrorMessage!),
                ),
              const SizedBox(height: 12),
              if (isCurrentReport) ...[
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final tableHeight = constraints.maxHeight > 500
                          ? constraints.maxHeight - 220
                          : 300.0;
                      return SingleChildScrollView(
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            minHeight: constraints.maxHeight,
                          ),
                          child: Column(
                            children: [
                              _summary(report),
                              const SizedBox(height: 10),
                              SizedBox(
                                height: tableHeight,
                                child: report.rows.isEmpty
                                    ? const Center(
                                        child: Text(
                                          'لا توجد سندات قبض أو استردادات مرتبطة في الفترة المحددة.',
                                        ),
                                      )
                                    : _table(report),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ] else if (reports.isTenantCollectionReportLoading) ...[
                const Expanded(
                  child: Center(child: CircularProgressIndicator()),
                ),
              ] else if (reports.tenantCollectionErrorMessage != null) ...[
                const Expanded(
                  child: Center(
                    child: Text('تعذر إعداد التقرير؛ راجع الرسالة أعلاه.'),
                  ),
                ),
              ] else ...[
                const Expanded(
                  child: Center(
                    child: Text('حدد الفترة ثم اختر «عرض التقرير».'),
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _dateField(String label, TextEditingController controller) => SizedBox(
    width: 220,
    child: TextFormField(
      controller: controller,
      readOnly: true,
      onTap: () => _selectDate(controller),
      decoration: InputDecoration(
        labelText: label,
        prefixIcon: const Icon(Icons.calendar_month_outlined),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
        isDense: true,
      ),
    ),
  );

  Widget _summary(TenantCollectionReport report) => Card(
    elevation: 0.5,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    child: Padding(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'الملخص النقدي',
            style: Theme.of(
              context,
            ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 24,
            runSpacing: 12,
            children: [
              _metric(
                'إجمالي القبوضات النقدية المرحلة',
                report.grossReceiptsMinor,
                report.currency,
              ),
              _metric(
                'الاستردادات النقدية المرتبطة المطابقة',
                report.linkedRefundsMinor,
                report.currency,
              ),
              _metric(
                'صافي التحصيل النقدي المؤكد',
                report.grossReceiptsMinor - report.linkedRefundsMinor,
                report.currency,
                color: Colors.green.shade700,
              ),
              _metric(
                'قبوض بلا تخصيص مثبت',
                report.unallocatedReceiptsMinor,
                report.currency,
              ),
              _metric(
                'استردادات نقدية تحتاج مراجعة',
                report.unverifiedRefundsMinor,
                report.currency,
              ),
              _countMetric(
                'سندات تخصيصها يحتاج مراجعة',
                report.sourceMismatchVoucherCount,
              ),
            ],
          ),
          const Divider(height: 24),
          const Text('إجمالي القبض حسب طريقة الدفع (قبل الرد والتصحيح)'),
          const SizedBox(height: 8),
          Wrap(
            spacing: 24,
            runSpacing: 12,
            children: [
              _metric('نقداً', report.grossCashMinor, report.currency),
              _metric('حوالة بنكية', report.grossBankTransferMinor, report.currency),
              _metric('شيك', report.grossCheckMinor, report.currency),
              _metric('طريقة غير محددة', report.grossUnknownMethodMinor, report.currency),
            ],
          ),
          if (report.rows.any((row) => row.isCorrectionReversal)) ...[
            const Divider(height: 24),
            Text(
              'عكوس تصحيح القبض — حركات محاسبية غير نقدية',
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.bold,
                color: Colors.indigo.shade700,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 24,
              runSpacing: 12,
              children: [
                _metric(
                  'عكوس تصحيح موثقة (غير نقدية)',
                  report.linkedReceiptCorrectionsMinor,
                  report.currency,
                  color: Colors.indigo.shade700,
                ),
                _metric(
                  'عكوس تصحيح تحتاج مراجعة (غير نقدية)',
                  report.unverifiedCorrectionReversalsMinor,
                  report.currency,
                  color: Colors.orange.shade800,
                ),
                _countMetric(
                  'عدد عكوس التصحيح غير النقدية',
                  report.rows.where((row) => row.isCorrectionReversal).length,
                ),
              ],
            ),
          ],
        ],
      ),
    ),
  );

  Widget _metric(String label, int amount, String currency, {Color? color}) =>
      SizedBox(
        width: 205,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: 2),
            Text(
              '${_amount(amount)} ${PrintUtils.currencyInArabic(currency)}',
              style: TextStyle(fontWeight: FontWeight.bold, color: color),
            ),
          ],
        ),
      );

  Widget _countMetric(String label, int count) => SizedBox(
    width: 205,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: Theme.of(context).textTheme.bodySmall),
        const SizedBox(height: 2),
        Text('$count', style: const TextStyle(fontWeight: FontWeight.bold)),
      ],
    ),
  );

  Widget _table(TenantCollectionReport report) => Card(
    clipBehavior: Clip.antiAlias,
    elevation: 1,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    child: Scrollbar(
      controller: _tableScrollController,
      thumbVisibility: true,
      child: SingleChildScrollView(
        controller: _tableScrollController,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: DataTable(
            headingRowColor: WidgetStatePropertyAll(
              Theme.of(context).colorScheme.surfaceContainerHighest,
            ),
            columns: const [
              DataColumn(label: Text('رقم السند')),
              DataColumn(label: Text('التاريخ')),
              DataColumn(label: Text('المستأجر')),
              DataColumn(label: Text('النوع')),
              DataColumn(label: Text('المبلغ الموقّع'), numeric: true),
              DataColumn(label: Text('الأصل / السند البديل')),
              DataColumn(label: Text('حالة التخصيص')),
              DataColumn(label: Text('اتساق مرجع التخصيص')),
            ],
            rows: [
              for (final row in report.rows)
                DataRow(
                  cells: [
                    DataCell(Text(row.voucherId.toString())),
                    DataCell(Text(row.voucherDate)),
                    DataCell(Text(row.tenantName)),
                    DataCell(
                      Text(
                        row.isCorrectionReversal
                            ? row.isVerifiedCorrectionReversal
                                  ? 'عكس تصحيح قبض (غير نقدي)'
                                  : 'عكس تصحيح قبض (غير نقدي — للمراجعة)'
                            : row.isRefund
                            ? row.isVerifiedRefund
                                  ? 'استرداد نقدي مرتبط'
                                  : 'استرداد نقدي للمراجعة'
                            : 'قبض نقدي',
                        style: TextStyle(
                          color: row.isCorrectionReversal
                              ? row.isVerifiedCorrectionReversal
                                    ? Colors.indigo.shade700
                                    : Colors.orange.shade800
                              : row.isRefund
                              ? row.isVerifiedRefund
                                    ? Colors.orange.shade800
                                    : Colors.red.shade700
                              : Colors.green.shade700,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    DataCell(
                      Text(
                        _amount(row.amountMinor),
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          color: row.amountMinor < 0
                              ? Colors.red.shade700
                              : null,
                        ),
                      ),
                    ),
                    DataCell(
                      Text(
                        row.sourceReceiptVoucherIds.isEmpty
                            ? '—'
                            : row.isCorrectionReversal
                            ? 'الأصل: ${row.sourceReceiptVoucherIds}\n'
                                  'البديل: ${row.replacementReceiptVoucherId ?? '—'}'
                            : row.sourceReceiptVoucherIds,
                      ),
                    ),
                    DataCell(
                      Text(
                        row.allocationStatus,
                        style: TextStyle(
                          color:
                              row.allocationStatus == 'التخصيص مطابق' ||
                                  row.allocationStatus == 'مرتبط ومطابق'
                              ? Colors.green.shade700
                              : Colors.orange.shade800,
                        ),
                      ),
                    ),
                    DataCell(
                      Text(
                        row.isCorrectionReversal &&
                                row.correctionReason?.trim().isNotEmpty == true
                            ? '${row.sourceConsistencyStatus}\n'
                                  'السبب: ${row.correctionReason}'
                            : row.sourceConsistencyStatus,
                        style: TextStyle(
                          color: row.sourceMismatchCount > 0
                              ? Colors.red.shade700
                              : row.sourceConsistencyStatus ==
                                    'لا توجد تخصيصات للمقارنة'
                              ? Colors.grey.shade700
                              : Colors.green.shade700,
                        ),
                      ),
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
    ),
  );

  Widget _errorBox(String message) => Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.errorContainer,
      borderRadius: BorderRadius.circular(10),
    ),
    child: Text(
      message,
      style: TextStyle(color: Theme.of(context).colorScheme.onErrorContainer),
    ),
  );
}
