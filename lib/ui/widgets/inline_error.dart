import 'package:flutter/material.dart';

import '../../core/constants/app_colors.dart';
import '../../core/extensions/context_extensions.dart';
import '../../core/utils/app_error.dart';
import '../../services/error_reporter.dart';

/// Replacement for `Text('$e')` in `AsyncValue.when(error: ...)`: shows the
/// friendly category message, reports the error once, offers [onRetry].
class InlineError extends StatefulWidget {
  const InlineError({super.key, required this.error, this.stackTrace, this.onRetry});

  final Object error;
  final StackTrace? stackTrace;
  final VoidCallback? onRetry;

  @override
  State<InlineError> createState() => _InlineErrorState();
}

class _InlineErrorState extends State<InlineError> {
  AppError? _resolved;

  @override
  void initState() {
    super.initState();
    _capture();
  }

  @override
  void didUpdateWidget(InlineError oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.error, widget.error)) _capture();
  }

  void _capture() {
    final error = widget.error;
    _resolved = null;
    ErrorReporter.capture(error, widget.stackTrace ?? StackTrace.current).then((appError) {
      if (mounted && identical(error, widget.error)) setState(() => _resolved = appError);
    });
  }

  @override
  Widget build(BuildContext context) {
    final appError = _resolved ?? AppError.map(widget.error);
    final l = context.l10n;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(appError.icon, size: 40, color: AppColors.error),
            const SizedBox(height: 12),
            Text(appError.getTitle(l),
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 6),
            Text(appError.getMessage(l),
                textAlign: TextAlign.center,
                style: TextStyle(color: context.colors.textSecondary)),
            if (widget.onRetry != null) ...[
              const SizedBox(height: 16),
              OutlinedButton(onPressed: widget.onRetry, child: Text(l.tryAgain)),
            ],
          ],
        ),
      ),
    );
  }
}
