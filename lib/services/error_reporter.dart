import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:flutter/foundation.dart';

import '../core/utils/app_error.dart';

/// The single place that talks to Crashlytics.
///
/// * Errors a user actually sees are reported once, as non-fatal issues,
///   through [capture] (called by UiUtils, SmartErrorWidget, InlineError and
///   catch sites).
/// * In release builds, debugPrint output becomes Crashlytics breadcrumbs,
///   attached to the next report, to show what led up to it.
/// * Uncaught errors are reported as fatal from main.dart.
class ErrorReporter {
  ErrorReporter._();

  static bool get _enabled => !kDebugMode;

  /// Call once after Firebase.initializeApp().
  static Future<void> init() async {
    await FirebaseCrashlytics.instance.setCrashlyticsCollectionEnabled(_enabled);
    if (!_enabled) return;

    debugPrint = (String? message, {int? wrapWidth}) {
      if (message == null || message.isEmpty) return;
      FirebaseCrashlytics.instance.log(message.length > 300 ? message.substring(0, 300) : message);
    };

    // Tie reports to the (pseudonymous) Firebase uid.
    FirebaseAuth.instance.authStateChanges().listen((user) {
      FirebaseCrashlytics.instance.setUserIdentifier(user?.uid ?? '');
    });
  }

  /// Decides what the user should be told about [error] and reports it if
  /// it is our fault. Network failures are only blamed on the connection
  /// when the device really is offline; otherwise our server failed.
  static Future<AppError> capture(Object error, StackTrace? stack, {String? reason}) async {
    final appError = AppError.map(error);
    if (appError.category == ErrorCategory.network) {
      if (await isOffline()) return appError;
      await record(error, stack, reason: reason ?? 'Server unreachable while online');
      return AppError(ErrorCategory.generic, technicalDetails: appError.technicalDetails, reportable: true);
    }
    if (appError.reportable) await record(error, stack, reason: reason);
    return appError;
  }

  /// Records a non-fatal issue (printed instead in debug builds).
  static Future<void> record(Object error, StackTrace? stack, {String? reason}) async {
    if (_alreadyReported(error)) return;
    final category = AppError.map(error).category.name;
    if (!_enabled) {
      // Can't use debugPrint's override here; this only runs in debug.
      debugPrint('⚠️ [would report] ${reason ?? category}: $error');
      return;
    }
    await FirebaseCrashlytics.instance.recordError(
      error,
      stack ?? StackTrace.current,
      reason: reason ?? 'User saw: $category error',
      information: ['category: $category'],
    );
  }

  static final _reported = Expando<bool>('reported');

  /// The same exception can surface in a provider and again in a widget.
  static bool _alreadyReported(Object error) {
    if (error is String || error is num || error is bool) return false;
    if (_reported[error] == true) return true;
    _reported[error] = true;
    return false;
  }

  static Future<bool> isOffline() async {
    try {
      final results = await Connectivity().checkConnectivity();
      return results.every((r) => r == ConnectivityResult.none);
    } catch (_) {
      return false;
    }
  }
}
