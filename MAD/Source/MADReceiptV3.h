//
//  MADReceiptV3.h
//  MAD
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Receipt version 3 metadata representation and validation (R1.0D2A).
//
//  This component parses, represents, validates and canonically serializes the
//  receipt v3 metadata contract defined by
//  docs/project/design/MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md revision 3
//  and docs/project/design/MAD_RECEIPT_V3_SCHEMA.json.  It is metadata
//  infrastructure only:
//
//    * It does not publish, write or consume receipt v3 publications in any
//      production path.  Existing writers still emit v1/v2 and existing
//      readers refuse a v3 generation receipt as an unsupported version.
//    * It does not open row databases or retained maps, does not hash file
//      bytes and does not implement verified-result ownership.  Map marker and
//      observed map digest facts are supplied by the caller (or by tests);
//      D2B supplies them from verified map bytes and owns the verified row
//      connection factory.
//    * A successful metadata validation never claims that row database
//      contents, retained map bytes, execution context or other external facts
//      were checked unless the corresponding expectation evidence was supplied
//      and the supplied check passed.  The result's `checkedFacts` records
//      completed checks that satisfied their applicable policy; failed,
//      unavailable or incomplete comparisons do not set their bit, and
//      warning-bearing bits do not imply exact identity equality.
//    * The integrity objective is accidental corruption, inconsistent metadata
//      and incorrect association.  It does not establish authenticity,
//      adversarial tamper resistance, power-loss durability or a historical
//      snapshot format.
//
//  Validation order (design §5.6):
//
//    1. Strict UTF-8/JSON parse, duplicate-key rejection, exact canonical
//       integer values (no fractions/exponents/negative zero/out-of-range
//       integers, no booleans or nulls), no BOM.
//    2. Envelope and unsupported-construct checks: receipt version,
//       rowStorage, integrityAlgorithm, requiredCapabilities, column type
//       tokens, and future scheme/algorithm/scope tokens.
//    3. Exact schema/field shape validation.
//    4. Publication state (a persisted receipt must be committed).
//    5. Canonical metadata digest (`metadataSha256`).
//    6. Internally checkable semantics: capability sorting and baseline,
//       timestamp calendar validity and `executedAt <= publishedAt`, unique
//       IDs/generations/files, node key/queryIdentifier/name relationships,
//       publication/execution/generation identity separation, source keyId
//       equality with the receipt's own executionContext keyId, ordered column
//       keys/encodings and scale only on Decimal/Number.
//    7. Contextual checks against supplied expectations (validate API only):
//       parameter presence/binding, execution definition, execution context
//       keyId/binding, declared source list and opaque identities, node plan
//       completeness, retained map markers and observed map digest/length
//       associations, optional auxiliary stable-map marker and document
//       revision provenance warning.
//
//  Internal contradictions in the receipt (for example a `sources[].identity`
//  keyId different from the receipt's own `executionContext.keyId`) are
//  `inconsistent_metadata`.  A coherent receipt whose required execution
//  context differs from independently supplied current context is
//  `context_incompatible`.  Malformed receipt metadata, unavailable
//  verification evidence, incompatible context and (later, D2B) confirmed
//  content corruption are distinct outcomes.
//
//  Errors follow docs/project/design/MAD_ERROR_AND_NULLABILITY.md.  Nil for a
//  nonnull parameter, malformed expectation objects and malformed map marker
//  initializer arguments are programmer errors and raise
//  NSInvalidArgumentException.  Recoverable parse/validation failures return
//  nil/NO and fill `error` when supplied (`error:NULL` is supported); the
//  failure state is always available through the validation result object and
//  is never conditional on the caller supplying an error slot.  Diagnostics
//  carry field paths, reasons and opaque identifiers only — never raw
//  credentials, parameter values, endpoints, account names or private paths.
//  Known schema members retain precise paths and safe positional indices are
//  preserved; unknown member names and malformed dynamic identifiers are
//  represented by the safe placeholder `<unexpected>` instead of echoing the
//  supplied name.
//

#ifndef MAD_MADReceiptV3_h
#define MAD_MADReceiptV3_h

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const MADReceiptV3ErrorDomain;

/// Keys in an error's userInfo.  All are optional and appear only when
/// applicable; failures always populate at least the reason key.
///
/// NSString: the design's failure category token (for example
/// `malformed_receipt`, `inconsistent_metadata`, `incomplete_publication`,
/// `unsupported_publication`, `context_incompatible`, `definition_incompatible`)
/// when the failure is a receipt-validation refusal.  Absent for unavailable
/// verification evidence and for programmer errors.
FOUNDATION_EXPORT NSString * const MADReceiptV3FailureCategoryErrorKey;
/// NSString: a stable machine reason token describing the specific failure
/// (for example `duplicate_key`, `invalid_utf8`, `number_not_canonical`,
/// `metadata_digest_mismatch`, `unsupported_column_type`,
/// `source_key_mismatch`, `missing_required_nodes`).
FOUNDATION_EXPORT NSString * const MADReceiptV3ReasonErrorKey;
/// NSString: the JSON field path (for example `$.nodes.13.integrity` or
/// `$.columns[2].scale`) or map-marker field name associated with the failure.
/// Never contains receipt values.
FOUNDATION_EXPORT NSString * const MADReceiptV3FieldPathErrorKey;

/// The metadata digest domain separator: UTF-8 bytes of
/// `MAD-RECEIPT-METADATA-V3` followed by exactly one LF (0x0A).  The checksum
/// input is these bytes followed by the canonical metadata payload (no
/// trailing newline).
FOUNDATION_EXPORT NSString * const MADReceiptV3MetadataDomainSeparator;

/// The receipt v3 retained-map marker schema token.
FOUNDATION_EXPORT NSString * const MADReceiptV3MapMarkerSchemaName;

typedef NS_ENUM(NSInteger, MADReceiptV3ErrorCode) {
	/// Strict JSON/UTF-8 lexical parse failure; see the reason token for
	/// `invalid_json`, `invalid_utf8`, `bom`, `duplicate_key`, `invalid_unicode`
	/// or `nesting_too_deep`.  Failure category `malformed_receipt`.
	MADReceiptV3ErrorJSONLexical = 1,
	/// Canonical value rule failure; see the reason token for
	/// `number_not_canonical`, `number_out_of_range` or `unsupported_value_type`.
	/// Failure category `malformed_receipt`.
	MADReceiptV3ErrorCanonicalization = 2,
	/// Missing/unexpected/mistyped receipt field or invalid field format.
	/// Failure category `malformed_receipt`.
	MADReceiptV3ErrorMalformedReceipt = 3,
	/// A known-future version, storage, algorithm, capability, scheme or column
	/// type token is not supported by this build.  Failure category
	/// `unsupported_publication`.
	MADReceiptV3ErrorUnsupportedPublication = 4,
	/// `metadataSha256` does not match the canonical metadata payload.  Failure
	/// category `inconsistent_metadata`.
	MADReceiptV3ErrorMetadataDigestMismatch = 5,
	/// Internally inconsistent metadata or a supplied map/identity association
	/// mismatch.  Failure category `inconsistent_metadata`.
	MADReceiptV3ErrorInconsistentMetadata = 6,
	/// The publication is incomplete (for example a non-committed persisted
	/// publication state or a node required by the execution plan is missing).
	/// Failure category `incomplete_publication`.
	MADReceiptV3ErrorIncompletePublication = 7,
	/// The receipt's execution definition does not match the supplied current
	/// document execution definition.  Failure category `definition_incompatible`.
	MADReceiptV3ErrorDefinitionIncompatible = 8,
	/// The receipt's coherent execution context does not match the supplied
	/// current execution context.  Failure category `context_incompatible`.
	MADReceiptV3ErrorContextIncompatible = 9,
	/// Required external verification evidence (current execution definition,
	/// context, sources, node plan, parameter binding or map observations) was
	/// not supplied.  This is not a receipt failure; the result carries no
	/// failure category and state `verification_evidence_unavailable`.
	MADReceiptV3ErrorVerificationEvidenceUnavailable = 10,
	/// A retained-map `madPublication` marker dictionary is structurally
	/// malformed (missing/unexpected/mistyped fields).  Failure category
	/// `inconsistent_metadata`.
	MADReceiptV3ErrorMalformedMapMarker = 11,
};

/// Failure category tokens from design §5.6.  Only the categories relevant to
/// metadata validation are produced by this component; the remaining values
/// are reserved for D2B/D3 integration (content/structure/historical/cancel)
/// so later stages share one vocabulary without redesign.
typedef NS_ENUM(NSInteger, MADReceiptV3FailureCategory) {
	MADReceiptV3FailureCategoryNone = 0,
	MADReceiptV3FailureCategoryMalformedReceipt = 1,
	MADReceiptV3FailureCategoryInconsistentMetadata,
	MADReceiptV3FailureCategoryIncompletePublication,
	MADReceiptV3FailureCategoryUnsupportedPublication,
	MADReceiptV3FailureCategoryContentDigestMismatch,
	MADReceiptV3FailureCategoryStructuralDamage,
	MADReceiptV3FailureCategoryContextIncompatible,
	MADReceiptV3FailureCategoryDefinitionIncompatible,
	MADReceiptV3FailureCategoryUnverifiedHistorical,
	MADReceiptV3FailureCategoryCancelled,
};

/// Returns the machine token for a failure category, or nil for None.
FOUNDATION_EXPORT NSString * _Nullable MADReceiptV3FailureCategoryToken(MADReceiptV3FailureCategory category);

/// Verification states from design §6.1 plus the documented §5.6 refusal states.
/// A metadata validation can report `metadata_validated` only after all
/// required expectation evidence was supplied and checked; it never reports a
/// structure or content state.  Refusal states (`malformed_receipt`,
/// `inconsistent_metadata`, `incomplete_publication`, `definition_incompatible`)
/// are the §6.1 transition refusal categories; `verification_evidence_unavailable`
/// distinguishes missing external evidence from a defective receipt.
typedef NS_ENUM(NSInteger, MADReceiptV3VerificationState) {
	MADReceiptV3VerificationStateDiscovered = 0,
	MADReceiptV3VerificationStateMetadataValidated,
	MADReceiptV3VerificationStateStructureValidated,
	MADReceiptV3VerificationStateContentUnchecked,
	MADReceiptV3VerificationStateContentVerifying,
	MADReceiptV3VerificationStateContentVerified,
	MADReceiptV3VerificationStateContentInvalid,
	MADReceiptV3VerificationStateUnverifiedHistorical,
	MADReceiptV3VerificationStateUnsupported,
	MADReceiptV3VerificationStateContextIncompatible,
	MADReceiptV3VerificationStateCancelled,
	MADReceiptV3VerificationStateMalformedReceipt,
	MADReceiptV3VerificationStateInconsistentMetadata,
	MADReceiptV3VerificationStateIncompletePublication,
	MADReceiptV3VerificationStateDefinitionIncompatible,
	MADReceiptV3VerificationStateVerificationEvidenceUnavailable,
};

/// Machine token for a verification state (always non-nil).
FOUNDATION_EXPORT NSString *MADReceiptV3VerificationStateToken(MADReceiptV3VerificationState state);

/// Completed checks that satisfied their applicable validation policy.
///
/// A bit is set only after its complete comparison succeeds.  A failed,
/// unavailable or incomplete comparison (including a collection-level check
/// that stops at a later source, node, map marker or map observation) never
/// sets that bit.  Previously completed successful checks remain visible on a
/// failed or evidence-unavailable validation result.  Parse/metadata-digest
/// failure sets `MADReceiptV3CheckedFactsNone`.
///
/// Warning-bearing bits (`AuxiliaryStableMap`, `DocumentRevision`) are set
/// when the supplied comparison completed under its policy, but do NOT prove
/// exact identity equality; inspect `warnings` for
/// `stale_auxiliary_stable_map` and `presentation_only_revision_difference`.
typedef NS_OPTIONS(NSUInteger, MADReceiptV3CheckedFacts) {
	MADReceiptV3CheckedFactsNone = 0,
	/// Strict parse, envelope/schema, metadata digest and internal semantics all
	/// completed successfully.
	MADReceiptV3CheckedFactsMetadataIntegrity = 1UL << 0,
	/// Execution-definition digest comparison matched.
	MADReceiptV3CheckedFactsExecutionDefinition = 1UL << 1,
	/// Parameter absence matched, or declaration presence, declaration digest and
	/// keyed value fingerprint all matched.
	MADReceiptV3CheckedFactsParameterBinding = 1UL << 2,
	/// Execution-context binding comparison matched.
	MADReceiptV3CheckedFactsExecutionContextBinding = 1UL << 3,
	/// Reported only when a current execution-context keyId was supplied and
	/// matched.
	MADReceiptV3CheckedFactsExecutionContextKeyId = 1UL << 4,
	/// Entire declared source list (count, drivers and opaque identities) matched.
	MADReceiptV3CheckedFactsSources = 1UL << 5,
	/// Entire required node plan matched (no missing or unexpected nodes).
	MADReceiptV3CheckedFactsNodePlan = 1UL << 6,
	/// Every retained-map marker association for every entry matched.
	MADReceiptV3CheckedFactsMapAssociations = 1UL << 7,
	/// Reported only when every entry's map observation supplied an observed map
	/// SHA-256 and byte length and all matched the receipt.
	MADReceiptV3CheckedFactsMapContentIdentity = 1UL << 8,
	/// Reported when an auxiliary stable-map marker observation was supplied and
	/// compared under policy: either exact root agreement when its publicationId
	/// matches, or a confirmed different-publication stale warning.  Does not
	/// imply exact identity equality; inspect `stale_auxiliary_stable_map`.
	MADReceiptV3CheckedFactsAuxiliaryStableMap = 1UL << 9,
	/// Reported when a current document revision was supplied and compared:
	/// equal without warning, or different with the presentation-only warning.
	/// Does not imply exact revision equality; inspect
	/// `presentation_only_revision_difference`.
	MADReceiptV3CheckedFactsDocumentRevision = 1UL << 10,
};

#pragma mark - Immutable receipt model

/// One column in a result entry's ordered column list.
@interface MADReceiptV3Column : NSObject
@property (nonatomic, readonly, copy) NSString *key;
/// The known MADDataType token (`MADDataTypeInteger`, …).
@property (nonatomic, readonly, copy) NSString *type;
/// The deterministic encoding token for `type`: `number`, `decimal-string`,
/// `boolean`, `base64` or `string`.
@property (nonatomic, readonly, copy) NSString *encoding;
/// YES when an authoritative positive `scale` (1...38) is recorded.  Absent
/// scale means no authoritative scale, not zero.  Scale is permitted only on
/// `MADDataTypeDecimal` and `MADDataTypeNumber`; it is not a general precision.
@property (nonatomic, readonly) BOOL hasScale;
@property (nonatomic, readonly) NSInteger scale;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

/// Whole-file content identity for a result entry's finalized row database and
/// retained column map.  These are recorded expectations; metadata validation
/// never hashes files.
@interface MADReceiptV3Integrity : NSObject
@property (nonatomic, readonly, copy) NSString *rowFileSha256;
@property (nonatomic, readonly) uint64_t rowFileBytes;
@property (nonatomic, readonly, copy) NSString *columnMapSha256;
@property (nonatomic, readonly) uint64_t columnMapBytes;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

/// The root result entry (inline root fields) or one node entry.
@interface MADReceiptV3ResultEntry : NSObject
@property (nonatomic, readonly, copy) NSString *generation;
/// Canonical decimal query identifier: `"0"` for the root, a positive decimal
/// equal to the `nodes` key for a node entry.
@property (nonatomic, readonly, copy) NSString *queryIdentifier;
@property (nonatomic, readonly, copy) NSString *rowFile;
@property (nonatomic, readonly, copy) NSString *columnMapFile;
@property (nonatomic, readonly) uint64_t rowCount;
@property (nonatomic, readonly, copy) NSArray<MADReceiptV3Column *> *columns;
@property (nonatomic, readonly) MADReceiptV3Integrity *integrity;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

/// One declared source classification and opaque keyed source identity.
@interface MADReceiptV3Source : NSObject
/// One of `sqlite3`, `mysql`, `postgres`, `sqlserver`, `unknown`.
@property (nonatomic, readonly, copy) NSString *driver;
@property (nonatomic, readonly, copy) NSString *identityScheme;
@property (nonatomic, readonly, copy) NSString *identityAlgorithm;
@property (nonatomic, readonly, copy) NSString *identityKeyId;
@property (nonatomic, readonly, copy) NSString *identityDigest;
/// Creates an immutable source descriptor.  Arguments are programmer inputs and
/// malformed tokens raise NSInvalidArgumentException.  No raw endpoint or
/// account metadata is ever part of a receipt v3 source.
- (instancetype)initWithDriver:(NSString *)driver
				identityScheme:(NSString *)scheme
			 identityAlgorithm:(NSString *)algorithm
				  identityKeyId:(NSString *)keyId
				 identityDigest:(NSString *)digest NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

/// Keyed parameter-value fingerprint (`MAD-PARAM-VALUES-V1`, `hmac-sha256`).
@interface MADReceiptV3Fingerprint : NSObject
@property (nonatomic, readonly, copy) NSString *scheme;
@property (nonatomic, readonly, copy) NSString *algorithm;
@property (nonatomic, readonly, copy) NSString *keyId;
@property (nonatomic, readonly, copy) NSString *digest;
- (instancetype)initWithScheme:(NSString *)scheme
					 algorithm:(NSString *)algorithm
						 keyId:(NSString *)keyId
						digest:(NSString *)digest NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

/// Parameter declaration digest and keyed value fingerprint.  The receipt never
/// contains plaintext parameter values.
@interface MADReceiptV3ParameterIdentity : NSObject
@property (nonatomic, readonly, copy) NSString *declarationDigest;
@property (nonatomic, readonly) MADReceiptV3Fingerprint *valueFingerprint;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

/// Opaque local execution-context binding (`MAD-EXECUTION-CONTEXT-V1`,
/// `user-local`).  The receipt never contains credentials or raw descriptor
/// values.
@interface MADReceiptV3ExecutionContext : NSObject
@property (nonatomic, readonly, copy) NSString *scheme;
@property (nonatomic, readonly, copy) NSString *scope;
@property (nonatomic, readonly, copy) NSString *keyId;
@property (nonatomic, readonly, copy) NSString *binding;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

/// Execution identity and data time: one actual execution/run and when its data
/// was produced.  Immutable provenance; a retry gets a new ID.
@interface MADReceiptV3Execution : NSObject
@property (nonatomic, readonly, copy) NSString *identifier;
@property (nonatomic, readonly, copy) NSString *executedAt;
/// Seconds since 1970-01-01T00:00:00Z in the proleptic Gregorian calendar.
@property (nonatomic, readonly) int64_t executedAtEpochSeconds;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

/// A fully parsed and internally validated receipt v3.  Instances are
/// immutable; caller mutation of input data, dictionaries or strings cannot
/// alter validated state.  A receipt produced by `MADReceiptV3ParseReceipt` has
/// passed only the internal checks (parse/envelope/schema/digest/internal
/// semantics).  It is not "metadata validated" until
/// `MADReceiptV3ValidateReceipt` has also compared every required expectation.
@interface MADReceiptV3Receipt : NSObject
@property (nonatomic, readonly) NSInteger version;
/// Always `committed` for a persisted, complete receipt.
@property (nonatomic, readonly, copy) NSString *publicationState;
@property (nonatomic, readonly, copy) NSString *publicationId;
/// Root generation token (same as `rootEntry.generation`).
@property (nonatomic, readonly, copy) NSString *generation;
/// Root query identifier, always `"0"`.
@property (nonatomic, readonly, copy) NSString *queryIdentifier;
@property (nonatomic, readonly, copy) NSString *publishedAt;
/// Seconds since 1970-01-01T00:00:00Z in the proleptic Gregorian calendar.
@property (nonatomic, readonly) int64_t publishedAtEpochSeconds;
@property (nonatomic, readonly) MADReceiptV3Execution *execution;
@property (nonatomic, readonly, copy) NSString *documentRevisionSha256;
@property (nonatomic, readonly, copy) NSString *executionDefinitionScheme;
@property (nonatomic, readonly, copy) NSString *executionDefinitionDigest;
/// Nil for an unparameterized publication; non-nil iff the execution definition
/// declares parameters.
@property (nonatomic, readonly, nullable) MADReceiptV3ParameterIdentity *parameter;
@property (nonatomic, readonly) MADReceiptV3ExecutionContext *executionContext;
@property (nonatomic, readonly, copy) NSString *rowStorageFormat;
@property (nonatomic, readonly) NSInteger rowStorageVersion;
@property (nonatomic, readonly, copy) NSArray<NSString *> *requiredCapabilities;
@property (nonatomic, readonly, copy) NSString *integrityAlgorithm;
@property (nonatomic, readonly, copy) NSString *metadataSha256;
@property (nonatomic, readonly, copy) NSArray<MADReceiptV3Source *> *sources;
@property (nonatomic, readonly) MADReceiptV3ResultEntry *rootEntry;
/// Node entries keyed by canonical positive decimal query identifier.
@property (nonatomic, readonly, copy) NSDictionary<NSString *, MADReceiptV3ResultEntry *> *nodeEntries;
/// Node query identifiers in ascending numeric order.
@property (nonatomic, readonly, copy) NSArray<NSString *> *nodeQueryIdentifiers;

/// Root entry convenience accessors.
@property (nonatomic, readonly, copy) NSString *rowFile;
@property (nonatomic, readonly, copy) NSString *columnMapFile;
@property (nonatomic, readonly) uint64_t rowCount;
@property (nonatomic, readonly, copy) NSArray<MADReceiptV3Column *> *columns;
@property (nonatomic, readonly) MADReceiptV3Integrity *integrity;

/// Canonical UTF-8 JSON of the complete receipt with the top-level
/// `metadataSha256` field omitted.  No trailing newline.  This is the digest
/// payload, not the receipt file bytes.
@property (nonatomic, readonly, copy) NSData *canonicalMetadataPayloadData;
/// `MAD-RECEIPT-METADATA-V3\n` bytes followed by the canonical metadata payload.
/// No trailing newline after the payload.
@property (nonatomic, readonly, copy) NSData *metadataChecksumInputData;
/// Complete canonical receipt file bytes: canonical JSON including
/// `metadataSha256`, UTF-8 without BOM, followed by exactly one LF (0x0A).
@property (nonatomic, readonly, copy) NSData *canonicalReceiptFileData;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

#pragma mark - Map marker and expectations

/// Retained-map `madPublication` marker.  Constructing a marker validates only
/// its field types; equality with the receipt/publication is checked during
/// validation so a well-typed mismatch is reported as `inconsistent_metadata`.
@interface MADReceiptV3MapMarker : NSObject
@property (nonatomic, readonly, copy) NSString *schema;
@property (nonatomic, readonly, copy) NSString *publicationId;
@property (nonatomic, readonly, copy) NSString *entryGeneration;
@property (nonatomic, readonly, copy) NSString *queryIdentifier;
@property (nonatomic, readonly) NSInteger receiptVersion;
- (instancetype)initWithSchema:(NSString *)schema
				 publicationId:(NSString *)publicationId
			   entryGeneration:(NSString *)entryGeneration
			   queryIdentifier:(NSString *)queryIdentifier
				receiptVersion:(NSInteger)receiptVersion NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
/// Parses a binary-plist/JSON dictionary carrying exactly the five marker
/// fields.  `receiptVersion` must be a non-boolean integer NSNumber; string
/// fields must be NSString.  Returns nil and fills `error` for malformed
/// dictionaries (`error` may be NULL).
+ (nullable instancetype)markerWithDictionary:(NSDictionary<NSString *, id> *)dictionary
										error:(NSError * _Nullable __autoreleasing * _Nullable)error;
@end

/// What a retained-map observation found for one generation.  D2A receives
/// these facts from a caller (D2B supplies them from verified map bytes).
typedef NS_ENUM(NSInteger, MADReceiptV3MapMarkerState) {
	/// The map carried no `madPublication` marker.
	MADReceiptV3MapMarkerStateAbsent = 0,
	/// The marker was present and structurally well-formed.
	MADReceiptV3MapMarkerStatePresent = 1,
	/// A `madPublication` value was present but structurally malformed.
	MADReceiptV3MapMarkerStateMalformed = 2,
};

@interface MADReceiptV3MapObservation : NSObject
@property (nonatomic, readonly) MADReceiptV3MapMarkerState markerState;
@property (nonatomic, readonly, nullable) MADReceiptV3MapMarker *marker;
/// Optional observed map digest/length from verified map bytes.  When supplied
/// they are compared with the receipt entry's `integrity` map fields.
@property (nonatomic, readonly, copy, nullable) NSString *observedColumnMapSha256;
@property (nonatomic, readonly, copy, nullable) NSNumber *observedColumnMapBytes;
+ (instancetype)observationWithNoMarker;
+ (instancetype)observationWithMarker:(MADReceiptV3MapMarker *)marker;
+ (instancetype)observationWithMalformedMarker;
- (instancetype)initWithMarkerState:(MADReceiptV3MapMarkerState)state
							 marker:(nullable MADReceiptV3MapMarker *)marker
			observedColumnMapSha256:(nullable NSString *)sha256
			 observedColumnMapBytes:(nullable NSNumber *)bytes NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

/// Independently supplied current facts for contextual validation.  Nil fields
/// mean the corresponding evidence is unavailable and the validation fails
/// closed with `MADReceiptV3ErrorVerificationEvidenceUnavailable`; they are
/// never fabricated or silently treated as matching.  Non-nil values are
/// format-validated at construction (malformed programmer inputs raise
/// NSInvalidArgumentException) and copied/scalarized so later caller mutation
/// cannot alter the expectations.
@interface MADReceiptV3Expectations : NSObject
@property (nonatomic, readonly, copy, nullable) NSString *executionDefinitionDigest;
@property (nonatomic, readonly, copy, nullable) NSString *executionContextKeyId;
@property (nonatomic, readonly, copy, nullable) NSString *executionContextBinding;
@property (nonatomic, readonly, copy, nullable) NSArray<MADReceiptV3Source *> *expectedSources;
/// Required node query identifiers from the current execution definition plan.
/// An empty array is supplied evidence meaning "root only"; nil is unavailable.
@property (nonatomic, readonly, copy, nullable) NSArray<NSString *> *requiredNodeIdentifiers;
/// NSNumber boolean: YES when the current document declares parameters, NO when
/// it declares none, nil when unavailable.
@property (nonatomic, readonly, copy, nullable) NSNumber *parameterDeclared;
@property (nonatomic, readonly, copy, nullable) NSString *parameterDeclarationDigest;
@property (nonatomic, readonly, nullable) MADReceiptV3Fingerprint *parameterValueFingerprint;
/// Map observations keyed by entry generation.  Every root/node entry needs an
/// observation for complete metadata validation.
@property (nonatomic, readonly, copy, nullable) NSDictionary<NSString *, MADReceiptV3MapObservation *> *mapObservations;
/// Optional auxiliary stable compatibility map marker observation.  When its
/// publicationId equals the receipt, its marker must agree with the root
/// entry; a different publicationId is reported as the
/// `stale_auxiliary_stable_map` warning.
@property (nonatomic, readonly, nullable) MADReceiptV3MapMarker *auxiliaryStableMapMarker;
/// Optional current document revision (provenance only).  A difference from
/// the receipt's `documentRevisionSha256` is the
/// `presentation_only_revision_difference` warning, not a failure.
@property (nonatomic, readonly, copy, nullable) NSString *currentDocumentRevisionSha256;
- (instancetype)initWithExecutionDefinitionDigest:(nullable NSString *)executionDefinitionDigest
							executionContextKeyId:(nullable NSString *)executionContextKeyId
						executionContextBinding:(nullable NSString *)executionContextBinding
								 expectedSources:(nullable NSArray<MADReceiptV3Source *> *)expectedSources
						  requiredNodeIdentifiers:(nullable NSArray<NSString *> *)requiredNodeIdentifiers
								parameterDeclared:(nullable NSNumber *)parameterDeclared
					 parameterDeclarationDigest:(nullable NSString *)parameterDeclarationDigest
						parameterValueFingerprint:(nullable MADReceiptV3Fingerprint *)parameterValueFingerprint
								 mapObservations:(nullable NSDictionary<NSString *, MADReceiptV3MapObservation *> *)mapObservations
					   auxiliaryStableMapMarker:(nullable MADReceiptV3MapMarker *)auxiliaryStableMapMarker
					  currentDocumentRevision:(nullable NSString *)currentDocumentRevisionSha256 NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

/// Structured outcome of contextual metadata validation.  Always populated
/// when the caller supplies a result out-parameter, independent of `error`.
@interface MADReceiptV3ValidationResult : NSObject
/// Non-nil only when validation fully succeeded (all required evidence was
/// supplied and matched).  Never a partial receipt on failure.
@property (nonatomic, readonly, nullable) MADReceiptV3Receipt *receipt;
@property (nonatomic, readonly) MADReceiptV3FailureCategory failureCategory;
/// Machine token for `failureCategory`, or nil when none.
@property (nonatomic, readonly, copy, nullable) NSString *failureCategoryToken;
/// Stable machine reason token; nil on success.
@property (nonatomic, readonly, copy, nullable) NSString *reasonToken;
@property (nonatomic, readonly) MADReceiptV3VerificationState verificationState;
@property (nonatomic, readonly, copy) NSString *verificationStateToken;
/// YES only for a complete metadata validation with all required evidence.
@property (nonatomic, readonly) BOOL metadataValidated;
/// Non-fatal warning tokens in deterministic order:
/// `stale_auxiliary_stable_map`, `presentation_only_revision_difference`.
@property (nonatomic, readonly, copy) NSArray<NSString *> *warnings;
/// Completed checks that satisfied their applicable policy; see
/// `MADReceiptV3CheckedFacts` for exact semantics and warning-bearing bits.
@property (nonatomic, readonly) MADReceiptV3CheckedFacts checkedFacts;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

#pragma mark - Validation API

/// Parses and internally validates a receipt v3 JSON document.  Checks strict
/// JSON/UTF-8, envelope/unsupported constructs, exact schema, publication
/// state, `metadataSha256`, capability ordering, timestamp validity/order,
/// identity uniqueness and internal semantics.  Does not compare against
/// current document, context, source, node-plan or map facts and therefore
/// never returns a "metadata validated" claim.  Returns nil and fills `error`
/// when supplied.  A nil `data` raises NSInvalidArgumentException.
FOUNDATION_EXPORT MADReceiptV3Receipt * _Nullable MADReceiptV3ParseReceipt(NSData *data,
																		  NSError * _Nullable __autoreleasing * _Nullable error);

/// Performs complete metadata validation: the internal checks above plus every
/// contextual comparison against `expectations`.  Returns YES and writes the
/// receipt, `MADReceiptV3VerificationStateMetadataValidated` and the checked
/// facts into `result` only when all required evidence was supplied and
/// matched.  Returns NO on malformed/inconsistent/incomplete/unsupported
/// receipts, incompatible definition/context, or unavailable evidence; `error`
/// is filled when supplied and `result` (when supplied) always records the
/// structured outcome even when `error` is NULL.  Nil `data` or `expectations`
/// raises NSInvalidArgumentException.
FOUNDATION_EXPORT BOOL MADReceiptV3ValidateReceipt(NSData *data,
												   MADReceiptV3Expectations *expectations,
												   MADReceiptV3ValidationResult * _Nullable * _Nullable result,
												   NSError * _Nullable __autoreleasing * _Nullable error);

/// Lowercase SHA-256 hex of the metadata checksum input for a canonical
/// metadata payload: `MAD-RECEIPT-METADATA-V3\n` bytes followed by
/// `canonicalPayloadData`.  `canonicalPayloadData` must already be canonical
/// JSON without a trailing newline.  Nil raises NSInvalidArgumentException.
FOUNDATION_EXPORT NSString *MADReceiptV3MetadataSHA256ForCanonicalPayloadData(NSData *canonicalPayloadData);

NS_ASSUME_NONNULL_END

#endif
