import '../../../core/error/result.dart';
import 'removed_file.dart';

/// Permanently deletes a file attached to a request. Admin only, enforced by the
/// relay. Cannot be undone, and never queued offline.
abstract interface class RequestFileRemover {
  Future<Result<void>> remove({
    required String requestId,
    required RequestFile file,
    required String reason,
  });
}
