import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rev_app/features/requests/domain/fund_request.dart';
import 'package:rev_app/features/requests/domain/removed_file.dart';

void main() {
  FundRequest r(Map<String, dynamic> m) =>
      FundRequest.fromMap('r1', {'status': 'released', ...m});

  test('parses a finished removal and ignores unknown keys', () {
    final at = DateTime(2026, 12, 23, 11, 40);
    final req = r({
      'removedFiles': {
        'releaseProofUrl': {
          'state': 'removed',
          'reason': 'Wrong photo',
          'removedByUid': 'a1',
          'removedByName': 'Ana',
          'removedAt': Timestamp.fromDate(at),
        },
        'somethingElse': {'state': 'removed'},
      },
    });
    expect(req.removedFiles, {
      RequestFile.releaseProof: RemovedFile(
          isPending: false,
          reason: 'Wrong photo',
          removedByName: 'Ana',
          removedAt: at),
    });
    expect(req.isRemoved(RequestFile.releaseProof), isTrue);
    expect(req.isRemoved(RequestFile.signature), isFalse);
  });

  test('an unfinished removal is not removed, and can be retried', () {
    final req = r({
      'proofImageUrl': 'https://x/a.jpg',
      'removedFiles': {
        'proofImageUrl': {'state': 'pending', 'reason': 'Wrong photo'},
      },
    });
    expect(req.isRemoved(RequestFile.requestPhoto), isFalse);
    expect(req.canRemove(RequestFile.requestPhoto), isTrue);
  });

  test('older requests have no removals, and creating one never writes any', () {
    expect(r({}).removedFiles, isEmpty);
    expect(r({}).toCreateMap(), isNot(contains('removedFiles')));
  });

  test('only a synced, existing file can be removed', () {
    const url = {'proofImageUrl': 'https://x/a.jpg'};
    bool can(Map<String, dynamic> m) =>
        r(m).canRemove(RequestFile.requestPhoto);
    expect(can(url), isTrue);
    expect(can({}), isFalse);
    expect(can({...url, 'releaseState': 'localPending'}), isFalse);
    expect(can({...url, 'pendingImageRef': 'local-1'}), isFalse);
    expect(can({...url, 'pendingImageRef': ''}), isTrue);
  });

  test('a reason needs 5 to 500 characters after trimming', () {
    expect(isValidRemovalReason('  abcd  '), isFalse);
    expect(isValidRemovalReason('abcde'), isTrue);
    expect(isValidRemovalReason('x' * 500), isTrue);
    expect(isValidRemovalReason('x' * 501), isFalse);
  });
}
