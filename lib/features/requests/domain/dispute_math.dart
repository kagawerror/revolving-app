import '../../../core/money/money.dart';
import '../../companies/domain/fund.dart';
import '../../replenishment/domain/replenishment_auto_approve.dart';
import 'fund_request.dart';

/// Pure outcome of disputing a release: the cash that goes back to the fund and
/// the fund state after it does. Mirrors `computeRelease`; the dispute
/// transaction re-reads both docs and calls [computeDisputeReturn] before
/// writing.
class DisputeReturnOutcome {
  /// Credited to the fund and recorded as the request's `returnedCentavos`.
  final Money returned;
  final Money newBalance;
  final FundStatus newStatus;

  const DisputeReturnOutcome({
    required this.returned,
    required this.newBalance,
    required this.newStatus,
  });
}

/// Returns [request]'s unreplenished remainder to [fund]. The part already
/// replenished is back in the fund, so crediting the full amount would pay it
/// twice.
///
/// A fund that is mid-replenishment stays `replenishing`: a dispute must not
/// unlock a fund another flow has locked. Throws [StateError] when nothing
/// remains to return.
DisputeReturnOutcome computeDisputeReturn(Fund fund, FundRequest request) {
  final returned = request.remaining;
  if (returned.centavos <= 0) {
    throw StateError('This request has no remaining amount to return.');
  }
  final credited = computeAutoApprove(fund, returned);
  return DisputeReturnOutcome(
    returned: returned,
    newBalance: credited.newBalance,
    newStatus: fund.status == FundStatus.replenishing
        ? FundStatus.replenishing
        : credited.newStatus,
  );
}
