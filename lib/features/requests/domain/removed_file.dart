import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:equatable/equatable.dart';

/// A file attached to a request. [field] is the request field holding its URL,
/// and its key in the request's `removedFiles` map.
enum RequestFile {
  requestPhoto('proofImageUrl', 'Request photo'),
  releaseProof('releaseProofUrl', 'Release proof photo'),
  signature('releaseSignatureUrl', 'Recipient signature');

  const RequestFile(this.field, this.label);

  final String field;
  final String label;
}

/// The trail left when an admin permanently removes a file. Written only by the
/// relay; `firestore.rules` stops every client from changing it.
class RemovedFile extends Equatable {
  /// The removal started but did not finish, so the file may still exist. An
  /// admin can retry; the original reason and admin are kept.
  final bool isPending;
  final String reason;
  final String removedByName;
  final DateTime? removedAt;

  const RemovedFile({
    required this.isPending,
    required this.reason,
    required this.removedByName,
    this.removedAt,
  });

  factory RemovedFile.fromMap(Map<String, dynamic> m) => RemovedFile(
        isPending: m['state'] != 'removed',
        reason: (m['reason'] ?? '') as String,
        removedByName: (m['removedByName'] ?? '') as String,
        removedAt: (m['removedAt'] as Timestamp?)?.toDate(),
      );

  /// Parses a request's `removedFiles` map, ignoring unknown keys.
  static Map<RequestFile, RemovedFile> mapFrom(Object? raw) {
    if (raw is! Map) return const {};
    return {
      for (final file in RequestFile.values)
        if (raw[file.field] case final Map entry)
          file: RemovedFile.fromMap(Map<String, dynamic>.from(entry)),
    };
  }

  @override
  List<Object?> get props => [isPending, reason, removedByName, removedAt];
}

/// Length limits for a removal reason. The relay enforces the same ones.
const int kMinRemovalReasonLength = 5;
const int kMaxRemovalReasonLength = 500;

bool isValidRemovalReason(String raw) {
  final length = raw.trim().length;
  return length >= kMinRemovalReasonLength && length <= kMaxRemovalReasonLength;
}
