import 'package:flutter_test/flutter_test.dart';
import 'package:app/models/tenant_collection_report_model.dart';

TenantCollectionReportRow row(
  int id,
  int amount,
  String? method, {
  bool refund = false,
  bool reversal = false,
}) => TenantCollectionReportRow(
  voucherId: id,
  voucherDate: '2026-12-01',
  tenantId: 1,
  tenantName: 'Tenant',
  isRefund: refund,
  isVerifiedRefund: refund,
  amountMinor: amount,
  allocationStatus: '',
  sourceReceiptVoucherIds: '',
  linkedAllocationMinor: 0,
  paymentMethod: method,
  isCorrectionReversal: reversal,
  isVerifiedCorrectionReversal: reversal,
);

void main() {
  test(
    'gross receipts partition by stored method without guessing legacy values',
    () {
      final report = TenantCollectionReport(
        startDate: '2026-12-01',
        endDate: '2026-12-31',
        currency: 'YER',
        rows: [
          row(1, 10000, 'cash'),
          row(2, 20000, 'bank_transfer'),
          row(3, 3000, 'check'),
          row(4, 4000, null),
          row(5, -1000, 'cash', refund: true),
          row(6, -2000, 'bank_transfer', reversal: true),
        ],
      );
      expect(report.grossCashMinor, 10000);
      expect(report.grossBankTransferMinor, 20000);
      expect(report.grossCheckMinor, 3000);
      expect(report.grossUnknownMethodMinor, 4000);
      expect(report.grossReceiptsMinor, 37000);
      expect(report.netCollectedMinor, 34000);
    },
  );
}
