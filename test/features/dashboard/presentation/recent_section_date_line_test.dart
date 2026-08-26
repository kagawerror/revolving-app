import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:rev_app/core/money/money.dart';
import 'package:rev_app/core/theme/app_accents.dart';
import 'package:rev_app/core/theme/theme_controller.dart';
import 'package:rev_app/features/dashboard/domain/dashboard_summary.dart';
import 'package:rev_app/features/dashboard/presentation/activity_history_providers.dart';
import 'package:rev_app/features/dashboard/presentation/dashboard_body.dart';
import 'package:rev_app/features/dashboard/presentation/dashboard_providers.dart';
import 'package:rev_app/features/requests/domain/fund_request.dart';
import 'package:rev_app/features/requests/domain/request_status.dart';

/// Regression cover for a behavior change to already-shipped UI: `AppListTile`
/// used to clip every subtitle to ONE line, so the `'purpose\ndate'` subtitle
/// that `recentDateLine` builds had its date silently thrown away and the
/// Recent-activity list never actually showed a date. `_RecentTile` now passes
/// `subtitleMaxLines: 2`, and `AppListTile` renders each `\n`-separated segment
/// as its own single-line `Text` — so a long purpose that wraps on its own
/// can no longer crowd the date line out of its shared budget either.
/// (`AppListTile`'s own default stays 1 — every other call site is
/// single-line and unaffected.)
const _emptySummary = DashboardSummary(
  totals: FundTotals(
    totalBudget: Money.zero,
    totalAvailable: Money.zero,
    fundCount: 0,
    lowFundCount: 0,
    replenishingFundCount: 0,
    totalAdjustmentsCentavos: 0,
  ),
  pendingRequestCount: 0,
  pendingReplenishmentCount: 0,
);

FundRequest _released({String purpose = 'Fuel reimbursement'}) => FundRequest(
      id: 'r1',
      companyId: 'c1',
      fundId: 'f1',
      createdByUid: 'u1',
      beneficiaryName: 'Maria Santos',
      amount: Money.fromCentavos(250000),
      purpose: purpose,
      proofImageUrl: 'https://example.test/proof.jpg',
      status: RequestStatus.released,
      createdAt: DateTime(2026, 6, 13, 10, 0),
      releasedAt: DateTime(2026, 6, 14, 9, 0),
    );

Widget _dashboardWithRequest(FundRequest request) => ProviderScope(
      overrides: [
        themeControllerProvider.overrideWithValue(
          ThemeState(
            mode: ThemeMode.light,
            seed: AppAccents.byId(AppAccents.defaultId).seed,
          ),
        ),
        dashboardSummaryProvider
            .overrideWithValue(const AsyncValue.data(_emptySummary)),
        dashboardFundsProvider.overrideWithValue(const AsyncValue.data([])),
        recentRequestsProvider.overrideWith((ref) => Stream.value([request])),
        dashboardPendingPartialByRequestProvider.overrideWithValue(const {}),
        companyNamesProvider.overrideWithValue(const {}),
        // Keep the Activity-history section inert; these tests are about the
        // pre-existing Recent-activity list.
        activityHistoryControllerProvider
            .overrideWith(ActivityHistoryController.new),
      ],
      child: const MaterialApp(home: Scaffold(body: DashboardBody())),
    );

void main() {
  testWidgets(
      'the Recent-activity tile renders its created/released date line instead '
      'of clipping it away', (tester) async {
    await tester.pumpWidget(_dashboardWithRequest(_released()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    await tester.dragUntilVisible(
      find.text('Maria Santos'),
      find.byType(Scrollable).first,
      const Offset(0, -260),
    );
    await tester.pump();

    // Notes and date now render as two independent single-line Text widgets
    // (Name / Notes / Created_date), each with its own line budget.
    final notes = find.text('Fuel reimbursement');
    final dateLine =
        find.text('Created 13 Jun 2026 · Released 14 Jun 2026');
    expect(notes, findsOneWidget);
    expect(dateLine, findsOneWidget);

    final notesWidget = tester.widget<Text>(notes);
    final dateWidget = tester.widget<Text>(dateLine);
    expect(notesWidget.maxLines, 1);
    expect(dateWidget.maxLines, 1);

    // Nothing was ellipsized away: each line fit inside its own budget.
    expect(tester.renderObject<RenderParagraph>(notes).didExceedMaxLines,
        isFalse);
    expect(tester.renderObject<RenderParagraph>(dateLine).didExceedMaxLines,
        isFalse);
  });

  testWidgets(
      'a long purpose that wraps onto two visual lines still leaves the '
      'created date visible below it', (tester) async {
    const longPurpose =
        'Reimbursement for fuel and toll expenses incurred during the '
        'multi-city supplier site visits conducted last week';
    await tester.pumpWidget(
      _dashboardWithRequest(_released(purpose: longPurpose)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    await tester.dragUntilVisible(
      find.text('Maria Santos'),
      find.byType(Scrollable).first,
      const Offset(0, -260),
    );
    await tester.pump();

    final dateLine =
        find.text('Created 13 Jun 2026 · Released 14 Jun 2026');
    expect(dateLine, findsOneWidget,
        reason: 'the wrapping purpose text must not crowd the date line '
            'out of the tile');
  });

  testWidgets(
      "a purpose with the user's own embedded newlines (the Purpose field is "
      'a 3-line TextFormField) still leaves the created date visible',
      (tester) async {
    // AppListTile's subtitle protocol treats every '\n' as a new line and
    // keeps only the first `subtitleMaxLines` of them. Without collapsing the
    // purpose's own newlines first, this 2-line purpose plus the date line
    // would split into 3 segments and the date (3rd) would be dropped.
    const multilinePurpose = 'Fuel and toll\nfor supplier site visit';
    await tester.pumpWidget(
      _dashboardWithRequest(_released(purpose: multilinePurpose)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    await tester.dragUntilVisible(
      find.text('Maria Santos'),
      find.byType(Scrollable).first,
      const Offset(0, -260),
    );
    await tester.pump();

    final dateLine =
        find.text('Created 13 Jun 2026 · Released 14 Jun 2026');
    expect(dateLine, findsOneWidget,
        reason: "the purpose's own embedded newline must not crowd the date "
            'line out of the tile');
    expect(find.textContaining('\n'), findsNothing,
        reason: 'the purpose newline must be collapsed to a single line');
  });
}
