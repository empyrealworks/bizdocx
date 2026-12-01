import 'dart:async';

import 'package:flutter/material.dart';
import '../constants/app_colors.dart';
import '../extensions/context_extensions.dart';
import '../../services/error_reporter.dart';
import 'app_error.dart';

abstract final class UiUtils {
  static void showErrorSnackBar(BuildContext context, String message) {
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: AppColors.error,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  /// Shows the friendly message for [error] and reports it if it is our
  /// fault (see ErrorReporter). Pass the exception, never a string built from it.
  static void showSmartErrorSnackBar(
    BuildContext context,
    Object error, {
    StackTrace? stackTrace,
    VoidCallback? onRetry,
  }) {
    final l = context.l10n;
    final messenger = ScaffoldMessenger.of(context);
    final stack = stackTrace ?? StackTrace.current;

    unawaited(ErrorReporter.capture(error, stack).then((appError) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Row(
              children: [
                Icon(appError.icon, color: Colors.white, size: 20),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    '${appError.getTitle(l)}: ${appError.getMessage(l)}',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ],
            ),
            backgroundColor: AppColors.error,
            behavior: SnackBarBehavior.floating,
            duration: const Duration(seconds: 5),
            action: onRetry != null && appError.category != ErrorCategory.quota
                ? SnackBarAction(label: l.tryAgain, textColor: Colors.white, onPressed: onRetry)
                : null,
          ),
        );
    }));
  }

  static void showSuccessSnackBar(BuildContext context, String message) {
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: AppColors.success,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  static void showErrorDialog(BuildContext context, String title, String message) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(context.l10n.ok),
          ),
        ],
      ),
    );
  }

  static Future<void> showSmartErrorDialog(
    BuildContext context,
    Object error, {
    StackTrace? stackTrace,
  }) async {
    final l = context.l10n;
    final appError = await ErrorReporter.capture(error, stackTrace ?? StackTrace.current);
    if (!context.mounted) return;

    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: Icon(appError.icon, color: AppColors.error, size: 40),
        title: Text(appError.getTitle(l)),
        content: Text(appError.getMessage(l), textAlign: TextAlign.center),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(l.ok),
          ),
        ],
      ),
    );
  }
}
