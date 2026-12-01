import 'dart:io';
import 'package:bizdocx/services/prefs_service.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:uuid/uuid.dart';

import '../core/constants/firestore_paths.dart';
import '../models/business_portfolio.dart';
import '../models/document_asset.dart';
import '../models/document_folder.dart';
import '../models/document_version.dart';
import '../models/user_context.dart';
import '../models/user_profile.dart';
import 'auth_security_service.dart';
import 'empyreal_api.dart';
import '../core/utils/app_exceptions.dart';

class FirebaseService {
  FirebaseService._();
  static final FirebaseService instance = FirebaseService._();

  final _db = FirebaseFirestore.instance;
  final _api = EmpyrealApi.instance;
  final _auth = FirebaseAuth.instance;
  final _uuid = const Uuid();

  String get currentUid => _auth.currentUser!.uid;

  // ── Offline Persistence ──────────────────────────────────────────────────
  static Future<void> initOfflinePersistence() async {
    FirebaseFirestore.instance.settings = const Settings(
      persistenceEnabled: true,
      cacheSizeBytes: Settings.CACHE_SIZE_UNLIMITED,
    );
    debugPrint('[Firestore] Offline persistence enabled.');
  }

  // ── Auth & Profile ───────────────────────────────────────────────────────
  Stream<User?> get authStateChanges => _auth.authStateChanges();
  
  Future<UserCredential> signInAnonymously() async {
    final cred = await _auth.signInAnonymously();
    await ensureProfile(cred.user!);
    return cred;
  }
  
  Future<UserCredential> signInWithEmail(String email, String password) async {
    final cred = await _auth.signInWithEmailAndPassword(email: email, password: password);
    await ensureProfile(cred.user!);
    return cred;
  }

  Future<UserCredential> createAccount({
    required String email,
    required String password,
    required String name,
  }) async {
    final currentUser = _auth.currentUser;
    if (currentUser != null && currentUser.isAnonymous) {
      debugPrint('[Auth] Linking anonymous user to new email account');
      final credential = EmailAuthProvider.credential(email: email, password: password);
      final linkedCred = await currentUser.linkWithCredential(credential);
      await linkedCred.user?.updateDisplayName(name);
      await ensureProfile(linkedCred.user!, name: name);
      return linkedCred;
    }

    final cred = await _auth.createUserWithEmailAndPassword(
        email: email, password: password);
    await cred.user?.updateDisplayName(name);
    await ensureProfile(cred.user!, name: name);
    return cred;
  }

  Future<UserCredential?> signInWithGoogle() async {
    try {
      await GoogleSignIn.instance.initialize(
        clientId: '776742749745-08dos1v3uk0th6e36komovsgk2hq3uqc.apps.googleusercontent.com'
      );
      final googleUser = await GoogleSignIn.instance.authenticate();
      final googleAuth = googleUser.authentication;
      final credential =
      GoogleAuthProvider.credential(idToken: googleAuth.idToken);

      final currentUser = _auth.currentUser;
      if (currentUser != null && currentUser.isAnonymous) {
        debugPrint('[Auth] Linking anonymous user to Google account');
        final linkedCred = await currentUser.linkWithCredential(credential);
        await ensureProfile(linkedCred.user!);
        return linkedCred;
      }

      final cred = await _auth.signInWithCredential(credential);
      await ensureProfile(cred.user!);
      return cred;
    } catch (e) {
      debugPrint('[FirebaseService] Google Sign-In error: $e');
      rethrow;
    }
  }

  Future<void> ensureProfile(User user, {String? name}) async {
    final doc = _db.doc(FirestorePaths.user(user.uid));
    final snap = await doc.get();
    if (!snap.exists) {
      final profile = UserProfile(
        uid: user.uid,
        email: user.email ?? '',
        displayName: name ?? user.displayName,
        createdAt: DateTime.now(),
        subscriptionCredits: 50, // Initial free allowance
        settings: {},
      );
      await doc.set(profile.toFirestore());
      debugPrint('[Profile] Created profile for user ${user.uid}');
    }
  }

  Stream<UserProfile?> watchProfile() {
    return _db
        .doc(FirestorePaths.user(currentUid))
        .snapshots()
        .map((s) => s.exists ? UserProfile.fromFirestore(s) : null);
  }

  Future<UserProfile> fetchProfile() async {
    final snap = await _db.doc(FirestorePaths.user(currentUid)).get();
    if (!snap.exists) {
      throw Exception('Profile not found');
    }
    return UserProfile.fromFirestore(snap);
  }

  Future<void> updateProfile(UserProfile profile) async {
    await _db
        .doc(FirestorePaths.user(profile.uid))
        .set(profile.toFirestore(), SetOptions(merge: true));
  }

  Future<void> updateSettings(Map<String, dynamic> settings) async {
    await _db
        .doc(FirestorePaths.user(currentUid))
        .update({'settings': settings, 'updatedAt': Timestamp.now()});
  }

  // ── Usage Tracking & Credits ─────────────────────────────────────────────
  
  /// Deducts the credits for one generation and returns what was taken, so
  /// it can be given back with [refundUsage] if the user gets nothing.
  Future<UsageCharge> trackUsage({
    required AssetPipeline pipeline,
    DocumentType? type,
    DocumentAsset? existingAsset,
    bool isFinalImage = false,
  }) async {
    final docRef = _db.doc(FirestorePaths.user(currentUid));

    return _db.runTransaction<UsageCharge>((tx) async {
      final snap = await tx.get(docRef);
      if (!snap.exists) throw Exception('User profile not found.');
      
      var profile = UserProfile.fromFirestore(snap);
      final now = DateTime.now();

      int cost = 0;
      if (pipeline == AssetPipeline.structural || pipeline == AssetPipeline.pdf) {
        if (existingAsset == null) {
          cost = CreditCosts.getDocCost(type ?? DocumentType.other);
        } else {
          if (existingAsset.isComplexType && existingAsset.revisionCount < 3) {
            cost = 0;
          } else {
            cost = CreditCosts.minorRevision;
          }
        }
      } else {
        cost = isFinalImage ? CreditCosts.imageFinal : CreditCosts.imageDraft;
      }

      if (profile.totalCredits < cost) {
        throw PlanLimitException('Insufficient credits. Need $cost, have ${profile.totalCredits}. Please top up.');
      }

      int subBalance = profile.subscriptionCredits;
      int topBalance = profile.topUpCredits;

      final fromSubscription = subBalance >= cost ? cost : subBalance;
      final fromTopUp = cost - fromSubscription;
      subBalance -= fromSubscription;
      topBalance -= fromTopUp;

      profile = profile.copyWith(
        subscriptionCredits: subBalance,
        topUpCredits: topBalance,
        updatedAt: now,
      );
      
      tx.update(docRef, profile.toFirestore());
      
      String? revisedAssetPath;
      if (existingAsset != null && pipeline == AssetPipeline.structural) {
         final assetRef = _db.doc(FirestorePaths.document(currentUid, existingAsset.portfolioId, existingAsset.id));
         tx.update(assetRef, {'revisionCount': existingAsset.revisionCount + 1});
         revisedAssetPath = assetRef.path;
      }
      return UsageCharge(
        fromSubscription: fromSubscription,
        fromTopUp: fromTopUp,
        revisedAssetPath: revisedAssetPath,
      );
    });
  }

  /// Gives back a [trackUsage] charge when the generation failed or was
  /// cancelled, to the same credit buckets it came from.
  Future<void> refundUsage(UsageCharge charge) async {
    if (charge.total == 0 && charge.revisedAssetPath == null) return;
    final batch = _db.batch();
    if (charge.total > 0) {
      batch.update(_db.doc(FirestorePaths.user(currentUid)), {
        'subscriptionCredits': FieldValue.increment(charge.fromSubscription),
        'topUpCredits': FieldValue.increment(charge.fromTopUp),
        'updatedAt': Timestamp.now(),
      });
    }
    if (charge.revisedAssetPath != null) {
      batch.update(_db.doc(charge.revisedAssetPath!), {'revisionCount': FieldValue.increment(-1)});
    }
    await batch.commit();
  }

  Future<void> processSubscriptionChange({
    required UserTier newTier,
    required DateTime purchaseDate,
    DateTime? expiryDate,
  }) async {
    final docRef = _db.doc(FirestorePaths.user(currentUid));
    debugPrint('[Subscription] Processing change to ${newTier.name} (Purchase Date: $purchaseDate)');

    await _db.runTransaction((tx) async {
      final snap = await tx.get(docRef);
      if (!snap.exists) {
        debugPrint('[Subscription] ABORT: Profile not found in Firestore.');
        return;
      }
      
      final profile = UserProfile.fromFirestore(snap);
      final now = DateTime.now();
      
      // Credit grant rule: only if this specific purchase (period) hasn't been credited yet
      bool shouldGrantCredits = profile.lastCreditReset == null || 
                                purchaseDate.isAfter(profile.lastCreditReset!);

      if (!shouldGrantCredits) {
        debugPrint('[Subscription] No credit grant needed (already processed). Updating tier/expiry only.');
        tx.update(docRef, {
          'tier': newTier.name, // Enum.name is used for string-indexed enums
          'subscriptionEndDate': expiryDate != null ? Timestamp.fromDate(expiryDate) : null,
          'updatedAt': Timestamp.now(),
        });
        return;
      }

      final limits = TierLimits.get(newTier);
      
      // Rollover Logic
      int rolledOver = profile.subscriptionCredits;
      if (profile.isFree) rolledOver = 0;
      
      if (rolledOver > limits.rolloverCap) {
        rolledOver = limits.rolloverCap;
      }
      
      int newBalance = rolledOver + limits.monthlyAllowance;
      if (newBalance > limits.rolloverCap) {
        newBalance = limits.rolloverCap;
      }

      debugPrint('[Subscription] GRANTING CREDITS: $rolledOver (rollover) + ${limits.monthlyAllowance} (allowance) = $newBalance');

      final updated = profile.copyWith(
        tier: newTier,
        subscriptionCredits: newBalance,
        lastCreditReset: purchaseDate,
        subscriptionEndDate: expiryDate,
        updatedAt: now,
      );
      
      tx.update(docRef, updated.toFirestore());
    });
  }

  Future<void> addTopUpCredits(int amount) async {
    final docRef = _db.doc(FirestorePaths.user(currentUid));
    debugPrint('[Top-Up] Adding $amount credits to top-up wallet.');
    await _db.runTransaction((tx) async {
      final snap = await tx.get(docRef);
      if (!snap.exists) return;
      final profile = UserProfile.fromFirestore(snap);
      tx.update(docRef, {
        'topUpCredits': profile.topUpCredits + amount, 
        'updatedAt': Timestamp.now()
      });
    });
  }

  Future<void> sendPasswordReset(String email) =>
      _auth.sendPasswordResetEmail(email: email);

  Future<void> sendEmailVerification() async {
    await _auth.currentUser?.sendEmailVerification();
  }

  bool get isEmailVerified => _auth.currentUser?.emailVerified ?? false;

  bool get isAnonymous => _auth.currentUser?.isAnonymous ?? false;

  Future<void> reloadUser() async {
    await _auth.currentUser?.reload();
  }

  Future<void> signOut() async {
    await _auth.signOut();
    await AuthSecurityService.instance.clearPin();
    await AuthSecurityService.instance.setBiometricsEnabled(false);
    await PrefsService.instance.clearAll();
  }

  Future<void> deleteUserAccount() async {
    final uid = currentUid;
    final user = _auth.currentUser;
    if (user == null) return;

    // Everything the user owns, including folders and version history
    // (subcollections are not removed with their parent document).
    final refs = <DocumentReference>[];
    final portfolios = await _db.collection(FirestorePaths.portfoliosCol(uid)).get();
    for (final p in portfolios.docs) {
      final docs = await _db.collection(FirestorePaths.documentsCol(uid, p.id)).get();
      for (final d in docs.docs) {
        final versions = await _db.collection(FirestorePaths.versionsCol(uid, p.id, d.id)).get();
        refs.addAll(versions.docs.map((v) => v.reference));
        refs.add(d.reference);
      }
      final folders = await _db.collection(FirestorePaths.foldersCol(uid, p.id)).get();
      refs.addAll(folders.docs.map((f) => f.reference));
      refs.add(_db.doc(FirestorePaths.userContextDoc(uid, p.id)));
      refs.add(p.reference);
    }
    refs.add(_db.doc(FirestorePaths.user(uid)));

    // Firestore batches are capped at 500 writes.
    for (var i = 0; i < refs.length; i += 450) {
      final batch = _db.batch();
      for (final ref in refs.skip(i).take(450)) {
        batch.delete(ref);
      }
      await batch.commit();
    }

    try {
      await _api.deleteAllMyFiles();
    } catch (e) {
      debugPrint('[FirebaseService] Storage deletion warning: $e');
    }

    await user.delete();
  }

  // ── Portfolio CRUD ────────────────────────────────────────────────────────
  Stream<List<BusinessPortfolio>> watchPortfolios() {
    return _db
        .collection(FirestorePaths.portfoliosCol(currentUid))
        .orderBy('createdAt', descending: true)
        .snapshots()
        .map((s) => s.docs.map(BusinessPortfolio.fromFirestore).toList());
  }

  Future<BusinessPortfolio> createPortfolio({
    required String name,
    String description = '',
    String mission = '',
    List<String> brandColors = const [],
    String targetAudience = '',
    String businessAddress = '',
    String businessEmail = '',
    String businessPhone = '',
    String website = '',
    String country = 'Nigeria',
    String defaultCurrency = 'NGN',
  }) async {
    final uid = currentUid;
    final profile = await fetchProfile();
    final limits = TierLimits.get(profile.tier);
    final countSnap = await _db.collection(FirestorePaths.portfoliosCol(uid)).count().get();
    if ((countSnap.count ?? 0) >= limits.maxWorkspaces) {
      throw PlanLimitException('Workspace limit reached for your tier (${profile.tier.name.toUpperCase()}). Please upgrade to add more.');
    }

    final id = _uuid.v4();
    final now = DateTime.now();
    final portfolio = BusinessPortfolio(
      id: id,
      userId: uid,
      name: name,
      description: description,
      mission: mission,
      brandColors: brandColors,
      targetAudience: targetAudience,
      businessAddress: businessAddress,
      businessEmail: businessEmail,
      businessPhone: businessPhone,
      website: website,
      country: country,
      defaultCurrency: defaultCurrency,
      createdAt: now,
    );
    await _db
        .doc(FirestorePaths.portfolio(uid, id))
        .set(portfolio.toFirestore());

    final ctx = UserContext(
      userId: uid,
      portfolioId: id,
      companyName: name,
      mission: mission,
      brandColors: brandColors,
      targetAudience: targetAudience,
      businessAddress: businessAddress,
      businessEmail: businessEmail,
      businessPhone: businessPhone,
      website: website,
      country: country,
      defaultCurrency: defaultCurrency,
      lastUpdated: now,
    );
    await _db
        .doc(FirestorePaths.userContextDoc(uid, id))
        .set(ctx.toFirestore());

    return portfolio;
  }

  Future<void> updatePortfolio(BusinessPortfolio portfolio) async {
    final uid = currentUid;
    final batch = _db.batch();
    batch.update(
      _db.doc(FirestorePaths.portfolio(uid, portfolio.id)),
      {...portfolio.toFirestore(), 'updatedAt': Timestamp.now()},
    );
    batch.update(
      _db.doc(FirestorePaths.userContextDoc(uid, portfolio.id)),
      {
        'companyName': portfolio.name,
        'mission': portfolio.mission,
        'brandColors': portfolio.brandColors,
        'targetAudience': portfolio.targetAudience,
        'businessAddress': portfolio.businessAddress,
        'businessEmail': portfolio.businessEmail,
        'businessPhone': portfolio.businessPhone,
        'website': portfolio.website,
        'country': portfolio.country,
        'defaultCurrency': portfolio.defaultCurrency,
        'lastUpdated': Timestamp.now(),
      },
    );
    await batch.commit();
  }

  Future<void> deletePortfolio(String portfolioId) async {
    final uid = currentUid;
    final batch = _db.batch();
    final docs = await _db
        .collection(FirestorePaths.documentsCol(uid, portfolioId))
        .get();
    for (final doc in docs.docs) {
      batch.delete(doc.reference);
    }
    batch.delete(_db.doc(FirestorePaths.portfolio(uid, portfolioId)));
    await batch.commit();
  }

  // ── Document CRUD ─────────────────────────────────────────────────────────
  Stream<List<DocumentAsset>> watchDocuments(String portfolioId) {
    return _db
        .collection(FirestorePaths.documentsCol(currentUid, portfolioId))
        .orderBy('createdAt', descending: true)
        .snapshots()
        .map((s) => s.docs.map(DocumentAsset.fromFirestore).toList());
  }

  Future<DocumentAsset> saveDocumentAsset(DocumentAsset asset) async {
    final uid = currentUid;
    final id = asset.id.isEmpty ? _uuid.v4() : asset.id;
    final doc = asset.copyWith(id: id);
    await _db
        .doc(FirestorePaths.document(uid, asset.portfolioId, id))
        .set(doc.toFirestore());
    await _db.doc(FirestorePaths.portfolio(uid, asset.portfolioId)).update({
      'documentIds': FieldValue.arrayUnion([id]),
      'updatedAt': Timestamp.now(),
    });
    return doc;
  }

  Future<DocumentAsset> updateDocumentAsset(DocumentAsset asset) async {
    final updated = asset.copyWith(updatedAt: DateTime.now());
    await _db
        .doc(FirestorePaths.document(currentUid, asset.portfolioId, asset.id))
        .update({...updated.toFirestore(), 'updatedAt': Timestamp.now()});
    return updated;
  }

  Future<DocumentAsset> duplicateDocumentAsset(DocumentAsset original) async {
    final newId = _uuid.v4();
    final now = DateTime.now();
    final duplicated = original.copyWith(
      id: newId,
      createdAt: now,
      updatedAt: now,
      revisionCount: 0,
      title: '${original.title} (Copy)',
      isCached: false,
      localCachePath: null,
      status: DocumentStatus.draft,
      signatureBase64: null,
      signedAt: null,
      signatureMetadata: null,
    );

    await saveDocumentAsset(duplicated);
    
    // Also duplicate the version history (v1)
    await saveDocumentVersion(
      asset: duplicated,
      versionNumber: 1,
      label: 'Original (Duplicated)',
    );

    return duplicated;
  }

  Future<void> deleteDocumentAsset(DocumentAsset asset) async {
    final uid = currentUid;
    await _db
        .doc(FirestorePaths.document(uid, asset.portfolioId, asset.id))
        .delete();
    if (asset.isGraphical && asset.storageUrl != null) {
      await _deleteByUrl(asset.storageUrl!);
    }
    await _db.doc(FirestorePaths.portfolio(uid, asset.portfolioId)).update({
      'documentIds': FieldValue.arrayRemove([asset.id]),
      'updatedAt': Timestamp.now(),
    });
  }

  // ── Folder CRUD ───────────────────────────────────────────────────────────

  Stream<List<DocumentFolder>> watchFolders(String portfolioId) {
    return _db
        .collection(FirestorePaths.foldersCol(currentUid, portfolioId))
        .orderBy('createdAt', descending: false)
        .snapshots()
        .map((s) => s.docs.map(DocumentFolder.fromFirestore).toList());
  }

  Future<DocumentFolder> saveFolder(DocumentFolder folder) async {
    final uid = currentUid;
    final id = folder.id.isEmpty ? _uuid.v4() : folder.id;
    final doc = folder.copyWith(id: id);
    await _db
        .doc(FirestorePaths.folder(uid, folder.portfolioId, id))
        .set(doc.toFirestore());
    return doc;
  }

  Future<void> deleteFolder(DocumentFolder folder) async {
    final uid = currentUid;
    final batch = _db.batch();
    
    // Deleting a folder unsets it from all documents
    final docs = await _db
        .collection(FirestorePaths.documentsCol(uid, folder.portfolioId))
        .where('folderId', isEqualTo: folder.id)
        .get();
        
    for (var doc in docs.docs) {
      batch.update(doc.reference, {'folderId': null});
    }
    
    batch.delete(_db.doc(FirestorePaths.folder(uid, folder.portfolioId, folder.id)));
    await batch.commit();
  }

  Future<void> renameFolder(DocumentFolder folder, String newName) async {
    await _db
        .doc(FirestorePaths.folder(currentUid, folder.portfolioId, folder.id))
        .update({'name': newName});
  }

  // ── Batch Operations ──────────────────────────────────────────────────────

  Future<void> batchMoveDocuments({
    required String portfolioId,
    required List<String> documentIds,
    String? targetFolderId,
  }) async {
    final uid = currentUid;
    final batch = _db.batch();
    
    for (var id in documentIds) {
      batch.update(
        _db.doc(FirestorePaths.document(uid, portfolioId, id)),
        {'folderId': targetFolderId},
      );
    }
    await batch.commit();
  }

  Future<void> batchDeleteDocuments(List<DocumentAsset> assets) async {
    final uid = currentUid;
    final batch = _db.batch();
    
    for (var asset in assets) {
      batch.delete(_db.doc(FirestorePaths.document(uid, asset.portfolioId, asset.id)));
      batch.update(_db.doc(FirestorePaths.portfolio(uid, asset.portfolioId)), {
        'documentIds': FieldValue.arrayRemove([asset.id]),
        'updatedAt': Timestamp.now(),
      });
      // Storage deletion handled separately as batch doesn't support it
      if (asset.isGraphical && asset.storageUrl != null) {
        await _deleteByUrl(asset.storageUrl!);
      }
    }
    await batch.commit();
  }

  // ── Version History ───────────────────────────────────────────────────────

  Stream<List<DocumentVersion>> watchVersions({
    required String portfolioId,
    required String documentId,
  }) {
    return _db
        .collection(
        FirestorePaths.versionsCol(currentUid, portfolioId, documentId))
        .orderBy('versionNumber', descending: true)
        .snapshots()
        .map((s) => s.docs
        .map((d) => DocumentVersion.fromFirestore(
        d as DocumentSnapshot<Map<String, dynamic>>))
        .toList());
  }

  Future<int> getNextVersionNumber(
      String portfolioId, String documentId) async {
    final snap = await _db
        .collection(FirestorePaths.versionsCol(
        currentUid, portfolioId, documentId))
        .count()
        .get();
    return (snap.count ?? 0) + 1;
  }

  Future<DocumentVersion> saveDocumentVersion({
    required DocumentAsset asset,
    required int versionNumber,
    String? refinementPrompt,
    String? label,
  }) async {
    final uid = currentUid;
    final vid = _uuid.v4();
    final version = DocumentVersion(
      id: vid,
      documentId: asset.id,
      portfolioId: asset.portfolioId,
      userId: uid,
      htmlContent: asset.isStructural ? asset.htmlContent! : '',
      imageUrl: asset.isGraphical ? asset.storageUrl : null,
      versionNumber: versionNumber,
      refinementPrompt: refinementPrompt,
      label: label,
      createdAt: DateTime.now(),
    );
    await _db
        .doc(FirestorePaths.version(
        uid, asset.portfolioId, asset.id, vid))
        .set(version.toFirestore());
    debugPrint('[Versions] Saved v$versionNumber for ${asset.id}');
    return version;
  }

  Future<DocumentAsset> restoreDocumentVersion({
    required DocumentAsset currentAsset,
    required DocumentVersion version,
  }) async {
    final restored = currentAsset.copyWith(
      htmlContent: currentAsset.isStructural ? version.htmlContent : currentAsset.htmlContent,
      storageUrl: currentAsset.isGraphical ? version.imageUrl : currentAsset.storageUrl,
      updatedAt: DateTime.now(),
      isCached: false,
    );
    return updateDocumentAsset(restored);
  }

  // ── UserContext ───────────────────────────────────────────────────────────
  Future<UserContext> fetchContext(String portfolioId) async {
    final uid = currentUid;
    final snap = await _db
        .doc(FirestorePaths.userContextDoc(uid, portfolioId))
        .get(const GetOptions(source: Source.serverAndCache));
    if (!snap.exists || snap.data() == null) {
      return UserContext.empty(uid, portfolioId);
    }
    return UserContext.fromFirestore(snap);
  }

  Future<void> updateContext(UserContext ctx) async {
    await _db
        .doc(FirestorePaths.userContextDoc(currentUid, ctx.portfolioId))
        .set(ctx.copyWith(lastUpdated: DateTime.now()).toFirestore(),
        SetOptions(merge: true));
  }

  Future<void> appendRecentDocument(
      String portfolioId, String docTitle) async {
    await _db
        .doc(FirestorePaths.userContextDoc(currentUid, portfolioId))
        .update({
      'recentDocumentTitles': FieldValue.arrayUnion([docTitle]),
      'lastUpdated': Timestamp.now(),
    });
  }

  // ── Logo Upload ───────────────────────────────────────────────────────────

  Future<String> uploadLogo({
    required File file,
    required String portfolioId,
    String contentType = 'image/png',
  }) async {
    final uid = currentUid;
    final storagePath =
    FirestorePaths.logoPath(uid, portfolioId, 'logo.png');
    final downloadUrl = await uploadAsset(
      file: file,
      storagePath: storagePath,
      contentType: contentType,
    );

    final batch = _db.batch();
    batch.update(_db.doc(FirestorePaths.portfolio(uid, portfolioId)),
        {'logoStoragePath': storagePath, 'updatedAt': Timestamp.now()});
    batch.update(
        _db.doc(FirestorePaths.userContextDoc(uid, portfolioId)),
        {'logoStorageUrl': downloadUrl, 'lastUpdated': Timestamp.now()});
    await batch.commit();

    debugPrint('[Storage] Logo uploaded: $downloadUrl');
    return downloadUrl;
  }

  Future<void> deleteLogo(String portfolioId) async {
    final uid = currentUid;
    try {
      await _api.deleteFile(FirestorePaths.logoPath(uid, portfolioId, 'logo.png'));
    } catch (_) {}

    final batch = _db.batch();
    batch.update(_db.doc(FirestorePaths.portfolio(uid, portfolioId)), {
      'logoStoragePath': FieldValue.delete(),
      'updatedAt': Timestamp.now(),
    });
    batch.update(_db.doc(FirestorePaths.userContextDoc(uid, portfolioId)), {
      'logoStorageUrl': FieldValue.delete(),
      'lastUpdated': Timestamp.now(),
    });
    await batch.commit();
  }

  Future<String> uploadContextAsset({
    required File file,
    required String portfolioId,
    required String filename,
    String? contentType,
  }) async {
    final uid = currentUid;
    final storagePath =
    FirestorePaths.uploadedAssetPath(uid, portfolioId, filename);
    final downloadUrl = await uploadAsset(
        file: file, storagePath: storagePath, contentType: contentType);

    await _db
        .doc(FirestorePaths.userContextDoc(uid, portfolioId))
        .update({
      'uploadedAssetStoragePaths': FieldValue.arrayUnion([downloadUrl]),
      'lastUpdated': Timestamp.now(),
    });

    return downloadUrl;
  }

  Future<void> removeContextAsset({
    required String portfolioId,
    required String assetUrl,
  }) async {
    await _deleteByUrl(assetUrl);
    await _db
        .doc(FirestorePaths.userContextDoc(currentUid, portfolioId))
        .update({
      'uploadedAssetStoragePaths': FieldValue.arrayRemove([assetUrl]),
      'lastUpdated': Timestamp.now(),
    });
  }

  // ── Storage ───────────────────────────────────────────────────────────────
  Future<String> uploadAsset({
    required File file,
    required String storagePath,
    String? contentType,
  }) async {
    return _api.uploadFile(
      path: storagePath,
      file: file,
      contentType: contentType ?? 'application/octet-stream',
    );
  }

  Future<void> deleteStorageAsset(String storagePath) async {
    try { await _api.deleteFile(storagePath); } catch (_) {}
  }

  /// Best-effort delete of a file by its download URL. Legacy Firebase
  /// Storage URLs are skipped: that bucket is no longer reachable.
  Future<void> _deleteByUrl(String url) async {
    final path = EmpyrealApi.pathFromUrl(url);
    if (path == null) return;
    try { await _api.deleteFile(path); } catch (_) {}
  }
}

/// Credits taken by one [FirebaseService.trackUsage] call.
class UsageCharge {
  const UsageCharge({required this.fromSubscription, required this.fromTopUp, this.revisedAssetPath});

  final int fromSubscription;
  final int fromTopUp;

  /// Document whose revision counter was bumped, to undo on refund.
  final String? revisedAssetPath;

  int get total => fromSubscription + fromTopUp;
}
