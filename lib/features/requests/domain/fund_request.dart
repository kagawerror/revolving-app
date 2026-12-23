import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:equatable/equatable.dart';

import '../../../core/money/money.dart';
import 'removed_file.dart';
import 'request_status.dart';

class FundRequest extends Equatable {
  final String id;
  final String companyId;
  final String fundId;
  final String createdByUid;
  final String beneficiaryName;
  final Money amount;
  final String purpose;
  final String proofImageUrl;
  final RequestStatus status;
  final String? replenishmentId;

  /// Captured at cash release: a proof photo of the handover and the recipient's
  /// signature image URL. Empty until release (and on legacy released docs).
  /// Both are immutable once set (enforced in firestore.rules). Never written
  /// by [toCreateMap] — they don't exist at creation time.
  final String releaseProofUrl;
  final String releaseSignatureUrl;

  /// Centavos of this request's [amount] already returned to the fund via
  /// replenishment (full or one-or-more partials). Default 0; legacy docs read
  /// as 0. The request closes (`replenished`) when a Full covers the remainder.
  final int replenishedCentavos;

  /// Centavos returned to the fund because an approver disputed the release (the
  /// unreplenished remainder at that moment). Above 0 the request is closed.
  /// Default 0, including on requests disputed before disputes returned money:
  /// those are still outstanding and stay replenishable.
  final int returnedCentavos;

  /// Server creation time. Null until the serverTimestamp materializes on the
  /// first server round-trip (and absent on legacy docs). Read-only: never set
  /// on create (toCreateMap uses FieldValue.serverTimestamp()).
  final DateTime? createdAt;

  /// Server release time, stamped when cash is released (the repository writes
  /// `releasedAt: serverTimestamp()`). Null until release confirms server-side
  /// (and on legacy/offline-pending docs). Read-only here: never set by
  /// [toCreateMap]. Used by the Reports feature as the released-row date.
  final DateTime? releasedAt;

  /// Offline-first release bookkeeping. All nullable so existing/legacy docs
  /// (and online-only writes) deserialize unchanged.
  ///
  /// [releaseState]: 'localPending' (optimistic, not yet server-confirmed) ·
  /// 'serverConfirmed' · 'conflict' (server rejected the deduction). Null on
  /// docs that never went through the offline release path.
  final String? releaseState;

  /// Stable client id minted when this release was first created on-device, so
  /// a replay after reconnect is idempotent. Null for non-release docs.
  final String? clientReleaseId;

  /// Dispute audit (post-hoc approver action). Null unless disputed.
  final String? disputedReason;
  final String? disputedByUid;
  final DateTime? disputedAt;

  /// Rejection audit. Null unless the request was rejected, and on legacy
  /// rejected docs (the trio predates neither — it is simply absent there).
  ///
  /// Stamped by `rejectBeforeRelease` (an incharge cancelling a request whose
  /// cash was never released) and, for the approver path, by the same
  /// `created → rejected` write. The reason is REQUIRED — see
  /// `core/validation/rejection_remarks.dart` — because a cancelled request
  /// with no explanation is an audit gap. Read-only: never set by
  /// [toCreateMap] (a request cannot be born rejected).
  final String? rejectedReason;
  final String? rejectedByUid;
  final DateTime? rejectedAt;

  /// Local reference to an image captured offline that still needs uploading +
  /// backfilling once a connection returns. Null when no image is pending.
  final String? pendingImageRef;

  /// Files an admin permanently removed, with who, when and why. Written only by
  /// the relay, so never set by [toCreateMap]. Empty on most requests.
  final Map<RequestFile, RemovedFile> removedFiles;

  const FundRequest({
    required this.id,
    required this.companyId,
    required this.fundId,
    required this.createdByUid,
    required this.beneficiaryName,
    required this.amount,
    required this.purpose,
    required this.proofImageUrl,
    required this.status,
    this.replenishmentId,
    this.releaseProofUrl = '',
    this.releaseSignatureUrl = '',
    this.replenishedCentavos = 0,
    this.returnedCentavos = 0,
    this.createdAt,
    this.releasedAt,
    this.releaseState,
    this.clientReleaseId,
    this.disputedReason,
    this.disputedByUid,
    this.disputedAt,
    this.rejectedReason,
    this.rejectedByUid,
    this.rejectedAt,
    this.pendingImageRef,
    this.removedFiles = const {},
  });

  String urlOf(RequestFile file) => switch (file) {
        RequestFile.requestPhoto => proofImageUrl,
        RequestFile.releaseProof => releaseProofUrl,
        RequestFile.signature => releaseSignatureUrl,
      };

  /// Whether [file] was permanently removed (not merely started).
  bool isRemoved(RequestFile file) =>
      removedFiles[file]?.isPending == false;

  /// Whether [file] can be removed now. Not while an upload is waiting to sync:
  /// it could still land after the removal.
  bool canRemove(RequestFile file) =>
      urlOf(file).isNotEmpty &&
      !isAwaitingSync &&
      (pendingImageRef ?? '').isEmpty;

  bool get hasProof => proofImageUrl.isNotEmpty;
  bool get hasReleaseProof => releaseProofUrl.isNotEmpty;
  bool get hasReleaseSignature => releaseSignatureUrl.isNotEmpty;

  Money get replenished => Money.fromCentavos(replenishedCentavos);

  Money get returned => Money.fromCentavos(returnedCentavos);

  /// Whether a dispute returned this request's cash to the fund, closing it.
  bool get isReturned => returnedCentavos > 0;

  /// Outstanding amount still owed back to the fund
  /// (amount − replenished − returned).
  Money get remaining => amount - replenished - returned;

  /// An offline release the server has not confirmed. The fund is debited only on
  /// confirmation, and confirming requires the request to still be `released`, so
  /// nothing may review, return or replenish it before then: that would credit
  /// the fund for cash it never deducted.
  bool get isAwaitingSync => releaseState == 'localPending';

  /// Whether the incharge can include this request in a replenishment.
  bool get canReplenish =>
      status.isReplenishable && !isAwaitingSync && remaining.centavos > 0;

  /// Whether this request still belongs in the incharge's active per-fund list.
  /// Fully-finished outcomes — `replenished` (reconciled), `rejected`, and
  /// disputed releases whose cash was returned — are
  /// hidden there to keep the worklist focused; they remain in Firestore and in
  /// reports / the request detail screen. Display-only.
  bool get isActiveInFund =>
      status != RequestStatus.replenished &&
      status != RequestStatus.rejected &&
      !isReturned;

  factory FundRequest.fromMap(String id, Map<String, dynamic> m) => FundRequest(
        id: id,
        companyId: (m['companyId'] ?? '') as String,
        fundId: (m['fundId'] ?? '') as String,
        createdByUid: (m['createdByUid'] ?? '') as String,
        beneficiaryName: (m['beneficiaryName'] ?? '') as String,
        amount: Money.fromCentavos((m['amountCentavos'] ?? 0) as int),
        purpose: (m['purpose'] ?? '') as String,
        proofImageUrl: (m['proofImageUrl'] ?? '') as String,
        status: RequestStatus.fromName(m['status'] as String?),
        replenishmentId: m['replenishmentId'] as String?,
        releaseProofUrl: (m['releaseProofUrl'] ?? '') as String,
        releaseSignatureUrl: (m['releaseSignatureUrl'] ?? '') as String,
        replenishedCentavos: (m['replenishedCentavos'] ?? 0) as int,
        returnedCentavos: (m['returnedCentavos'] ?? 0) as int,
        createdAt: (m['createdAt'] as Timestamp?)?.toDate(),
        releasedAt: (m['releasedAt'] as Timestamp?)?.toDate(),
        releaseState: m['releaseState'] as String?,
        clientReleaseId: m['clientReleaseId'] as String?,
        disputedReason: m['disputedReason'] as String?,
        disputedByUid: m['disputedByUid'] as String?,
        disputedAt: (m['disputedAt'] as Timestamp?)?.toDate(),
        rejectedReason: m['rejectedReason'] as String?,
        rejectedByUid: m['rejectedByUid'] as String?,
        rejectedAt: (m['rejectedAt'] as Timestamp?)?.toDate(),
        pendingImageRef: m['pendingImageRef'] as String?,
        removedFiles: RemovedFile.mapFrom(m['removedFiles']),
      );

  Map<String, dynamic> toCreateMap() => {
        'companyId': companyId,
        'fundId': fundId,
        'createdByUid': createdByUid,
        'beneficiaryName': beneficiaryName,
        'amountCentavos': amount.centavos,
        'purpose': purpose,
        'proofImageUrl': proofImageUrl,
        'status': status.name,
        'replenishmentId': null,
        'replenishedCentavos': 0,
        'createdAt': FieldValue.serverTimestamp(),
        // Offline create: the proof image may not be uploaded yet — carry a
        // local pending reference so the rule can accept an empty proofImageUrl
        // and the outbox can backfill the URL once a connection returns.
        if (pendingImageRef != null) 'pendingImageRef': pendingImageRef,
      };

  FundRequest copyWith({
    String? id,
    String? companyId,
    String? fundId,
    String? createdByUid,
    String? beneficiaryName,
    Money? amount,
    String? purpose,
    String? proofImageUrl,
    RequestStatus? status,
    String? replenishmentId,
    String? releaseProofUrl,
    String? releaseSignatureUrl,
    int? replenishedCentavos,
    int? returnedCentavos,
    DateTime? createdAt,
    DateTime? releasedAt,
    String? releaseState,
    String? clientReleaseId,
    String? disputedReason,
    String? disputedByUid,
    DateTime? disputedAt,
    String? rejectedReason,
    String? rejectedByUid,
    DateTime? rejectedAt,
    String? pendingImageRef,
    Map<RequestFile, RemovedFile>? removedFiles,
  }) =>
      FundRequest(
        id: id ?? this.id,
        companyId: companyId ?? this.companyId,
        fundId: fundId ?? this.fundId,
        createdByUid: createdByUid ?? this.createdByUid,
        beneficiaryName: beneficiaryName ?? this.beneficiaryName,
        amount: amount ?? this.amount,
        purpose: purpose ?? this.purpose,
        proofImageUrl: proofImageUrl ?? this.proofImageUrl,
        status: status ?? this.status,
        replenishmentId: replenishmentId ?? this.replenishmentId,
        releaseProofUrl: releaseProofUrl ?? this.releaseProofUrl,
        releaseSignatureUrl: releaseSignatureUrl ?? this.releaseSignatureUrl,
        replenishedCentavos: replenishedCentavos ?? this.replenishedCentavos,
        returnedCentavos: returnedCentavos ?? this.returnedCentavos,
        createdAt: createdAt ?? this.createdAt,
        releasedAt: releasedAt ?? this.releasedAt,
        releaseState: releaseState ?? this.releaseState,
        clientReleaseId: clientReleaseId ?? this.clientReleaseId,
        disputedReason: disputedReason ?? this.disputedReason,
        disputedByUid: disputedByUid ?? this.disputedByUid,
        disputedAt: disputedAt ?? this.disputedAt,
        rejectedReason: rejectedReason ?? this.rejectedReason,
        rejectedByUid: rejectedByUid ?? this.rejectedByUid,
        rejectedAt: rejectedAt ?? this.rejectedAt,
        pendingImageRef: pendingImageRef ?? this.pendingImageRef,
        removedFiles: removedFiles ?? this.removedFiles,
      );

  @override
  List<Object?> get props => [
        id, companyId, fundId, createdByUid, beneficiaryName,
        amount, purpose, proofImageUrl, status, replenishmentId,
        releaseProofUrl, releaseSignatureUrl,
        replenishedCentavos, returnedCentavos, createdAt, releasedAt,
        releaseState, clientReleaseId,
        disputedReason, disputedByUid, disputedAt,
        rejectedReason, rejectedByUid, rejectedAt, pendingImageRef,
        removedFiles,
      ];
}
