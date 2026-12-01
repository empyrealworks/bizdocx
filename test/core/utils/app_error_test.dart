import 'dart:async';
import 'dart:io';

import 'package:bizdocx/core/utils/app_error.dart';
import 'package:bizdocx/core/utils/app_exceptions.dart';
import 'package:bizdocx/services/empyreal_api.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('AppError mapping', () {
    test('plan limits are shown as quota and not reported', () {
      final e = AppError.map(const PlanLimitException('Workspace limit reached'));
      expect(e.category, ErrorCategory.quota);
      expect(e.reportable, isFalse);
    });

    test('Worker failures map by feature and are reported', () {
      final ai = AppError.map(EmpyrealApiException('rate_limited', 'x', area: ApiArea.ai, statusCode: 429));
      expect(ai.category, ErrorCategory.ai, reason: 'a 429 is not a plan quota');
      expect(ai.reportable, isTrue);
      expect(AppError.map(EmpyrealApiException('pdf_failed', 'x', area: ApiArea.pdf)).category, ErrorCategory.pdf);
      expect(AppError.map(EmpyrealApiException('forbidden', 'x', area: ApiArea.storage)).category, ErrorCategory.generic);
    });

    test('connection failures are network and not reported here', () {
      for (final e in <Object>[
        EmpyrealApiException('network', 'x', area: ApiArea.ai),
        const SocketException('down'),
        TimeoutException('slow'),
        FirebaseAuthException(code: 'network-request-failed'),
      ]) {
        final mapped = AppError.map(e);
        expect(mapped.category, ErrorCategory.network, reason: '$e');
        expect(mapped.reportable, isFalse, reason: '$e');
      }
    });

    test('words like "failed" or "email" no longer read as AI errors', () {
      final e = AppError.map(Exception('Failed to send email'));
      expect(e.category, ErrorCategory.generic);
      expect(e.reportable, isTrue);
    });

    test('re-sign-in is an auth message the user can act on', () {
      final e = AppError.map(FirebaseAuthException(code: 'requires-recent-login'));
      expect(e.category, ErrorCategory.auth);
      expect(e.reportable, isFalse);
    });
  });
}
