import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:freezed_annotation/freezed_annotation.dart';

part 'document_asset.freezed.dart';
part 'document_asset.g.dart';

enum DocumentType {
  invoice,
  proposal,
  letterhead,
  businessCard,
  logo,
  icon,
  contract,
  receipt, // Added receipt
  other,
}

enum DocumentSource { sent, received }

enum DocumentStatus { draft, signed }

enum PaperSize {
  a4,
  a3,
  a5,
  letter,
  legal,
  executive,
  tabloid,
  continuous,
}

enum AssetPipeline { structural, graphical, pdf }

@freezed
abstract class DocumentAsset with _$DocumentAsset {
  const factory DocumentAsset({
    required String id,
    required String portfolioId,
    required String userId,
    required String title,
    required DocumentType type,
    required AssetPipeline pipeline,
    @Default(DocumentSource.sent) DocumentSource source,
    // Structural pipeline fields
    String? htmlContent,
    // Graphical pipeline fields
    String? storageUrl,
    // Shared / cache
    String? localCachePath,  // absolute path on device
    String? prompt,          // the original user prompt
    @Default(false) bool isCached,
    required DateTime createdAt,
    DateTime? updatedAt,
    // Template & Formatting
    String? templateId,
    String? aspectRatio,
    String? orientation,
    @Default(PaperSize.a4) PaperSize paperSize,

    // Revision tracking for credit logic
    @Default(0) int revisionCount,

    // Organization & Scanning
    String? folderId,
    String? clientName,
    @Default(false) bool isScanned,
    @Default({}) Map<String, dynamic> metadata,

    // E-Signature
    @Default(DocumentStatus.draft) DocumentStatus status,
    String? signatureBase64,
    DateTime? signedAt,
    Map<String, dynamic>? signatureMetadata,
  }) = _DocumentAsset;

  const DocumentAsset._();

  factory DocumentAsset.fromJson(Map<String, dynamic> json) =>
      _$DocumentAssetFromJson(json);

  factory DocumentAsset.fromFirestore(DocumentSnapshot<Map<String, dynamic>> doc) {
    final data = doc.data()!;
    return DocumentAsset.fromJson({
      ...data,
      'id': doc.id,
      'createdAt': data['createdAt'] is Timestamp 
          ? (data['createdAt'] as Timestamp).toDate().toIso8601String()
          : data['createdAt'],
      'updatedAt': data['updatedAt'] is Timestamp
          ? (data['updatedAt'] as Timestamp).toDate().toIso8601String()
          : data['updatedAt'],
      'signedAt': data['signedAt'] is Timestamp
          ? (data['signedAt'] as Timestamp).toDate().toIso8601String()
          : data['signedAt'],
    });
  }

  Map<String, dynamic> toFirestore() {
    final json = toJson();
    return {
      ...json,
      'createdAt': Timestamp.fromDate(createdAt),
      'updatedAt': updatedAt != null ? Timestamp.fromDate(updatedAt!) : null,
      'signedAt': signedAt != null ? Timestamp.fromDate(signedAt!) : null,
    }..remove('id')..remove('localCachePath')..remove('isCached');
  }

  bool get isStructural => pipeline == AssetPipeline.structural;
  bool get isGraphical => pipeline == AssetPipeline.graphical;
  bool get isPdf => pipeline == AssetPipeline.pdf;
  
  bool get isComplexType => type == DocumentType.proposal || type == DocumentType.contract;
  bool get isSent => source == DocumentSource.sent;
  bool get isReceived => source == DocumentSource.received;
}
