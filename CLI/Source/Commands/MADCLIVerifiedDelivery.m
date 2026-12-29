//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLIVerifiedDelivery.m
//  mad
//
//  See MADCLIVerifiedDelivery.h.
//

#import "MADCLIVerifiedDelivery.h"

#import <MAD/MADDocumentDataProtocol.h>
#import <MAD/MADDocumentExecution.h>
#import <MAD/MADPublicationReceipt.h>
#import <MAD/MADQLError.h>
#import <MAD/MADReceiptV3.h>
#import <MAD/MADReportExportSource.h>
#import <MAD/RptqDocument.h>
#import <MAD/RptqQuery.h>
#import <MAD/RptqQuery+Extras.h>
#import <MADSqlite3/MADDataTableFast.h>

@interface MADCLIVerifiedResultView ()
@property (nonatomic, readwrite) MADVerifiedResultOperation operation;
@property (nonatomic, readwrite, copy) NSString *queryIdentifier;
@property (nonatomic, readwrite, copy) NSString *generation;
@property (nonatomic, readwrite, copy) NSString *publishedAt;
@property (nonatomic, readwrite) BOOL metadataValidated;
@property (nonatomic, readwrite, copy, nullable) NSNumber *declaredRowCount;
@property (nonatomic, readwrite, copy, nullable) NSNumber *observedRowCount;
@property (nonatomic, readwrite) MADVerifiedResultStructureState structureState;
@property (nonatomic, readwrite) MADVerifiedResultContentState contentVerificationState;
@property (nonatomic, readwrite) BOOL structurallyAvailable;
@property (nonatomic, readwrite) BOOL contentVerified;
@property (nonatomic, readwrite) BOOL mayConsumeRows;
@property (nonatomic, readwrite, copy, nullable) NSString *rowConsumptionRefusalReason;
@property (nonatomic, readwrite, copy, nullable) NSError *failureError;
@property (nonatomic, readwrite) BOOL cancelled;
@property (nonatomic, readwrite) BOOL declaredOnly;
@property (nonatomic, readwrite) BOOL reusedCurrentVerification;
@property (nonatomic, readwrite) uint64_t mapBytesVerifiedDuringObservation;
@property (nonatomic, readwrite) uint64_t rowBytesHashedDuringObservation;
@property (nonatomic, readwrite) uint64_t snapshotBytesCopiedDuringObservation;
@property (nonatomic, readwrite, strong, nullable) MADVerifiedResultObservation *rawObservation;
@end

@implementation MADCLIVerifiedResultView
@end

#pragma mark - Safe diagnostics

static void MADCLICollectErrorTokens(NSError *error, NSString **categoryOut, NSString **reasonOut) {
	NSError *current = error;
	for (NSUInteger depth = 0; depth < 8 && [current isKindOfClass: [NSError class]]; depth++) {
		NSDictionary *info = current.userInfo;
		if (*categoryOut == nil) {
			for (NSString *key in @[ MADVerifiedResultFailureCategoryErrorKey, MADReceiptV3FailureCategoryErrorKey ]) {
				id value = info[key];
				if ([value isKindOfClass: [NSString class]] && ((NSString *)value).length > 0) {
					*categoryOut = (NSString *)value;
					break;
				}
			}
		}
		if (*reasonOut == nil) {
			for (NSString *key in @[ MADVerifiedResultReasonErrorKey, MADReceiptV3ReasonErrorKey ]) {
				id value = info[key];
				if ([value isKindOfClass: [NSString class]] && ((NSString *)value).length > 0) {
					*reasonOut = (NSString *)value;
					break;
				}
			}
		}
		id underlying = info[NSUnderlyingErrorKey];
		if (![underlying isKindOfClass: [NSError class]]) break;
		current = (NSError *)underlying;
	}
}

static BOOL MADCLIReasonContains(NSString * _Nullable reason, NSString *needle) {
	return reason != nil && [reason rangeOfString: needle options: NSCaseInsensitiveSearch].location != NSNotFound;
}

static BOOL MADCLIErrorChainHasVerifiedCode(NSError *error, MADVerifiedResultErrorCode code) {
	NSError *current = error;
	for (NSUInteger depth = 0; depth < 8 && [current isKindOfClass: [NSError class]]; depth++) {
		if ([current.domain isEqualToString: MADVerifiedResultErrorDomain] && current.code == code) return YES;
		id underlying = current.userInfo[NSUnderlyingErrorKey];
		if (![underlying isKindOfClass: [NSError class]]) break;
		current = (NSError *)underlying;
	}
	return NO;
}

BOOL MADCLIVerifiedErrorIsCancellation(NSError *error) {
	if (error == nil) return NO;
	NSString *category = nil;
	NSString *reason = nil;
	MADCLICollectErrorTokens(error, &category, &reason);
	if ([category isEqualToString: @"cancelled"] ||
		[reason isEqualToString: @"cancelled"] ||
		[reason hasPrefix: @"cancel"]) return YES;
	if (MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorCancelled)) return YES;
	NSError *current = error;
	for (NSUInteger depth = 0; depth < 8 && [current isKindOfClass: [NSError class]]; depth++) {
		if ([current.domain isEqualToString: MADQLErrorDomain] &&
			[current.userInfo[MADQLDiagnosticCodeErrorKey] isEqualToString: @"E_CANCELLED"]) return YES;
		id underlying = current.userInfo[NSUnderlyingErrorKey];
		if (![underlying isKindOfClass: [NSError class]]) break;
		current = (NSError *)underlying;
	}
	return NO;
}

NSString *MADCLIVerifiedSafeMessage(NSError *error) {
	if (error == nil) return @"The verified result could not be used.";
	if (MADCLIVerifiedErrorIsCancellation(error)) {
		return @"The operation was cancelled.";
	}
	NSString *category = nil;
	NSString *reason = nil;
	MADCLICollectErrorTokens(error, &category, &reason);
	if ([category isEqualToString: @"content_digest_mismatch"] ||
		MADCLIReasonContains(reason, @"digest") ||
		MADCLIReasonContains(reason, @"sha") ||
		MADCLIReasonContains(reason, @"length_mismatch")) {
		return @"The published result content does not match its verified digest. Refresh the report.";
	}
	if ([category isEqualToString: @"structural_damage"]) {
		return @"The published result's structure does not match its verified metadata. Refresh the report.";
	}
	if ([category isEqualToString: @"unsupported_publication"] ||
		[reason isEqualToString: @"unsupported_version"] ||
		MADCLIReasonContains(reason, @"unsupported")) {
		return @"The published result uses a format this build does not support.";
	}
	if ([category isEqualToString: @"definition_incompatible"]) {
		return @"The published result was created for a different document definition.";
	}
	if ([category isEqualToString: @"context_incompatible"]) {
		return @"The published result is not bound to the current execution context.";
	}
	if ([category isEqualToString: @"unverified_historical"] ||
		[reason isEqualToString: @"legacy_receipt_version"]) {
		return @"The cached result uses a legacy receipt and is not content-verified.";
	}
	if ([category isEqualToString: @"malformed_receipt"] ||
		[category isEqualToString: @"inconsistent_metadata"] ||
		[category isEqualToString: @"incomplete_publication"]) {
		return @"The published result metadata is invalid or incomplete. Refresh the report.";
	}
	if (MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorVerificationEvidenceUnavailable) ||
		[reason isEqualToString: @"verification_evidence_unavailable"] ||
		MADCLIReasonContains(reason, @"evidence")) {
		return @"Required verification evidence for the published result is unavailable.";
	}
	if (MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorDefinitionIncompatible)) {
		return @"The published result was created for a different document definition.";
	}
	if (MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorContextIncompatible)) {
		return @"The published result is not bound to the current execution context.";
	}
	if (MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorUnsupportedPublication)) {
		return @"The published result uses a format this build does not support.";
	}
	if (MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorContentDigestMismatch)) {
		return @"The published result content does not match its verified digest. Refresh the report.";
	}
	if (MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorStructuralDamage)) {
		return @"The published result's structure does not match its verified metadata. Refresh the report.";
	}
	if (MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorReceiptInvalid) ||
		MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorReceiptUnavailable)) {
		return @"The published result metadata is invalid or incomplete. Refresh the report.";
	}
	if (MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorPublicationChanged)) {
		return @"The publication changed; the requested generation is no longer available.";
	}
	if (MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorInvalidated)) {
		return @"The verified result is no longer available.";
	}
	if (MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorPermission)) {
		return @"The result cache is not authorized for verified reading.";
	}
	if (MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorAdapterUnavailable)) {
		return @"A verified SQLite connection is not available on this platform.";
	}
	if (MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorDatabaseInUse) ||
		MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorCloseTimedOut)) {
		return @"The verified result is in use; retry the operation.";
	}
	if (MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorInvalidRequest)) {
		return @"The verified result selection is invalid.";
	}
	if (MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorUnverifiedHistorical)) {
		return @"The cached result uses a legacy receipt and is not content-verified.";
	}
	if (MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorIO) ||
		MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorReceiptUnavailable)) {
		return @"The verified result could not be read.";
	}
	if (MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorCancelled)) {
		return @"The operation was cancelled.";
	}
	return @"The verified result could not be used.";
}

NSString *MADCLIVerifiedDetailText(NSError *error) {
	if (error == nil) return @"The verified result could not be used.";
	if ([error.domain isEqualToString: MADQLErrorDomain]) {
		return error.localizedDescription.length > 0 ? error.localizedDescription : @"The verified result could not be used.";
	}
	return MADCLIVerifiedSafeMessage(error);
}

static NSError *MADCLIErrorAddingUnderlying(NSError *error, NSError *underlying) {
	if (underlying == nil) return error;
	NSMutableDictionary *info = [error.userInfo mutableCopy] ?: [NSMutableDictionary dictionary];
	info[NSUnderlyingErrorKey] = underlying;
	return [NSError errorWithDomain: error.domain code: error.code userInfo: info];
}

NSError *MADCLIVerifiedDeliveryError(NSError *underlying, NSString *phase) {
	if (underlying != nil && [underlying.domain isEqualToString: MADQLErrorDomain]) {
		NSString *code = underlying.userInfo[MADQLDiagnosticCodeErrorKey];
		if ([code isEqualToString: @"E_GENERATION"] || [code isEqualToString: @"E_CANCELLED"]) {
			return underlying;
		}
	}
	NSString *safePhase = phase.length > 0 ? phase : @"read";
	NSString *message = MADCLIVerifiedSafeMessage(underlying);
	if (MADCLIVerifiedErrorIsCancellation(underlying)) {
		return MADCLIErrorAddingUnderlying(MADQLErrorMake(MADQLErrorCancelled, @"E_CANCELLED", message, safePhase, nil, nil), underlying);
	}
	return MADCLIErrorAddingUnderlying(MADQLErrorMake(MADQLErrorInput, @"E_GENERATION", message, safePhase, nil, nil), underlying);
}

static NSError *MADCLIVerifiedSyntheticFailure(MADVerifiedResultErrorCode code,
											   NSString *category,
											   NSString *reason,
											   NSString *message,
											   NSString *generation) {
	NSMutableDictionary *info = [NSMutableDictionary dictionary];
	info[NSLocalizedDescriptionKey] = message;
	if (category.length > 0) info[MADVerifiedResultFailureCategoryErrorKey] = category;
	if (reason.length > 0) info[MADVerifiedResultReasonErrorKey] = reason;
	if (generation.length > 0) info[MADVerifiedResultEntryGenerationErrorKey] = generation;
	return [NSError errorWithDomain: MADVerifiedResultErrorDomain code: code userInfo: info];
}

static BOOL MADCLIVerifiedErrorIsConfirmedInvalid(NSError *error) {
	if (error == nil) return NO;
	if (MADCLIVerifiedErrorIsCancellation(error)) return NO;
	NSString *category = nil;
	NSString *reason = nil;
	MADCLICollectErrorTokens(error, &category, &reason);
	for (NSString *token in @[ @"content_digest_mismatch", @"structural_damage",
								 @"malformed_receipt", @"inconsistent_metadata",
								 @"incomplete_publication", @"unsupported_publication" ]) {
		if ([category isEqualToString: token]) return YES;
	}
	if ([reason isEqualToString: @"unsupported_version"]) return YES;
	if (MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorContentDigestMismatch) ||
		MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorStructuralDamage) ||
		MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorReceiptInvalid) ||
		MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorUnsupportedPublication)) return YES;
	return NO;
}

NSString *MADCLIVerificationStructureTokenForError(NSError *error) {
	if (error == nil) return @"unavailable";
	if (MADCLIVerifiedErrorIsConfirmedInvalid(error)) return @"invalid";
	return @"unavailable";
}

NSDictionary<NSString *, NSString *> *MADCLIVerificationObjectForView(MADCLIVerifiedResultView *view, BOOL rowsRead) {
	NSString *structure = @"unavailable";
	NSString *content = @"not-checked";
	if (view != nil) {
		if (view.declaredOnly || view.operation == MADVerifiedResultOperationInspectMetadata) {
			structure = MADCLIVerificationStructureTokenForError(view.failureError);
			if (view.metadataValidated && view.failureError == nil) structure = @"unavailable";
		} else if (view.structurallyAvailable) {
			structure = @"verified";
		} else if (view.structureState == MADVerifiedResultStructureStateInvalid) {
			structure = @"invalid";
		} else if (view.structureState == MADVerifiedResultStructureStateUnavailable ||
				   view.structureState == MADVerifiedResultStructureStateUnobserved) {
			structure = MADCLIVerificationStructureTokenForError(view.failureError);
			if (view.structureState == MADVerifiedResultStructureStateUnavailable) structure = @"unavailable";
		}
		if (!view.declaredOnly && view.metadataValidated &&
			view.contentVerificationState == MADVerifiedResultContentStateVerified) {
			content = @"verified";
		}
	}
	return @{
		@"structure": structure,
		@"rows": rowsRead ? @"read" : @"not-read",
		@"content": content,
	};
}

#pragma mark - Delivery

@interface MADCLIVerifiedDelivery ()
@property (nonatomic, readwrite, copy) NSString *documentURLPath;
@property (nonatomic, readwrite, copy) NSString *documentFingerprint;
@property (nonatomic, readwrite, copy) NSString *publicationId;
@property (nonatomic, readwrite, copy) NSString *publishedAt;
@property (nonatomic, readwrite, copy) NSString *executedAt;
@property (nonatomic, readwrite, strong) MADVerifiedResult *handle;
@property (nonatomic, readwrite) BOOL isClosed;
@property (nonatomic, copy, nullable) NSString *storedParameterDeclarationDigest;
@property (nonatomic, copy, nullable) NSDictionary<NSString *, id> *storedNormalizedParameterValues;
@end

static BOOL MADCLIVerifiedValidateParameterBinding(NSArray<MADQLParameterDeclaration *> *declarations,
													NSDictionary<NSString *, id> *normalizedValues,
													NSString *storedDigest,
													NSDictionary<NSString *, id> *storedValues,
													NSError **error) {
	declarations = declarations ?: @[];
	if (declarations.count > 0) {
		if (storedValues == nil || storedDigest.length == 0) {
			if (error != NULL) {
				*error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
					@"The verified result's parameter evidence is unavailable.", @"read", nil, nil);
			}
			return NO;
		}
		NSString *documentDigest = MADPublicationParameterDeclarationDigest(declarations);
		if (documentDigest == nil ||
			[documentDigest caseInsensitiveCompare: storedDigest] != NSOrderedSame) {
			if (error != NULL) {
				*error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
					@"The verified result was produced with different parameter declarations.", @"read", nil, nil);
			}
			return NO;
		}
		NSDictionary<NSString *, id> *normalizedSupplied = nil;
		NSDictionary<NSString *, id> *normalizedStored = nil;
		NSError *normalizeError = nil;
		if (!MADPublicationNormalizeParameterValues(declarations, normalizedValues ?: @{}, NO, &normalizedSupplied, &normalizeError) ||
			!MADPublicationNormalizeParameterValues(declarations, storedValues, NO, &normalizedStored, &normalizeError)) {
			if (error != NULL) {
				*error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
					@"The parameter values do not match the verified publication.", @"read", nil, nil);
			}
			return NO;
		}
		if (![(normalizedSupplied ?: @{}) isEqualToDictionary: (normalizedStored ?: @{})]) {
			if (error != NULL) {
				*error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
					@"The parameter values do not match the verified publication.", @"read", nil, nil);
			}
			return NO;
		}
	} else {
		BOOL storedValuesEmpty = storedValues == nil || storedValues.count == 0;
		BOOL digestEmptyOrAbsent = storedDigest.length == 0;
		if (!digestEmptyOrAbsent) {
			NSString *emptyDigest = MADPublicationParameterDeclarationDigest(@[]);
			if (emptyDigest == nil ||
				[emptyDigest caseInsensitiveCompare: storedDigest] != NSOrderedSame) {
				if (error != NULL) {
					*error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
						@"The verified result was produced with different parameter declarations.", @"read", nil, nil);
				}
				return NO;
			}
		}
		BOOL suppliedEmpty = normalizedValues == nil || normalizedValues.count == 0;
		if (!storedValuesEmpty || !suppliedEmpty) {
			if (error != NULL) {
				*error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
					@"The verified publication declares no parameters.", @"read", nil, nil);
			}
			return NO;
		}
	}
	return YES;
}

@implementation MADCLIVerifiedDelivery

- (instancetype)initWithHandle:(MADVerifiedResult *)handle
					 documentURL:(NSURL *)documentURL
			   documentFingerprint:(NSString *)documentFingerprint
	   parameterDeclarationDigest:(NSString *)parameterDeclarationDigest
		  normalizedParameterValues:(NSDictionary<NSString *, id> *)normalizedParameterValues
						   error:(NSError **)error {
	if (handle == nil || documentURL == nil || documentFingerprint.length == 0) {
		if (error != NULL) {
			*error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
				@"The verified delivery binding is incomplete.", @"read", nil, nil);
		}
		return nil;
	}
	MADReceiptV3CheckedFacts required = MADReceiptV3CheckedFactsMetadataIntegrity |
		MADReceiptV3CheckedFactsExecutionDefinition |
		MADReceiptV3CheckedFactsParameterBinding |
		MADReceiptV3CheckedFactsExecutionContextBinding |
		MADReceiptV3CheckedFactsSources |
		MADReceiptV3CheckedFactsNodePlan |
		MADReceiptV3CheckedFactsMapAssociations |
		MADReceiptV3CheckedFactsMapContentIdentity;
	if (handle.isClosed || handle.isInvalidated || !handle.metadataValidated ||
		!handle.wholePublicationMapsVerified ||
		(handle.checkedFacts & required) != required) {
		if (error != NULL) {
			*error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
				@"The verified result has not completed independent metadata verification.", @"read", nil, nil);
		}
		return nil;
	}
	if (self = [super init]) {
		_handle = handle;
		_documentURLPath = [[documentURL URLByStandardizingPath] path] ?: documentURL.path ?: @"";
		_documentFingerprint = [documentFingerprint copy];
		_storedParameterDeclarationDigest = [parameterDeclarationDigest copy];
		_storedNormalizedParameterValues = [normalizedParameterValues copy];
		_publicationId = [handle.publicationId copy];
		_publishedAt = [handle.publishedAt copy] ?: @"";
		_executedAt = [handle.executedAt copy] ?: @"";
	}
	return self;
}

- (void)dealloc {
	[_handle closeWithError:NULL];
}

- (BOOL)bindToDocumentAtURL:(NSURL *)documentURL
				   document:(id<MADDocumentDataProtocol>)document
	normalizedParameterValues:(NSDictionary<NSString *, id> *)normalizedValues
					  error:(NSError **)error {
	NSString *requestedPath = [[documentURL URLByStandardizingPath] path] ?: documentURL.path ?: @"";
	if (![requestedPath isEqualToString: self.documentURLPath]) {
		if (error != NULL) {
			*error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
				@"The verified result belongs to a different document.", @"read", nil, nil);
		}
		return NO;
	}
	NSString *actualFingerprint = MADPublicationDocumentFingerprint(documentURL, NULL);
	if (actualFingerprint.length == 0 ||
		[actualFingerprint caseInsensitiveCompare: self.documentFingerprint] != NSOrderedSame) {
		if (error != NULL) {
			*error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
				@"The document changed after its verified result was provisioned.", @"read", nil, nil);
		}
		return NO;
	}
	NSArray<MADQLParameterDeclaration *> *declarations = nil;
	NSError *declarationError = nil;
	if (!MADPublicationParameterDeclarationsForDocument(document, &declarations, NULL, &declarationError)) {
		if (error != NULL) *error = MADCLIVerifiedDeliveryError(declarationError, @"read");
		return NO;
	}
	declarations = declarations ?: @[];
	return MADCLIVerifiedValidateParameterBinding(declarations, normalizedValues,
		self.storedParameterDeclarationDigest, self.storedNormalizedParameterValues, error);
}

- (BOOL)validateNormalizedParameterValues:(NSDictionary<NSString *, id> *)normalizedValues
							 declarations:(NSArray<MADQLParameterDeclaration *> *)declarations
									error:(NSError **)error {
	return MADCLIVerifiedValidateParameterBinding(declarations, normalizedValues,
		self.storedParameterDeclarationDigest, self.storedNormalizedParameterValues, error);
}

- (BOOL)hasEntryForQueryIdentifier:(NSString *)queryIdentifier {
	return queryIdentifier.length > 0 && [self.handle entryForQueryIdentifier: queryIdentifier] != nil;
}

- (NSString *)generationForQueryIdentifier:(NSString *)queryIdentifier {
	if (queryIdentifier.length == 0) return nil;
	return [self.handle entryForQueryIdentifier: queryIdentifier].generation;
}

- (BOOL)validateRequestedGeneration:(NSString *)requestedGeneration
				  forQueryIdentifier:(NSString *)queryIdentifier
								error:(NSError **)error {
	MADVerifiedResultEntry *entry = queryIdentifier.length > 0
		? [self.handle entryForQueryIdentifier: queryIdentifier] : nil;
	if (entry == nil) {
		if (error != NULL) {
			*error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
				@"The requested result is not part of the verified publication.", @"read", nil, nil);
		}
		return NO;
	}
	if (requestedGeneration != nil && ![requestedGeneration isEqualToString: entry.generation]) {
		if (error != NULL) {
			*error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
				@"The reviewed generation is not available in the verified publication.", @"read", nil, nil);
		}
		return NO;
	}
	return YES;
}

- (MADVerifiedResultEntry *)entryForQueryIdentifier:(NSString *)queryIdentifier {
	if (queryIdentifier.length == 0) return nil;
	return [self.handle entryForQueryIdentifier: queryIdentifier];
}

- (MADCLIVerifiedResultView *)metadataViewForQueryIdentifier:(NSString *)queryIdentifier
													   error:(NSError **)error {
	MADVerifiedResultObservation *observation = [self.handle observeOperation: MADVerifiedResultOperationInspectMetadata
															  queryIdentifiers: @[ queryIdentifier ?: @"" ]
																 freshContent: NO
																		error: NULL];
	MADCLIVerifiedResultView *view = [[MADCLIVerifiedResultView alloc] init];
	view.operation = observation.operation;
	view.queryIdentifier = observation.selectedQueryIdentifiers.firstObject ?: queryIdentifier ?: @"";
	view.rawObservation = observation;
	MADVerifiedResultEntry *entry = [self entryForQueryIdentifier: queryIdentifier];
	view.generation = entry.generation ?: @"";
	view.publishedAt = self.publishedAt;
	view.metadataValidated = observation.metadataValidated;
	view.declaredOnly = YES;
	MADVerifiedResultEntryObservation *entryObservation = [observation entryObservationForQueryIdentifier: queryIdentifier];
	view.declaredRowCount = entryObservation.declaredRowCount;
	// Deliberately no retained observed count, structure, content or
	// consumption claim: a metadata-only operation establishes none of them.
	view.observedRowCount = nil;
	view.structureState = MADVerifiedResultStructureStateUnobserved;
	view.contentVerificationState = MADVerifiedResultContentStateUnchecked;
	view.structurallyAvailable = NO;
	view.contentVerified = NO;
	view.mayConsumeRows = NO;
	view.rowConsumptionRefusalReason = observation.metadataValidated ? @"inspection_only"
		: (observation.rowConsumptionRefusalReason ?: @"metadata_unvalidated");
	view.failureError = entryObservation.failureError ?: observation.failureError;
	if (view.failureError == nil && !observation.metadataValidated) {
		view.failureError = MADCLIVerifiedSyntheticFailure(MADVerifiedResultErrorReceiptInvalid,
			@"inconsistent_metadata", @"metadata_unvalidated",
			@"The published result metadata could not be validated.", entry.generation);
	}
	view.cancelled = observation.cancelled;
	view.reusedCurrentVerification = NO;
	view.mapBytesVerifiedDuringObservation = observation.mapBytesVerifiedDuringObservation;
	view.rowBytesHashedDuringObservation = observation.rowBytesHashedDuringObservation;
	view.snapshotBytesCopiedDuringObservation = observation.snapshotBytesCopiedDuringObservation;
	if (error != NULL) *error = view.failureError;
	return view;
}

- (MADCLIVerifiedResultView *)observationViewForOperation:(MADVerifiedResultOperation)operation
										  queryIdentifier:(NSString *)queryIdentifier
											 freshContent:(BOOL)freshContent
													error:(NSError **)error {
	MADVerifiedResultEntry *priorEntry = [self entryForQueryIdentifier: queryIdentifier];
	BOOL priorStructurallyVerified = priorEntry != nil &&
		priorEntry.structureState == MADVerifiedResultStructureStateValid &&
		priorEntry.contentVerificationState == MADVerifiedResultContentStateVerified;
	MADVerifiedResultObservation *observation = [self.handle observeOperation: operation
															  queryIdentifiers: @[ queryIdentifier ?: @"" ]
																 freshContent: freshContent
																		error: NULL];
	NSError *validationError = nil;
	if (![self.handle validateObservation: observation error: &validationError]) {
		// The immutable observation still records its captured facts; the
		// boundary revalidation failure is reported through the view error.
	}
	MADCLIVerifiedResultView *view = [[MADCLIVerifiedResultView alloc] init];
	view.operation = observation.operation;
	view.queryIdentifier = observation.selectedQueryIdentifiers.firstObject ?: queryIdentifier ?: @"";
	view.rawObservation = observation;
	MADVerifiedResultEntry *entry = [self entryForQueryIdentifier: queryIdentifier];
	view.generation = entry.generation ?: @"";
	view.publishedAt = self.publishedAt;
	view.metadataValidated = observation.metadataValidated;
	view.declaredOnly = NO;
	MADVerifiedResultEntryObservation *entryObservation = [observation entryObservationForQueryIdentifier: queryIdentifier];
	view.declaredRowCount = entryObservation.declaredRowCount;
	view.observedRowCount = entryObservation.observedRowCount;
	view.structureState = entryObservation.structureState;
	view.contentVerificationState = entryObservation.contentVerificationState;
	view.structurallyAvailable = observation.metadataValidated && observation.selectionCurrent &&
		entryObservation != nil && entryObservation.structurallyAvailable &&
		entryObservation.structureState == MADVerifiedResultStructureStateValid &&
		entryObservation.failureError == nil && observation.failureError == nil;
	view.contentVerified = observation.metadataValidated && observation.selectionCurrent &&
		entryObservation != nil &&
		entryObservation.contentVerificationState == MADVerifiedResultContentStateVerified &&
		entryObservation.failureError == nil && observation.failureError == nil;
	view.mayConsumeRows = operation == MADVerifiedResultOperationConsumeRows &&
		observation.mayConsumeRows && entryObservation.rowConsumptionPermitted &&
		entryObservation.failureError == nil && observation.failureError == nil &&
		!observation.cancelled;
	view.rowConsumptionRefusalReason = observation.rowConsumptionRefusalReason;
	view.cancelled = observation.cancelled;
	view.failureError = entryObservation.failureError ?: observation.failureError ?: validationError;
	if (view.failureError == nil && !view.structurallyAvailable) {
		if (observation.cancelled) {
			view.failureError = MADCLIVerifiedSyntheticFailure(MADVerifiedResultErrorCancelled,
				@"cancelled", @"cancelled", @"The operation was cancelled.", entry.generation);
		} else if (entryObservation.structureState == MADVerifiedResultStructureStateInvalid) {
			view.failureError = MADCLIVerifiedSyntheticFailure(MADVerifiedResultErrorStructuralDamage,
				@"structural_damage", @"structure_invalid",
				@"The published result's structure does not match its verified metadata.", entry.generation);
		} else if (entryObservation.structureState == MADVerifiedResultStructureStateUnavailable) {
			view.failureError = MADCLIVerifiedSyntheticFailure(MADVerifiedResultErrorIO,
				nil, @"structure_unavailable", @"The verified result structure could not be observed.", entry.generation);
		} else {
			view.failureError = MADCLIVerifiedSyntheticFailure(MADVerifiedResultErrorInvalidated,
				nil, @"structure_unobserved", @"The verified result structure has not been observed.", entry.generation);
		}
	}
	if (view.failureError == nil && operation == MADVerifiedResultOperationConsumeRows && !view.mayConsumeRows) {
		NSString *reason = view.rowConsumptionRefusalReason;
		if ([reason isEqualToString: @"content_invalid"] || [reason isEqualToString: @"structure_invalid"]) {
			view.failureError = MADCLIVerifiedSyntheticFailure(MADVerifiedResultErrorStructuralDamage,
				@"structural_damage", reason ?: @"structure_invalid",
				@"The published result is not usable.", entry.generation);
		} else if ([reason isEqualToString: @"content_unchecked"] || [reason isEqualToString: @"operation_failed"]) {
			view.failureError = MADCLIVerifiedSyntheticFailure(MADVerifiedResultErrorStructuralDamage,
				@"content_digest_mismatch", reason ?: @"content_unchecked",
				@"The published result content could not be verified.", entry.generation);
		}
	}
	view.reusedCurrentVerification = priorStructurallyVerified && !freshContent &&
		observation.mapBytesVerifiedDuringObservation == 0 &&
		observation.rowBytesHashedDuringObservation == 0 &&
		observation.snapshotBytesCopiedDuringObservation == 0;
	view.mapBytesVerifiedDuringObservation = observation.mapBytesVerifiedDuringObservation;
	view.rowBytesHashedDuringObservation = observation.rowBytesHashedDuringObservation;
	view.snapshotBytesCopiedDuringObservation = observation.snapshotBytesCopiedDuringObservation;
	if (error != NULL) *error = view.failureError;
	return view;
}

- (MADCLIVerifiedResultView *)structureViewForQueryIdentifier:(NSString *)queryIdentifier
												 freshContent:(BOOL)freshContent
														error:(NSError **)error {
	return [self observationViewForOperation: MADVerifiedResultOperationInspectStructure
							 queryIdentifier: queryIdentifier
								freshContent: freshContent
									   error: error];
}

- (MADCLIVerifiedResultView *)consumeViewForQueryIdentifier:(NSString *)queryIdentifier
											   freshContent:(BOOL)freshContent
													  error:(NSError **)error {
	return [self observationViewForOperation: MADVerifiedResultOperationConsumeRows
							 queryIdentifier: queryIdentifier
								freshContent: freshContent
									   error: error];
}

- (BOOL)revalidateView:(MADCLIVerifiedResultView *)view
				 error:(NSError **)error {
	if (view == nil || view.rawObservation == nil) {
		if (error != NULL) {
			*error = MADCLIVerifiedSyntheticFailure(MADVerifiedResultErrorInvalidRequest, nil,
				@"observation_invalid", @"The verified result observation is unavailable.", nil);
		}
		return NO;
	}
	NSError *validationError = nil;
	if (![self.handle validateObservation: view.rawObservation error: &validationError]) {
		if (error != NULL) {
			*error = validationError ?: MADCLIVerifiedSyntheticFailure(MADVerifiedResultErrorInvalidated, nil,
				@"observation_stale", @"The verified result observation is no longer current.", view.generation);
		}
		return NO;
	}
	MADVerifiedResultEntry *entry = [self entryForQueryIdentifier: view.queryIdentifier];
	if (entry == nil || self.handle.isClosed || self.handle.isInvalidated ||
		entry.structureState != MADVerifiedResultStructureStateValid ||
		entry.contentVerificationState != MADVerifiedResultContentStateVerified) {
		if (error != NULL) {
			*error = MADCLIVerifiedSyntheticFailure(MADVerifiedResultErrorInvalidated, nil,
				@"entry_not_usable", @"The verified result entry is no longer usable.", view.generation);
		}
		return NO;
	}
	if (view.operation == MADVerifiedResultOperationConsumeRows &&
		(!view.mayConsumeRows || entry.rowContentVerified == NO)) {
		if (error != NULL) {
			*error = MADCLIVerifiedSyntheticFailure(MADVerifiedResultErrorInvalidated, nil,
				@"consumption_not_permitted", @"Row consumption is no longer permitted.", view.generation);
		}
		return NO;
	}
	return YES;
}

- (nullable MADReportExportSource *)newSourceForQueryIdentifier:(NSString *)queryIdentifier
													   document:(id<MADDocumentDataProtocol>)document
														  query:(nullable RptqQuery *)query
											fullStreamFresh:(BOOL)fullStreamFresh
														error:(NSError **)error {
	RptqDocument *model = document.activeDocumentModel;
	BOOL root = query == nil || [query isLayoutRootInDocument: model];
	NSString *factoryIdentifier = root ? @"0" : [NSString stringWithFormat: @"%lld", (long long)query.identifier];
	if (![factoryIdentifier isEqualToString: queryIdentifier]) {
		if (error != NULL) {
			*error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
				@"The verified result does not match the requested query.", @"read", nil, nil);
		}
		return nil;
	}
	NSError *tableError = nil;
	MADDataTableFast *table = [self.handle newVerifiedTableForQueryIdentifier: queryIdentifier
													freshContentVerification: NO
																	  error: &tableError];
	if (table == nil) {
		if (error != NULL) *error = MADCLIVerifiedDeliveryError(tableError, @"read");
		return nil;
	}
	NSError *sourceError = nil;
	MADReportExportSource *source = [MADReportExportSource verifiedSourceWithTable: table
																		  document: document
																			 query: query
						   fullStreamFreshContentVerification: fullStreamFresh
																			 error: &sourceError];
	if (source == nil) {
		[table closeConnections];
		if (error != NULL) {
			if (sourceError != nil &&
				([sourceError.domain isEqualToString: @"MADReportExport"] ||
				 [sourceError.domain isEqualToString: MADDocumentExecutionErrorDomain])) {
				*error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
					sourceError.localizedDescription ?: MADCLIVerifiedSafeMessage(sourceError),
					@"read", nil, nil);
			} else {
				*error = MADCLIVerifiedDeliveryError(sourceError, @"read");
			}
		}
		return nil;
	}
	return source;
}

- (nullable MADReportExportSource *)newExportSourceForQueryIdentifier:(NSString *)queryIdentifier
															 document:(id<MADDocumentDataProtocol>)document
																query:(nullable RptqQuery *)query
														  consumeView:(MADCLIVerifiedResultView *)consumeView
																error:(NSError **)error {
	if (consumeView == nil || consumeView.operation != MADVerifiedResultOperationConsumeRows ||
		!consumeView.mayConsumeRows || consumeView.failureError != nil || consumeView.cancelled ||
		![consumeView.queryIdentifier isEqualToString: queryIdentifier]) {
		if (error != NULL) {
			*error = MADCLIVerifiedDeliveryError(consumeView.failureError, @"read");
		}
		return nil;
	}
	NSError *revalidateError = nil;
	if (![self revalidateView: consumeView error: &revalidateError]) {
		if (error != NULL) *error = MADCLIVerifiedDeliveryError(revalidateError, @"read");
		return nil;
	}
	MADVerifiedResultEntry *entry = [self entryForQueryIdentifier: queryIdentifier];
	if (entry == nil || ![entry.generation isEqualToString: consumeView.generation] ||
		!entry.rowContentVerified ||
		entry.contentVerificationState != MADVerifiedResultContentStateVerified ||
		entry.structureState != MADVerifiedResultStructureStateValid) {
		if (error != NULL) {
			*error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
				@"The verified result entry is no longer usable.", @"read", nil, nil);
		}
		return nil;
	}
	return [self newSourceForQueryIdentifier: queryIdentifier
									document: document
									   query: query
							  fullStreamFresh: NO
									   error: error];
}

- (nullable MADReportExportSource *)newPresentationSourceForQueryIdentifier:(NSString *)queryIdentifier
																  document:(id<MADDocumentDataProtocol>)document
																	 query:(nullable RptqQuery *)query
															 structureView:(MADCLIVerifiedResultView *)structureView
																	 error:(NSError **)error {
	if (structureView == nil || structureView.operation != MADVerifiedResultOperationInspectStructure ||
		!structureView.structurallyAvailable || structureView.failureError != nil ||
		![structureView.queryIdentifier isEqualToString: queryIdentifier]) {
		if (error != NULL) {
			*error = MADCLIVerifiedDeliveryError(structureView.failureError, @"read");
		}
		return nil;
	}
	NSError *revalidateError = nil;
	if (![self revalidateView: structureView error: &revalidateError]) {
		if (error != NULL) *error = MADCLIVerifiedDeliveryError(revalidateError, @"read");
		return nil;
	}
	return [self newSourceForQueryIdentifier: queryIdentifier
									document: document
									   query: query
							  fullStreamFresh: YES
									   error: error];
}

- (BOOL)closeWithError:(NSError **)error {
	if (self.isClosed) return YES;
	BOOL ok = [self.handle closeWithError: error];
	if (ok || self.handle.isClosed) self.isClosed = YES;
	return ok;
}

@end
