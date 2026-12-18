part of 'database_helper.dart';

Future<void> _installGeneralCorrections(DatabaseExecutor db) async {
  await db.execute('''CREATE TABLE IF NOT EXISTS general_corrections(
    source INTEGER PRIMARY KEY REFERENCES vouchers(id),
    reversal INTEGER NOT NULL UNIQUE REFERENCES vouchers(id),
    replacement INTEGER NOT NULL UNIQUE REFERENCES vouchers(id),
    reason TEXT NOT NULL CHECK(length(trim(reason)) BETWEEN 1 AND 500),
    actor INTEGER NOT NULL REFERENCES users(id),
    created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CHECK(source<>reversal AND source<>replacement AND reversal<>replacement)
  )''');
  for (final action in ['UPDATE', 'DELETE']) {
    await db.execute(
      "CREATE TRIGGER IF NOT EXISTS general_correction_no_$action BEFORE $action ON general_corrections BEGIN SELECT RAISE(ABORT,'immutable_correction'); END",
    );
  }
}

extension GeneralCorrection on DatabaseHelper {
  Future<int> _reverseGeneral(
    Transaction tx,
    int source,
    String kind,
    String date,
    String reason,
  ) async {
    PermissionRuntime.require('accounting', AppPermissionAction.edit);
    PermissionRuntime.require('voucher_history', AppPermissionAction.view);
    if (reason.trim().isEmpty ||
        reason.trim().length > 500 ||
        !_isIsoCalendarDate(date)) {
      throw ArgumentError('تاريخ التصحيح أو السبب غير صالح');
    }
    final rows = await tx.rawQuery(
      '''SELECT v.*, j.entry_date FROM vouchers v
      JOIN journal_entries j ON j.id=v.journal_entry_id AND j.is_posted=1
      WHERE v.id=? AND v.voucher_type=? AND v.tenant_id IS NULL
      AND NOT EXISTS(SELECT 1 FROM general_corrections g WHERE g.source=v.id)
      AND NOT EXISTS(SELECT 1 FROM maintenance_jobs m WHERE m.expense_voucher_id=v.id)
      AND ((v.voucher_type='صرف مستحقات مالك' AND EXISTS(
        SELECT 1 FROM owner_settlements s WHERE s.voucher_id=v.id AND s.journal_entry_id=j.id
        AND s.amount_minor=CAST(ROUND(v.amount*100) AS INTEGER)))
        OR (v.voucher_type<>'صرف مستحقات مالك' AND NOT EXISTS(SELECT 1 FROM owner_settlements s WHERE s.voucher_id=v.id)))
      AND NOT EXISTS(SELECT 1 FROM vouchers other WHERE other.journal_entry_id=j.id AND other.id<>v.id)
      AND NOT EXISTS(SELECT 1 FROM treasury_events t JOIN journal_lines l ON l.id=t.matched_line_id WHERE l.journal_entry_id=j.id)
      AND NOT EXISTS(SELECT 1 FROM tax_invoices i WHERE i.journal_entry_id=j.id)
      AND NOT EXISTS(SELECT 1 FROM credit_notes c WHERE c.journal_entry_id=j.id OR c.reversal_journal_entry_id=j.id)
      AND NOT EXISTS(SELECT 1 FROM collection_allocations ca WHERE ca.voucher_id=v.id)
      ''',
      [source, kind],
    );
    if (rows.length != 1) {
      throw StateError('سند غير مؤهل، مرتبط بمستند آخر أو سبق عكسه');
    }
    final old = rows.single;
    if (old['entry_date'] != old['voucher_date'] ||
        !_isIsoCalendarDate(old['entry_date'] as String) ||
        date.compareTo(old['entry_date'] as String) < 0) {
      throw StateError('تاريخ التصحيح يسبق الأصل أو تاريخ الأصل غير متطابق');
    }
    final lines = await tx.query(
      'journal_lines',
      where: 'journal_entry_id=?',
      whereArgs: [old['journal_entry_id']],
      orderBy: 'id',
    );
    final total = (old['amount'] as num).toDouble();
    if (lines.length < 2 || !_hasCentPrecision(total) || total <= 0) {
      throw StateError('بيانات قيد الأصل غير مكتملة');
    }
    final ownerSettlement = kind == 'صرف مستحقات مالك';
    if (ownerSettlement) {
      final linked = (await tx.query(
        'owner_settlements',
        where: 'voucher_id=?',
        whereArgs: [source],
      )).single;
      if (lines.length != 2 ||
          linked['owner_account_id'] != lines.first['account_id'] ||
          linked['cash_account_id'] != lines.last['account_id']) {
        throw StateError('لا يطابق قيد السداد بيانات تسوية المالك');
      }
    }
    final cashLine = ownerSettlement ? lines.last : lines.first;
    final cash = cashLine['account_id'] as int;
    await _requireOwnerSettlementCashAccountTx(tx, cash);
    var sum = 0;
    final receipt = kind == 'قبض عام';
    for (final line in lines) {
      final isCash = line['id'] == cashLine['id'];
      final debit = (line['debit'] as num).toDouble();
      final credit = (line['credit'] as num).toDouble();
      if (!_hasCentPrecision(debit) ||
          !_hasCentPrecision(credit) ||
          (isCash == receipt
              ? (debit <= 0 || credit != 0)
              : (credit <= 0 || debit != 0))) {
        throw StateError('اتجاه أو دقة بند القيد غير صالح');
      }
      final cents = InternalTax.toMinorUnits(debit + credit);
      if (isCash) {
        if (cents != InternalTax.toMinorUnits(total)) {
          throw StateError('مبلغ النقدية لا يطابق السند');
        }
      } else {
        if (line['account_id'] == cash) {
          throw StateError('حساب مقابل مكرر مع النقدية');
        }
        await _requireLeafAccountTx(tx, line['account_id'] as int);
        sum += cents;
      }
    }
    if (sum != InternalTax.toMinorUnits(total)) {
      throw StateError('القيد الأصلي غير متوازن');
    }
    final description = 'عكس $kind رقم $source — $reason';
    final journal = await tx.insert('journal_entries', {
      'entry_date': date,
      'is_posted': 1,
      'description': description,
    });
    for (final line in lines) {
      final debit = (line['credit'] as num).toDouble();
      final credit = (line['debit'] as num).toDouble();
      await tx.insert('journal_lines', {
        'journal_entry_id': journal,
        'account_id': line['account_id'],
        'cost_center_id': line['cost_center_id'],
        'debit': debit,
        'credit': credit,
        'description': 'عكس: ${line['description'] ?? ''}',
      });
      await _updateBalanceTx(tx, line['account_id'] as int, debit, credit);
    }
    return tx.insert('vouchers', {
      'voucher_type': 'عكس $kind',
      'voucher_date': date,
      'journal_entry_id': journal,
      'party_name': old['party_name'],
      'description': description,
      'amount': total,
    });
  }
}
