import 'package:flutter/material.dart';
import '../../core/constants/app_colors.dart';
import '../../core/extensions/context_extensions.dart';
import '../../core/utils/app_error.dart';
import '../../services/error_reporter.dart';

class SmartErrorWidget extends StatefulWidget {
  const SmartErrorWidget({
    super.key,
    required this.error,
    required this.onDismiss,
    this.onRetry,
    this.onUpgrade,
  });

  final Object error;
  final VoidCallback onDismiss;
  final VoidCallback? onRetry;
  final VoidCallback? onUpgrade;

  @override
  State<SmartErrorWidget> createState() => _SmartErrorWidgetState();
}

class _SmartErrorWidgetState extends State<SmartErrorWidget> {
  /// Set once ErrorReporter has checked connectivity and reported.
  AppError? _resolved;

  @override
  void initState() {
    super.initState();
    _capture();
  }

  @override
  void didUpdateWidget(SmartErrorWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.error, widget.error)) _capture();
  }

  void _capture() {
    final error = widget.error;
    _resolved = null;
    ErrorReporter.capture(error, StackTrace.current).then((appError) {
      if (mounted && identical(error, widget.error)) setState(() => _resolved = appError);
    });
  }

  @override
  Widget build(BuildContext context) {
    final appError = _resolved ?? AppError.map(widget.error);
    final onDismiss = widget.onDismiss;
    final onRetry = widget.onRetry;
    final onUpgrade = widget.onUpgrade;
    final c = context.colors;
    final l = context.l10n;

    return Material(
      type: MaterialType.transparency,
      child: Container(
        color: c.overlayBarrier,
        child: Center(
          child: Container(
            margin: const EdgeInsets.all(32),
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: c.card,
              borderRadius: BorderRadius.circular(16),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.2),
                  blurRadius: 20,
                  offset: const Offset(0, 10),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: (appError.category == ErrorCategory.quota
                            ? const Color(0xFFFFD60A)
                            : AppColors.error)
                        .withValues(alpha: 0.1),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    appError.icon,
                    color: appError.category == ErrorCategory.quota
                        ? const Color(0xFFFFB703)
                        : AppColors.error,
                    size: 40,
                  ),
                ),
                const SizedBox(height: 20),
                Text(
                  appError.getTitle(l),
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 12),
                Text(
                  appError.getMessage(l),
                  style: TextStyle(
                    color: c.textSecondary,
                    fontSize: 14,
                    height: 1.5,
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 24),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: onDismiss,
                        child: Text(l.dismiss),
                      ),
                    ),
                    if (onRetry != null && appError.category != ErrorCategory.quota) ...[
                      const SizedBox(width: 12),
                      Expanded(
                        child: FilledButton(
                          onPressed: onRetry,
                          child: Text(l.tryAgain),
                        ),
                      ),
                    ],
                    if (appError.category == ErrorCategory.quota && onUpgrade != null) ...[
                      const SizedBox(width: 12),
                      Expanded(
                        child: FilledButton(
                          onPressed: onUpgrade,
                          style: FilledButton.styleFrom(
                            backgroundColor: const Color(0xFFFF6B35),
                          ),
                          child: Text(l.viewPlans),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
