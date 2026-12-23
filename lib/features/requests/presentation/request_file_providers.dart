import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/app_secrets.dart';
import '../../../services/firebase/firebase_providers.dart';
import '../data/http_request_file_remover.dart';
import '../domain/request_file_remover.dart';

/// Whether file removal is available. Off until the admin relay is configured,
/// because only the relay can delete a file.
final fileRemovalEnabledProvider =
    Provider<bool>((_) => AppSecrets.hasAdminRelay);

final requestFileRemoverProvider = Provider<RequestFileRemover>(
  (ref) => HttpRequestFileRemover(
    relayUrl: AppSecrets.adminRelayUrl,
    auth: ref.watch(firebaseAuthProvider),
  ),
);

/// Drops this device's cached copy of an image.
final evictImageProvider = Provider<Future<void> Function(String url)>(
  (_) => (url) async => CachedNetworkImage.evictFromCache(url),
);
