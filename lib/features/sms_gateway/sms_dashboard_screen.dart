import 'package:flutter/material.dart';
import '../../core/app_theme.dart';
import '../../core/permission_policy.dart';
import 'package:provider/provider.dart';
import '../../providers/sms_provider.dart';
import '../../providers/leasing_provider.dart';
import '../../providers/reports_provider.dart';
import '../../providers/auth_provider.dart';
import 'package:intl/intl.dart';

class SmsDashboardScreen extends StatefulWidget {
  const SmsDashboardScreen({super.key});

  @override
  State<SmsDashboardScreen> createState() => _SmsDashboardScreenState();
}

class _SmsDashboardScreenState extends State<SmsDashboardScreen> {
  final _messageController = TextEditingController();
  int? _selectedTenantId;
  String _messagePreview = '';
  late AuthProvider _authProvider;
  String _permissionFingerprint = '';

  @override
  void initState() {
    super.initState();
    _authProvider = Provider.of<AuthProvider>(context, listen: false);
    _permissionFingerprint = _currentPermissionFingerprint();
    _authProvider.addListener(_onAuthPermissionsChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _reloadDataForCurrentPermissions();
    });
  }

  String _currentPermissionFingerprint() {
    final user = _authProvider.currentUser;
    final permissions = [
      for (final module in AppPermissionCatalog.modules)
        for (final action in AppPermissionAction.values)
          '${module.code}:${action.name}:${PermissionRuntime.allows(module.code, action)}',
    ];
    return '${user?.id}:${user?.role}:${permissions.join('|')}';
  }

  void _reloadDataForCurrentPermissions() {
    final leasingProvider = Provider.of<LeasingProvider>(
      context,
      listen: false,
    );
    final canViewTenantData =
        PermissionRuntime.allows('leasing', AppPermissionAction.view) ||
        PermissionRuntime.allows('tenant_financial', AppPermissionAction.view);
    if (canViewTenantData) {
      leasingProvider.loadInitialData();
    } else {
      leasingProvider.clearSensitiveData();
    }

    final reportsProvider = Provider.of<ReportsProvider>(
      context,
      listen: false,
    );
    final canViewAlerts =
        PermissionRuntime.allows('reports', AppPermissionAction.view) ||
        PermissionRuntime.allows('system_services', AppPermissionAction.view);
    if (!PermissionRuntime.allows('reports', AppPermissionAction.view)) {
      reportsProvider.clearReportResults();
    }
    if (canViewAlerts) {
      reportsProvider.loadAlertsDashboard();
    } else {
      reportsProvider.clearSensitiveAlerts();
    }
  }

  void _onAuthPermissionsChanged() {
    if (!mounted) return;
    final nextFingerprint = _currentPermissionFingerprint();
    if (nextFingerprint == _permissionFingerprint) return;
    _permissionFingerprint = nextFingerprint;
    _reloadDataForCurrentPermissions();
    setState(() {
      _selectedTenantId = null;
      _messagePreview = '';
      _messageController.clear();
    });
  }

  @override
  void dispose() {
    _authProvider.removeListener(_onAuthPermissionsChanged);
    _messageController.dispose();
    super.dispose();
  }

  void _updatePreview(String template, Map<String, dynamic> variables) {
    String res = template;
    variables.forEach((key, value) {
      res = res.replaceAll('{$key}', value.toString());
    });
    setState(() {
      _messagePreview = res;
      _messageController.value = TextEditingValue(
        text: res,
        selection: TextSelection.collapsed(offset: res.length),
      );
    });
  }

  void _generatePreviewForTenant(int tenantId) {
    if (!PermissionRuntime.allows('leasing', AppPermissionAction.view) &&
        !PermissionRuntime.allows(
          'tenant_financial',
          AppPermissionAction.view,
        )) {
      return;
    }
    final leasingProv = Provider.of<LeasingProvider>(context, listen: false);
    final smsProv = Provider.of<SmsProvider>(context, listen: false);
    final tenant = leasingProv.tenants.firstWhere((t) => t['id'] == tenantId);
    final reportProv = Provider.of<ReportsProvider>(context, listen: false);
    final due =
        reportProv.dueInstallments
            .where((item) => item['tenant_id'] == tenantId)
            .toList()
          ..sort(
            (a, b) =>
                a['due_date'].toString().compareTo(b['due_date'].toString()),
          );

    final template =
        smsProv.settings?['reminder_template'] ??
        'عزيزي {اسم_المستأجر}، نود تذكيركم بقسط الإيجار البالغ {المبلغ} والمستحق بتاريخ {تاريخ_الاستحقاق}.';
    if (due.isEmpty) {
      final name = tenant['name']?.toString() ?? '';
      setState(() {
        _messagePreview =
            'مرحباً $name، نرجو التواصل مع إدارة العقار عند الحاجة.';
        _messageController.text = _messagePreview;
      });
      return;
    }
    final installment = due.first;
    final remaining =
        (installment['remaining_amount'] as num?)?.toDouble() ??
        ((installment['amount'] as num).toDouble() -
            (installment['paid_amount'] as num? ?? 0).toDouble());
    _updatePreview(template, {
      'اسم_المستأجر': tenant['name'] ?? '',
      'المبلغ': remaining.toStringAsFixed(2),
      'تاريخ_الاستحقاق': installment['due_date'] ?? '',
    });
  }

  void _sendIndividualMessage() async {
    final canViewTenantData =
        PermissionRuntime.allows('leasing', AppPermissionAction.view) ||
        PermissionRuntime.allows('tenant_financial', AppPermissionAction.view);
    if (!canViewTenantData) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('لا تملك صلاحية عرض بيانات المستأجرين.')),
      );
      return;
    }
    if (_selectedTenantId == null || _messagePreview.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('الرجاء اختيار مستأجر والتأكد من نص الرسالة'),
        ),
      );
      return;
    }

    final tenant = Provider.of<LeasingProvider>(
      context,
      listen: false,
    ).tenants.firstWhere((t) => t['id'] == _selectedTenantId);
    final mobile = tenant['mobile'];

    if (mobile == null || mobile.toString().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('المستأجر لا يملك رقم جوال مسجل')),
      );
      return;
    }

    try {
      await Provider.of<SmsProvider>(
        context,
        listen: false,
      ).sendMessage(recipientNumber: mobile, messageText: _messagePreview);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('استقبل مزود الرسائل الطلب بنجاح')),
        );
        _messageController.clear();
        setState(() {
          _messagePreview = '';
          _selectedTenantId = null;
        });
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('خطأ: $e')));
      }
    }
  }

  bool get _canSendBulkReminders =>
      PermissionRuntime.allows('sms', AppPermissionAction.add) &&
      (PermissionRuntime.allows('leasing', AppPermissionAction.view) ||
          PermissionRuntime.allows(
            'tenant_financial',
            AppPermissionAction.view,
          )) &&
      (PermissionRuntime.allows('reports', AppPermissionAction.view) ||
          PermissionRuntime.allows(
            'system_services',
            AppPermissionAction.view,
          ));

  void _sendBulkReminders() async {
    if (!_canSendBulkReminders) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('لا تملك صلاحية بيانات التنبيهات والإرسال.'),
        ),
      );
      return;
    }
    final smsProv = Provider.of<SmsProvider>(context, listen: false);
    final repProv = Provider.of<ReportsProvider>(context, listen: false);

    if (repProv.dueInstallments.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('لا توجد أقساط متأخرة أو قريبة الاستحقاق'),
        ),
      );
      return;
    }

    int successCount = 0;
    int failedCount = 0;
    var stoppedForPermissionChange = false;
    final leasingProv = Provider.of<LeasingProvider>(context, listen: false);
    final installments = List<Map<String, dynamic>>.from(
      repProv.dueInstallments,
    );
    for (var index = 0; index < installments.length; index++) {
      if (!mounted || !_canSendBulkReminders) {
        stoppedForPermissionChange = true;
        failedCount += installments.length - index;
        break;
      }
      final inst = installments[index];
      // Find tenant mobile
      final tenantId = inst['tenant_id'];
      final tenant = leasingProv.tenants.firstWhere(
        (t) => t['id'] == tenantId,
        orElse: () => {},
      );
      final mobile = tenant['mobile'];

      if (mobile != null && mobile.toString().isNotEmpty) {
        String template =
            smsProv.settings?['reminder_template'] ??
            'عزيزي {اسم_المستأجر}، نود تذكيركم بقسط الإيجار البالغ {المبلغ} والمستحق بتاريخ {تاريخ_الاستحقاق}.';
        String finalMsg = template
            .replaceAll('{اسم_المستأجر}', inst['tenant_name'].toString())
            .replaceAll(
              '{المبلغ}',
              ((inst['remaining_amount'] as num?)?.toDouble() ??
                      ((inst['amount'] as num).toDouble() -
                          (inst['paid_amount'] as num? ?? 0).toDouble()))
                  .toStringAsFixed(2),
            )
            .replaceAll('{تاريخ_الاستحقاق}', inst['due_date'].toString());

        try {
          await smsProv.sendMessage(
            recipientNumber: mobile,
            messageText: finalMsg,
          );
          successCount++;
        } catch (_) {
          failedCount++;
        }
      } else {
        failedCount++;
      }

      if (!mounted || !_canSendBulkReminders) {
        stoppedForPermissionChange = true;
        failedCount += installments.length - index - 1;
        break;
      }
    }

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            stoppedForPermissionChange
                ? 'توقف الإرسال بعد تغير الصلاحيات. قبل المزود $successCount طلباً، وفشل/تعذر $failedCount.'
                : 'قبل المزود $successCount طلباً، وفشل/تعذر $failedCount. تحقق من سجل الرسائل.',
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final canSend = PermissionRuntime.allows('sms', AppPermissionAction.add);
    final canViewTenantData =
        PermissionRuntime.allows('leasing', AppPermissionAction.view) ||
        PermissionRuntime.allows('tenant_financial', AppPermissionAction.view);
    final canViewReports =
        PermissionRuntime.allows('reports', AppPermissionAction.view) ||
        PermissionRuntime.allows('system_services', AppPermissionAction.view);
    final canSendBulk = canSend && canViewTenantData && canViewReports;
    return Consumer2<LeasingProvider, SmsProvider>(
      builder: (context, leasingProv, smsProv, child) {
        if (leasingProv.isLoading || smsProv.isLoading) {
          return const Center(child: CircularProgressIndicator());
        }

        return Padding(
          padding: const EdgeInsets.all(24.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'إرسال رسالة فردية',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 16),
              if (!canSend)
                const Padding(
                  padding: EdgeInsets.only(bottom: 12),
                  child: Text(
                    'حسابك يستطيع عرض الرسائل فقط؛ لا يملك صلاحية الإرسال.',
                    style: TextStyle(color: Colors.orange),
                  ),
                ),
              if (canViewTenantData)
                Row(
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<int>(
                        initialValue: _selectedTenantId,
                        items: leasingProv.tenants
                            .map(
                              (t) => DropdownMenuItem<int>(
                                value: t['id'],
                                child: Text('${t['name']} - ${t['mobile']}'),
                              ),
                            )
                            .toList(),
                        onChanged: (val) {
                          setState(() => _selectedTenantId = val);
                          if (val != null) _generatePreviewForTenant(val);
                        },
                        decoration: const InputDecoration(
                          labelText: 'اختر المستأجر',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                  ],
                )
              else
                const Text(
                  'اختر مستأجرًا أو أرسل تذكيرًا فقط بعد منح صلاحية عرض التأجير أو المالية.',
                  style: TextStyle(color: Colors.orange),
                ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: AppPalette.navy.withValues(alpha: 0.05),
                  border: Border.all(
                    color: AppPalette.navy.withValues(alpha: 0.24),
                  ),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'معاينة الرسالة النهائية:',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: AppPalette.navy,
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _messageController,
                      maxLines: 4,
                      onChanged: (value) =>
                          setState(() => _messagePreview = value),
                      decoration: const InputDecoration(
                        hintText: 'نص الرسالة القابل للتعديل',
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              ElevatedButton.icon(
                onPressed: canSend && canViewTenantData
                    ? _sendIndividualMessage
                    : null,
                icon: const Icon(Icons.send),
                label: const Text('إرسال الآن'),
                style: ElevatedButton.styleFrom(
                  padding: const EdgeInsets.all(16),
                ),
              ),
              const SizedBox(height: 32),
              const Divider(),
              const SizedBox(height: 16),
              const Text(
                'الإرسال الجماعي (التنبيهات الذكية)',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(24),
                decoration: BoxDecoration(
                  color: Colors.orange.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'إرسال تذكير لجميع المتأخرين',
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.bold,
                              color: Colors.orange,
                            ),
                          ),
                          SizedBox(height: 8),
                          Text(
                            'سيتم سحب جميع الأقساط التي يحل موعدها خلال 3 أيام أو المتأخرة، وإرسال رسالة SMS تلقائية لهم باستخدام قالب التذكير.',
                            style: TextStyle(color: Colors.black54),
                          ),
                        ],
                      ),
                    ),
                    ElevatedButton.icon(
                      onPressed: !canSendBulk || smsProv.isLoading
                          ? null
                          : _sendBulkReminders,
                      icon: const Icon(Icons.group),
                      label: const Text('إرسال للجميع بضغطة زر'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.orange,
                        padding: const EdgeInsets.all(16),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class SmsLogsScreen extends StatelessWidget {
  const SmsLogsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Consumer<SmsProvider>(
      builder: (context, provider, child) {
        if (provider.isLoading) {
          return const Center(child: CircularProgressIndicator());
        }

        return Padding(
          padding: const EdgeInsets.all(24.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'سجل الرسائل المرسلة',
                style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 24),
              Expanded(
                child: provider.logs.isEmpty
                    ? const Center(child: Text('لا توجد رسائل مرسلة بعد'))
                    : ListView.builder(
                        itemCount: provider.logs.length,
                        itemBuilder: (context, index) {
                          final log = provider.logs[index];
                          final date = DateTime.parse(log['sent_at']);
                          final formattedDate = DateFormat(
                            'yyyy-MM-dd HH:mm',
                          ).format(date);
                          final accepted = log['status'] == 'Accepted';

                          return Card(
                            margin: const EdgeInsets.only(bottom: 12),
                            child: ListTile(
                              leading: CircleAvatar(
                                backgroundColor: accepted
                                    ? Colors.green
                                    : Colors.red,
                                child: Icon(
                                  accepted ? Icons.check : Icons.error_outline,
                                  color: Colors.white,
                                ),
                              ),
                              title: Text(log['recipient_number']),
                              subtitle: Text(log['message_text']),
                              trailing: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  Text(
                                    formattedDate,
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: Colors.grey,
                                    ),
                                  ),
                                  Text(
                                    log['status'],
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      color: accepted
                                          ? Colors.green
                                          : Colors.red,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        );
      },
    );
  }
}
