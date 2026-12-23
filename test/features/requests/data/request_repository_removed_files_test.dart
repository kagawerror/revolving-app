import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rev_app/core/error/result.dart';
import 'package:rev_app/features/requests/data/firestore_request_repository.dart';
import 'package:rev_app/features/requests/domain/fund_request.dart';

/// A queued offline upload must not refill a file an admin removed. It has to
/// finish cleanly too: the rules reject the write, so trying would retry forever.
void main() {
  const removed = {'state': 'removed', 'reason': 'Wrong photo'};

  Future<FakeFirebaseFirestore> seed(Map<String, dynamic> extra) async {
    final db = FakeFirebaseFirestore();
    await db.collection('requests').doc('r1').set({
      'companyId': 'c1',
      'fundId': 'f1',
      'amountCentavos': 1000,
      'status': 'released',
      'releaseState': 'serverConfirmed',
      'proofImageUrl': '',
      'releaseProofUrl': '',
      'releaseSignatureUrl': '',
      ...extra,
    });
    return db;
  }

  Future<Map<String, dynamic>> read(FakeFirebaseFirestore db) async =>
      (await db.collection('requests').doc('r1').get()).data()!;

  test('the request photo backfill skips a removed photo', () async {
    final db = await seed({
      'removedFiles': {'proofImageUrl': removed},
    });
    final res = await FirestoreRequestRepository(db)
        .backfillCreateImage(requestId: 'r1', proofImageUrl: 'https://x/new');
    expect(res, isA<Ok<void>>());
    expect((await read(db))['proofImageUrl'], '');
  });

  test('the release backfill skips only the removed file', () async {
    final db = await seed({
      'removedFiles': {'releaseProofUrl': removed},
    });
    final res = await FirestoreRequestRepository(db).confirmPendingRelease(
      request: FundRequest.fromMap('r1', await read(db)),
      clientReleaseId: 'k',
      releaseProofUrl: 'https://x/proof',
      releaseSignatureUrl: 'https://x/sig',
      actorUid: 'u1',
    );
    expect(res, isA<Ok>());
    final after = await read(db);
    expect(after['releaseProofUrl'], '');
    expect(after['releaseSignatureUrl'], 'https://x/sig');
  });
}
