import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rev_app/core/error/failure.dart';
import 'package:rev_app/core/error/result.dart';
import 'package:rev_app/core/money/money.dart';
import 'package:rev_app/features/auth/domain/app_user.dart';
import 'package:rev_app/features/auth/presentation/auth_providers.dart';
import 'package:rev_app/features/replenishment/domain/replenishment.dart';
import 'package:rev_app/features/replenishment/presentation/replenishment_providers.dart';
import 'package:rev_app/features/requests/domain/fund_request.dart';
import 'package:rev_app/features/requests/domain/removed_file.dart';
import 'package:rev_app/features/requests/domain/request_breakdown.dart';
import 'package:rev_app/features/requests/domain/request_file_remover.dart';
import 'package:rev_app/features/requests/domain/request_status.dart';
import 'package:rev_app/features/requests/presentation/conflict_worklist_providers.dart';
import 'package:rev_app/features/requests/presentation/post_release_review_body.dart';
import 'package:rev_app/features/requests/presentation/request_detail_screen.dart';
import 'package:rev_app/features/requests/presentation/request_file_providers.dart';
import 'package:rev_app/features/requests/presentation/widgets/request_detail_sheet.dart';
import 'package:rev_app/features/requests/presentation/widgets/request_file_controls.dart';

class _FakeRemover implements RequestFileRemover {
  final calls = <(String, RequestFile, String)>[];
  final results = <Future<Result<void>>>[];

  @override
  Future<Result<void>> remove({
    required String requestId,
    required RequestFile file,
    required String reason,
  }) {
    calls.add((requestId, file, reason));
    return results.isEmpty ? Future.value(const Ok(null)) : results.removeAt(0);
  }
}

RemovedFile _trail({bool pending = false}) => RemovedFile(
      isPending: pending,
      reason: 'Wrong attachment',
      removedByName: 'Ana Admin',
      removedAt: DateTime(2026, 12, 23, 11, 40),
    );

FundRequest _request({
  RequestStatus status = RequestStatus.released,
  String proofImageUrl = 'https://example.test/a.jpg',
  String? releaseState,
  Map<RequestFile, RemovedFile> removedFiles = const {},
}) =>
    FundRequest(
      id: 'r1',
      companyId: 'c1',
      fundId: 'f1',
      createdByUid: 'u1',
      beneficiaryName: 'Ben',
      amount: Money.fromCentavos(50000),
      purpose: 'Supplies',
      proofImageUrl: proofImageUrl,
      status: status,
      releaseState: releaseState,
      removedFiles: removedFiles,
    );

void main() {
  late _FakeRemover remover;
  late List<String> evicted;
  setUp(() {
    remover = _FakeRemover();
    evicted = [];
  });

  Future<void> pump(WidgetTester tester, Widget child,
      {UserRole role = UserRole.admin,
      bool enabled = true,
      List<FundRequest> toReview = const []}) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        fileRemovalEnabledProvider.overrideWithValue(enabled),
        requestFileRemoverProvider.overrideWithValue(remover),
        evictImageProvider.overrideWithValue((url) async => evicted.add(url)),
        currentUserProvider.overrideWith((ref) => Stream.value(AppUser(
              uid: 'x1',
              companyId: 'c1',
              role: role,
              displayName: 'X',
              email: 'x@acme.test',
            ))),
        pendingReplenishmentsProvider
            .overrideWith((ref) => Stream.value(const <Replenishment>[])),
        postReleaseReviewProvider.overrideWith((ref) => Stream.value(toReview)),
      ],
      child: MaterialApp(home: child),
    ));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  Widget controls(FundRequest r) => Scaffold(
      body: RequestFileControls(request: r, file: RequestFile.requestPhoto));

  /// Opens the controls on a pushed page, so closing that page is observable.
  Future<void> openPage(WidgetTester tester, FundRequest r) async {
    await pump(
        tester,
        Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => controls(r))),
              child: const Text('open'),
            ),
          ),
        ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  FilledButton deleteButton(WidgetTester tester) =>
      tester.widget(find.byType(FilledButton));

  group('the remove button', () {
    for (final status in RequestStatus.values) {
      testWidgets('is offered to an admin when ${status.name}',
          (tester) async {
        await pump(tester, controls(_request(status: status)));
        expect(find.text('Remove file'), findsOneWidget);
      });
    }

    for (final role in UserRole.values.where((r) => !r.isAdmin)) {
      testWidgets('is hidden from ${role.name}', (tester) async {
        await pump(tester, controls(_request()), role: role);
        expect(find.text('Remove file'), findsNothing);
      });
    }

    testWidgets('is hidden without a relay, a file, or a finished sync',
        (tester) async {
      await pump(tester, controls(_request()), enabled: false);
      expect(find.text('Remove file'), findsNothing);
      await pump(tester, controls(_request(proofImageUrl: '')));
      expect(find.text('Remove file'), findsNothing);
      await pump(tester, controls(_request(releaseState: 'localPending')));
      expect(find.text('Remove file'), findsNothing);
    });
  });

  testWidgets('requires a reason, deletes, clears the cache and closes',
      (tester) async {
    await openPage(tester, _request());
    await tester.tap(find.text('Remove file'));
    await tester.pumpAndSettle();
    expect(find.textContaining('cannot be undone'), findsOneWidget);
    expect(deleteButton(tester).onPressed, isNull);

    await tester.enterText(find.byType(TextField), 'Wrong photo');
    await tester.pump();
    await tester.tap(find.text('Delete permanently'));
    await tester.pumpAndSettle();

    expect(remover.calls, [('r1', RequestFile.requestPhoto, 'Wrong photo')]);
    expect(evicted, ['https://example.test/a.jpg']);
    expect(find.text('Request photo permanently deleted.'), findsOneWidget);
    expect(find.text('open'), findsOneWidget);
  });

  testWidgets('cancelling deletes nothing', (tester) async {
    await openPage(tester, _request());
    await tester.tap(find.text('Remove file'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(remover.calls, isEmpty);
    expect(find.text('Remove file'), findsOneWidget);
  });

  testWidgets('a failure stays in the sheet and can be retried',
      (tester) async {
    remover.results
        .add(Future.value(const Err(UnexpectedFailure('Try again to finish'))));
    await openPage(tester, _request());
    await tester.tap(find.text('Remove file'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Wrong photo');
    await tester.pump();
    await tester.tap(find.text('Delete permanently'));
    await tester.pumpAndSettle();
    expect(find.text('Try again to finish'), findsOneWidget);
    expect(evicted, isEmpty);

    await tester.tap(find.text('Delete permanently'));
    await tester.pumpAndSettle();
    expect(remover.calls, hasLength(2));
    expect(find.text('open'), findsOneWidget);
  });

  testWidgets('cannot be closed or sent twice while deleting', (tester) async {
    final gate = Completer<Result<void>>();
    remover.results.add(gate.future);
    await openPage(tester, _request());
    await tester.tap(find.text('Remove file'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Wrong photo');
    await tester.pump();
    await tester.tap(find.text('Delete permanently'));
    await tester.pump();
    expect(deleteButton(tester).onPressed, isNull);
    await tester.tapAt(const Offset(5, 5)); // the area behind the sheet
    await tester.pumpAndSettle();
    expect(find.text('Deleting…'), findsOneWidget);
    gate.complete(const Ok(null));
    await tester.pumpAndSettle();
    expect(remover.calls, hasLength(1));
  });

  testWidgets('everyone sees who removed the file, when and why',
      (tester) async {
    await pump(
        tester,
        controls(_request(
            proofImageUrl: '',
            removedFiles: {RequestFile.requestPhoto: _trail()})),
        role: UserRole.incharge);
    expect(find.text('File removed by Ana Admin · Dec 23, 2026 11:40 AM'),
        findsOneWidget);
    expect(find.text('Reason: Wrong attachment'), findsOneWidget);
    expect(find.byType(TextButton), findsNothing);
  });

  testWidgets('an admin can retry an unfinished removal, keeping its reason',
      (tester) async {
    final r = _request(
        removedFiles: {RequestFile.requestPhoto: _trail(pending: true)});
    await openPage(tester, r);
    expect(find.textContaining('Removal not finished'), findsOneWidget);
    await tester.tap(find.text('Retry removal'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).readOnly, isTrue);
    await tester.tap(find.text('Delete permanently'));
    await tester.pumpAndSettle();
    expect(remover.calls.single.$3, 'Wrong attachment');
  });

  group('where it appears', () {
    final allRemoved = _request(
      proofImageUrl: '',
      removedFiles: {for (final f in RequestFile.values) f: _trail()},
    );

    testWidgets('the detail screen shows all three notes', (tester) async {
      await pump(tester, RequestDetailScreen(request: allRemoved),
          role: UserRole.employee);
      expect(find.textContaining('File removed by'), findsNWidgets(3));
      expect(find.text('No proof photo'), findsNothing);
    });

    testWidgets('the detail sheet shows all three notes', (tester) async {
      await pump(
          tester,
          Builder(
            builder: (context) => TextButton(
              onPressed: () => showRequestDetailSheet(context,
                  request: allRemoved,
                  breakdown: computeRequestBreakdown(allRemoved,
                      pendingPartial: Money.zero)),
              child: const Text('open'),
            ),
          ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.textContaining('File removed by'), findsNWidgets(3));
    });

    testWidgets('the review list says removed, not pending sync',
        (tester) async {
      await pump(tester, const Scaffold(body: PostReleaseReviewBody()),
          toReview: [allRemoved]);
      expect(find.text('File removed'), findsNWidgets(2));
      expect(find.text('Pending sync'), findsNothing);
    });
  });
}
