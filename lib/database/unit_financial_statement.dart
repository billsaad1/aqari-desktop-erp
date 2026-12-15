part of 'database_helper.dart';

extension UnitFinancialStatement on DatabaseHelper {
  Future<List<Map<String, Object?>>> unitInstallmentHistory({
    required int propertyId,
    required int contractId,
    required String throughDate,
  }) async {
    PermissionRuntime.require('reports', AppPermissionAction.view);
    if (!_isIsoCalendarDate(throughDate)) throw ArgumentError('تاريخ غير صالح');
    final revision = PermissionRuntime.authorizationRevision.value;
    final db = await database;
    final rows = await db.rawQuery(
      '''
      WITH selected AS (
        SELECT i.id,i.due_date,i.amount,i.status,c.tenant_id,c.id contract_id
        FROM contract_installments i JOIN contracts c ON c.id=i.contract_id
        JOIN units u ON u.id=c.unit_id WHERE u.property_id=? AND c.id=?
      ), allocations AS (
        SELECT a.id,a.installment_id,a.voucher_id,a.amount_minor
        FROM collection_allocations a JOIN selected s ON s.id=a.installment_id
        JOIN vouchers v ON v.id=a.voucher_id AND v.tenant_id=s.tenant_id
        WHERE v.voucher_type='قبض مستأجر'
      ), movements AS (
        SELECT installment_id,voucher_id,amount_minor FROM allocations
        UNION ALL
        SELECT a.installment_id,r.refund_voucher_id,-r.amount_minor
        FROM allocations a JOIN refund_allocations r ON r.collection_allocation_id=a.id
        UNION ALL
        SELECT a.installment_id,c.reversal_voucher_id,-x.amount_minor
        FROM allocations a JOIN tenant_receipt_correction_allocations x ON x.collection_allocation_id=a.id
        JOIN tenant_receipt_corrections c ON c.id=x.correction_id AND c.source_receipt_voucher_id=a.voucher_id
      ), posted AS (
        SELECT m.*,v.voucher_type,j.id journal_id,j.entry_date FROM movements m
        JOIN vouchers v ON v.id=m.voucher_id JOIN journal_entries j ON j.id=v.journal_entry_id
        WHERE j.is_posted=1 AND substr(j.entry_date,1,10)<=?
      )
      SELECT s.id installment_id,s.amount,s.due_date,s.status,ti.id invoice_id,
        ti.total_amount invoice_total,ti.journal_entry_id invoice_journal,
        p.voucher_id,p.voucher_type,p.journal_id,p.amount_minor,p.entry_date
      FROM selected s LEFT JOIN posted p ON p.installment_id=s.id
      LEFT JOIN tax_invoices ti ON ti.installment_id=s.id AND ti.contract_id=s.contract_id
        AND EXISTS(SELECT 1 FROM journal_entries j WHERE j.id=ti.journal_entry_id AND j.is_posted=1 AND substr(j.entry_date,1,10)<=?)
      ORDER BY s.due_date,s.id,p.entry_date,p.voucher_id
    ''',
      [propertyId, contractId, throughDate, throughDate],
    );
    if (revision != PermissionRuntime.authorizationRevision.value) {
      throw StateError('تغيرت الصلاحيات');
    }
    return rows;
  }

  /// Current contract-level scheduled obligations and documented allocations.
  /// Historical contracts remain separate; unidentified legacy payments are
  /// not assigned to a payment channel.
  Future<List<Map<String, dynamic>>> getPropertyUnitFinancialRows(
    int propertyId, {
    String? throughDate,
    String? fromDate,
  }) async {
    PermissionRuntime.require('reports', AppPermissionAction.view);
    if (propertyId <= 0) throw ArgumentError('العقار غير صالح');
    final cutoff =
        throughDate ?? DateTime.now().toIso8601String().substring(0, 10);
    if (!_isIsoCalendarDate(cutoff)) throw ArgumentError('تاريخ غير صالح');
    if (fromDate != null &&
        (!_isIsoCalendarDate(fromDate) || fromDate.compareTo(cutoff) > 0)) {
      throw ArgumentError('بداية الفترة غير صالحة');
    }
    final revision = PermissionRuntime.authorizationRevision.value;
    final db = await database;
    return db.transaction((tx) async {
      final end = await _unitSnapshot(tx, propertyId, cutoff);
      final before = <int, Map<String, dynamic>>{};
      if (fromDate != null) {
        final start = DateTime.parse('${fromDate}T00:00:00Z');
        final previous = start
            .subtract(const Duration(days: 1))
            .toIso8601String()
            .substring(0, 10);
        for (final row in await _unitSnapshot(tx, propertyId, previous)) {
          final id = row['contract_id'];
          if (id is int) before[id] = row;
        }
      }
      if (revision != PermissionRuntime.authorizationRevision.value) {
        throw StateError('تغيرت الصلاحيات');
      }
      return end.map((row) {
        final prior = before[row['contract_id']];
        int old(String key) => (prior?[key] as int?) ?? 0;
        int delta(String key) => (row[key] as int) - old(key);
        final opening = old('due_minor') - old('paid_minor');
        final periodDue = delta('due_minor');
        final periodPaid = delta('paid_minor');
        final closing = (row['due_minor'] as int) - (row['paid_minor'] as int);
        if (opening + periodDue - periodPaid != closing) {
          throw StateError('تعذرت مطابقة حركة العقد');
        }
        return <String, dynamic>{
          ...row,
          'opening_minor': opening,
          'period_due_minor': periodDue,
          'period_paid_minor': periodPaid,
          'due_balance_minor': closing,
          for (final key in [
            'cash_minor',
            'bank_minor',
            'check_minor',
            'unknown_minor',
            'refunded_minor',
            'credit_minor',
          ])
            'period_$key': delta(key),
        };
      }).toList();
    });
  }

  Future<List<Map<String, dynamic>>> _unitSnapshot(
    DatabaseExecutor db,
    int propertyId,
    String cutoff,
  ) async {
    final rows = await db.rawQuery(
      """
      WITH posted AS (
        SELECT id FROM journal_entries WHERE is_posted = 1 AND substr(entry_date, 1, 10) <= ?
      ), selected_contracts AS (
        SELECT c.* FROM contracts c JOIN units u ON u.id = c.unit_id
        WHERE u.property_id = ?
      ), installments AS (
        SELECT i.* FROM contract_installments i
        JOIN selected_contracts c ON c.id = i.contract_id
        WHERE COALESCE(i.status, '') != 'Cancelled'
      ), credits AS (
        SELECT n.invoice_id, SUM(n.total_amount_minor) AS amount_minor
        FROM credit_notes n JOIN posted j ON j.id = n.journal_entry_id
        JOIN tax_invoices ti ON ti.id = n.invoice_id
        JOIN installments i ON i.id = ti.installment_id
        LEFT JOIN posted reversal ON reversal.id = n.reversal_journal_entry_id
        WHERE n.status IN ('posted', 'reversed') AND reversal.id IS NULL
        GROUP BY n.invoice_id
      ), scheduled AS (
        SELECT i.contract_id, i.id, substr(i.due_date, 1, 10) AS due_date, COALESCE(cr.amount_minor, 0) AS credit_minor,
          CASE WHEN j.id IS NOT NULL THEN
            CAST(ROUND(ti.total_amount * 100) AS INTEGER) - COALESCE(cr.amount_minor, 0)
            ELSE CAST(ROUND(i.amount * 100) AS INTEGER) END AS obligation_minor
        FROM installments i
        LEFT JOIN tax_invoices ti ON ti.installment_id = i.id AND ti.contract_id = i.contract_id
        LEFT JOIN posted j ON j.id = ti.journal_entry_id
        LEFT JOIN credits cr ON cr.invoice_id = ti.id AND j.id IS NOT NULL
      ), refunds AS (
        SELECT r.collection_allocation_id, SUM(r.amount_minor) AS amount_minor
        FROM refund_allocations r
        JOIN collection_allocations ca ON ca.id = r.collection_allocation_id
        JOIN installments si ON si.id = ca.installment_id
        JOIN vouchers v ON v.id = r.refund_voucher_id
        JOIN posted j ON j.id = v.journal_entry_id
        WHERE v.voucher_type = 'رد مستأجر'
        GROUP BY r.collection_allocation_id
      ), reversals AS (
        SELECT a.collection_allocation_id, SUM(a.amount_minor) AS amount_minor,
          MIN(COALESCE(integrity.journals_match, 0)) AS valid
        FROM tenant_receipt_correction_allocations a
        JOIN tenant_receipt_corrections c ON c.id = a.correction_id
        LEFT JOIN tenant_receipt_correction_journal_integrity integrity
          ON integrity.correction_id = c.id
        JOIN collection_allocations ca ON ca.id = a.collection_allocation_id AND ca.voucher_id = c.source_receipt_voucher_id
        JOIN installments si ON si.id = ca.installment_id
        JOIN vouchers v ON v.id = c.reversal_voucher_id AND v.voucher_type = 'عكس قبض مستأجر'
        JOIN posted j ON j.id = v.journal_entry_id
        GROUP BY a.collection_allocation_id
      ), net_allocations AS (
        SELECT i.contract_id, i.id, v.payment_method, COALESCE(x.valid, 1) AS valid, COALESCE(r.amount_minor, 0) AS refunded_minor,
          a.amount_minor - COALESCE(r.amount_minor, 0) -
          COALESCE(x.amount_minor, 0) AS net_minor
        FROM collection_allocations a
        JOIN installments i ON i.id = a.installment_id
        JOIN selected_contracts c ON c.id = i.contract_id
        JOIN vouchers v ON v.id = a.voucher_id AND v.tenant_id = c.tenant_id
        JOIN posted j ON j.id = v.journal_entry_id
        LEFT JOIN refunds r ON r.collection_allocation_id = a.id
        LEFT JOIN reversals x ON x.collection_allocation_id = a.id
        WHERE v.voucher_type = 'قبض مستأجر'
      ), by_installment AS (
        SELECT id, SUM(net_minor) AS paid_minor FROM net_allocations GROUP BY id
      ), outstanding AS (
        SELECT s.*, s.obligation_minor - COALESCE(n.paid_minor, 0) AS remaining
        FROM scheduled s LEFT JOIN by_installment n ON n.id = s.id
      ), obligations AS (
        SELECT contract_id, SUM(obligation_minor) AS obligation_minor,
          SUM(credit_minor) AS credit_minor,
          SUM(CASE WHEN due_date <= ? THEN obligation_minor ELSE 0 END) AS due_minor,
          SUM(CASE WHEN due_date < ? THEN MAX(remaining, 0) ELSE 0 END) AS overdue_minor,
          SUM(CASE WHEN due_date = ? THEN MAX(remaining, 0) ELSE 0 END) AS today_minor,
          SUM(CASE WHEN due_date > ? THEN MAX(remaining, 0) ELSE 0 END) AS future_minor,
          SUM(MAX(-remaining, 0)) AS excess_minor
        FROM outstanding GROUP BY contract_id
      ), paid AS (
        SELECT contract_id, MIN(valid) AS valid, SUM(net_minor) AS paid_minor, SUM(refunded_minor) AS refunded_minor,
          SUM(CASE WHEN payment_method = 'cash' THEN net_minor ELSE 0 END) AS cash_minor,
          SUM(CASE WHEN payment_method = 'bank_transfer' THEN net_minor ELSE 0 END) AS bank_minor,
          SUM(CASE WHEN payment_method = 'check' THEN net_minor ELSE 0 END) AS check_minor
        FROM net_allocations GROUP BY contract_id
      )
      SELECT COALESCE(p.valid, 1) AS valid, u.id AS unit_id, u.unit_number, u.status AS unit_status,
        c.id AS contract_id, c.status AS contract_status, t.id AS tenant_id,
        t.name AS tenant_name, t.mobile,
        CASE WHEN c.id IS NULL THEN NULL
             WHEN o.contract_id IS NULL THEN 'بلا أقساط'
             WHEN o.overdue_minor > 0 THEN 'متأخر'
             WHEN o.today_minor > 0 THEN 'مستحق'
             WHEN o.future_minor > 0 THEN 'غير مستحق حالياً'
             WHEN o.excess_minor > 0 THEN 'رصيد دائن'
             ELSE 'مسدد' END AS payment_status,
        CAST(ROUND(c.rent_amount * 100) AS INTEGER) AS rent_minor,
        COALESCE(o.credit_minor, 0) AS credit_minor,
        COALESCE(o.due_minor, 0) AS due_minor,
        COALESCE(o.overdue_minor, 0) AS overdue_minor,
        COALESCE(o.today_minor, 0) AS today_minor,
        COALESCE(o.future_minor, 0) AS future_minor,
        COALESCE(o.excess_minor, 0) AS excess_minor,
        COALESCE(p.refunded_minor, 0) AS refunded_minor,
        COALESCE(o.obligation_minor, 0) AS obligation_minor,
        COALESCE(p.paid_minor, 0) AS paid_minor,
        COALESCE(p.cash_minor, 0) AS cash_minor,
        COALESCE(p.bank_minor, 0) AS bank_minor,
        COALESCE(p.check_minor, 0) AS check_minor,
        COALESCE(p.paid_minor, 0) - COALESCE(p.cash_minor, 0) -
          COALESCE(p.bank_minor, 0) - COALESCE(p.check_minor, 0) AS unknown_minor,
        COALESCE(o.obligation_minor, 0) - COALESCE(p.paid_minor, 0) AS balance_minor
      FROM units u
      LEFT JOIN selected_contracts c ON c.unit_id = u.id
      LEFT JOIN tenants t ON t.id = c.tenant_id
      LEFT JOIN obligations o ON o.contract_id = c.id
      LEFT JOIN paid p ON p.contract_id = c.id
      WHERE u.property_id = ?
      ORDER BY u.unit_number COLLATE NOCASE, u.id, c.start_date, c.id
    """,
      [cutoff, propertyId, cutoff, cutoff, cutoff, cutoff, propertyId],
    );
    PermissionRuntime.require('reports', AppPermissionAction.view);
    if (rows.any((row) => row['valid'] != 1)) {
      throw StateError(
        'تعذر اعتماد أرصدة العقار لوجود عكس قبض لا يطابق القيود. راجع تقرير التحصيل.',
      );
    }
    return rows;
  }
}
