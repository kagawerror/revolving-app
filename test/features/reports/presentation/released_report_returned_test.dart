import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rev_app/core/money/money.dart';
import 'package:rev_app/features/reports/presentation/released_report_body.dart';
import 'package:rev_app/features/reports/presentation/report_providers.dart';

void main() {
  testWidgets('marks only the release whose dispute returned the cash',
      (tester) async {
    ReleasedRequestRow row(String who, {required bool isReturned}) =>
        ReleasedRequestRow(
          requestId: who,
          beneficiaryName: who,
          purpose: 'Fuel',
          amount: Money.fromCentavos(10000),
          effectiveDate: DateTime(2026, 6, 13),
          datePending: false,
          isReturned: isReturned,
          fundName: 'PC',
        );
    await tester.pumpWidget(ProviderScope(
      overrides: [
        releasedReportProvider.overrideWith((ref) async => ReportSummary(
              rows: [
                row('Ann', isReturned: true),
                row('Bob', isReturned: false),
              ],
              grandTotal: Money.fromCentavos(20000),
              period: ReportPeriod(
                granularity: PeriodGranularity.month,
                anchor: DateTime(2026, 6, 1),
              ),
            )),
      ],
      child: const MaterialApp(home: Scaffold(body: ReleasedReportBody())),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Ann'), findsOneWidget);
    expect(find.text('Bob'), findsOneWidget);
    expect(find.text('Disputed – returned'), findsOneWidget);
  });
}
