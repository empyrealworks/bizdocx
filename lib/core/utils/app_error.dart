import 'dart:async';
import 'dart:io';

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import '../../l10n/app_localizations.dart';
import '../../services/empyreal_api.dart';
import 'app_exceptions.dart';

enum ErrorCategory {
  network,
  quota,
  ai,
  pdf,
  auth,
  generic,
}

/// What the user is told about an error, and whether we want an alert.
///
/// Policy: only errors the user can act on get a specific message (offline,
/// plan limits, re-sign-in). Everything else gets the reassuring
/// category message ("...our team has been notified") and is reported to
/// Crashlytics by ErrorReporter. Technical details are never shown.
class AppError {
  final ErrorCategory category;

  /// For Crashlytics only; never displayed.
  final String? technicalDetails;

  /// True when this is a fault on our side that we want an alert for.
  final bool reportable;

  AppError(this.category, {this.technicalDetails, bool? reportable})
      : reportable = reportable ??
            !(category == ErrorCategory.quota ||
                category == ErrorCategory.auth ||
                category == ErrorCategory.network);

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
    if (error is AppError) return error;
    final details = error.toString();

    if (error is PlanLimitException) return AppError(ErrorCategory.quota, technicalDetails: details);

    // Worker calls say which feature failed.
    if (error is EmpyrealApiException) {
      if (error.isNetwork) return AppError(ErrorCategory.network, technicalDetails: details);
      return switch (error.area) {
        ApiArea.ai => AppError(ErrorCategory.ai, technicalDetails: details),
        ApiArea.pdf => AppError(ErrorCategory.pdf, technicalDetails: details),
        _ => AppError(ErrorCategory.generic, technicalDetails: details),
      };
    }

    if (error is FirebaseException) {
      switch (error.code) {
        case 'network-request-failed':
        case 'unavailable':
          return AppError(ErrorCategory.network, technicalDetails: details);
        case 'requires-recent-login':
        case 'user-token-expired':
        case 'user-disabled':
          return AppError(ErrorCategory.auth, technicalDetails: details);
        default:
          return AppError(ErrorCategory.generic, technicalDetails: details);
      }
    }

    if (error is SocketException ||
        error is TimeoutException ||
        error is HandshakeException ||
        error is http.ClientException) {
      return AppError(ErrorCategory.network, technicalDetails: details);
    }

    // The PDF pipeline throws plain exceptions mentioning PDF.
    if (details.toLowerCase().contains('pdf')) {
      return AppError(ErrorCategory.pdf, technicalDetails: details);
    }

    return AppError(ErrorCategory.generic, technicalDetails: details);
  }
}
