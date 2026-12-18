part of 'database_helper.dart';

Future<void> _installTreasury(DatabaseExecutor db) async {
  await db.execute('''CREATE TABLE IF NOT EXISTS treasury_events(
    id INTEGER PRIMARY KEY, kind TEXT NOT NULL CHECK(kind IN ('transfer','bank','count')),
    account_id INTEGER NOT NULL REFERENCES accounts(id),
    event_date TEXT NOT NULL, reference TEXT NOT NULL,
    amount_minor INTEGER NOT NULL, book_minor INTEGER,
    journal_id INTEGER UNIQUE REFERENCES journal_entries(id),
    matched_line_id INTEGER UNIQUE REFERENCES journal_lines(id),
    created_by INTEGER NOT NULL REFERENCES users(id), approved_by INTEGER REFERENCES users(id),
    UNIQUE(kind,account_id,reference),
    CHECK(kind='count' OR amount_minor<>0),
    CHECK((kind='transfer')=(journal_id IS NOT NULL)),
    CHECK((kind='count')=(book_minor IS NOT NULL)),
    CHECK(kind='bank' OR matched_line_id IS NULL),
    CHECK(approved_by IS NULL OR approved_by<>created_by)
  )''');
  await db.execute(
    'CREATE INDEX IF NOT EXISTS treasury_date ON treasury_events(event_date,account_id)',
  );
}

typedef TreasuryRow = Map<String, Object?>;

class TreasuryStatement {
  final int opening;
  final List<TreasuryRow> lines, events;
  TreasuryStatement(this.opening, this.lines, this.events);
  int get incoming => lines.fold(0, (s, r) => s + (r['incoming'] as int));
  int get outgoing => lines.fold(0, (s, r) => s + (r['outgoing'] as int));
  int get closing => opening + incoming - outgoing;
}

extension Treasury on DatabaseHelper {
  Future<T> _treasuryTx<T>(
    AppPermissionAction permission,
    Future<T> Function(Transaction, int) operation,
  ) async {
    return _sessionTx('accounting', permission, operation);
  }

  Future<T> _sessionTx<T>(
    String module,
    AppPermissionAction permission,
    Future<T> Function(Transaction, int) operation,
  ) async {
    PermissionRuntime.require(module, AppPermissionAction.view);
    PermissionRuntime.require(module, permission);
    final revision = PermissionRuntime.authorizationRevision.value;
    final db = await database;
    return db.transaction((tx) async {
      final actor = await _verifiedAuditUserId(tx);
      if (actor == null ||
          (await tx.query(
            'users',
            columns: ['id'],
            where: 'id=? AND is_active=1',
            whereArgs: [actor],
          )).isEmpty) {
        throw StateError('يلزم مستخدم نشط');
      }
      final result = await operation(tx, actor);
      if (revision != PermissionRuntime.authorizationRevision.value) {
        throw StateError('تغيرت جلسة المستخدم');
      }
      return result;
    });
  }

  Future<void> _treasuryDate(Transaction tx, String date) async {
    if (!_isIsoCalendarDate(date)) throw ArgumentError('تاريخ غير صالح');
    if ((await tx.rawQuery(
      "SELECT 1 FROM accounting_periods WHERE status IN ('closed','locked') AND ? BETWEEN start_date AND end_date",
      [date],
    )).isNotEmpty) {
      throw StateError('الفترة مقفلة');
    }
  }

  Future<int> _book(Transaction tx, int account, String date) async =>
      (await tx.rawQuery(
            '''SELECT COALESCE(SUM(CAST(ROUND(l.debit*100) AS INTEGER)-CAST(ROUND(l.credit*100) AS INTEGER)),0) AS total
      FROM journal_lines l JOIN journal_entries j ON j.id=l.journal_entry_id
      WHERE j.is_posted=1 AND l.account_id=? AND substr(j.entry_date,1,10)<=?''',
            [account, date],
          )).single['total']
          as int;

  Future<int> recordTreasuryEvent({
    required String kind,
    required int account,
    required String date,
    required String reference,
    required int amountMinor,
    int? destination,
  }) => _treasuryTx(
    kind == 'transfer' ? AppPermissionAction.post : AppPermissionAction.add,
    (tx, actor) async {
      final ref = reference.trim();
      if (!['transfer', 'bank', 'count'].contains(kind) ||
          ref.isEmpty ||
          ref.length > 120 ||
          amountMinor.abs() > 99999999999999 ||
          (kind == 'transfer' &&
              (destination == null ||
                  destination == account ||
                  amountMinor <= 0)) ||
          (kind == 'bank' && amountMinor == 0) ||
          (kind == 'count' && amountMinor < 0)) {
        throw ArgumentError('راجع المرجع والحساب والمبلغ');
      }
      await _treasuryDate(tx, date);
      await _requireOwnerSettlementCashAccountTx(tx, account);
      if ((await tx.query(
        'treasury_events',
        columns: ['id'],
        where: 'kind=? AND account_id=? AND reference=?',
        whereArgs: [kind, account, ref],
      )).isNotEmpty) {
        throw StateError('سبق تسجيل المرجع لهذا الحساب');
      }
      int? journal;
      if (kind == 'transfer') {
        await _requireOwnerSettlementCashAccountTx(tx, destination!);
        final text = 'تحويل داخلي من حساب $account إلى $destination — $ref';
        journal = await tx.insert('journal_entries', {
          'entry_date': date,
          'description': text,
          'is_posted': 1,
        });
        for (final id in [account, destination]) {
          final debit = id == destination ? amountMinor / 100 : 0.0;
          final credit = id == account ? amountMinor / 100 : 0.0;
          await tx.insert('journal_lines', {
            'journal_entry_id': journal,
            'account_id': id,
            'debit': debit,
            'credit': credit,
            'description': text,
          });
          await _updateBalanceTx(tx, id, debit, credit);
        }
      }
      final book = kind == 'count' ? await _book(tx, account, date) : null;
      final id = await tx.insert('treasury_events', {
        'kind': kind,
        'account_id': account,
        'event_date': date,
        'reference': ref,
        'amount_minor': amountMinor,
        'book_minor': book,
        'journal_id': journal,
        'created_by': actor,
      });
      await _recordAuditTx(
        tx,
        action: 'TREASURY_EVENT_CREATED',
        entityType: 'treasury_event',
        entityId: id,
        amountMinor: amountMinor,
        details: {
          'kind': kind,
          'reference': ref,
          'account': account,
          'destination': destination,
          'journal_entry_id': journal,
          'book_minor': book,
          'date': date,
        },
      );
      return id;
    },
  );

  Future<List<TreasuryRow>> countOffsets(bool surplus) => _treasuryTx(
    AppPermissionAction.post,
    (tx, actor) => tx.rawQuery(
      """SELECT id,code,name FROM accounts a WHERE account_type=? AND parent_id IS NOT NULL
    AND NOT EXISTS(SELECT 1 FROM accounts c WHERE c.parent_id=a.id) ORDER BY code""",
      [surplus ? 'Revenue' : 'Expense'],
    ),
  );

  Future<void> approveTreasuryEvent(
    int event, {
    int? line,
    int? offset,
  }) => _treasuryTx(AppPermissionAction.post, (tx, actor) async {
    final rows = await tx.query(
      'treasury_events',
      where: "id=? AND approved_by IS NULL AND kind IN ('bank','count')",
      whereArgs: [event],
    );
    if (rows.isEmpty || rows.single['created_by'] == actor) {
      throw StateError('يلزم سجل مفتوح واعتماد من مستخدم آخر');
    }
    final r = rows.single;
    final date = r['event_date'] as String;
    final account = r['account_id'] as int;
    await _treasuryDate(tx, date);
    await _requireOwnerSettlementCashAccountTx(tx, account);
    if (r['kind'] == 'bank') {
      final valid = await tx.rawQuery(
        '''SELECT l.id FROM journal_lines l JOIN journal_entries j ON j.id=l.journal_entry_id
          WHERE l.id=? AND l.account_id=? AND j.is_posted=1 AND substr(j.entry_date,1,10)=?
          AND CAST(ROUND(l.debit*100) AS INTEGER)-CAST(ROUND(l.credit*100) AS INTEGER)=?
          AND NOT EXISTS(SELECT 1 FROM treasury_events e WHERE e.matched_line_id=l.id)''',
        [line, account, date, r['amount_minor']],
      );
      if (valid.isEmpty) {
        throw StateError('الحركة غير متطابقة أو تمت مطابقتها سابقاً');
      }
    } else if (line != null ||
        r['book_minor'] != await _book(tx, account, date)) {
      throw StateError('تغير الرصيد الدفتري، أعد الجرد بمرجع جديد');
    }
    int? adjustment;
    if (offset != null) {
      if (r['kind'] != 'count') throw ArgumentError('حساب التسوية للجرد فقط');
      final difference = (r['amount_minor'] as int) - (r['book_minor'] as int);
      if (difference == 0 || difference.abs() > 99999999999999) {
        throw StateError('فرق الجرد غير صالح للتسوية');
      }
      final surplus = difference > 0;
      await _requireLeafAccountTx(tx, offset);
      if ((await tx.rawQuery(
        'SELECT id FROM accounts WHERE id=? AND parent_id IS NOT NULL AND account_type=?',
        [offset, surplus ? 'Revenue' : 'Expense'],
      )).isEmpty) {
        throw StateError('راجع نوع حساب تسوية الجرد');
      }
      final description =
          "تسوية ${surplus ? 'زيادة' : 'عجز'} جرد #$event • ${r['reference']}";
      adjustment = await tx.insert('journal_entries', {
        'entry_date': date,
        'description': description,
        'is_posted': 1,
      });
      for (final id in [account, offset]) {
        final debit = (id == account) == surplus ? difference.abs() / 100 : 0.0;
        final credit = (id == account) != surplus
            ? difference.abs() / 100
            : 0.0;
        await tx.insert('journal_lines', {
          'journal_entry_id': adjustment,
          'account_id': id,
          'debit': debit,
          'credit': credit,
          'description': description,
        });
        await _updateBalanceTx(tx, id, debit, credit);
      }
      if (await _book(tx, account, date) != r['amount_minor']) {
        throw StateError('لم يتطابق الرصيد بعد التسوية');
      }
      await _recordAuditTx(
        tx,
        action: 'CASH_COUNT_SETTLED',
        entityType: 'journal_entry',
        entityId: adjustment,
        amountMinor: difference.abs(),
        details: {
          'event': event,
          'difference_minor': difference,
          'offset': offset,
        },
      );
    }
    await tx.update(
      'treasury_events',
      {'approved_by': actor, 'matched_line_id': line},
      where: 'id=?',
      whereArgs: [event],
    );
    await _recordAuditTx(
      tx,
      action: 'TREASURY_EVENT_APPROVED',
      entityType: 'treasury_event',
      entityId: event,
      details: {
        'adjustment_journal_id': adjustment,
        'line': line,
        'created_by': r['created_by'],
      },
    );
  });

  Future<TreasuryStatement> treasuryStatement(
    String start,
    String end, {
    int? account,
  }) => _treasuryTx(AppPermissionAction.view, (tx, actor) async {
    if (!_isIsoCalendarDate(start) ||
        !_isIsoCalendarDate(end) ||
        start.compareTo(end) > 0) {
      throw ArgumentError('الفترة غير صالحة');
    }
    final ids = await tx.rawQuery(
      """WITH RECURSIVE cash(id) AS (
        SELECT id FROM accounts WHERE code='11' AND account_type='Asset' UNION
        SELECT a.id FROM accounts a JOIN cash c ON a.parent_id=c.id WHERE a.account_type='Asset')
        SELECT id FROM cash WHERE NOT EXISTS (SELECT 1 FROM accounts child WHERE child.parent_id=cash.id)
        AND (? IS NULL OR id=?)""",
      [account, account],
    );
    if (ids.isEmpty) throw ArgumentError('لا يوجد حساب نقدية تفصيلي');
    final list = ids.map((r) => r['id'] as int).join(',');
    final opening =
        (await tx.rawQuery(
              '''SELECT COALESCE(SUM(CAST(ROUND(l.debit*100) AS INTEGER)-CAST(ROUND(l.credit*100) AS INTEGER)),0) total
        FROM journal_lines l JOIN journal_entries j ON j.id=l.journal_entry_id
        WHERE j.is_posted=1 AND l.account_id IN ($list) AND j.entry_date<?''',
              [start],
            )).single['total']
            as int;
    final lines = await tx.rawQuery(
      '''WITH links AS (
        SELECT voucher_id,installment_id FROM collection_allocations
        UNION ALL SELECT r.refund_voucher_id,a.installment_id FROM refund_allocations r
        JOIN collection_allocations a ON a.id=r.collection_allocation_id
        UNION ALL SELECT c.reversal_voucher_id,a.installment_id FROM tenant_receipt_corrections c
        JOIN collection_allocations a ON a.voucher_id=c.source_receipt_voucher_id
      ), locations AS (
        SELECT links.voucher_id,group_concat(DISTINCT p.name || ' / ' || un.unit_number) location
        FROM links JOIN contract_installments i ON i.id=links.installment_id
        JOIN contracts c ON c.id=i.contract_id JOIN units un ON un.id=c.unit_id
        JOIN properties p ON p.id=un.property_id GROUP BY links.voucher_id
      )
      SELECT loc.location,t.name tenant,l.id,l.account_id,j.id journal_id,substr(j.entry_date,1,10) day,a.name account,
        COALESCE(NULLIF(l.description,''),j.description) description,
        CAST(ROUND(l.debit*100) AS INTEGER) incoming,CAST(ROUND(l.credit*100) AS INTEGER) outgoing,
        v.id voucher,v.party_name,v.payment_bank_name,COALESCE(v.payment_reference,tr.reference) reference,
        COALESCE(v.voucher_type,CASE WHEN tr.id IS NOT NULL THEN 'تحويل داخلي' ELSE 'قيد' END) operation,
        m.id matched,COALESCE(u.full_name,(SELECT actor_name FROM audit_logs al
          WHERE ((al.entity_type='voucher' AND al.entity_id=v.id) OR (al.entity_type='journal_entry' AND al.entity_id=j.id))
          AND (al.action LIKE '%POSTED' OR al.action='CASH_COUNT_SETTLED') ORDER BY al.id LIMIT 1)) actor
        FROM journal_lines l JOIN journal_entries j ON j.id=l.journal_entry_id JOIN accounts a ON a.id=l.account_id
        LEFT JOIN vouchers v ON v.id=(SELECT MIN(v2.id) FROM vouchers v2 WHERE v2.journal_entry_id=j.id HAVING COUNT(*)=1)
        LEFT JOIN locations loc ON loc.voucher_id=v.id LEFT JOIN tenants t ON t.id=v.tenant_id
        LEFT JOIN treasury_events tr ON tr.journal_id=j.id LEFT JOIN users u ON u.id=tr.created_by
        LEFT JOIN treasury_events m ON m.matched_line_id=l.id
        WHERE j.is_posted=1 AND l.account_id IN ($list) AND j.entry_date>=? AND substr(j.entry_date,1,10)<=?
        ORDER BY j.entry_date,j.id,l.id''',
      [start, end],
    );
    final events = await tx.rawQuery(
      """SELECT e.*,a.name account FROM treasury_events e JOIN accounts a ON a.id=e.account_id
        WHERE e.kind!='transfer' AND e.account_id IN ($list) AND e.event_date BETWEEN ? AND ? ORDER BY e.event_date,e.id""",
      [start, end],
    );
    return TreasuryStatement(opening, lines, events);
  });
}
