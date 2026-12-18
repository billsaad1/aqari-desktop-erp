part of 'database_helper.dart';

enum DocumentTarget {
  tenant('مستأجر', 'tenants', 'leasing'),
  owner('مالك', 'owners', 'properties'),
  property('عقار', 'properties', 'properties'),
  unit('وحدة', 'units', 'properties'),
  contract('عقد', 'contracts', 'leasing'),
  voucher('سند قبض أو صرف', 'vouchers', 'voucher_history'),
  invoice('فاتورة', 'tax_invoices', 'tenant_financial'),
  maintenance('صيانة', 'maintenance_jobs', 'properties'),
  sale('بيع', 'property_sale_executions', 'property_sales'),
  settlement('تسوية مالك', 'owner_settlements', 'accounting');

  const DocumentTarget(this.label, this.table, this.module);
  final String label, table, module;
  String get column => 'link_$name';
}

Future<void> _installOperations(DatabaseExecutor db) async {
  await db.execute("""CREATE TABLE IF NOT EXISTS maintenance_jobs(
    id INTEGER PRIMARY KEY,property_id INTEGER NOT NULL REFERENCES properties(id),
    unit_id INTEGER REFERENCES units(id),tenant_id INTEGER REFERENCES tenants(id),
    problem TEXT NOT NULL, priority TEXT NOT NULL, contractor TEXT NOT NULL,
    responsible TEXT NOT NULL, parts TEXT NOT NULL, estimated_minor INTEGER NOT NULL CHECK(estimated_minor>=0),
    actual_minor INTEGER CHECK(actual_minor>=0),expense_voucher_id INTEGER UNIQUE REFERENCES vouchers(id),
    created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,created_by INTEGER NOT NULL REFERENCES users(id),
    approved_by INTEGER REFERENCES users(id),closed_by INTEGER REFERENCES users(id),closed_at TEXT,
    status TEXT NOT NULL DEFAULT 'open' CHECK(status IN ('open','approved','closed')),
    CHECK(approved_by IS NULL OR approved_by<>created_by),
    CHECK(status!='closed' OR (closed_by IS NOT NULL AND approved_by IS NOT NULL AND actual_minor IS NOT NULL))
  )""");
  await db.execute(
    'CREATE INDEX IF NOT EXISTS maintenance_status ON maintenance_jobs(status,property_id)',
  );
  final links = DocumentTarget.values
      .map(
        (t) =>
            '${t.column} INTEGER REFERENCES ${t.table}(id) ON DELETE RESTRICT',
      )
      .join(',');
  final count = DocumentTarget.values
      .map((t) => '(${t.column} IS NOT NULL)')
      .join('+');
  await db.execute("""CREATE TABLE IF NOT EXISTS archived_documents(
    id INTEGER PRIMARY KEY, $links,
    title TEXT NOT NULL, category TEXT NOT NULL, format TEXT NOT NULL CHECK(format IN ('pdf','png','jpg')),
    content BLOB NOT NULL CHECK(length(content) BETWEEN 1 AND 8388608),
    digest TEXT NOT NULL, created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    created_by INTEGER NOT NULL REFERENCES users(id),CHECK(($count)=1)
  )""");
  for (final target in DocumentTarget.values) {
    await db.execute(
      'CREATE UNIQUE INDEX IF NOT EXISTS doc_${target.name} ON archived_documents(${target.column},digest) WHERE ${target.column} IS NOT NULL',
    );
  }
  for (final action in ['UPDATE', 'DELETE']) {
    await db.execute(
      "CREATE TRIGGER IF NOT EXISTS document_no_$action BEFORE $action ON archived_documents BEGIN SELECT RAISE(ABORT,'immutable_document'); END",
    );
  }
}

extension PropertyOperations on DatabaseHelper {
  Future<int> openMaintenance({
    required int property,
    int? unit,
    int? tenant,
    required String problem,
    required String priority,
    required String responsible,
    required String contractor,
    required String parts,
    required int estimateMinor,
  }) => _sessionTx('properties', AppPermissionAction.add, (tx, actor) async {
    if (problem.trim().isEmpty ||
        problem.length > 500 ||
        estimateMinor < 0 ||
        !['عادية', 'مرتفعة', 'عاجلة'].contains(priority) ||
        !['المالك', 'المستأجر', 'المكتب'].contains(responsible) ||
        contractor.trim().isEmpty ||
        contractor.length > 150 ||
        parts.length > 500) {
      throw ArgumentError('بيانات البلاغ غير صالحة');
    }
    if (unit != null &&
        (await tx.rawQuery('SELECT 1 FROM units WHERE id=? AND property_id=?', [
          unit,
          property,
        ])).isEmpty) {
      throw StateError('الوحدة لا تخص العقار');
    }
    if (tenant != null) {
      PermissionRuntime.require('leasing', AppPermissionAction.view);
      if (unit == null ||
          (await tx.rawQuery(
            "SELECT 1 FROM contracts WHERE tenant_id=? AND unit_id=? AND status='Active'",
            [tenant, unit],
          )).isEmpty) {
        throw StateError('المستأجر لا يملك عقدًا نشطًا للوحدة');
      }
    }
    final id = await tx.insert('maintenance_jobs', {
      'property_id': property,
      'unit_id': unit,
      'tenant_id': tenant,
      'problem': problem.trim(),
      'priority': priority,
      'contractor': contractor.trim(),
      'parts': parts.trim(),
      'responsible': responsible,
      'estimated_minor': estimateMinor,
      'created_by': actor,
    });
    await _recordAuditTx(
      tx,
      action: 'MAINTENANCE_OPENED',
      entityType: 'maintenance',
      entityId: id,
      amountMinor: estimateMinor,
      details: {'property': property, 'unit': unit, 'responsible': responsible},
    );
    return id;
  });

  Future<void> advanceMaintenance(
    int id, {
    int? actualMinor,
    int? expenseVoucher,
  }) => _sessionTx('properties', AppPermissionAction.edit, (tx, actor) async {
    final job = (await tx.query(
      'maintenance_jobs',
      where: 'id=?',
      whereArgs: [id],
    )).single;
    final approving = job['status'] == 'open';
    if (approving) {
      if (job['created_by'] == actor ||
          actualMinor != null ||
          expenseVoucher != null) {
        throw StateError('يلزم اعتماد البلاغ من مستخدم آخر قبل الإغلاق');
      }
    } else {
      if (job['status'] != 'approved' ||
          actualMinor == null ||
          actualMinor < 0) {
        throw StateError('لا يمكن إغلاق البلاغ بهذه البيانات');
      }
      if (actualMinor > 0 &&
          job['responsible'] == 'المكتب' &&
          expenseVoucher == null) {
        throw StateError('يلزم سند صرف مصروف المكتب');
      }
      if (expenseVoucher != null) {
        PermissionRuntime.require('accounting', AppPermissionAction.post);
        final rows = await tx.rawQuery(
          """SELECT v.id FROM vouchers v
            JOIN journal_entries j ON j.id=v.journal_entry_id
            JOIN journal_lines l ON l.journal_entry_id=j.id JOIN accounts a ON a.id=l.account_id
            JOIN properties p ON p.id=?
            WHERE v.id=? AND v.voucher_type='صرف عام' AND j.is_posted=1
              AND CAST(ROUND(v.amount*100) AS INTEGER)=?
              AND NOT EXISTS(SELECT 1 FROM general_corrections g WHERE g.source=v.id)
              AND NOT EXISTS(SELECT 1 FROM owner_settlements os WHERE os.voucher_id=v.id)
              AND a.account_type='Expense' AND l.debit>0 AND l.cost_center_id=p.cost_center_id
              AND p.cost_center_id IS NOT NULL
              AND NOT EXISTS(SELECT 1 FROM properties p2 WHERE p2.cost_center_id=p.cost_center_id AND p2.id<>p.id)
            GROUP BY v.id HAVING SUM(CAST(ROUND(l.debit*100) AS INTEGER))=?""",
          [job['property_id'], expenseVoucher, actualMinor, actualMinor],
        );
        if (rows.isEmpty) {
          throw StateError(
            'تحقق من سند صرف المصروف ومبلغه ومركز التكلفة المنفرد للعقار',
          );
        }
      }
    }
    await tx.update(
      'maintenance_jobs',
      approving
          ? {'status': 'approved', 'approved_by': actor}
          : {
              'status': 'closed',
              'actual_minor': actualMinor,
              'expense_voucher_id': expenseVoucher,
              'closed_by': actor,
              'closed_at': DateTime.now().toUtc().toIso8601String(),
            },
      where: 'id=?',
      whereArgs: [id],
    );
    await _recordAuditTx(
      tx,
      action: approving ? 'MAINTENANCE_APPROVED' : 'MAINTENANCE_CLOSED',
      entityType: 'maintenance',
      entityId: id,
      amountMinor: actualMinor,
      details: {'expense_voucher': expenseVoucher, 'old_status': job['status']},
    );
  });

  Future<List<Map<String, Object?>>> maintenanceJobs() => _sessionTx(
    'properties',
    AppPermissionAction.view,
    (tx, actor) => tx.rawQuery(
      '''SELECT m.*,p.name property,u.unit_number FROM maintenance_jobs m
    JOIN properties p ON p.id=m.property_id LEFT JOIN units u ON u.id=m.unit_id ORDER BY m.id DESC''',
    ),
  );

  Future<int> archiveDocument(
    DocumentTarget target,
    int id, {
    required String title,
    required String category,
    required Uint8List bytes,
  }) async {
    PermissionRuntime.require(target.module, AppPermissionAction.add);
    PermissionRuntime.require(target.module, AppPermissionAction.view);
    if (id <= 0 ||
        title.trim().isEmpty ||
        title.length > 140 ||
        category.trim().isEmpty ||
        category.length > 60 ||
        RegExp(r'[/\\\x00-\x1f]').hasMatch(title) ||
        bytes.length < 12 ||
        bytes.length > 8388608) {
      throw ArgumentError('تحقق من الاسم والتصنيف وحجم الملف حتى 8 ميجابايت');
    }
    final data = Uint8List.fromList(bytes);
    final String format;
    if (ascii.decode(data.take(5).toList(), allowInvalid: true) == '%PDF-') {
      final tail = latin1.decode(data.sublist(math.max(0, data.length - 1024)));
      if (!tail.contains('%%EOF')) throw ArgumentError('ملف PDF غير مكتمل');
      format = 'pdf';
    } else {
      final decoder = img.findDecoderForData(data);
      if (decoder is! img.PngDecoder && decoder is! img.JpegDecoder) {
        throw ArgumentError('الملفات المقبولة PDF أو PNG أو JPEG');
      }
      final info = decoder!.startDecode(data);
      if (info == null ||
          info.width * info.height > 16000000 ||
          info.numFrames != 1 ||
          decoder.decodeFrame(0) == null) {
        throw ArgumentError('الصورة تالفة أو كبيرة أو متحركة');
      }
      format = decoder is img.PngDecoder ? 'png' : 'jpg';
    }
    final digest = sha256.convert(data).toString();
    return _sessionTx(target.module, AppPermissionAction.add, (
      tx,
      actor,
    ) async {
      if ((await tx.query(
        target.table,
        columns: ['id'],
        where: 'id=?',
        whereArgs: [id],
      )).isEmpty) {
        throw StateError('السجل المرتبط غير موجود');
      }
      final doc = await tx.insert('archived_documents', {
        target.column: id,
        'title': title.trim(),
        'category': category.trim(),
        'format': format,
        'content': data,
        'digest': digest,
        'created_by': actor,
      });
      await _recordAuditTx(
        tx,
        action: 'DOCUMENT_ARCHIVED',
        entityType: 'document',
        entityId: doc,
        details: {'target': target.name, 'record': id, 'sha256': digest},
      );
      return doc;
    });
  }

  Future<List<Map<String, Object?>>> searchDocuments(
    DocumentTarget target,
    String term, {
    int? beforeId,
  }) {
    final needle = term.trim().toLowerCase();
    if (needle.isEmpty) throw ArgumentError('حدد عبارة البحث أو رقم السجل');
    return _sessionTx(
      target.module,
      AppPermissionAction.view,
      (tx, actor) => tx.rawQuery(
        '''SELECT d.id,d.${target.column} record_id,d.title,d.format,d.category,d.created_at,u.full_name,length(d.content) size
      FROM archived_documents d JOIN users u ON u.id=d.created_by
      WHERE d.${target.column} IS NOT NULL AND (? IS NULL OR d.id<?)
      AND instr(lower(d.title||' '||d.category||' '||u.full_name||' '||d.created_at||' '||d.format),?)>0
      ORDER BY d.id DESC LIMIT 101''',
        [beforeId, beforeId, needle],
      ),
    );
  }

  Future<List<Map<String, Object?>>> documents(
    DocumentTarget target,
    int id,
  ) => _sessionTx(
    target.module,
    AppPermissionAction.view,
    (tx, actor) => tx.rawQuery(
      '''SELECT d.id,d.${target.column} record_id,d.title,d.format,d.category,d.created_at,u.full_name,length(d.content) size
    FROM archived_documents d JOIN users u ON u.id=d.created_by WHERE d.${target.column}=? ORDER BY d.id DESC''',
      [id],
    ),
  );

  Future<Uint8List> documentContent(
    DocumentTarget target,
    int id,
    int document,
  ) => _sessionTx(target.module, AppPermissionAction.view, (tx, actor) async {
    final row = (await tx.query(
      'archived_documents',
      columns: ['content', 'digest'],
      where: 'id=? AND ${target.column}=?',
      whereArgs: [document, id],
    )).single;
    final bytes = row['content'] as Uint8List;
    if (sha256.convert(bytes).toString() != row['digest']) {
      throw StateError('فشل التحقق من سلامة المرفق');
    }
    return bytes;
  });
}

Future<void> _verifyDocumentDigests(DatabaseExecutor db) async {
  // Read one payload at a time so a large archive need not fit into memory.
  final entries = await db.rawQuery(
    'SELECT id,digest,length(content) size FROM archived_documents',
  );
  for (final entry in entries) {
    final size = entry['size'] as int;
    if (size < 1 || size > 8388608) {
      throw StateError('حجم مرفق غير صالح في النسخة');
    }
    final row = (await db.query(
      'archived_documents',
      columns: ['content'],
      where: 'id=?',
      whereArgs: [entry['id']],
    )).single;
    if (sha256.convert(row['content'] as Uint8List).toString() !=
        entry['digest']) {
      throw StateError("محتوى المرفق ${entry['id']} لا يطابق بصمته");
    }
  }
}
