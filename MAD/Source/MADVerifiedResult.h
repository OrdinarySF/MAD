//
//  MADVerifiedResult.h
//  MAD
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Engine-internal verified-result handle and connection factory (R1.0D2B).
//
//  A verified result selects and pins one coherent receipt v3 publication
//  under the shared publication lock, validates its metadata against
//  independently supplied evidence, verifies the exact retained-map bytes and
//  finalized row-database bytes of the selected entries, and exposes SQLite
//  connections/enumerators only through leases bound to those verified bytes
//  (descriptor-bound POSIX connections or an owner-private verified snapshot).
//
//  This is an internal engine component.  Production writers still emit v1/v2
//  receipts, ordinary readers still refuse v3 receipts, and no CLI/serve/UI
//  consumption contract is changed here (R1.0D3).  A normal pathname open
//  never inherits verified status.
//

#ifndef MAD_MADVerifiedResult_h
#define MAD_MADVerifiedResult_h

#import <Foundation/Foundation.h>
#import <MAD/MADReceiptV3.h>

NS_ASSUME_NONNULL_BEGIN

@class MADDataTableFast, MADReportExportSource;

FOUNDATION_EXPORT NSString * const MADVerifiedResultErrorDomain;

/// Keys in MADVerifiedResultErrorDomain errors.  Values are opaque diagnostic
/// tokens or generation/publication identifiers; never credentials, parameter
/// values, raw endpoints or row values.
FOUNDATION_EXPORT NSString * const MADVerifiedResultFailureCategoryErrorKey;
FOUNDATION_EXPORT NSString * const MADVerifiedResultReasonErrorKey;
FOUNDATION_EXPORT NSString * const MADVerifiedResultEntryGenerationErrorKey;
FOUNDATION_EXPORT NSString * const MADVerifiedResultVerificationStateErrorKey;

typedef NS_ENUM(NSInteger, MADVerifiedResultErrorCode) {
	MADVerifiedResultErrorCancelled = 1,
	MADVerifiedResultErrorReceiptUnavailable,
	MADVerifiedResultErrorReceiptInvalid,
	MADVerifiedResultErrorUnsupportedPublication,
	MADVerifiedResultErrorVerificationEvidenceUnavailable,
	MADVerifiedResultErrorDefinitionIncompatible,
	MADVerifiedResultErrorContextIncompatible,
	MADVerifiedResultErrorStructuralDamage,
	MADVerifiedResultErrorContentDigestMismatch,
	MADVerifiedResultErrorUnverifiedHistorical,
	MADVerifiedResultErrorDatabaseInUse,
	MADVerifiedResultErrorPublicationChanged,
	MADVerifiedResultErrorInvalidated,
	MADVerifiedResultErrorAdapterUnavailable,
	MADVerifiedResultErrorPermission,
	MADVerifiedResultErrorIO,
	MADVerifiedResultErrorInvalidRequest,
	MADVerifiedResultErrorCloseTimedOut,
};

/// Adapter used to bind SQLite consumption to verified row-database bytes.
typedef NS_ENUM(NSInteger, MADVerifiedResultAdapter) {
	/// Descriptor-bound POSIX connections where supported, otherwise an
	/// owner-private verified snapshot.
	MADVerifiedResultAdapterAutomatic = 0,
	/// Descriptor-bound POSIX connections only; refuses where unavailable.
	MADVerifiedResultAdapterDescriptorPath = 1,
	/// Owner-private verified snapshot copy for every verified row entry.
	MADVerifiedResultAdapterPrivateSnapshot = 2,
};

/// Independently supplied current facts compared with the receipt v3 metadata.
/// Nil fields mean the evidence is unavailable: the handle must refuse with
/// `verification_evidence_unavailable` rather than fabricate or take the
/// receipt's own claims as corroboration.  A complete verified open currently
/// requires all execution-definition, execution-context, source, node-plan and
/// parameter facts; execution-definition/context/source identity capture is a
/// future writer/consumer boundary (D3/D4) and is supplied explicitly by the
/// engine caller.
@interface MADVerifiedResultEvidence : NSObject

@property (nonatomic, readonly, copy, nullable) NSString *executionDefinitionDigest;
@property (nonatomic, readonly, copy, nullable) NSString *executionContextKeyId;
@property (nonatomic, readonly, copy, nullable) NSString *executionContextBinding;
@property (nonatomic, readonly, copy, nullable) NSArray<MADReceiptV3Source *> *expectedSources;
@property (nonatomic, readonly, copy, nullable) NSArray<NSString *> *requiredNodeIdentifiers;
/// NSNumber boolean: YES when the definition declares parameters, NO otherwise.
@property (nonatomic, readonly, copy, nullable) NSNumber *parameterDeclared;
@property (nonatomic, readonly, copy, nullable) NSString *parameterDeclarationDigest;
@property (nonatomic, readonly, nullable) MADReceiptV3Fingerprint *parameterValueFingerprint;
/// Optional current saved-document revision (provenance warning only).
@property (nonatomic, readonly, copy, nullable) NSString *currentDocumentRevisionSha256;

- (instancetype)initWithExecutionDefinitionDigest:(nullable NSString *)executionDefinitionDigest
							executionContextKeyId:(nullable NSString *)executionContextKeyId
						 executionContextBinding:(nullable NSString *)executionContextBinding
								   expectedSources:(nullable NSArray<MADReceiptV3Source *> *)expectedSources
						  requiredNodeIdentifiers:(nullable NSArray<NSString *> *)requiredNodeIdentifiers
								parameterDeclared:(nullable NSNumber *)parameterDeclared
					   parameterDeclarationDigest:(nullable NSString *)parameterDeclarationDigest
					   parameterValueFingerprint:(nullable MADReceiptV3Fingerprint *)parameterValueFingerprint
					   currentDocumentRevision:(nullable NSString *)currentDocumentRevisionSha256 NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

/// Captures only facts available without the future execution-definition,
/// execution-context and source-identity capture boundaries.  The returned
/// evidence leaves those facts nil and therefore cannot by itself grant
/// verification.
+ (MADVerifiedResultEvidence *)evidenceCapturingDocumentRevision:(nullable NSString *)documentRevisionSha256
												parameterDeclared:(nullable NSNumber *)parameterDeclared
									   parameterDeclarationDigest:(nullable NSString *)parameterDeclarationDigest
									   parameterValueFingerprint:(nullable MADReceiptV3Fingerprint *)parameterValueFingerprint;

@end

/// Selection and verification options.  The default selects the root entry of
/// the current publication with automatic adapter selection.
@interface MADVerifiedResultOptions : NSObject
@property (nonatomic) MADVerifiedResultAdapter adapter;
/// When non-nil the selected receipt must carry this publicationId; a
/// different current publication is refused, never silently substituted.
@property (nonatomic, copy, nullable) NSString *expectedPublicationId;
/// Optional exact generation expectations keyed by canonical query identifier
/// ("0" for root).  A missing identifier or a different generation refuses.
@property (nonatomic, copy, nullable) NSDictionary<NSString *, NSString *> *expectedGenerationsByQueryIdentifier;
/// Query identifiers whose entries are content-verified for row consumption.
/// Nil or empty means the root entry ("0") only.
@property (nonatomic, copy, nullable) NSArray<NSString *> *selectedQueryIdentifiers;
/// Passed to MADPublicationLock; < 0 uses the default timeout.
@property (nonatomic) NSTimeInterval lockTimeout;
/// Bounded wait for dependent leases during close/invalidation.
@property (nonatomic) NSTimeInterval closeTimeout;
@end

/// Immutable description of one verified publication entry.  Whole-publication
/// metadata validation covers every entry's retained map; row content
/// verification is per entry and reported only by `rowContentVerified`.
@interface MADVerifiedResultEntry : NSObject
@property (nonatomic, readonly, copy) NSString *queryIdentifier;
@property (nonatomic, readonly, copy) NSString *generation;
@property (nonatomic, readonly, copy) NSString *rowFile;
@property (nonatomic, readonly, copy) NSString *columnMapFile;
@property (nonatomic, readonly) uint64_t rowCount;
@property (nonatomic, readonly, copy) NSArray<MADReceiptV3Column *> *columns;
/// YES only after the exact row-database bytes were streamed and matched the
/// receipt integrity digest/length for this entry's verified epoch.
@property (nonatomic, readonly) BOOL rowContentVerified;
/// The exact verified retained-map bytes (nil for an entry whose row was never
/// verified and whose map bytes were not retained after whole-publication
/// metadata validation).
@property (nonatomic, readonly, copy, nullable) NSData *verifiedColumnMapData;
@property (nonatomic, readonly, copy, nullable) NSString *observedRowFileSha256;
@property (nonatomic, readonly) uint64_t observedRowFileBytes;
@property (nonatomic, readonly, copy, nullable) NSString *observedColumnMapSha256;
@property (nonatomic, readonly) uint64_t observedColumnMapBytes;
@end

@interface MADVerifiedResult : NSObject

@property (nonatomic, readonly, copy) NSString *publicationId;
/// Root generation token.
@property (nonatomic, readonly, copy) NSString *generation;
@property (nonatomic, readonly, copy) NSString *metadataSha256;
@property (nonatomic, readonly) MADReceiptV3VerificationState verificationState;
@property (nonatomic, readonly, copy) NSString *verificationStateToken;
@property (nonatomic, readonly) BOOL metadataValidated;
@property (nonatomic, readonly) BOOL wholePublicationMapsVerified;
@property (nonatomic, readonly, copy) NSArray<NSString *> *warnings;
@property (nonatomic, readonly) MADReceiptV3CheckedFacts checkedFacts;
/// The adapter that actually bound the verified row bytes.
@property (nonatomic, readonly) MADVerifiedResultAdapter adapterUsed;
/// Non-nil when the verified private snapshot fallback is in use; owned by the
/// handle and removed on close/invalidation after all leases end.
@property (nonatomic, readonly, copy, nullable) NSURL *snapshotDirectoryURL;
/// Entry generations whose row content is currently verified.
@property (nonatomic, readonly, copy) NSArray<NSString *> *rowContentVerifiedEntryGenerations;
@property (nonatomic, readonly) BOOL isClosed;
@property (nonatomic, readonly) BOOL isInvalidated;
/// Cumulative verification work for diagnostics/benchmarking.
@property (nonatomic, readonly) uint64_t totalMapBytesVerified;
@property (nonatomic, readonly) uint64_t totalRowBytesVerified;
@property (nonatomic, readonly) uint64_t totalSnapshotBytesCopied;
/// Current/peak retained map-budget usage for diagnostics; bounded by the
/// configured retained-map limit and reset to zero after cleanup.
@property (nonatomic, readonly) uint64_t retainedMapBytes;
@property (nonatomic, readonly) uint64_t peakRetainedMapBytes;
/// Number of outstanding consumer/connection leases and bound connections.
@property (nonatomic, readonly) NSUInteger activeLeaseCount;
@property (nonatomic, readonly) NSUInteger leasedConnectionCount;
@property (nonatomic, readonly) NSUInteger pendingConnectionCount;
@property (nonatomic, readonly) BOOL hasActivePins;

/// Selects, pins, verifies and returns a handle for a receipt v3 publication.
/// Expensive digest work runs outside the publication lock; the selected
/// entries are revalidated before the handle is returned.  Returns nil and
/// fills `error` on refusal, cancellation or missing evidence.  `error` may be
/// NULL; transitions never depend on the error slot.
+ (nullable instancetype)openVerifiedResultInCacheDirectory:(NSURL *)cacheDirectory
												   evidence:(MADVerifiedResultEvidence *)evidence
													options:(nullable MADVerifiedResultOptions *)options
											   cancellation:(nullable BOOL (^)(void))cancellation
													  error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// The immutable verified metadata for any entry of the publication.  Returns
/// nil for an unknown identifier; rowContentVerified is NO until that entry's
/// row bytes have been verified.
- (nullable MADVerifiedResultEntry *)entryForQueryIdentifier:(NSString *)queryIdentifier;
- (nullable MADVerifiedResultEntry *)entryForGeneration:(NSString *)generation;

/// Freshly verifies selected entries (all row-content-verified entries when
/// `queryIdentifiers` is nil).  A digest or identity mismatch invalidates the
/// affected entry and its leases.
- (BOOL)verifyFreshForQueryIdentifiers:(nullable NSArray<NSString *> *)queryIdentifiers
								 error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Creates a verified-mode table whose map bytes are the retained verified map
/// buffer and whose every SQLite connection/enumerator goes through this
/// handle.  `fresh` re-verifies the entry's whole-file digest first.
- (nullable MADDataTableFast *)newVerifiedTableForQueryIdentifier:(NSString *)queryIdentifier
										  freshContentVerification:(BOOL)fresh
															error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Creates an export source backed exclusively by a verified table entry
/// (fresh whole-entry verification is performed when the full row stream is
/// acquired).  No independent publication pin or pathname lookup is used.
- (nullable MADReportExportSource *)newVerifiedExportSourceForQueryIdentifier:(NSString *)queryIdentifier
																		error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Identity/epoch revalidation for an operation boundary without a full digest
/// unless `fresh` is YES.
- (BOOL)revalidateEntryForQueryIdentifier:(NSString *)queryIdentifier
									fresh:(BOOL)fresh
									error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Explicitly invalidates the handle: cancels every leased enumerator and
/// connection, refuses further acquisitions, and releases descriptors, snapshot
/// files and pins once dependent resources have closed.  Idempotent.
- (void)invalidateWithReason:(nullable NSString *)reason;

/// Cancels/invalidates outstanding leases, waits within the timeout for them
/// to close, then releases descriptors, snapshot files and pins.  Fails without
/// releasing pins when dependent resources do not close in time.
- (BOOL)closeWithError:(NSError * _Nullable __autoreleasing * _Nullable)error;
- (BOOL)closeWithTimeout:(NSTimeInterval)timeout
			cancellation:(nullable BOOL (^)(void))cancellation
				   error:(NSError * _Nullable __autoreleasing * _Nullable)error;

@end

/// Test-only deterministic coordination (R1.0D2B).  Production never sets this
/// callback.  Tests may install a block invoked synchronously at named
/// verification stages (for example `map_hashed_before_parse`,
/// `row_open_before_hash`, `row_hashed_before_store`) to interleave a
/// deterministic file replacement, mutation or cancellation request.  The hook
/// cannot grant verified status or alter results directly; it only coordinates
/// timing.  Pass nil to clear.
FOUNDATION_EXPORT void MADVerifiedResultSetTestInterlock(void (^ _Nullable block)(NSString *stage));

/// Test-only map-limit override (pass 0 for both to restore production defaults
/// of 64 MiB per map and 256 MiB retained in aggregate).  Production never calls
/// this; tests use reduced bounds to exercise boundary success/overflow refusal
/// and bounded peak retention.
FOUNDATION_EXPORT void MADVerifiedResultSetTestMapLimits(uint64_t maximumColumnMapBytes,
														  uint64_t maximumRetainedMapBytes);

/// Test-only deterministic snapshot finalization fault injection: when enabled,
/// the next successful snapshot file close reports failure after the descriptor
/// is actually closed exactly once.  Used to exercise write/finalization error
/// rollback and cleanup.  Production never calls this.
FOUNDATION_EXPORT void MADVerifiedResultSetTestSnapshotCloseFailure(BOOL failNextClose);

NS_ASSUME_NONNULL_END

#endif
