import 'dart:io';

import 'package:app/core/permission_policy.dart';
import 'package:app/database/database_helper.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
  final testDirectory = Directory.systemTemp.createTempSync(
    'aqari_count_test_',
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
    'count surplus and shortage require correct offset, roll back on failure and post once',
    () async {
      final db = await helper.database;
      final cash =
          (await helper.getOwnerSettlementCashAccounts()).singleWhere(
                (r) => r['code'] == '1101',
              )['id']
              as int;
      final other = await db.insert('users', {
        'username': 'counter',
        'password_hash': 'fixture',
        'full_name': 'المعتمد',
        'role': 'Accountant',
      });
      const date = '2026-04-02';
      void login(int id) => PermissionRuntime.activate(
        userId: id,
        role: id == 1 ? 'SuperAdmin' : 'Accountant',
        permissionRows: const [],
      );
      Future<int> count(int n) async {
        login(1);
        final event = await helper.recordTreasuryEvent(
          kind: 'count',
          account: cash,
          date: date,
          reference: 'C$n',
          amountMinor: n,
        );
        login(other);
        return event;
      }

      final income = (await helper.countOffsets(true)).first['id'] as int;
      final expense = (await helper.countOffsets(false)).first['id'] as int;
      final surplus = await count(10001);
      await expectLater(
        helper.approveTreasuryEvent(surplus, offset: expense),
        throwsStateError,
      );
      await db.execute(
        "CREATE TRIGGER fail_count BEFORE UPDATE ON treasury_events BEGIN SELECT RAISE(ABORT,'fail'); END",
      );
      await expectLater(
        helper.approveTreasuryEvent(surplus, offset: income),
        throwsA(anything),
      );
      expect(await db.query('journal_entries'), isEmpty);
      await db.execute('DROP TRIGGER fail_count');
      await helper.approveTreasuryEvent(surplus, offset: income);
      await expectLater(
        helper.approveTreasuryEvent(surplus, offset: income),
        throwsStateError,
      );
      final stale = await count(555);
      final shortage = await count(9999);
      await expectLater(
        helper.approveTreasuryEvent(shortage, offset: income),
        throwsStateError,
      );
      await helper.approveTreasuryEvent(shortage, offset: expense);
      await expectLater(
        helper.approveTreasuryEvent(stale, offset: expense),
        throwsStateError,
      );
      final report = await helper.treasuryStatement(date, date, account: cash);
      expect(report.incoming, 10001);
      expect(report.outgoing, 2);
      expect(report.closing, 9999);
      expect(
        await db.query('audit_logs', where: "action='CASH_COUNT_SETTLED'"),
        hasLength(2),
      );
      expect(await db.query('journal_lines'), hasLength(4));
    },
  );
}
