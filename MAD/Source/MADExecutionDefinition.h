//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADExecutionDefinition.h
//  MAD
//
//  R1.0D3C shared engine decision: what part of a report definition determines
//  its materialized result, and whether a result produced for one definition
//  may still be used for another saved revision.
//
//  MADExecutionDefinitionSnapshot is an immutable, deterministic projection of
//  the execution-affecting definition.  Its digest is the proposed
//  MAD-EXECUTION-DEFINITION-V1 value carried by receipt v3
//  (`executionDefinition.digest`) and captured with a result when it is
//  produced.  The projection follows the actual execution paths in this build:
//
//    * MADQL documents: the validated revision-5 stored program (canonical
//      definition digest and root node), its parameter declarations in declared
//      order, and its stored source configuration in ordinal order.
//    * Classic composed documents: the root query and every reachable query
//      closure, each query's owning database identifier, tables, all query
//      fields with output key/index, ordered outputs for composing nodes,
//      links, filters (including literal values), groups (weight order and
//      field), sort, and the ordered active projection of each leaf query
//      (layout field references, links, groups and upstream-required fields,
//      ordered as the classic compiler orders them), plus every database's
//      stored source configuration.
//    * Classic single-query documents: the selected default query (the only
//      query in its database; an ambiguous default query refuses) with the same
//      query semantics, its owning database identifier, its ordered active-field
//      projection and the classic 50-row design cap policy, plus every
//      database's stored source configuration.
//
//  Proven presentation exclusions (they do not enter the projection unless the
//  actual execution path consumes them): section/band geometry and order,
//  element position/size/font/colour/border/padding/margin/alignment, static
//  label text, numeric/date display formatting, paper type and page settings,
//  thumbnails, document naming/metadata, comments, recovery/session state and
//  UI settings.  Layout data-element field bindings DO enter indirectly for
//  classic and composed leaf queries because the classic compiler derives the
//  materialized SELECT list from them (MADQueryActiveQueryFields).
//
//  Canonical byte encoding (all multi-byte values big-endian; deterministic on
//  every supported platform; no locale or object descriptions):
//
//    string(arg):   0x00 for nil; otherwise 0x01 + u64(UTF-8 byte length) +
//                   UTF-8 bytes.  Absent (nil) and empty ("") are distinct.
//    bool(arg):     0x10 + 0x00/0x01.
//    int64(arg):    0x20 + 8-byte two's-complement.
//    sequence(n):   0x30 + u64(element count), followed by the documented
//                   element fields in order.
//    optionalInt:   bool(present), then int64(value) when present.
//    value(arg):    generic canonical value for transport configuration:
//                   null 0x40; bool 0x41+0/1; int64 0x42+u64 bits; double
//                   0x43+u64 IEEE-754 bits; string 0x44+string(arg); array
//                   0x45+u64 count+elements; dictionary 0x46+u64 count+entries
//                   sorted by UTF-8 bytes of key, each string(key)+value.
//
//  MAD-EXECUTION-DEFINITION-V1 byte stream:
//    raw bytes "MAD-EXECUTION-DEFINITION-V1\n"
//    string(mode)                 "classic" | "composed" | "madql"
//    bool(parameterDeclared)
//    sequence(declarations)       each: string(name), int64(typeKind),
//                                 int64(precision), int64(scale), bool(nullable)
//    int64(effectiveRowLimit)     0 = unbounded; 50 = classic design cap
//    mode-specific body:
//      "madql":
//        string(programDefinitionDigest)
//        string(rootNodeID)
//        sequence(sources)        sorted by (ordinal, logicalName UTF-8):
//                                 string(logicalName), int64(ordinal),
//                                 string(driverToken), string(driverIdentifier),
//                                 int64(driverTypeEnum),
//                                 string(host), int64(port),
//                                 string(databaseName), string(instance),
//                                 string(filePath), string(server),
//                                 string(connectionKey)
//      "classic" / "composed":
//        sequence(databases)      sorted by identifier:
//                                 int64(identifier), string(driverType),
//                                 int64(driverTypeEnum),
//                                 bool(hasCredential),
//                                 [when hasCredential: int64(credentialID),
//                                  string(driverID), string(dbname),
//                                  string(host), int64(port),
//                                  string(server), string(domain), string(url)]
//        int64(rootQueryIdentifier)   (for classic: the default query)
//        sequence(queries)        sorted by identifier:
//                                 int64(identifier),
//                                 optionalInt(owningDatabaseID),
//                                 string(name),
//                                 bool(override), string(sqlSourceText),
//                                 string(overrideText),
//                                 sequence(tables) sorted by identifier:
//                                   int64(identifier), string(alias),
//                                   int64(dropIndex),
//                                   int64(schemaTableID), string(schemaTableName),
//                                   optionalInt(upstreamQueryID),
//                                   sequence(fields) sorted by identifier:
//                                     field identity (below)
//                                 sequence(links) sorted by identifier:
//                                   int64(identifier), int64(type),
//                                   string(fieldLeftID), string(fieldRightID),
//                                   string(tableLeftID), string(tableRightID),
//                                   bool(hasLeftField), [field], bool(hasRightField), [field]
//                                 sequence(predicates) sorted by identifier:
//                                   int64(identifier), int64(comparson),
//                                   string(leftFieldID), string(rigthFieldID),
//                                   bool(hasLeftField), [field], bool(hasRightField), [field]
//                                 sequence(groups) sorted by (weight, identifier):
//                                   int64(identifier), int64(sort), int64(weight),
//                                   bool(hasField), [field]
//                                 bool(hasSort),
//                                 [when hasSort: int64(identifier), bool(ascending),
//                                  bool(hasField), [field]]
//                                 sequence(selectedProjection) in execution order:
//                                   field identity repeated
//                                 [classic single query only: active fields in
//                                  the classic compiler's alias order;
//                                  composing node: ordered output fields where
//                                  outputKey is non-nil sorted by outputIndex;
//                                  leaf query: active fields including
//                                  upstream-required fields in alias order]
//    field identity: int64(identifier), int64(outputIndex), string(outputKey),
//                    int64(inQueryTable.identifier), string(inQueryTable.alias),
//                    optionalInt(inQueryTable.upstreamQuery.identifier),
//                    bool(hasSchemaField),
//                    [when present: int64(schemaField.identifier),
//                     string(schemaField.name), int64(schemaField.dataType),
//                     int64(schemaField.dataTypeNative),
//                     int64(schemaField.decimals), int64(schemaField.width),
//                     bool(schemaField.primaryKey),
//                     optionalInt(schemaField.inTable.identifier)]
//
//  The snapshot's digest is lowercase SHA-256 hex of the complete byte stream.
//  Unknown or unprovable cases (unreadable MADQL program, missing selected
//  query, ambiguous default query, duplicate output order, unavailable driver
//  identifier quoting) return nil with an error: callers must treat a nil
//  snapshot as unavailable/incompatible evidence, never as a match.
//
//  MAD-EXECUTION-SOURCE-CONTEXT-V1 snapshots observe the *effective* source
//  resolution produced by this build's real resolution code (SQLite relative
//  paths resolve against the document URL; non-SQLite sources record stored
//  endpoint facts without any connection).  Per-source canonical descriptor
//  bytes are exposed so a trusted internal caller may derive opaque
//  MAD-SOURCE-IDENTITY-V1 tokens with its own key; this engine never persists
//  or derives a key, and offline observations never prove live permissions.
//  A session-only connection override replaces the effective endpoint for this
//  process without changing the stored configuration or transport settings, so
//  the snapshot records only that an override is present.  Two different
//  override endpoints can therefore share a stored-configuration digest; the
//  effective binding cannot be established and compatibility reports
//  EvidenceUnavailable with `session_source_override_evidence_unavailable`
//  rather than claiming a match.
//
//  Source-context canonical byte stream:
//    raw bytes "MAD-EXECUTION-SOURCE-CONTEXT-V1\n"
//    sequence(sourceFacts): each 0x50 + u64(descriptor length) + descriptor bytes
//    bool(observedSessionConnectionOverride)
//    sequence(transportEntries): each int64(queryIdentifier) + generic value
//  Classic per-database canonical descriptor (one source fact per database,
//  sorted by database identifier):
//    string("classic-database"), int64(database.identifier),
//    string(effective driver token), string(database.driverType),
//    int64(database.driverTypeEnum), string(credential.driverID),
//    string(credential.dbname), string(credential.host), int64(port),
//    string(server), string(domain), string(url),
//    string(resolved SQLite path for sqlite3; nil for other drivers or when
//    no document URL was supplied).
//  MADQL per-source canonical descriptor (one source fact per stored source in
//  (ordinal, logicalName UTF-8) order):
//    string("madql-source"), string(logicalName), int64(ordinal),
//    string(canonical driver token), string(source.driverIdentifier),
//    int64(source.databaseDriverTypeEnum), int64(source.databaseIdentifier),
//    string(descriptor.host), int64(descriptor.port),
//    string(descriptor.database), string(descriptor.instance),
//    string(descriptor.filePath), string(source.server),
//    string(descriptor.transportMode), string(descriptor.transportServerName),
//    string(descriptor.transportTrustPolicy), string(descriptor.transportCAPath),
//    string(descriptor.transportCAAnchorSha256).
//  Compatibility outcomes use the existing receipt-v3 vocabulary:
//    definition mismatch -> definition_incompatible / execution_definition_mismatch;
//    source context mismatch -> context_incompatible / source_context_mismatch;
//    parameter declaration mismatch -> definition_incompatible /
//      parameter_declaration_mismatch; an active session source override or
//      missing facts -> EvidenceUnavailable with no category token and an
//      *_evidence_unavailable reason.
//
//  MADExecutionProvenance is an immutable capture of the execution inputs that
//  produced a result, and MADExecutionPreviewPromotionCreate evaluates whether a
//  captured preview may become a new publication while preserving its original
//  execution identity/time (new publication ID/time, never fabricated
//  executedAt).  completeForPublication requires definition/source snapshots
//  with no active session source override, a lowercase SHA-256 document
//  revision, a fresh UUID execution identifier, a strict UTC executedAt,
//  lowercase SHA-256 context keyId/binding, one trusted source token per
//  observed source fact in the same defined order with the matching driver
//  token and a source identity keyId equal to the execution context keyId
//  (the receipt v3 source_key_mismatch/source_driver_mismatch invariants), an
//  explicit parameterDeclared flag coherent with the engine-captured definition
//  snapshot, and, when parameters are declared, a matching lowercase SHA-256
//  declaration digest and a complete value fingerprint (no fingerprint when
//  undeclared).  Promotion additionally requires the current definition,
//  effective source context and parameter declaration to match, a new valid
//  publication UUID distinct from the execution identifier and a publication
//  date not earlier than executedAt.  No writer is changed by this header and
//  no file is created or modified.
//

#ifndef MAD_MADExecutionDefinition_h
#define MAD_MADExecutionDefinition_h

#import <Foundation/Foundation.h>
#import <MAD/MADReceiptV3.h>

NS_ASSUME_NONNULL_BEGIN

@protocol MADDocumentDataProtocol;

FOUNDATION_EXPORT NSString * const MADExecutionDefinitionScheme;
FOUNDATION_EXPORT NSString * const MADExecutionSourceContextScheme;
FOUNDATION_EXPORT NSString * const MADExecutionDefinitionErrorDomain;

/// Keys in MADExecutionDefinitionErrorDomain errors (safe machine tokens only;
/// never raw endpoints, paths, parameter values or credentials).
FOUNDATION_EXPORT NSString * const MADExecutionDefinitionReasonErrorKey;
FOUNDATION_EXPORT NSString * const MADExecutionCompatibilityWarningKey;

typedef NS_ENUM(NSInteger, MADExecutionDefinitionErrorCode) {
	MADExecutionDefinitionErrorInvalidInput = 1,
	MADExecutionDefinitionErrorUnsupportedDocument,
	MADExecutionDefinitionErrorUnreadableDefinition,
	MADExecutionDefinitionErrorAmbiguousDefinition,
	MADExecutionDefinitionErrorDocumentURLRequired,
	MADExecutionDefinitionErrorIncompleteProvenance,
	MADExecutionDefinitionErrorInvalidPublicationIdentity,
	MADExecutionDefinitionErrorInvalidTime,
	MADExecutionDefinitionErrorDefinitionIncompatible,
	MADExecutionDefinitionErrorSourceContextIncompatible,
};

/// One observed effective source descriptor in definition-declared order.
/// `canonicalDescriptorData` is the deterministic descriptor byte stream for
/// this source; a trusted caller may compute an opaque keyed identity over it.
/// It is internal evidence and must never be logged or persisted.
@interface MADExecutionSourceFact : NSObject
/// "sqlite3", "mysql", "postgres", "sqlserver" or "unknown".
@property (nonatomic, readonly, copy) NSString *driverToken;
/// Lowercase SHA-256 of `canonicalDescriptorData`.
@property (nonatomic, readonly, copy) NSString *descriptorDigest;
@property (nonatomic, readonly, strong) NSData *canonicalDescriptorData;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

/// Immutable deterministic projection of the execution-affecting definition.
@interface MADExecutionDefinitionSnapshot : NSObject
@property (nonatomic, readonly, copy) NSString *scheme;
/// Lowercase SHA-256 of the canonical projection byte stream.
@property (nonatomic, readonly, copy) NSString *digest;
/// "classic", "composed" or "madql".
@property (nonatomic, readonly, copy) NSString *modeToken;
/// Sorted ascending canonical decimal query identifiers of required non-root
/// node entries (empty for single-query and MADQL publications).
@property (nonatomic, readonly, copy) NSArray<NSString *> *requiredNodeIdentifiers;
@property (nonatomic, readonly) BOOL parameterDeclared;
/// MAD-PARAM-DECL-V1 digest of the declared parameters (the empty-list digest
/// when no parameters are declared).
@property (nonatomic, readonly, copy) NSString *parameterDeclarationDigest;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

/// Captures the current definition.  Nil with `error` for unsupported or
/// unprovable definitions.  Performs no source connection and no row walk.
+ (nullable instancetype)snapshotForDocument:(id<MADDocumentDataProtocol>)document
										error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Yes only when both snapshots exist and their scheme and digest match.
- (BOOL)isCompatibleWithSnapshot:(nullable MADExecutionDefinitionSnapshot *)other;
@end

/// Immutable observation of effective source resolution for one document
/// revision and location.  No provider is contacted and no credential is read.
@interface MADExecutionSourceContextSnapshot : NSObject
@property (nonatomic, readonly, copy) NSString *scheme;
/// Lowercase SHA-256 of the canonical snapshot byte stream.
@property (nonatomic, readonly, copy) NSString *digest;
@property (nonatomic, readonly, copy) NSArray<MADExecutionSourceFact *> *sourceFacts;
/// YES while a session-only source override is installed.  The override endpoint
/// is not captured, so effective binding cannot be established from this snapshot;
/// comparison and publication eligibility refuse rather than treat it as a match.
@property (nonatomic, readonly) BOOL observedSessionConnectionOverride;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

/// Resolves the effective source facts of `document` for its location
/// `documentURL` (required when any source is a relative SQLite path).
+ (nullable instancetype)snapshotForDocument:(id<MADDocumentDataProtocol>)document
								 documentURL:(nullable NSURL *)documentURL
									   error:(NSError * _Nullable __autoreleasing * _Nullable)error;
@end

/// Outcome of comparing captured execution facts with independently obtained
/// current facts.  Categories use the existing receipt-v3 vocabulary.
typedef NS_ENUM(NSInteger, MADExecutionCompatibilityOutcome) {
	MADExecutionCompatibilityOutcomeCompatible = 0,
	MADExecutionCompatibilityOutcomeCompatibleRevisionDifference,
	MADExecutionCompatibilityOutcomeDefinitionIncompatible,
	MADExecutionCompatibilityOutcomeContextIncompatible,
	MADExecutionCompatibilityOutcomeEvidenceUnavailable,
};

@interface MADExecutionCompatibilityResult : NSObject
@property (nonatomic, readonly) MADExecutionCompatibilityOutcome outcome;
@property (nonatomic, readonly, copy, nullable) NSString *categoryToken;
@property (nonatomic, readonly, copy, nullable) NSString *reasonToken;
@property (nonatomic, readonly, copy) NSArray<NSString *> *warnings;
@property (nonatomic, readonly) BOOL compatible;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

@interface MADExecutionCompatibility : NSObject
/// Compares a captured definition snapshot with current facts.  A nil snapshot
/// is unavailable evidence, not a match.
+ (MADExecutionCompatibilityResult *)evaluateCapturedDefinition:(nullable MADExecutionDefinitionSnapshot *)captured
											  currentDefinition:(nullable MADExecutionDefinitionSnapshot *)current
										currentDocumentRevision:(nullable NSString *)currentRevision
									   capturedDocumentRevision:(nullable NSString *)capturedRevision;

/// Compares a captured effective source-context snapshot with current facts.
/// An active session connection override in either snapshot is reported as
/// unavailable evidence (`session_source_override_evidence_unavailable`).
+ (MADExecutionCompatibilityResult *)evaluateCapturedSourceContext:(nullable MADExecutionSourceContextSnapshot *)captured
												currentSourceContext:(nullable MADExecutionSourceContextSnapshot *)current;

/// Compares parameter declaration presence and digest evidence.
+ (MADExecutionCompatibilityResult *)evaluateCapturedParameterDeclared:(nullable NSNumber *)capturedDeclared
											capturedDeclarationDigest:(nullable NSString *)capturedDigest
													 currentDeclared:(nullable NSNumber *)currentDeclared
											  currentDeclarationDigest:(nullable NSString *)currentDigest;
@end

/// Immutable execution provenance captured when a result is produced.  The
/// definition and effective source facts are captured by the engine from the
/// live document; execution identity/time, the saved revision, parameter
/// binding and trusted context/source tokens are supplied by the trusted
/// internal caller.  Missing facts remain nil; nothing is fabricated later.
@interface MADExecutionProvenance : NSObject
@property (nonatomic, readonly, strong, nullable) MADExecutionDefinitionSnapshot *definitionSnapshot;
@property (nonatomic, readonly, strong, nullable) MADExecutionSourceContextSnapshot *sourceContextSnapshot;
@property (nonatomic, readonly, copy, nullable) NSString *documentRevisionSha256;
@property (nonatomic, readonly, copy, nullable) NSString *executionIdentifier;
@property (nonatomic, readonly, copy, nullable) NSString *executedAt;
@property (nonatomic, readonly, copy, nullable) NSString *executionContextKeyId;
@property (nonatomic, readonly, copy, nullable) NSString *executionContextBinding;
@property (nonatomic, readonly, copy, nullable) NSArray<MADReceiptV3Source *> *sources;
@property (nonatomic, readonly, copy, nullable) NSNumber *parameterDeclared;
@property (nonatomic, readonly, copy, nullable) NSString *parameterDeclarationDigest;
@property (nonatomic, readonly, strong, nullable) MADReceiptV3Fingerprint *parameterValueFingerprint;
/// YES only when every fact needed to preserve this execution in a future v3
/// publication is present and internally coherent.  False for an active session
/// source override, a source token whose key id or ordered driver disagrees with
/// the execution context or observed facts, and declaration facts that
/// contradict the captured definition snapshot or omit a required fingerprint.
@property (nonatomic, readonly) BOOL completeForPublication;
+ (instancetype)new NS_UNAVAILABLE;

/// Captures the definition and effective source facts from `document` and
/// stores the caller-supplied trusted execution facts.  Fails only when the
/// engine cannot capture the definition/source facts; missing trusted facts are
/// stored as nil so eligibility refuses later rather than fabricating them.
+ (nullable instancetype)provenanceForDocument:(id<MADDocumentDataProtocol>)document
								   documentURL:(nullable NSURL *)documentURL
						  documentRevisionSha256:(nullable NSString *)documentRevisionSha256
							   executionIdentifier:(nullable NSString *)executionIdentifier
									   executedAt:(nullable NSString *)executedAt
							executionContextKeyId:(nullable NSString *)executionContextKeyId
						 executionContextBinding:(nullable NSString *)executionContextBinding
								 expectedSources:(nullable NSArray<MADReceiptV3Source *> *)sources
							   parameterDeclared:(nullable NSNumber *)parameterDeclared
					  parameterDeclarationDigest:(nullable NSString *)parameterDeclarationDigest
					  parameterValueFingerprint:(nullable MADReceiptV3Fingerprint *)parameterValueFingerprint
										 error:(NSError * _Nullable __autoreleasing * _Nullable)error;
@end

/// Internal preview-promotion plan: a new publication identity/time with the
/// original execution identity/time preserved exactly.  Creating a plan writes
/// nothing; a future v3 writer would commit it.
@interface MADExecutionPreviewPromotionPlan : NSObject
@property (nonatomic, readonly, copy) NSString *executionIdentifier;
@property (nonatomic, readonly, copy) NSString *executedAt;
@property (nonatomic, readonly, copy) NSString *publicationIdentifier;
@property (nonatomic, readonly, copy) NSString *publishedAt;
+ (instancetype)new NS_UNAVAILABLE;
@end

/// Evaluates whether a captured preview execution may be promoted into a new
/// publication for the current document.  Missing provenance refuses with
/// `missing_execution_provenance` and never fabricates an execution time.
/// Caller-supplied publication identity and date must be new and not earlier
/// than the captured execution time.  The returned plan preserves executedAt
/// verbatim and never modifies the document or publication files.
FOUNDATION_EXPORT MADExecutionPreviewPromotionPlan * _Nullable MADExecutionPreviewPromotionCreate(
		MADExecutionProvenance * _Nullable captured,
		id<MADDocumentDataProtocol> _Nullable document,
		NSURL * _Nullable documentURL,
		NSString * _Nullable publicationIdentifier,
		NSDate * _Nullable publicationDate,
		NSError * _Nullable __autoreleasing * _Nullable error);

NS_ASSUME_NONNULL_END

#endif
