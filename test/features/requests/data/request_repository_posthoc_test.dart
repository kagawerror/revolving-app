import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rev_app/core/error/failure.dart';
import 'package:rev_app/features/requests/data/firestore_request_repository.dart';
import 'package:rev_app/features/requests/domain/fund_request.dart';
import 'package:rev_app/features/requests/domain/request_status.dart';

/// Data-layer tests for the post-release / conflict-resolution repo methods
/// (G2). All run against FakeFirebaseFirestore. Money paths assert the fund
/// balance moves (or doesn't) exactly as the lifecycle requires.
void main() {
  late FakeFirebaseFirestore fake;
  late FirestoreRequestRepository repo;

  Future<void> seedFund({int balance = 500000, String status = 'active'}) =>
      fake.collection('funds').doc('f1').set(<String, dynamic>{
        'companyId': 'c1',
        'name': 'PC',
        'originalBudgetCentavos': 10000000, // ₱100,000
        'availableBalanceCentavos': balance,
        'lowBalanceThresholdPct': 3,
        'status': status,
      });

  Future<FundRequest> seedRequest(
    String status, {
    int amountCentavos = 200000,
    String releaseProofUrl = 'https://img/release.jpg',
    String releaseSignatureUrl = 'https://img/sig.png',
    String? clientReleaseId,
  }) async {
    final map = <String, dynamic>{
      'companyId': 'c1',
      'fundId': 'f1',
      'createdByUid': 'u1',
      'beneficiaryName': 'Ben',
      'amountCentavos': amountCentavos,
      'purpose': 'x',
      'proofImageUrl': 'https://img/x.jpg',
      'status': status,
      'releaseProofUrl': releaseProofUrl,
      'releaseSignatureUrl': releaseSignatureUrl,
      'clientReleaseId': clientReleaseId,
    };
    await fake.collection('requests').doc('r1').set(map);
    return FundRequest.fromMap('r1', map);
  }

  Future<int> fundBalance() async =>
      (await fake.collection('funds').doc('f1').get())
          .data()!['availableBalanceCentavos'] as int;

  Future<List<Map<String, dynamic>>> history() async => (await fake
          .collection('requests')
          .doc('r1')
          .collection('history')
          .get())
      .docs
      .map((d) => d.data())
      .toList();

  setUp(() {
    fake = FakeFirebaseFirestore();
    repo = FirestoreRequestRepository(fake);
  });

  group('acknowledgePostRelease', () {
    test('moves released → acknowledged, writes history, changes NO balance',
        () async {
      await seedFund();
      final req = await seedRequest('released');

      final result =
          await repo.acknowledgePostRelease(request: req, actorUid: 'approver1');

      expect(result.isOk, isTrue);
      final after =
          (await fake.collection('requests').doc('r1').get()).data()!;
      expect(after['status'], 'acknowledged');
      expect(after['approverUid'], 'approver1');
      expect(after['approverDecisionAt'], isNotNull);
      // Balance untouched — acknowledge moves no money.
      expect(await fundBalance(), 500000);

      final ackEvents =
          (await history()).where((m) => m['to'] == 'acknowledged').toList();
      expect(ackEvents, hasLength(1));
      expect(ackEvents.first['from'], 'released');
      expect(ackEvents.first['actorUid'], 'approver1');
    });
  });

  test('acknowledge is blocked until the release has synced, so the sync can '
      'still debit the fund', () async {
    await seedFund();
    final req = await seedRequest('released',
        releaseProofUrl: '', releaseSignatureUrl: '', clientReleaseId: 'k1');
    final doc = fake.collection('requests').doc('r1');
    await doc.update({'releaseState': 'localPending'});

    final early =
        await repo.acknowledgePostRelease(request: req, actorUid: 'a');

    expect((early.failureOrNull as ValidationFailure).message,
        'This release has not synced yet. Try again once it has.');
    expect((await doc.get()).data()!['status'], 'released');
    expect(await history(), isEmpty);
    expect((await fake.collection('notifications').get()).docs, isEmpty);

    // The sync completes and debits; acknowledging then works.
    await repo.confirmPendingRelease(
      request: req,
      clientReleaseId: 'k1',
      releaseProofUrl: 'https://img/p.jpg',
      releaseSignatureUrl: 'https://img/s.png',
      actorUid: 'u1',
    );
    expect(await fundBalance(), 300000);
    final late = await repo.acknowledgePostRelease(request: req, actorUid: 'a');
    expect(late.isOk, isTrue);
    expect(await fundBalance(), 300000);
  });

  group('dispute', () {
    Future<Map<String, dynamic>> request() async =>
        (await fake.collection('requests').doc('r1').get()).data()!;
    Future<Map<String, dynamic>> fund() async =>
        (await fake.collection('funds').doc('f1').get()).data()!;
    Future<void> expectNothingWritten(String status) async {
      final r = await request();
      expect(r['status'], status);
      expect(r['returnedCentavos'], isNull);
      expect(await history(), isEmpty);
      expect((await fake.collection('notifications').get()).docs, isEmpty);
    }

    test('returns a released request to the fund and records it', () async {
      await seedFund();
      final req = await seedRequest('released');

      final result = await repo.dispute(
        request: req,
        actorUid: 'approver1',
        reason: 'wrong attachment',
      );

      expect(result.isOk, isTrue);
      final after = await request();
      expect(after['status'], 'disputed');
      expect(after['disputedReason'], 'wrong attachment');
      expect(after['disputedByUid'], 'approver1');
      expect(after['disputedAt'], isNotNull);
      expect(after['returnedCentavos'], 200000);
      expect(after['amountCentavos'], 200000);

      final f = await fund();
      expect(f['availableBalanceCentavos'], 700000);
      expect(f['status'], 'active');
      expect(f['originalBudgetCentavos'], 10000000);
      expect(f['adjustmentsCentavos'], isNull);

      final events = await history();
      expect(events, hasLength(1));
      expect(events.first['from'], 'released');
      expect(events.first['to'], 'disputed');
      expect(events.first['note'], 'wrong attachment');
      expect(events.first['returnedCentavos'], 200000);
    });

    test('returns an acknowledged request to the fund', () async {
      await seedFund();
      final req = await seedRequest('acknowledged');

      final result = await repo.dispute(
          request: req, actorUid: 'approver1', reason: 'late objection');

      expect(result.isOk, isTrue);
      expect((await request())['status'], 'disputed');
      expect(await fundBalance(), 700000);
      expect((await history()).first['from'], 'acknowledged');
    });

    test('a low fund becomes active when the return lifts it', () async {
      await seedFund(balance: 200000, status: 'low');
      final req = await seedRequest('released');

      await repo.dispute(request: req, actorUid: 'a', reason: 'wrong');

      expect((await fund())['status'], 'active');
    });

    test('a stale screen returns only the true remainder', () async {
      await seedFund();
      final stale = await seedRequest('released');
      await fake
          .collection('requests')
          .doc('r1')
          .update({'replenishedCentavos': 80000});

      final result =
          await repo.dispute(request: stale, actorUid: 'a', reason: 'wrong');

      expect(result.isOk, isTrue);
      expect((await request())['returnedCentavos'], 120000);
      expect(await fundBalance(), 620000);
    });

    test('a second dispute fails and credits nothing', () async {
      await seedFund();
      final req = await seedRequest('released');
      await repo.dispute(request: req, actorUid: 'a', reason: 'wrong');

      // Same stale `released` object, as from a second approver's open screen.
      final second =
          await repo.dispute(request: req, actorUid: 'b', reason: 'again');

      expect(second.failureOrNull, isA<ValidationFailure>());
      expect(await fundBalance(), 700000);
      expect((await request())['disputedByUid'], 'a');
      expect(await history(), hasLength(1));
    });

    test('blocks a release that has not synced: the fund was never debited',
        () async {
      await seedFund();
      final req = await seedRequest('released');
      await fake
          .collection('requests')
          .doc('r1')
          .update({'releaseState': 'localPending'});

      final result =
          await repo.dispute(request: req, actorUid: 'a', reason: 'wrong');

      expect((result.failureOrNull as ValidationFailure).message,
          'This release has not synced yet. Try again once it has.');
      await expectNothingWritten('released');
      expect(await fundBalance(), 500000);
    });

    test('changes nothing when the fund is missing', () async {
      final req = await seedRequest('released');

      final result =
          await repo.dispute(request: req, actorUid: 'a', reason: 'wrong');

      expect((result.failureOrNull as ValidationFailure).message,
          'Fund not found.');
      await expectNothingWritten('released');
    });
  });

  group('resolveConflict', () {
    test('to rejected: plain transition, history, NO money moved', () async {
      await seedFund();
      final req = await seedRequest('conflict');

      final result = await repo.resolveConflict(
        request: req,
        to: RequestStatus.rejected,
        actorUid: 'incharge1',
      );

      expect(result.isOk, isTrue);
      final after =
          (await fake.collection('requests').doc('r1').get()).data()!;
      expect(after['status'], 'rejected');
      expect(await fundBalance(), 500000);

      final rejEvents =
          (await history()).where((m) => m['to'] == 'rejected').toList();
      expect(rejEvents, hasLength(1));
      expect(rejEvents.first['from'], 'conflict');
    });

    test('to released: re-runs release, debits the fund exactly once', () async {
      await seedFund(balance: 500000);
      final req = await seedRequest(
        'conflict',
        amountCentavos: 200000,
        clientReleaseId: 'cid-original',
      );

      final result = await repo.resolveConflict(
        request: req,
        to: RequestStatus.released,
        actorUid: 'incharge1',
      );

      expect(result.isOk, isTrue);
      final after =
          (await fake.collection('requests').doc('r1').get()).data()!;
      expect(after['status'], 'released');
      // Debited exactly once: 5,000 - 2,000 = 3,000.
      expect(await fundBalance(), 300000);
      // The original clientReleaseId is reused (idempotent reconcile).
      expect(after['clientReleaseId'], 'cid-original');

      final relEvents =
          (await history()).where((m) => m['to'] == 'released').toList();
      expect(relEvents, hasLength(1));
      expect(relEvents.first['clientReleaseId'], 'cid-original');
    });

    test('to an illegal target returns a ValidationFailure', () async {
      await seedFund();
      final req = await seedRequest('conflict');

      final result = await repo.resolveConflict(
        request: req,
        to: RequestStatus.acknowledged,
        actorUid: 'incharge1',
      );

      expect(result.isOk, isFalse);
    });
  });

  group('release persists clientReleaseId', () {
    test('writes clientReleaseId onto the request doc AND the history event',
        () async {
      await seedFund();
      final req = await seedRequest('created',
          releaseProofUrl: '', releaseSignatureUrl: '');

      final result = await repo.release(
        request: req,
        actorUid: 'incharge1',
        releaseProofUrl: 'https://img/release.jpg',
        releaseSignatureUrl: 'https://img/sig.png',
        clientReleaseId: 'cid-release-42',
      );

      expect(result.isOk, isTrue);
      final after =
          (await fake.collection('requests').doc('r1').get()).data()!;
      expect(after['clientReleaseId'], 'cid-release-42');
      expect(after['releaseState'], 'serverConfirmed');

      final relEvents =
          (await history()).where((m) => m['to'] == 'released').toList();
      expect(relEvents, hasLength(1));
      expect(relEvents.first['clientReleaseId'], 'cid-release-42');
    });
  });
}
