import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mocktail/mocktail.dart';
import 'package:rev_app/core/error/failure.dart';
import 'package:rev_app/core/error/result.dart';
import 'package:rev_app/features/requests/data/http_request_file_remover.dart';
import 'package:rev_app/features/requests/domain/removed_file.dart';

class _MockAuth extends Mock implements FirebaseAuth {}

class _MockUser extends Mock implements User {}

void main() {
  final sent = <http.Request>[];
  setUp(sent.clear);

  Future<Result<void>> remove(
    Future<http.Response> Function() respond, {
    String relayUrl = 'https://relay.example',
    bool signedIn = true,
  }) {
    final auth = _MockAuth();
    final user = _MockUser();
    when(() => user.getIdToken()).thenAnswer((_) async => 'tok');
    when(() => auth.currentUser).thenReturn(signedIn ? user : null);
    return HttpRequestFileRemover(
      relayUrl: relayUrl,
      auth: auth,
      client: MockClient((req) {
        sent.add(req);
        return respond();
      }),
    ).remove(
        requestId: 'r1',
        file: RequestFile.signature,
        reason: '  Wrong person ');
  }

  test('sends the request, field and trimmed reason with the token', () async {
    final res = await remove(() async => http.Response('{"ok":true}', 200));
    expect(res, isA<Ok<void>>());
    final req = sent.single;
    expect(req.url.toString(),
        'https://relay.example/admin/remove-request-file');
    expect(req.headers['authorization'], 'Bearer tok');
    expect(jsonDecode(req.body), {
      'requestId': 'r1',
      'field': 'releaseSignatureUrl',
      'reason': 'Wrong person',
    });
  });

  test('sends nothing when not configured or signed out', () async {
    Future<http.Response> ok() async => http.Response('{}', 200);
    expect((await remove(ok, relayUrl: '')).failureOrNull,
        isA<UnexpectedFailure>());
    expect((await remove(ok, signedIn: false)).failureOrNull,
        isA<AuthFailure>());
    expect(sent, isEmpty);
  });

  test('a dropped connection is an error, never success', () async {
    final res = await remove(() async => throw http.ClientException('gone'));
    expect(res.failureOrNull!.message, contains('Could not confirm'));
  });

  for (final (status, code, type, text) in [
    (400, 'bad_input', ValidationFailure, 'reason'),
    (401, 'unauthorized', AuthFailure, 'Sign in'),
    (403, 'forbidden', PermissionFailure, 'Only admins'),
    (404, 'not_found', NotFoundFailure, 'no longer exists'),
    (409, 'not_synced', ValidationFailure, 'still syncing'),
    (409, 'unsupported_file', ValidationFailure, 'storage'),
    (409, 'shared_file', ValidationFailure, 'also used'),
    (409, 'changed', ValidationFailure, 'just updated'),
    (502, 'file_host_failed', UnexpectedFailure, 'Try again to finish'),
    (500, 'server_error', UnexpectedFailure, 'Could not remove'),
  ]) {
    test('$status $code is explained', () async {
      final f = (await remove(
              () async => http.Response('{"error":"$code"}', status)))
          .failureOrNull!;
      expect(f.runtimeType, type);
      expect(f.message, contains(text));
    });
  }
}
