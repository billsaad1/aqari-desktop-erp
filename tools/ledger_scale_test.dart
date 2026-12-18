import 'dart:io';

import 'package:app/core/permission_policy.dart';
import 'package:app/database/database_helper.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

// Run explicitly with flutter test tools/ledger_scale_test.dart.
// Synthetic SQL loading measures storage, not the interactive posting workflow.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('million-line isolated ledger and property schedule', () async {
    final root = await Directory.systemTemp.createTemp('aqari_scale_');
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => root.path);
    PermissionRuntime.activate(
      userId: 1,
      role: 'SuperAdmin',
      permissionRows: const [],
    );
    final helper = DatabaseHelper.instance;
    addTearDown(() async {
      await helper.close();
      PermissionRuntime.clear();
      messenger.setMockMethodCallHandler(channel, null);
      await root.delete(recursive: true);
    });
    final db = await helper.database;
    expect(db.path, startsWith('${root.path}${Platform.pathSeparator}'));
    expect(await db.query('journal_entries', limit: 1), isEmpty);
    final cash =
        (await db.rawQuery(
              "SELECT id FROM accounts WHERE code='1101'",
            )).single['id']
            as int;
    final bank =
        (await db.rawQuery(
              "SELECT id FROM accounts WHERE code='1102'",
            )).single['id']
            as int;
    final timer = Stopwatch()..start();
    void mark(String label) {
      stdout.writeln('BENCH $label ${timer.elapsedMilliseconds} ms');
      timer.reset();
    }

    await db.transaction((txn) async {
      await txn.execute('CREATE TEMP TABLE seq(n INTEGER PRIMARY KEY)');
      await txn.execute(
        'WITH RECURSIVE x(n) AS (VALUES(1) UNION ALL SELECT n+1 FROM x WHERE n<500000) INSERT INTO seq SELECT n FROM x',
      );
      await txn.execute("INSERT INTO owners(id,name) VALUES(1,'مالك اختبار')");
      await txn.execute(
        "INSERT INTO properties(id,name,owner_id) SELECT n,'عقار '||n,1 FROM seq WHERE n<=2000",
      );
      await txn.execute(
        "INSERT INTO units(id,property_id,unit_number) SELECT n,1+(n-1)/10,n FROM seq WHERE n<=20000",
      );
      await txn.execute(
        "INSERT INTO tenants(id,name) SELECT n,'مستأجر '||n FROM seq WHERE n<=20000",
      );
      await txn.execute(
        "INSERT INTO contracts(id,tenant_id,unit_id,start_date,end_date,rent_amount,status) SELECT n,n,n,'2026-01-01','2026-12-31',100,'Active' FROM seq WHERE n<=20000",
      );
      await txn.execute(
        "INSERT INTO contract_installments(contract_id,amount,due_date) SELECT n,100,'2026-01-01' FROM seq WHERE n<=20000",
      );
      await txn.execute(
        "INSERT INTO journal_entries(id,entry_date,is_posted,description) SELECT n, date('2020-01-01','+'||(n%2000)||' days'),1,'اختبار' FROM seq",
      );
      await txn.execute(
        "INSERT INTO journal_lines(journal_entry_id,account_id,debit) SELECT n,$cash,1 FROM seq",
      );
      await txn.execute(
        "INSERT INTO journal_lines(journal_entry_id,account_id,credit) SELECT n,$bank,1 FROM seq",
      );
      await txn.execute(
        "INSERT INTO vouchers(voucher_type,voucher_date,amount,journal_entry_id) SELECT 'قبض عام',entry_date,1,id FROM journal_entries",
      );
    });
    mark('load');
    expect(
      (await db.rawQuery('SELECT COUNT(*) n FROM journal_lines')).single['n'],
      1000000,
    );
    expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    expect(
      (await db.rawQuery('PRAGMA integrity_check')).single.values.single,
      'ok',
    );
    mark('integrity');
    final rows = await helper.getPropertyUnitFinancialRows(
      1000,
      throughDate: '2026-01-02',
    );
    expect(rows, hasLength(10));
    expect(rows.every((row) => row['overdue_minor'] == 10000), isTrue);
    mark('property');
    final report = await helper.getLedgerAccountStatement(
      accountId: cash,
      startDate: '2024-01-01',
      endDate: '2024-01-01',
    );
    expect(report.lines, hasLength(250));
    expect(report.totalDebit, 250);
    mark('ledger');
    final backup = '${root.path}/snapshot.db';
    await db.execute('VACUUM INTO ?', [backup]);
    mark('snapshot');
    await File(backup).copy('${root.path}/restore.db');
    await db.execute('ATTACH DATABASE ? AS restored', [
      '${root.path}/restore.db',
    ]);
    expect(
      (await db.rawQuery(
        'SELECT COUNT(*) n FROM restored.journal_lines',
      )).single['n'],
      1000000,
    );
    await db.execute('DETACH DATABASE restored');
    mark('copy_and_count');
  }, timeout: const Timeout(Duration(minutes: 10)));
}
