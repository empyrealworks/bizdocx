// lib/env/env.dart
import 'package:envied/envied.dart';

part 'env.g.dart';

@Envied(path: '.env', obfuscate: true, randomSeed: 42)
abstract class Env {
  /// Base URL of the shared empyreal-api Cloudflare Worker (no trailing /v1).
  @EnviedField(varName: 'EMPYREAL_API_URL')
  static final String empyrealApiUrl = _Env.empyrealApiUrl;

  @EnviedField(varName: 'PDF_ENGINE_URL')
  static final String pdfEngineUrl = _Env.pdfEngineUrl;

  @EnviedField(varName: 'BACKUP_PDF_ENGINE_URL')
  static final String backupPdfEngineUrl = _Env.backupPdfEngineUrl;

  @EnviedField(varName: 'PDF_ENGINE_API_KEY')
  static final String pdfEngineApiKey = _Env.pdfEngineApiKey;

  @EnviedField(varName: 'REVENUECAT_ANDROID_KEY')
  static final String revenueCatAndroidKey = _Env.revenueCatAndroidKey;

  @EnviedField(varName: 'REVENUECAT_IOS_KEY')
  static final String revenueCatIosKey = _Env.revenueCatIosKey;
}
