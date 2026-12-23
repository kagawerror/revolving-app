import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;

import 'package:firebase_auth/firebase_auth.dart';
import 'package:http/http.dart' as http;

import '../../../core/error/failure.dart';
import '../../../core/error/result.dart';
import '../domain/removed_file.dart';
import '../domain/request_file_remover.dart';

/// Calls the admin relay, which checks the role, records the trail and deletes
/// the file. SECURITY: the reason and the bearer token are never logged.
class HttpRequestFileRemover implements RequestFileRemover {
  HttpRequestFileRemover({
    required this.relayUrl,
    required FirebaseAuth auth,
    http.Client? client,
  })  :
        // ignore: prefer_initializing_formals
        _auth = auth,
        _client = client ?? http.Client();

  final String relayUrl;
  final FirebaseAuth _auth;
  final http.Client _client;

  @override
  Future<Result<void>> remove({
    required String requestId,
    required RequestFile file,
    required String reason,
  }) async {
    if (relayUrl.isEmpty) {
      return const Err(UnexpectedFailure('File removal is not configured.'));
    }
    try {
      final token = await _auth.currentUser?.getIdToken();
      if (token == null) return const Err(AuthFailure('Sign in again.'));
      final resp = await _client
          .post(
            Uri.parse('$relayUrl/admin/remove-request-file'),
            headers: {
              'content-type': 'application/json',
              'authorization': 'Bearer $token',
            },
            body: jsonEncode({
              'requestId': requestId,
              'field': file.field,
              'reason': reason.trim(),
            }),
          )
          .timeout(const Duration(seconds: 30));
      if (resp.statusCode == 200) return const Ok(null);
      return Err(mapRemoveFileError(resp.statusCode, resp.body));
    } catch (e) {
      developer.log('remove request file failed', name: 'requests', error: e);
      // The relay may have finished before the connection dropped. Repeating a
      // finished removal is harmless, so retrying is always safe advice.
      return const Err(UnexpectedFailure(
          'Could not confirm the removal. Check your connection and try again.'));
    }
  }
}

/// Maps the relay's status and `error` code to a user-safe [Failure].
Failure mapRemoveFileError(int statusCode, String body) {
  switch (statusCode) {
    case 400:
      return const ValidationFailure(
          'Enter a reason of $kMinRemovalReasonLength to '
          '$kMaxRemovalReasonLength characters.');
    case 401:
      return const AuthFailure('Your session expired. Sign in again.');
    case 403:
      return const PermissionFailure('Only admins can remove files.');
    case 404:
      return const NotFoundFailure('That file no longer exists.');
    case 409 when body.contains('not_synced'):
      return const ValidationFailure(
          'This request is still syncing. Try again once it has synced.');
    case 409 when body.contains('unsupported_file'):
      return const ValidationFailure(
          'This file is not in the app’s storage, so it cannot be removed here.');
    case 409 when body.contains('shared_file'):
      return const ValidationFailure(
          'This file is also used by another record, so it cannot be removed.');
    case 409:
      return const ValidationFailure(
          'This request was just updated. Try again.');
    case 502:
      return const UnexpectedFailure(
          'The file could not be deleted yet. Try again to finish.');
    default:
      return const UnexpectedFailure('Could not remove the file. Try again.');
  }
}
