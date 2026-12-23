import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/theme/app_tokens.dart';
import '../../domain/fund_request.dart';
import '../../domain/removed_file.dart';
import '../request_file_providers.dart';

/// Confirms and performs the permanent removal of one file. It stays open while
/// the relay works and shows any failure in place, so the admin can try again.
/// Pops `true` once the file is gone.
class RemoveFileSheet extends ConsumerStatefulWidget {
  const RemoveFileSheet({super.key, required this.request, required this.file});

  final FundRequest request;
  final RequestFile file;

  static Future<bool?> show(
          BuildContext context, FundRequest request, RequestFile file) =>
      showModalBottomSheet<bool>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        // Dragging ignores PopScope, so it could close mid-deletion.
        enableDrag: false,
        builder: (ctx) => Padding(
          padding:
              EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
          child: RemoveFileSheet(request: request, file: file),
        ),
      );

  @override
  ConsumerState<RemoveFileSheet> createState() => _RemoveFileSheetState();
}

class _RemoveFileSheetState extends ConsumerState<RemoveFileSheet> {
  /// Set when finishing an earlier attempt, whose reason the relay keeps.
  late final String? _originalReason =
      widget.request.removedFiles[widget.file]?.reason;
  late final _controller = TextEditingController(text: _originalReason);
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _remove() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final evict = ref.read(evictImageProvider);
    final res = await ref.read(requestFileRemoverProvider).remove(
          requestId: widget.request.id,
          file: widget.file,
          reason: _controller.text,
        );
    final failure = res.failureOrNull;
    if (failure == null) {
      // Best effort: a cache problem must not look like a failed removal.
      unawaited(evict(widget.request.urlOf(widget.file))
          .then((_) {}, onError: (_) {}));
    }
    if (!mounted) return;
    if (failure == null) {
      Navigator.of(context).pop(true);
    } else {
      setState(() {
        _busy = false;
        _error = failure.message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    // Block back/drag while deleting: closing would hide the outcome.
    return PopScope(
      canPop: !_busy,
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(AppTokens.lg),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Permanently delete this file?',
                  style: textTheme.titleMedium
                      ?.copyWith(fontWeight: FontWeight.w700)),
              const SizedBox(height: AppTokens.sm),
              Container(
                padding: const EdgeInsets.all(AppTokens.md),
                decoration: BoxDecoration(
                  color: scheme.errorContainer,
                  borderRadius: AppTokens.brField,
                ),
                child: Text(
                  '${widget.file.label} will be deleted. This cannot be undone, '
                  'and no replacement can be added.',
                  style: textTheme.bodyMedium
                      ?.copyWith(color: scheme.onErrorContainer),
                ),
              ),
              const SizedBox(height: AppTokens.lg),
              TextField(
                controller: _controller,
                enabled: !_busy,
                readOnly: _originalReason != null,
                autofocus: _originalReason == null,
                minLines: 2,
                maxLines: 4,
                maxLength: kMaxRemovalReasonLength,
                decoration: const InputDecoration(
                  labelText: 'Reason (required)',
                  helperText: 'Everyone who can open this request will see it.',
                ),
              ),
              if (_error case final error?) ...[
                const SizedBox(height: AppTokens.sm),
                Text(error, style: TextStyle(color: scheme.error)),
              ],
              const SizedBox(height: AppTokens.md),
              ValueListenableBuilder(
                valueListenable: _controller,
                builder: (context, value, _) => FilledButton(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(52),
                    backgroundColor: scheme.error,
                    foregroundColor: scheme.onError,
                  ),
                  onPressed: !_busy && isValidRemovalReason(value.text)
                      ? _remove
                      : null,
                  child: Text(_busy ? 'Deleting…' : 'Delete permanently'),
                ),
              ),
              const SizedBox(height: AppTokens.sm),
              TextButton(
                onPressed: _busy ? null : () => Navigator.of(context).pop(),
                child: const Text('Cancel'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
