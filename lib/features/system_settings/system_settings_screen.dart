import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/material.dart';
import '../../core/app_theme.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';

import '../../core/company_logo_storage.dart';
import '../../core/lease_contract_terms.dart';
import '../../core/permission_policy.dart';
import '../../core/print_utils.dart';
import '../../database/database_helper.dart';
import '../../services/automatic_backup_service.dart';
import '../../models/company_info_model.dart';
import '../../providers/auth_provider.dart';
import '../../providers/navigation_provider.dart';
import '../auth/login_screen.dart';
import 'users_tab.dart';

class SystemSettingsScreen extends StatefulWidget {
  const SystemSettingsScreen({super.key});

  @override
  State<SystemSettingsScreen> createState() => _SystemSettingsScreenState();
}

class _SystemSettingsScreenState extends State<SystemSettingsScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        TabBar(
          controller: _tabController,
          labelColor: AppPalette.navy,
          unselectedLabelColor: Colors.grey,
          tabs: const [
            Tab(text: 'بيانات المنشأة'),
            Tab(text: 'المستخدمين والصلاحيات'),
            Tab(text: 'الصيانة والنسخ الاحتياطي'),
          ],
        ),
        Expanded(
          child: TabBarView(
            controller: _tabController,
            children: const [CompanyInfoTab(), UsersTab(), MaintenanceTab()],
          ),
        ),
      ],
    );
  }
}

class CompanyInfoTab extends StatefulWidget {
  const CompanyInfoTab({super.key});

  @override
  State<CompanyInfoTab> createState() => _CompanyInfoTabState();
}

class _CompanyInfoTabState extends State<CompanyInfoTab> {
  final _formKey = GlobalKey<FormState>();
  bool _isLoading = true;
  bool _isSavingCompany = false;
  CompanyInfo? _companyInfo;
  String? _savedLogoPath;
  String? _pendingLogoPath;
  bool _removeLogoRequested = false;

  final _nameArController = TextEditingController();
  final _nameEnController = TextEditingController();
  final _activityController = TextEditingController();
  final _addressController = TextEditingController();

  final _activityArController = TextEditingController();
  final _activityEnController = TextEditingController();
  final _addressArController = TextEditingController();
  final _addressEnController = TextEditingController();
  final _taxNumberController = TextEditingController();
  final _taxRateController = TextEditingController(text: '0');
  final _commercialRegisterController = TextEditingController();
  final _poBoxController = TextEditingController();
  final _telephoneController = TextEditingController();
  final _faxController = TextEditingController();
  final _mobileController = TextEditingController();

  String? _selectedCurrency = 'ريال سعودي (SAR)';
  final _logoPathController = TextEditingController();
  final _termsController = TextEditingController();

  final List<String> _currencies = [
    'ريال يمني (YER)',
    'ريال سعودي (SAR)',
    'دولار أمريكي (USD)',
  ];

  @override
  void initState() {
    super.initState();
    _loadCompanyInfo();
  }

  Future<void> _loadCompanyInfo() async {
    final infoMap = await DatabaseHelper.instance.getCompanyInfo();
    if (!mounted) return;
    if (infoMap != null) {
      _companyInfo = CompanyInfo.fromMap(infoMap);
      _nameArController.text = _companyInfo!.nameAr;
      _nameEnController.text = _companyInfo!.nameEn ?? '';
      _activityController.text = _companyInfo!.activity ?? '';
      _addressController.text = _companyInfo!.address ?? '';
      _savedLogoPath = _companyInfo!.logoPath;
      _logoPathController.text = _savedLogoPath ?? '';
      _termsController.text =
          _companyInfo!.termsConditions?.trim().isNotEmpty == true
          ? _companyInfo!.termsConditions!
          : LeaseContractTerms.defaultText;

      _activityArController.text = _companyInfo!.activityNameAr ?? '';
      _activityEnController.text = _companyInfo!.activityNameEn ?? '';
      _addressArController.text = _companyInfo!.addressAr ?? '';
      _addressEnController.text = _companyInfo!.addressEn ?? '';
      _taxNumberController.text = _companyInfo!.taxNumber ?? '';
      _taxRateController.text = _companyInfo!.taxRate.toString();
      _commercialRegisterController.text =
          _companyInfo!.commercialRegister ?? '';
      _poBoxController.text = _companyInfo!.poBox ?? '';
      _telephoneController.text = _companyInfo!.telephone ?? '';
      _faxController.text = _companyInfo!.fax ?? '';
      _mobileController.text = _companyInfo!.mobile ?? '';

      if (_companyInfo!.defaultCurrency != null &&
          _companyInfo!.defaultCurrency!.isNotEmpty) {
        if (_currencies.contains(_companyInfo!.defaultCurrency)) {
          _selectedCurrency = _companyInfo!.defaultCurrency;
        }
      }
    }
    setState(() {
      _isLoading = false;
    });
  }

  String? get _logoPathError {
    final path = _pendingLogoPath;
    if (path == null || path.isEmpty) return null;
    try {
      final file = File(path);
      if (!file.existsSync()) {
        return 'ملف الشعار المؤقت غير موجود؛ أعد اختياره.';
      }
      if (!CompanyLogoStorage.supportedExtensions.contains(
        p.extension(path).toLowerCase(),
      )) {
        return 'صيغة الشعار يجب أن تكون PNG أو JPG.';
      }
      if (file.lengthSync() > CompanyLogoStorage.maxBytes) {
        return 'حجم ملف الشعار أكبر من 8 ميغابايت.';
      }
    } catch (_) {
      return 'تعذر قراءة ملف الشعار؛ أعد اختياره من جهازك.';
    }
    return null;
  }

  bool get _savedLogoIsMissing =>
      !_removeLogoRequested &&
      _pendingLogoPath == null &&
      _savedLogoPath != null &&
      !File(_savedLogoPath!).existsSync();

  Future<void> _selectLogo() async {
    try {
      final selected = await openFile(
        acceptedTypeGroups: const [
          XTypeGroup(label: 'صور الشعار', extensions: ['png', 'jpg', 'jpeg']),
        ],
      );
      if (selected == null) return;
      final fileName = selected.name.isNotEmpty
          ? selected.name
          : p.basename(selected.path);
      final fileSize = await selected.length();
      if (fileSize > CompanyLogoStorage.maxBytes) {
        _showLogoMessage('حجم ملف الشعار يجب ألا يتجاوز 8 ميغابايت.');
        return;
      }
      final bytes = await selected.readAsBytes();
      final validationError = CompanyLogoStorage.validateBytes(fileName, bytes);
      if (validationError != null) {
        _showLogoMessage(validationError);
        return;
      }

      final supportDirectory = await getApplicationSupportDirectory();
      final savedFile = await CompanyLogoStorage.saveCandidate(
        fileName: fileName,
        bytes: bytes,
        supportDirectory: supportDirectory.path,
      );
      final previousCandidate = _pendingLogoPath;
      if (!mounted) {
        await CompanyLogoStorage.deleteManagedFile(
          savedFile.path,
          supportDirectory: supportDirectory.path,
        );
        return;
      }
      setState(() {
        _pendingLogoPath = savedFile.path;
        _removeLogoRequested = false;
        _logoPathController.text = savedFile.path;
      });
      if (previousCandidate != null) {
        unawaited(
          CompanyLogoStorage.deleteManagedFile(
            previousCandidate,
            supportDirectory: supportDirectory.path,
          ),
        );
      }
      PrintUtils.clearLogoCache();
      _showLogoMessage(
        'تم التحقق من ملف الشعار؛ اضغط «حفظ التعديلات» لاعتماده.',
      );
    } catch (e) {
      _showLogoMessage('تعذر تحميل الشعار: $e');
    }
  }

  void _removeLogo() {
    final previousCandidate = _pendingLogoPath;
    PrintUtils.clearLogoCache();
    setState(() {
      _pendingLogoPath = null;
      _removeLogoRequested = _savedLogoPath != null;
      _logoPathController.clear();
    });
    if (previousCandidate != null) {
      unawaited(CompanyLogoStorage.deleteManagedFile(previousCandidate));
    }
  }

  void _showLogoMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _saveCompanyInfo() async {
    if (_isSavingCompany) return;
    final logoError = _logoPathError;
    if (logoError != null) {
      _showLogoMessage(logoError);
      return;
    }
    if (!_formKey.currentState!.validate()) return;

    final previousLogoPath = _savedLogoPath;
    final candidatePath = _pendingLogoPath;
    final logoPathToSave = _removeLogoRequested
        ? null
        : (candidatePath ?? previousLogoPath);
    final updatedInfo = CompanyInfo(
      id: _companyInfo?.id ?? 1,
      nameAr: _nameArController.text,
      nameEn: _nameEnController.text,
      activity: _activityController.text,
      address: _addressController.text,
      defaultCurrency: _selectedCurrency,
      logoPath: logoPathToSave,
      termsConditions: _termsController.text,
      activityNameAr: _activityArController.text,
      activityNameEn: _activityEnController.text,
      addressAr: _addressArController.text,
      addressEn: _addressEnController.text,
      taxNumber: _taxNumberController.text,
      taxRate: double.parse(_taxRateController.text.trim()),
      commercialRegister: _commercialRegisterController.text,
      poBox: _poBoxController.text,
      telephone: _telephoneController.text,
      fax: _faxController.text,
      mobile: _mobileController.text,
    );

    setState(() => _isSavingCompany = true);
    try {
      await DatabaseHelper.instance.updateCompanyInfo(updatedInfo.toMap());
      // The database now owns the candidate path; disposal must not remove it.
      _savedLogoPath = logoPathToSave;
      _pendingLogoPath = null;
      _removeLogoRequested = false;
      _companyInfo = updatedInfo;
      _logoPathController.text = logoPathToSave ?? '';
      PrintUtils.clearLogoCache();
      if (previousLogoPath != null && previousLogoPath != logoPathToSave) {
        await CompanyLogoStorage.deleteManagedFile(previousLogoPath);
      }
      if (!mounted) return;
      setState(() {});
      final message = _savedLogoIsMissing
          ? 'حُفظت البيانات، لكن ملف الشعار القديم غير موجود؛ أعد رفعه أو أزله.'
          : 'تم حفظ بيانات المنشأة واعتماد الشعار.';
      _showLogoMessage(message);
    } catch (error) {
      if (!mounted && candidatePath != null) {
        unawaited(CompanyLogoStorage.deleteManagedFile(candidatePath));
      }
      if (mounted) _showLogoMessage('تعذر حفظ بيانات المنشأة: $error');
    } finally {
      if (mounted) setState(() => _isSavingCompany = false);
    }
  }

  @override
  void dispose() {
    final candidate = _pendingLogoPath;
    if (candidate != null && !_isSavingCompany) {
      unawaited(CompanyLogoStorage.deleteManagedFile(candidate));
    }
    _nameArController.dispose();
    _nameEnController.dispose();
    _activityController.dispose();
    _addressController.dispose();
    _logoPathController.dispose();
    _termsController.dispose();
    _activityArController.dispose();
    _activityEnController.dispose();
    _addressArController.dispose();
    _addressEnController.dispose();
    _taxNumberController.dispose();
    _taxRateController.dispose();
    _commercialRegisterController.dispose();
    _poBoxController.dispose();
    _telephoneController.dispose();
    _faxController.dispose();
    _mobileController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) return const Center(child: CircularProgressIndicator());
    final canEditCompanyInfo = PermissionRuntime.allows(
      'system_settings',
      AppPermissionAction.edit,
    );
    final selectedLogoPath = _removeLogoRequested
        ? ''
        : (_pendingLogoPath ?? _savedLogoPath ?? '').trim();
    final selectedLogo = selectedLogoPath.isEmpty
        ? null
        : File(selectedLogoPath);
    final hasPreviewLogo = selectedLogo != null && selectedLogo.existsSync();

    return Padding(
      padding: const EdgeInsets.all(24.0),
      child: Form(
        key: _formKey,
        child: ListView(
          children: [
            if (!canEditCompanyInfo)
              Container(
                margin: const EdgeInsets.only(bottom: 16),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.blueGrey.shade50,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Text(
                  'وضع قراءة فقط: لا تملك صلاحية تعديل بيانات المنشأة.',
                ),
              ),
            TextFormField(
              controller: _nameArController,
              enabled: canEditCompanyInfo,
              decoration: const InputDecoration(
                labelText: 'اسم المنشأة (عربي)',
                border: OutlineInputBorder(),
              ),
              validator: (value) =>
                  value == null || value.isEmpty ? 'مطلوب' : null,
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _nameEnController,
              enabled: canEditCompanyInfo,
              decoration: const InputDecoration(
                labelText: 'اسم المنشأة (إنجليزي)',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: TextFormField(
                    controller: _activityArController,
                    enabled: canEditCompanyInfo,
                    decoration: const InputDecoration(
                      labelText: 'النشاط (عربي)',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: TextFormField(
                    controller: _activityEnController,
                    enabled: canEditCompanyInfo,
                    decoration: const InputDecoration(
                      labelText: 'النشاط (إنجليزي)',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: TextFormField(
                    controller: _commercialRegisterController,
                    enabled: canEditCompanyInfo,
                    decoration: const InputDecoration(
                      labelText: 'السجل التجاري (C.R)',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: TextFormField(
                    controller: _taxNumberController,
                    enabled: canEditCompanyInfo,
                    decoration: const InputDecoration(
                      labelText: 'الرقم الضريبي (VAT)',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _taxRateController,
              enabled: canEditCompanyInfo,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: const InputDecoration(
                labelText: 'نسبة الضريبة الداخلية (%)',
                border: OutlineInputBorder(),
                helperText: 'تبدأ من 0% ولا تتجاوز 100%',
              ),
              validator: (value) {
                final rate = double.tryParse((value ?? '').trim());
                return rate == null || !rate.isFinite || rate < 0 || rate > 100
                    ? 'أدخل نسبة بين 0 و100'
                    : null;
              },
            ),
            const SizedBox(height: 4),
            Text(
              'تستخدم النسبة لحساب الفواتير داخل النظام فقط، ولا تعني وجود تكامل رسمي أو اعتماد ضريبي إلكتروني.',
              style: TextStyle(color: Colors.blueGrey.shade700, fontSize: 12),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: TextFormField(
                    controller: _addressArController,
                    enabled: canEditCompanyInfo,
                    decoration: const InputDecoration(
                      labelText: 'العنوان (عربي)',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: TextFormField(
                    controller: _addressEnController,
                    enabled: canEditCompanyInfo,
                    decoration: const InputDecoration(
                      labelText: 'العنوان (إنجليزي)',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: TextFormField(
                    controller: _poBoxController,
                    enabled: canEditCompanyInfo,
                    decoration: const InputDecoration(
                      labelText: 'ص.ب (P.O Box)',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: TextFormField(
                    controller: _telephoneController,
                    enabled: canEditCompanyInfo,
                    decoration: const InputDecoration(
                      labelText: 'هاتف (Telephone)',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: TextFormField(
                    controller: _faxController,
                    enabled: canEditCompanyInfo,
                    decoration: const InputDecoration(
                      labelText: 'فاكس (Fax)',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: TextFormField(
                    controller: _mobileController,
                    enabled: canEditCompanyInfo,
                    decoration: const InputDecoration(
                      labelText: 'جوال (Mobile)',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            DropdownButtonFormField<String>(
              initialValue: _selectedCurrency,
              decoration: const InputDecoration(
                labelText: 'العملة الافتراضية',
                border: OutlineInputBorder(),
              ),
              items: _currencies
                  .map(
                    (curr) => DropdownMenuItem(value: curr, child: Text(curr)),
                  )
                  .toList(),
              onChanged: canEditCompanyInfo
                  ? (val) {
                      setState(() {
                        _selectedCurrency = val;
                      });
                    }
                  : null,
            ),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                border: Border.all(color: Colors.grey.shade400),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Container(
                    width: 96,
                    height: 96,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: Colors.white,
                      border: Border.all(color: Colors.grey.shade300),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: hasPreviewLogo
                        ? ClipRRect(
                            borderRadius: BorderRadius.circular(6),
                            child: Image.file(
                              selectedLogo,
                              width: 94,
                              height: 94,
                              fit: BoxFit.contain,
                              errorBuilder: (_, _, _) => const Icon(
                                Icons.broken_image_outlined,
                                size: 38,
                                color: Colors.grey,
                              ),
                            ),
                          )
                        : const Icon(
                            Icons.image_outlined,
                            size: 38,
                            color: Colors.grey,
                          ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'شعار المنشأة',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 4),
                        const Text(
                          'اختر ملف الشعار الأصلي؛ سيُدرج مباشرة في ترويسة وتذييل المستندات مع الحفاظ على أبعاده.',
                        ),
                        if (selectedLogoPath.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Text(
                            'الملف المختار: ${p.basename(selectedLogoPath)}',
                            style: const TextStyle(color: Colors.black54),
                          ),
                        ],
                        if (_logoPathError != null) ...[
                          const SizedBox(height: 4),
                          Text(
                            _logoPathError!,
                            style: const TextStyle(color: Colors.red),
                          ),
                        ],
                        if (_savedLogoIsMissing) ...[
                          const SizedBox(height: 4),
                          const Text(
                            'ملف الشعار المسجل غير موجود؛ يمكنك حفظ بقية البيانات، أو رفع شعار جديد، أو إزالة المرجع.',
                            style: TextStyle(color: Colors.orange),
                          ),
                        ],
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            ElevatedButton.icon(
                              onPressed:
                                  PermissionRuntime.allows(
                                    'system_settings',
                                    AppPermissionAction.edit,
                                  )
                                  ? _selectLogo
                                  : null,
                              icon: const Icon(Icons.upload_file),
                              label: Text(
                                hasPreviewLogo
                                    ? 'استبدال الشعار'
                                    : 'رفع الشعار',
                              ),
                            ),
                            if (selectedLogoPath.isNotEmpty)
                              OutlinedButton.icon(
                                onPressed:
                                    PermissionRuntime.allows(
                                      'system_settings',
                                      AppPermissionAction.edit,
                                    )
                                    ? _removeLogo
                                    : null,
                                icon: const Icon(Icons.delete_outline),
                                label: const Text('إزالة الشعار'),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _termsController,
              enabled: canEditCompanyInfo,
              minLines: 7,
              maxLines: 12,
              textDirection: TextDirection.rtl,
              textAlign: TextAlign.right,
              decoration: const InputDecoration(
                labelText: 'الشروط والأحكام الافتراضية لعقد الإيجار',
                helperText:
                    'اكتب كل شرط في سطر مستقل. العقد المطبوع يقرأ هذه الشروط بعد حفظها هنا.',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 32),
            ElevatedButton(
              onPressed:
                  _isSavingCompany ||
                      !PermissionRuntime.allows(
                        'system_settings',
                        AppPermissionAction.edit,
                      )
                  ? null
                  : _saveCompanyInfo,
              style: ElevatedButton.styleFrom(
                padding: const EdgeInsets.all(16),
              ),
              child: _isSavingCompany
                  ? const SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('حفظ التعديلات', style: TextStyle(fontSize: 18)),
            ),
          ],
        ),
      ),
    );
  }
}

class MaintenanceTab extends StatefulWidget {
  const MaintenanceTab({super.key});

  @override
  State<MaintenanceTab> createState() => _MaintenanceTabState();
}

class _MaintenanceTabState extends State<MaintenanceTab> {
  String _localBackupPath = '';
  String _externalBackupPath = '';
  String? _lastAutomaticBackupTime;
  String? _lastAutomaticBackupPaths;
  String? _lastAutomaticBackupError;
  bool _automaticBackupEnabled = true;
  int _automaticBackupRetention = AutomaticBackupService.defaultRetentionCount;
  bool _isBackingUp = false;
  bool _isRestoring = false;
  final _localBackupPathController = TextEditingController();
  final _externalBackupPathController = TextEditingController();
  final _confirmController = TextEditingController();
  final _factoryResetPasswordController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _loadBackupPaths();
  }

  Future<void> _loadBackupPaths() async {
    final prefs = await SharedPreferences.getInstance();
    final lastSuccess = prefs.getInt(AutomaticBackupService.lastSuccessKey);
    if (!mounted) return;
    setState(() {
      _localBackupPath =
          prefs.getString('backup_local_path') ??
          prefs.getString('backup_path') ??
          '';
      _externalBackupPath = prefs.getString('backup_external_path') ?? '';
      _automaticBackupEnabled =
          prefs.getBool(AutomaticBackupService.enabledKey) ?? true;
      _automaticBackupRetention =
          (prefs.getInt(AutomaticBackupService.retentionKey) ??
                  AutomaticBackupService.defaultRetentionCount)
              .clamp(1, 90)
              .toInt();
      _lastAutomaticBackupTime = lastSuccess == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(
              lastSuccess,
            ).toLocal().toString().substring(0, 19);
      _lastAutomaticBackupPaths = prefs.getString(
        AutomaticBackupService.lastPathsKey,
      );
      _lastAutomaticBackupError = prefs.getString(
        AutomaticBackupService.lastErrorKey,
      );
      _localBackupPathController.text = _localBackupPath;
      _externalBackupPathController.text = _externalBackupPath;
    });
  }

  Future<void> _setAutomaticBackupEnabled(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(AutomaticBackupService.enabledKey, enabled);
    if (!mounted) return;
    setState(() => _automaticBackupEnabled = enabled);
    if (enabled) unawaited(AutomaticBackupService.instance.runNow());
  }

  Future<void> _setAutomaticBackupRetention(int count) async {
    final bounded = count.clamp(1, 90).toInt();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(AutomaticBackupService.retentionKey, bounded);
    if (!mounted) return;
    setState(() => _automaticBackupRetention = bounded);
  }

  Future<void> _selectBackupFolder({required bool external}) async {
    final selectedDirectory = await getDirectoryPath();
    if (selectedDirectory != null) {
      final prefs = await SharedPreferences.getInstance();
      final preferenceKey = external
          ? 'backup_external_path'
          : 'backup_local_path';
      await prefs.setString(preferenceKey, selectedDirectory);
      if (!external) await prefs.setString('backup_path', selectedDirectory);
      if (!mounted) return;
      setState(() {
        if (external) {
          _externalBackupPath = selectedDirectory;
          _externalBackupPathController.text = selectedDirectory;
        } else {
          _localBackupPath = selectedDirectory;
          _localBackupPathController.text = selectedDirectory;
        }
      });
    }
  }

  Future<void> _performBackup() async {
    final destinations = {
      if (_localBackupPath.trim().isNotEmpty) _localBackupPath.trim(),
      if (_externalBackupPath.trim().isNotEmpty) _externalBackupPath.trim(),
    }.toList();
    if (destinations.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('حدد مجلدًا محليًا أو خارجيًا للنسخ الاحتياطي أولاً'),
        ),
      );
      return;
    }

    setState(() => _isBackingUp = true);
    final timestamp = DateTime.now()
        .toIso8601String()
        .replaceAll(':', '')
        .replaceAll('-', '')
        .replaceAll('.', '');
    final succeeded = <String>[];
    final failures = <String>[];
    try {
      for (final destination in destinations) {
        final backupFilePath = p.join(
          destination,
          'aqari_erp_backup_$timestamp.db',
        );
        try {
          await DatabaseHelper.instance.backupToFile(backupFilePath);
          succeeded.add(backupFilePath);
        } catch (error) {
          failures.add('$destination: $error');
        }
      }
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(
            failures.isEmpty
                ? 'اكتمل النسخ الاحتياطي'
                : 'نتيجة النسخ الاحتياطي',
          ),
          content: SizedBox(
            width: 620,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (succeeded.isNotEmpty) ...[
                    Text('نسخ تم إنشاؤها والتحقق منها (${succeeded.length}):'),
                    const SizedBox(height: 8),
                    for (final path in succeeded) ...[
                      SelectableText(path, textDirection: TextDirection.ltr),
                      const SizedBox(height: 8),
                    ],
                  ],
                  if (failures.isNotEmpty) ...[
                    Text(
                      succeeded.isEmpty
                          ? 'فشل النسخ في جميع الوجهات:'
                          : 'لم تنجح الوجهات التالية:',
                    ),
                    const SizedBox(height: 8),
                    for (final failure in failures) ...[
                      SelectableText(failure),
                      const SizedBox(height: 8),
                    ],
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('إغلاق'),
            ),
          ],
        ),
      );
    } finally {
      if (mounted) setState(() => _isBackingUp = false);
    }
  }

  Future<void> _selectAndRestoreBackup() async {
    final selected = await openFile(
      acceptedTypeGroups: [
        const XTypeGroup(
          label: 'نسخة قاعدة بيانات Aqari',
          extensions: ['db', 'sqlite', 'sqlite3'],
        ),
      ],
    );
    if (selected == null || !mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('تأكيد استعادة قاعدة البيانات'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'سيستبدل النظام بيانات التشغيل بمحتوى النسخة بعد فحص سلامتها ومخططها. سيحفظ نسخة رجوع من البيانات الحالية قبل الاستبدال، وستحتاج إلى تسجيل الدخول مجددًا.',
            ),
            const SizedBox(height: 12),
            SelectableText(selected.path, textDirection: TextDirection.ltr),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('فحص واستعادة'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) await _performRestore(selected.path);
  }

  Future<void> _performRestore(String backupPath) async {
    final authProvider = Provider.of<AuthProvider>(context, listen: false);
    final navigationProvider = Provider.of<NavigationProvider>(
      context,
      listen: false,
    );
    setState(() => _isRestoring = true);
    try {
      final rollbackPath = await DatabaseHelper.instance.restoreFromFile(
        backupPath,
      );
      await authProvider.logout();
      if (!mounted) return;
      final messenger = ScaffoldMessenger.of(context);
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            'تمت الاستعادة. أدخل مفتاح API للرسائل من جديد إذا لزم. '
            'نسخة الرجوع محفوظة في: $rollbackPath',
          ),
          duration: const Duration(seconds: 10),
        ),
      );
      navigationProvider.reset();
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const LoginScreen()),
        (_) => false,
      );
    } catch (error) {
      if (!mounted) return;
      final rollbackFailed = error.toString().contains(
        'تعذرت الاستعادة التلقائية',
      );
      if (rollbackFailed) {
        await authProvider.logout();
        if (!mounted) return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('لم تتم الاستعادة: $error'),
          duration: const Duration(seconds: 10),
        ),
      );
      if (rollbackFailed) {
        navigationProvider.reset();
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(builder: (_) => const LoginScreen()),
          (_) => false,
        );
      }
    } finally {
      if (mounted) setState(() => _isRestoring = false);
    }
  }

  void _showFactoryResetDialog() {
    _confirmController.clear();
    _factoryResetPasswordController.clear();
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setStateDialog) {
            return AlertDialog(
              title: const Text(
                'تحذير خطير: تهيئة النظام',
                style: TextStyle(
                  color: Colors.red,
                  fontWeight: FontWeight.bold,
                ),
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'سيعيد النظام إلى قاعدة فارغة ويمسح بياناته الحالية. قبل ذلك سيحفظ نسخة رجوع متحققًا منها تلقائيًا؛ احتفظ بمسارها إذا احتجت إلى الاستعادة.',
                  ),
                  const SizedBox(height: 16),
                  const Text('لتأكيد الحذف، اكتب كلمة "تأكيد" في الحقل أدناه:'),
                  const SizedBox(height: 8),
                  TextFormField(
                    controller: _confirmController,
                    decoration: const InputDecoration(
                      border: OutlineInputBorder(),
                      hintText: 'تأكيد',
                    ),
                    onChanged: (val) => setStateDialog(() {}),
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _factoryResetPasswordController,
                    obscureText: true,
                    decoration: const InputDecoration(
                      border: OutlineInputBorder(),
                      labelText: 'كلمة المرور الحالية',
                    ),
                    onChanged: (val) => setStateDialog(() {}),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () {
                    _factoryResetPasswordController.clear();
                    Navigator.pop(context);
                  },
                  child: const Text('إلغاء'),
                ),
                ElevatedButton(
                  onPressed:
                      _confirmController.text == 'تأكيد' &&
                          _factoryResetPasswordController.text.isNotEmpty
                      ? () async {
                          final currentPassword =
                              _factoryResetPasswordController.text;
                          Navigator.pop(context);
                          _factoryResetPasswordController.clear();
                          await _performFactoryReset(currentPassword);
                        }
                      : null,
                  style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
                  child: const Text(
                    'مسح البيانات نهائياً',
                    style: TextStyle(color: Colors.white),
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Future<void> _performFactoryReset(String currentPassword) async {
    final authProvider = Provider.of<AuthProvider>(context, listen: false);
    final navigationProvider = Provider.of<NavigationProvider>(
      context,
      listen: false,
    );
    try {
      final rollbackPath = await DatabaseHelper.instance.factoryReset(
        currentPassword: currentPassword,
      );
      await authProvider.logout();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'اكتملت التهيئة؛ أعد إدخال مفتاح API للرسائل عند الحاجة. '
              'نسخة الرجوع: $rollbackPath',
            ),
            duration: const Duration(seconds: 10),
          ),
        );
        navigationProvider.reset();
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(builder: (_) => const LoginScreen()),
          (_) => false,
        );
      }
    } catch (e) {
      if (!mounted) return;
      final rollbackFailed = e.toString().contains('تعذرت الاستعادة التلقائية');
      late final String errorText;
      if (e.toString().contains('كلمة المرور الحالية غير صحيحة')) {
        errorText = 'لم تتم التهيئة؛ كلمة المرور غير صحيحة ولم تُمسح البيانات.';
      } else if (e.toString().contains('مقيد مؤقتًا')) {
        errorText = 'لم تتم التهيئة؛ أُوقف التحقق مؤقتًا بعد محاولات خاطئة.';
      } else {
        errorText = 'فشلت التهيئة؛ راجع حالة قاعدة البيانات: $e';
      }
      if (rollbackFailed) {
        await authProvider.logout();
        if (!mounted) return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(errorText),
          duration: const Duration(seconds: 10),
        ),
      );
      if (rollbackFailed) {
        navigationProvider.reset();
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(builder: (_) => const LoginScreen()),
          (_) => false,
        );
      }
    }
  }

  @override
  void dispose() {
    _localBackupPathController.dispose();
    _externalBackupPathController.dispose();
    _confirmController.dispose();
    _factoryResetPasswordController.dispose();
    super.dispose();
  }

  Widget _backupLocationRow({
    required String label,
    required TextEditingController controller,
    required bool external,
  }) {
    return Row(
      children: [
        Expanded(
          child: TextFormField(
            decoration: InputDecoration(
              labelText: label,
              border: const OutlineInputBorder(),
            ),
            controller: controller,
            readOnly: true,
          ),
        ),
        const SizedBox(width: 12),
        OutlinedButton.icon(
          onPressed:
              _isBackingUp ||
                  _isRestoring ||
                  !PermissionRuntime.allows(
                    'system_settings',
                    AppPermissionAction.edit,
                  )
              ? null
              : () => _selectBackupFolder(external: external),
          icon: const Icon(Icons.folder),
          label: const Text('اختيار'),
          style: OutlinedButton.styleFrom(padding: const EdgeInsets.all(16)),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(24.0),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'النسخ الاحتياطي والاستعادة',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            const Text(
              'اختر وجهة محلية، خارجية (مثل USB)، أو كلتيهما. يلزم إذن تعديل إعدادات النظام. النسخة لا تحتوي مفتاح SMS السري؛ أعد إدخاله بعد الاستعادة. كل نسخة تُفحص ولا يُستبدل ملف موجود.',
            ),
            const SizedBox(height: 16),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SwitchListTile(
                      value: _automaticBackupEnabled,
                      onChanged:
                          PermissionRuntime.allows(
                                'system_settings',
                                AppPermissionAction.edit,
                              ) &&
                              !_isBackingUp &&
                              !_isRestoring
                          ? _setAutomaticBackupEnabled
                          : null,
                      title: const Text('نسخ احتياطي تلقائي يوميًا'),
                      subtitle: const Text(
                        'يبدأ بعد تسجيل الدخول، ويعمل أثناء فتح البرنامج فقط. إذا لم تحدد مجلدًا محليًا، تُحفظ النسخ في مجلد دعم التطبيق. يحتفظ النظام بعدد النسخ المحدد لكل وجهة.',
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsetsDirectional.fromSTEB(
                        16,
                        0,
                        16,
                        12,
                      ),
                      child: SizedBox(
                        width: 260,
                        child: DropdownButtonFormField<int>(
                          initialValue: _automaticBackupRetention,
                          decoration: const InputDecoration(
                            labelText: 'عدد النسخ التلقائية المحتفظ بها',
                            border: OutlineInputBorder(),
                          ),
                          items: const [7, 14, 30]
                              .map(
                                (count) => DropdownMenuItem<int>(
                                  value: count,
                                  child: Text('$count'),
                                ),
                              )
                              .toList(),
                          onChanged:
                              PermissionRuntime.allows(
                                    'system_settings',
                                    AppPermissionAction.edit,
                                  ) &&
                                  !_isBackingUp &&
                                  !_isRestoring
                              ? (count) {
                                  if (count != null) {
                                    unawaited(
                                      _setAutomaticBackupRetention(count),
                                    );
                                  }
                                }
                              : null,
                        ),
                      ),
                    ),
                    ListTile(
                      dense: true,
                      leading: const Icon(Icons.schedule_outlined),
                      title: Text(
                        'آخر نسخة تلقائية: ${_lastAutomaticBackupTime ?? "لم تُنشأ بعد"}',
                      ),
                      subtitle: _lastAutomaticBackupPaths == null
                          ? null
                          : SelectableText(
                              _lastAutomaticBackupPaths!,
                              textDirection: TextDirection.ltr,
                            ),
                    ),
                    if (_lastAutomaticBackupError?.isNotEmpty == true)
                      Padding(
                        padding: const EdgeInsetsDirectional.fromSTEB(
                          16,
                          0,
                          16,
                          12,
                        ),
                        child: Text(
                          'ملاحظة النسخ الأخير: $_lastAutomaticBackupError',
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            _backupLocationRow(
              label: 'مجلد النسخ المحلي',
              controller: _localBackupPathController,
              external: false,
            ),
            const SizedBox(height: 12),
            _backupLocationRow(
              label: 'مجلد النسخ الخارجي (اختياري)',
              controller: _externalBackupPathController,
              external: true,
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 12,
              runSpacing: 8,
              children: [
                ElevatedButton.icon(
                  onPressed:
                      _isBackingUp ||
                          _isRestoring ||
                          !PermissionRuntime.allows(
                            'system_settings',
                            AppPermissionAction.edit,
                          )
                      ? null
                      : _performBackup,
                  icon: _isBackingUp
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.backup),
                  label: Text(
                    _isBackingUp ? 'جارٍ النسخ والفحص...' : 'نسخ احتياطي الآن',
                  ),
                  style: ElevatedButton.styleFrom(
                    padding: const EdgeInsets.all(16),
                    backgroundColor: Colors.green,
                  ),
                ),
                OutlinedButton.icon(
                  onPressed:
                      _isBackingUp ||
                          _isRestoring ||
                          !PermissionRuntime.allows(
                            'system_settings',
                            AppPermissionAction.delete,
                          )
                      ? null
                      : _selectAndRestoreBackup,
                  icon: _isRestoring
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.settings_backup_restore),
                  label: Text(
                    _isRestoring
                        ? 'جارٍ فحص/استعادة النسخة...'
                        : 'استعادة نسخة',
                  ),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.all(16),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 48),
            const Divider(),
            const SizedBox(height: 24),
            const Text(
              'تهيئة وتصفير النظام',
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.bold,
                color: Colors.red,
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              'يتطلب هذا الإجراء تأكيدًا صريحًا، وينشئ نسخة رجوع متحققًا منها قبل مسح قاعدة التشغيل.',
            ),
            const SizedBox(height: 16),
            ElevatedButton.icon(
              onPressed:
                  _isBackingUp ||
                      _isRestoring ||
                      !PermissionRuntime.allows(
                        'system_settings',
                        AppPermissionAction.delete,
                      )
                  ? null
                  : _showFactoryResetDialog,
              icon: const Icon(Icons.warning, color: Colors.white),
              label: const Text(
                'تصفير النظام بالكامل',
                style: TextStyle(color: Colors.white),
              ),
              style: ElevatedButton.styleFrom(
                padding: const EdgeInsets.all(16),
                backgroundColor: Colors.red,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
