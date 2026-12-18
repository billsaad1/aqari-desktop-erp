import 'dart:io';

import 'package:app/core/permission_policy.dart';
import 'package:app/database/database_helper.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
  final testDirectory = Directory.systemTemp.createTempSync(
    'aqari_correction_test_',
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
    'general receipt and expense corrections reverse each line, rollback and reject duplicates',
    () async {
      final db = await helper.database;
      Future<int> account(String code) async =>
          (await db.query(
                'accounts',
                where: 'code=?',
                whereArgs: [code],
              )).single['id']
              as int;
      final cash = await account('1101');
      final bank = await account('1102');
      for (final kind in ['قبض عام', 'صرف عام']) {
        final type = kind == 'قبض عام' ? 'Revenue' : 'Expense';
        final accounts = await db.rawQuery(
          'SELECT id FROM accounts a WHERE account_type=? AND parent_id IS NOT NULL AND NOT EXISTS(SELECT 1 FROM accounts c WHERE c.parent_id=a.id) LIMIT 2',
          [type],
        );
        expect(accounts, hasLength(2));
        Future<int> post(int? source) => helper.insertGeneralVoucherWithLines(
          {
            'voucher_type': kind,
            'voucher_date': source == null ? '2026-02-01' : '2026-02-02',
            'description': 'بيان',
            'party_name': source == null ? 'أصلي' : 'بديل',
            'amount': source == null ? 100.0 : 110.0,
          },
          source == null ? cash : bank,
          [
            {
              'account_id': accounts.first['id'],
              'description': 'بند أ',
              'amount': 40.0,
            },
            {
              'account_id': accounts.last['id'],
              'description': 'بند ب',
              'amount': source == null ? 60.0 : 70.0,
            },
          ],
          kind,
          correctSource: source,
          correctionReason: 'تصحيح الحساب والمبلغ',
        );
        final original = await post(null);
        final balances = await db.query('accounts', orderBy: 'id');
        final vouchers = await db.query('vouchers', orderBy: 'id');
        await db.execute(
          "CREATE TRIGGER reject_link BEFORE INSERT ON general_corrections BEGIN SELECT RAISE(ABORT,'test'); END",
        );
        await expectLater(post(original), throwsA(anything));
        await db.execute('DROP TRIGGER reject_link');
        expect(await db.query('accounts', orderBy: 'id'), balances);
        expect(await db.query('vouchers', orderBy: 'id'), vouchers);
        final replacement = await post(original);
        final detail = await helper.getVoucherDetails(original);
        expect(
          (detail!['general_corrections'] as List).single['replacement'],
          replacement,
        );
        expect((detail['voucher'] as Map)['amount'], 100);
        await expectLater(post(original), throwsStateError);
        await expectLater(
          helper.correctGeneralVoucherDescription(
            voucherId: original,
            newDescription: 'جديد',
            reason: 'تغيير',
          ),
          throwsStateError,
        );
        final cashLedger = await helper.treasuryStatement(
          '2026-02-01',
          '2026-02-02',
          account: cash,
        );
        expect(cashLedger.closing, 0);
        final bankLedger = await helper.treasuryStatement(
          '2026-02-01',
          '2026-02-02',
          account: bank,
        );
        expect(bankLedger.closing, type == 'Revenue' ? 11000 : 0);
      }
    },
  );
}
