import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:rev_app/core/error/result.dart';
import 'package:rev_app/core/money/money.dart';
import 'package:rev_app/features/auth/domain/app_user.dart';
import 'package:rev_app/features/auth/presentation/auth_providers.dart';
import 'package:rev_app/features/companies/domain/fund.dart';
import 'package:rev_app/features/replenishment/domain/replenishment.dart';
import 'package:rev_app/features/replenishment/presentation/replenishment_providers.dart';
import 'package:rev_app/features/requests/domain/fund_request.dart';
import 'package:rev_app/features/requests/domain/request_repository.dart';
import 'package:rev_app/features/requests/domain/request_status.dart';
import 'package:rev_app/features/requests/presentation/conflict_worklist_providers.dart';
import 'package:rev_app/features/requests/presentation/post_release_review_body.dart';
import 'package:rev_app/features/requests/presentation/request_detail_screen.dart';
import 'package:rev_app/features/requests/presentation/request_providers.dart';
import 'package:rev_app/features/sync/presentation/sync_providers.dart';

class _MockRepo extends Mock implements RequestRepository {}

const _approver = AppUser(
  uid: 'm1',
  companyId: 'c1',
  role: UserRole.ceo,
  displayName: 'Cleo',
  email: 'cleo@acme.test',
);

FundRequest _released({
  RequestStatus status = RequestStatus.released,
  int replenishedCentavos = 0,
  int returnedCentavos = 0,
  String? releaseState,
}) =>
    FundRequest(
      id: 'r1',
      companyId: 'c1',
      fundId: 'f1',
      createdByUid: 'u1',
      beneficiaryName: 'Ben',
      amount: Money.fromCentavos(50000),
      purpose: 'Supplies',
      // Empty image URLs so there is no perpetual CachedNetworkImage spinner —
      // keeps pumpAndSettle from timing out; the action row is what we exercise.
      proofImageUrl: '',
      status: status,
      replenishedCentavos: replenishedCentavos,
      returnedCentavos: returnedCentavos,
      releaseState: releaseState,
      disputedReason: status == RequestStatus.disputed ? 'wrong photo' : null,
    );

void main() {
  setUpAll(() => registerFallbackValue(_released()));

  Future<void> pumpDetail(WidgetTester tester, _MockRepo repo,
      {FundRequest? request}) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          requestRepositoryProvider.overrideWithValue(repo),
          currentUserProvider.overrideWith((ref) => Stream.value(_approver)),
          // Drives pendingPartialByRequestProvider to empty (no breakdown card).
          pendingReplenishmentsProvider
              .overrideWith((ref) => Stream.value(const <Replenishment>[])),
          // The detail screen pre-warms the fund stream while a decision is
          // possible (to resolve the display-only fundName for the incharge's
          // notification). Override it so this widget test never touches real
          // Firestore via fundRepositoryProvider.
          fundByIdProvider.overrideWith((ref, fundId) => Stream.value(
                Fund(
                  id: fundId,
                  companyId: 'c1',
                  name: 'Petty Cash',
                  originalBudget: Money.fromCentavos(10000000),
                  availableBalance: Money.fromCentavos(100000),
                  lowBalanceThresholdPct: 3,
                  status: FundStatus.active,
                ),
              )),
        ],
        child: MaterialApp(home: RequestDetailScreen(request: request ?? _released())),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
      'Dispute passes the REAL collected reason (not a hard-coded string)',
      (tester) async {
    final repo = _MockRepo();
    when(() => repo.dispute(
          request: any(named: 'request'),
          actorUid: any(named: 'actorUid'),
          reason: any(named: 'reason'),
          actorName: any(named: 'actorName'),
          fundName: any(named: 'fundName'),
        )).thenAnswer((_) async => const Ok(null));

    await pumpDetail(tester, repo);

    // Open the dispute reason sheet.
    await tester.tap(find.widgetWithText(OutlinedButton, 'Dispute'));
    await tester.pumpAndSettle();
    expect(find.byType(DisputeReasonSheet), findsOneWidget);

    // No call before a reason is entered + submitted.
    verifyNever(() => repo.dispute(
        request: any(named: 'request'),
        actorUid: any(named: 'actorUid'),
        reason: any(named: 'reason')));

    // Enter a real reason; submit enables only when non-empty.
    const reason = 'Amount does not match the receipt';
    await tester.enterText(find.byType(TextField), reason);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Submit dispute'));
    await tester.pumpAndSettle();

    final captured = verify(() => repo.dispute(
          request: any(named: 'request'),
          actorUid: 'm1',
          reason: captureAny(named: 'reason'),
          actorName: any(named: 'actorName'),
          fundName: any(named: 'fundName'),
        )).captured;
    expect(captured.single, reason);
    expect(captured.single, isNot('Disputed by approver'));
  });

  for (final (name, replenished, expected) in [
    ('the full amount', 0, 50000),
    ('only the unreplenished remainder', 20000, 30000),
  ]) {
    testWidgets('the dispute sheet promises to return $name', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: DisputeReasonSheet(
              request: _released(replenishedCentavos: replenished)),
        ),
      ));
      expect(
        find.text('${Money.fromCentavos(expected).format()} will be returned '
            'to the fund. This request will be closed.'),
        findsOneWidget,
      );
      expect(find.textContaining('NOT reverse'), findsNothing);
    });
  }

  testWidgets('an unsynced release cannot be acknowledged or disputed yet',
      (tester) async {
    await pumpDetail(tester, _MockRepo(),
        request: _released(releaseState: 'localPending'));
    expect(find.text('Release pending sync'), findsOneWidget);
    expect(find.text('Acknowledge'), findsNothing);
    expect(find.text('Dispute'), findsNothing);
  });

  testWidgets('a returned dispute is labelled and shows what went back',
      (tester) async {
    await pumpDetail(tester, _MockRepo(),
        request: _released(
            status: RequestStatus.disputed, returnedCentavos: 50000));
    expect(find.text('Disputed – returned'), findsWidgets);
    expect(find.text('Returned to fund'), findsOneWidget);
    expect(find.text('wrong photo'), findsOneWidget);
  });

  testWidgets('an older dispute that returned nothing keeps its plain label',
      (tester) async {
    await pumpDetail(tester, _MockRepo(),
        request: _released(status: RequestStatus.disputed));
    expect(find.text('Disputed'), findsWidgets);
    expect(find.text('Disputed – returned'), findsNothing);
    expect(find.text('Returned to fund'), findsNothing);
  });

  group('review list', () {
    Future<void> pumpList(
        WidgetTester tester, _MockRepo repo, FundRequest request) async {
      tester.view.physicalSize = const Size(1200, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          requestRepositoryProvider.overrideWithValue(repo),
          currentUserProvider.overrideWith((ref) => Stream.value(_approver)),
          postReleaseReviewProvider
              .overrideWith((ref) => Stream.value([request])),
        ],
        child: const MaterialApp(
            home: Scaffold(body: PostReleaseReviewBody())),
      ));
      await tester.pumpAndSettle();
    }

    testWidgets('explains why an unsynced release cannot be reviewed yet',
        (tester) async {
      await pumpList(
          tester, _MockRepo(), _released(releaseState: 'localPending'));
      expect(
          find.text('Waiting for this release to sync. '
              'You can review it once it has.'),
          findsOneWidget);
      expect(find.text('Acknowledge'), findsNothing);
      expect(find.text('Dispute'), findsNothing);
    });

    testWidgets('confirms how much was returned', (tester) async {
      final repo = _MockRepo();
      when(() => repo.dispute(
            request: any(named: 'request'),
            actorUid: any(named: 'actorUid'),
            reason: any(named: 'reason'),
            actorName: any(named: 'actorName'),
            fundName: any(named: 'fundName'),
          )).thenAnswer((_) async => const Ok(null));
      await pumpList(tester, repo, _released(replenishedCentavos: 20000));
      await tester.tap(find.text('Dispute'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'wrong photo');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Submit dispute'));
      // Not pumpAndSettle: the card spins until the live stream drops the row,
      // which this fixed stream never does.
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(
        find.text('Disputed. ${Money.fromCentavos(30000).format()} '
            'returned to the fund.'),
        findsOneWidget,
      );
    });
  });

  testWidgets('Acknowledge is behind a confirmation dialog', (tester) async {
    final repo = _MockRepo();
    when(() => repo.acknowledgePostRelease(
          request: any(named: 'request'),
          actorUid: any(named: 'actorUid'),
          actorName: any(named: 'actorName'),
          fundName: any(named: 'fundName'),
        )).thenAnswer((_) async => const Ok(null));

    await pumpDetail(tester, repo);

    await tester.tap(find.widgetWithText(FilledButton, 'Acknowledge'));
    await tester.pumpAndSettle();
    // Confirm dialog up; nothing called yet.
    verifyNever(() => repo.acknowledgePostRelease(
          request: any(named: 'request'),
          actorUid: any(named: 'actorUid'),
          actorName: any(named: 'actorName'),
          fundName: any(named: 'fundName'),
        ));

    // Confirm via the dialog's Acknowledge button (the second one in the tree).
    await tester.tap(find.widgetWithText(FilledButton, 'Acknowledge').last);
    await tester.pumpAndSettle();

    verify(() => repo.acknowledgePostRelease(
          request: any(named: 'request'),
          actorUid: 'm1',
          actorName: any(named: 'actorName'),
          fundName: any(named: 'fundName'),
        )).called(1);
  });
}
