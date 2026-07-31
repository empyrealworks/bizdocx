import 'package:flutter/material.dart';
import '../constants/app_colors.dart';
import '../extensions/context_extensions.dart';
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

  static void showSmartErrorSnackBar(BuildContext context, dynamic error) {
    final appError = AppError.map(error);
    final l = context.l10n;
    
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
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
        duration: const Duration(seconds: 4),
        action: SnackBarAction(
          label: l.ok,
          textColor: Colors.white,
          onPressed: () {},
        ),
      ),
    );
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

  static void showSmartErrorDialog(BuildContext context, dynamic error) {
    final appError = AppError.map(error);
    final l = context.l10n;
    final c = context.colors;

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: Icon(appError.icon, color: AppColors.error, size: 40),
        title: Text(appError.getTitle(l)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              appError.getMessage(l),
              textAlign: TextAlign.center,
            ),
            if (appError.category == ErrorCategory.generic && appError.technicalDetails != null) ...[
               const SizedBox(height: 16),
               Text(
                 'Details: ${appError.technicalDetails}',
                 style: TextStyle(color: c.textMuted, fontSize: 10),
                 textAlign: TextAlign.center,
               ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(l.ok),
          ),
          if (appError.category == ErrorCategory.quota)
            FilledButton(
              onPressed: () {
                Navigator.pop(ctx);
                // Implementation depends on where it's called, 
                // but usually handled by the caller or specialized widget
              },
              child: Text(l.viewPlans),
            ),
        ],
      ),
    );
  }
}
