import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../../core/theme/app_tokens.dart';
import '../../../auth/presentation/auth_providers.dart';
import '../../domain/fund_request.dart';
import '../../domain/removed_file.dart';
import '../request_file_providers.dart';
import 'remove_file_sheet.dart';

/// Sits under a request's file: the removal trail for everyone, and the remove
/// (or retry) button for admins. Renders nothing when neither applies.
class RequestFileControls extends ConsumerWidget {
  const RequestFileControls(
      {super.key, required this.request, required this.file});

  final FundRequest request;
  final RequestFile file;

  Future<void> _remove(BuildContext context) async {
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final removed = await RemoveFileSheet.show(context, request, file);
    if (removed != true) return;
    messenger.showSnackBar(
        SnackBar(content: Text('${file.label} permanently deleted.')));
    // This view holds a snapshot of the request, so close it, as the other
    // request actions do. Reopening shows the trail.
    if (context.mounted) navigator.pop();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final trail = request.removedFiles[file];
    final canRemove = request.canRemove(file) &&
        ref.watch(fileRemovalEnabledProvider) &&
        (ref.watch(currentUserProvider).valueOrNull?.role.isAdmin ?? false);
    if (trail == null && !canRemove) return const SizedBox.shrink();

    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: AppTokens.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (trail != null) _RemovalNote(file: file, trail: trail),
          if (canRemove)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                style: TextButton.styleFrom(foregroundColor: scheme.error),
                onPressed: () => _remove(context),
                icon: const Icon(Icons.delete_forever_rounded, size: 18),
                label: Text(trail == null ? 'Remove file' : 'Retry removal'),
              ),
            ),
        ],
      ),
    );
  }
}

class _RemovalNote extends StatelessWidget {
  const _RemovalNote({required this.file, required this.trail});

  final RequestFile file;
  final RemovedFile trail;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final by = trail.removedByName.isEmpty ? 'an admin' : trail.removedByName;
    final at = trail.removedAt;
    final when =
        at == null ? '' : ' · ${DateFormat('MMM d, y h:mm a').format(at)}';

    return Container(
      padding: const EdgeInsets.all(AppTokens.md),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: AppTokens.brField,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(file.label,
              style:
                  textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(height: AppTokens.xs),
          Text(trail.isPending
              ? 'Removal not finished · started by $by$when'
              : 'File removed by $by$when'),
          Text('Reason: ${trail.reason}'),
        ],
      ),
    );
  }
}
