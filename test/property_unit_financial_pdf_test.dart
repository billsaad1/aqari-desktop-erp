import 'dart:convert';

import 'package:app/features/reports_inquiry/property_unit_financial_screen.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'renders a multipage Arabic property schedule including vacant units',
    () async {
      final bytes = await PropertyUnitFinancialPdf.build(
        rows: List.generate(
          120,
          (i) => {
            'unit_number': 'A-$i',
            'unit_status': i == 0 ? 'شاغرة' : 'مؤجرة',
            if (i != 0) ...{
              'tenant_name': 'اسم مستأجر عربي طويل لاختبار التقرير',
              'contract_id': i,
              'rent_minor': 1250050,
              'payment_status': 'متأخر',
              'overdue_minor': 1250050,
              'balance_minor': 1250050,
            },
          },
        ),
        cutoff: '2026-05-01',
        propertyName: 'عقار الاختبار',
        company: {'default_currency': 'SAR'},
      );
      final pdf = latin1.decode(bytes);
      expect(pdf, startsWith('%PDF-'));
      expect(RegExp(r'/Type\s*/Page\b').allMatches(pdf).length, greaterThan(1));
    },
  );
}
