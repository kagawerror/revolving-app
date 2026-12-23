import 'package:flutter_test/flutter_test.dart';
import 'package:rev_app/core/money/money.dart';
import 'package:rev_app/features/companies/domain/fund.dart';
import 'package:rev_app/features/requests/domain/dispute_math.dart';
import 'package:rev_app/features/requests/domain/fund_request.dart';
import 'package:rev_app/features/requests/domain/request_breakdown.dart';
import 'package:rev_app/features/requests/domain/request_status.dart';

Fund _fund({int balance = 500000, FundStatus status = FundStatus.active}) =>
    Fund(
      id: 'f1',
      companyId: 'c1',
      name: 'PC',
      originalBudget: Money.fromCentavos(10000000), // threshold 3% = 300000
      availableBalance: Money.fromCentavos(balance),
      lowBalanceThresholdPct: 3,
      status: status,
    );

FundRequest _request({
  int replenished = 0,
  int? returned,
  String status = 'released',
}) =>
    FundRequest.fromMap('r1', {
      'companyId': 'c1',
      'fundId': 'f1',
      'amountCentavos': 100000,
      'status': status,
      'replenishedCentavos': replenished,
      if (returned != null) 'returnedCentavos': returned,
    });

void main() {
  group('computeDisputeReturn', () {
    test('returns the full amount when nothing was replenished', () {
      final o = computeDisputeReturn(_fund(), _request());
      expect(o.returned.centavos, 100000);
      expect(o.newBalance.centavos, 600000);
      expect(o.newStatus, FundStatus.active);
    });

    test('returns only the unreplenished remainder', () {
      final o = computeDisputeReturn(_fund(), _request(replenished: 40000));
      expect(o.returned.centavos, 60000);
      expect(o.newBalance.centavos, 560000);
    });

    test('low becomes active above the threshold, stays low at it', () {
      expect(
        computeDisputeReturn(
                _fund(balance: 250000, status: FundStatus.low), _request())
            .newStatus,
        FundStatus.active,
      );
      expect(
        computeDisputeReturn(
                _fund(balance: 200000, status: FundStatus.low), _request())
            .newStatus,
        FundStatus.low,
      );
    });

    test('keeps a fund that is mid-replenishment in replenishing', () {
      expect(
        computeDisputeReturn(
                _fund(status: FundStatus.replenishing), _request())
            .newStatus,
        FundStatus.replenishing,
      );
    });

    test('throws when nothing remains to return', () {
      expect(
        () => computeDisputeReturn(_fund(), _request(replenished: 100000)),
        throwsStateError,
      );
      expect(
        () => computeDisputeReturn(_fund(), _request(returned: 100000)),
        throwsStateError,
      );
    });
  });

  group('FundRequest.returnedCentavos', () {
    test('defaults to 0 on existing documents', () {
      final r = _request(status: 'disputed');
      expect(r.returnedCentavos, 0);
      expect(r.isReturned, isFalse);
      expect(r.remaining.centavos, 100000);
      expect(r.isActiveInFund, isTrue);
    });

    test('a returned request owes nothing and leaves the active list', () {
      final r =
          _request(status: 'disputed', replenished: 40000, returned: 60000);
      expect(r.isReturned, isTrue);
      expect(r.returned.centavos, 60000);
      expect(r.remaining.centavos, 0);
      expect(r.isActiveInFund, isFalse);
    });

    test('copyWith carries it and equality sees it', () {
      final r = _request();
      final returned =
          r.copyWith(status: RequestStatus.disputed, returnedCentavos: 100000);
      expect(returned.returnedCentavos, 100000);
      expect(returned.copyWith().returnedCentavos, 100000);
      expect(r.copyWith(returnedCentavos: 1), isNot(r));
    });
  });

  test('the breakdown shows the return and leaves nothing remaining', () {
    final b = computeRequestBreakdown(
      _request(status: 'disputed', replenished: 40000, returned: 60000),
      pendingPartial: Money.zero,
    );
    expect(b.returned.centavos, 60000);
    expect(b.hasReturned, isTrue);
    expect(b.projectedRemaining.centavos, 0);
  });
}
