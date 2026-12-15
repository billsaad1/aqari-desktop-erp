import "package:image/image.dart" as img;
import 'dart:io';

import 'package:app/core/permission_policy.dart';
import 'package:app/database/database_helper.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
  final testDirectory = Directory.systemTemp.createTempSync(
    'aqari_operations_test_',
  );
  final helper = DatabaseHelper.instance;

  setUpAll(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, (call) async {
          if (call.method == 'getApplicationSupportDirectory') {
            return testDirectory.path;
          }
          if (call.method == 'getApplicationDocumentsDirectory') {
            return testDirectory.path;
          }
          return null;
        });
    PermissionRuntime.activate(
      userId: 1,
      role: 'SuperAdmin',
      permissionRows: const [],
    );
  });

  setUp(() async {
    await helper.close();
  });

  tearDownAll(() async {
    await helper.close();
    PermissionRuntime.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, null);
    if (await testDirectory.exists()) {
      await testDirectory.delete(recursive: true);
    }
  });

  test(
    'maintenance and immutable evidence survive backup, restore and session changes',
    () async {
      final db = await helper.database;
      final owner = await db.insert('owners', {'name': 'مالك'});
      final prop = await db.insert('properties', {
        'name': 'مبنى',
        'owner_id': owner,
      });
      final unit = await db.insert('units', {
        'property_id': prop,
        'unit_number': '102',
      });
      final job = await helper.openMaintenance(
        property: prop,
        unit: unit,
        problem: 'تسرب مياه',
        priority: 'عاجلة',
        responsible: 'المالك',
        contractor: 'فني',
        parts: 'أنبوب',
        estimateMinor: 12000,
      );
      await expectLater(helper.advanceMaintenance(job), throwsStateError);
      final bytes = img.encodePng(img.Image(width: 4, height: 4));
      const target = DocumentTarget.maintenance;
      Future<int> add(String title, Uint8List data) => helper.archiveDocument(
        target,
        job,
        title: title,
        category: 'صيانة',
        bytes: data,
      );
      await expectLater(add('../file.png', bytes), throwsArgumentError);
      await expectLater(add('file.png', Uint8List(50)), throwsArgumentError);
      final doc = await add('تقرير', bytes);
      await expectLater(add('تكرار', bytes), throwsA(anything));
      await expectLater(db.delete('archived_documents'), throwsA(anything));
      await expectLater(
        helper.documentContent(DocumentTarget.unit, unit, doc),
        throwsStateError,
      );
      final other = await db.insert('users', {
        'username': 'review',
        'password_hash': 'fixture',
        'full_name': 'مراجع',
        'role': 'SuperAdmin',
      });
      PermissionRuntime.activate(
        userId: other,
        role: 'SuperAdmin',
        permissionRows: const [],
      );
      await helper.advanceMaintenance(job);
      await helper.advanceMaintenance(job, actualMinor: 12500);
      await expectLater(
        helper.advanceMaintenance(job, actualMinor: 13000),
        throwsStateError,
      );
      final backup = '${testDirectory.path}/ops.db';
      await helper.backupToFile(backup);
      await helper.restoreFromFile(backup);
      PermissionRuntime.activate(
        userId: 1,
        role: 'SuperAdmin',
        permissionRows: const [],
      );
      expect((await helper.maintenanceJobs()).single['actual_minor'], 12500);
      expect(await helper.documentContent(target, job, doc), bytes);
      expect((await helper.documents(target, job)).single['category'], 'صيانة');
      PermissionRuntime.clear();
      await expectLater(helper.documents(target, job), throwsA(anything));
    },
  );
}
