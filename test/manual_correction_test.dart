import 'dart:io';

import 'package:app/core/permission_policy.dart';
import 'package:app/database/database_helper.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
  final testDirectory = Directory.systemTemp.createTempSync(
    'aqari_manual_test_',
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
    'manual correction rolls back, swaps balances and blocks repeat or reversal',
    () async {
      final db = await helper.database;
      final accounts = await helper.getOwnerSettlementCashAccounts();
      final cash =
          accounts.singleWhere((r) => r['code'] == '1101')['id'] as int;
      final bank =
          accounts.singleWhere((r) => r['code'] == '1102')['id'] as int;
      const day = '2026-01-04';
      Future<int> post(double amount, {int? source, int? target}) =>
          helper.insertJournalEntryWithLines(
            {
              'entry_date': day,
              'description': 'يدوي',
              'corrects': source,
              'reason': 'تعديل القيمة',
            },
            [
              {'account_id': cash, 'debit': amount, 'credit': 0.0},
              {'account_id': target ?? bank, 'credit': amount, 'debit': 0.0},
            ],
          );
      final source = await post(50);
      expect(
        (await helper.manualCorrectionPreview(source))['amount_minor'],
        5000,
      );
      await expectLater(
        post(30, source: source, target: 999999),
        throwsA(anything),
      );
      expect(await db.query('journal_entries'), hasLength(1));
      final replacement = await post(30, source: source);
      expect(
        (await helper.treasuryStatement(day, day, account: cash)).closing,
        3000,
      );
      expect(
        (await helper.treasuryStatement(day, day, account: bank)).closing,
        -3000,
      );
      await expectLater(post(40, source: source), throwsStateError);
      final reversal =
          (await db.query(
                'journal_entries',
                where: 'id NOT IN (?,?)',
                whereArgs: [source, replacement],
              )).single['id']
              as int;
      await expectLater(post(40, source: reversal), throwsStateError);
      expect(await db.query('journal_entries'), hasLength(3));
    },
  );

}
