import 'package:app/core/print_utils.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'issue and reprint identify only tenant receipts as tenant payments',
    () {
      for (final prefix in ['', 'سند ']) {
        expect(
          PrintUtils.receiptPayerLine('$prefixقبض مستأجر', ' خالد محمد سالم '),
          'استلمنا من المستأجر: خالد محمد سالم',
        );
        expect(
          PrintUtils.receiptPayerLine('$prefixقبض عام', ' شركة '),
          'استلمنا من: شركة',
        );
        expect(
          PrintUtils.receiptPayerLine('$prefixعكس قبض مستأجر', 'خالد'),
          isNull,
        );
        expect(PrintUtils.receiptPayerLine('$prefixصرف عام', 'خالد'), isNull);
      }
    },
  );
}
