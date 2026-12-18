import 'dart:io';

import 'package:app/core/permission_policy.dart';
import 'package:app/database/database_helper.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
  final testDirectory = Directory.systemTemp.createTempSync(
    'aqari_treasury_test_',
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
    'transfer, bank matching and count remain balanced, authorized and atomic',
    () async {
      final db = await helper.database;
      final accounts = await helper.getOwnerSettlementCashAccounts();
      final cash =
          accounts.singleWhere((r) => r['code'] == '1101')['id'] as int;
      final bank =
          accounts.singleWhere((r) => r['code'] == '1102')['id'] as int;
      const date = '2026-01-02';
      Future<int> record(String kind, int amount, String ref, {int? target}) =>
          helper.recordTreasuryEvent(
            kind: kind,
            account: cash,
            date: date,
            reference: ref,
            amountMinor: amount,
            destination: target,
          );
      await expectLater(
        record('transfer', 5000, 'bad', target: cash),
        throwsArgumentError,
      );
      await db.execute(
        "CREATE TRIGGER reject_transfer BEFORE INSERT ON treasury_events BEGIN SELECT RAISE(ABORT,'error'); END",
      );
      await expectLater(
        record('transfer', 5000, 'ref', target: bank),
        throwsA(anything),
      );
      expect(await db.query('journal_entries'), isEmpty);
      await db.execute('DROP TRIGGER reject_transfer');
      await record('transfer', 5000, 'ref', target: bank);
      await expectLater(
        record('transfer', 5000, 'ref', target: bank),
        throwsStateError,
      );
      final all = await helper.treasuryStatement(date, date);
      expect(all.lines, hasLength(2));
      expect(all.incoming, 5000);
      expect(all.outgoing, 5000);
      expect(all.closing, 0);
      expect(
        (await helper.treasuryStatement(
          '2026-01-03',
          '2026-01-03',
          account: bank,
        )).opening,
        5000,
      );
      final count = await record('count', 0, 'count1');
      final event = await record('bank', -5000, 'BK');
      final line =
          all.lines.singleWhere((r) => r['account_id'] == cash)['id'] as int;
      await expectLater(
        helper.approveTreasuryEvent(event, line: line),
        throwsStateError,
      );
      final other = await db.insert('users', {
        'username': 'reviewer',
        'password_hash': 'fixture',
        'full_name': 'مراجع',
        'role': 'Accountant',
      });
      PermissionRuntime.activate(
        userId: other,
        role: 'Accountant',
        permissionRows: const [],
      );
      await expectLater(
        helper.approveTreasuryEvent(event, line: line + 1),
        throwsStateError,
      );
      await helper.approveTreasuryEvent(event, line: line);
      await helper.approveTreasuryEvent(count);
      final updated = await helper.treasuryStatement(date, date, account: cash);
      expect(updated.lines.single['matched'], event);
      expect(updated.events.first['book_minor'], -5000);
      expect(updated.events.last['approved_by'], other);
      expect(await db.query('journal_entries'), hasLength(1));
      PermissionRuntime.clear();
      await expectLater(
        Future.sync(() => helper.treasuryStatement(date, date)),
        throwsA(anything),
      );
    },
  );
}
