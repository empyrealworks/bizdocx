import 'package:flutter/material.dart';
import '../../l10n/app_localizations.dart';
import '../../services/empyreal_api.dart';

enum ErrorCategory {
  network,
  quota,
  ai,
  pdf,
  auth,
  generic,
}

class AppError {
  final ErrorCategory category;
  final String? technicalDetails;

  AppError(this.category, {this.technicalDetails});

  String getTitle(AppLocalizations l) {
    switch (category) {
      case ErrorCategory.network: return l.errorNetworkTitle;
      case ErrorCategory.quota: return l.errorQuotaTitle;
      case ErrorCategory.ai: return l.errorAiTitle;
      case ErrorCategory.pdf: return l.errorPdfTitle;
      case ErrorCategory.auth: return l.errorAuthTitle;
      case ErrorCategory.generic: return l.errorGenericTitle;
    }
  }

  String getMessage(AppLocalizations l) {
    switch (category) {
      case ErrorCategory.network: return l.errorNetworkMessage;
      case ErrorCategory.quota: return l.errorQuotaMessage;
      case ErrorCategory.ai: return l.errorAiMessage;
      case ErrorCategory.pdf: return l.errorPdfMessage;
      case ErrorCategory.auth: return l.errorAuthMessage;
      case ErrorCategory.generic: return l.errorGenericMessage;
    }
  }

  IconData get icon {
    switch (category) {
      case ErrorCategory.network: return Icons.wifi_off_rounded;
      case ErrorCategory.quota: return Icons.stars_rounded;
      case ErrorCategory.ai: return Icons.auto_awesome_motion_rounded;
      case ErrorCategory.pdf: return Icons.picture_as_pdf_rounded;
      case ErrorCategory.auth: return Icons.lock_person_rounded;
      case ErrorCategory.generic: return Icons.error_outline_rounded;
    }
  }

  factory AppError.map(dynamic error) {
    // Worker calls say which feature failed; no need to sniff the text.
    if (error is EmpyrealApiException) {
      final details = error.toString();
      if (error.isNetwork) return AppError(ErrorCategory.network, technicalDetails: details);
      return switch (error.area) {
        ApiArea.ai => AppError(ErrorCategory.ai, technicalDetails: details),
        ApiArea.pdf => AppError(ErrorCategory.pdf, technicalDetails: details),
        _ => AppError(ErrorCategory.generic, technicalDetails: details),
      };
    }

    final technical = error.toString().toLowerCase();

    if (technical.contains('quota') || technical.contains('limit') || technical.contains('credits') || technical.contains('429')) {
      return AppError(ErrorCategory.quota, technicalDetails: error.toString());
    }
    
    if (technical.contains('socket') || technical.contains('host') || technical.contains('connection') || technical.contains('network')) {
      return AppError(ErrorCategory.network, technicalDetails: error.toString());
    }

    if (technical.contains('ai') || technical.contains('gemini') || technical.contains('safety') || technical.contains('model')) {
      return AppError(ErrorCategory.ai, technicalDetails: error.toString());
    }

    if (technical.contains('pdf') || technical.contains('printing') || technical.contains('layout')) {
      return AppError(ErrorCategory.pdf, technicalDetails: error.toString());
    }

    if (technical.contains('auth') || technical.contains('permission') || technical.contains('unauthorized')) {
      return AppError(ErrorCategory.auth, technicalDetails: error.toString());
    }

    return AppError(ErrorCategory.generic, technicalDetails: error.toString());
  }
}
