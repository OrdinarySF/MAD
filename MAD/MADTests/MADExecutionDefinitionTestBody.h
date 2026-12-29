//
//  MADExecutionDefinitionTestBody.h
//  MADTests / Linux Tests / Windows Engine Tests (shared portable body)
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Shared permanent tests for the R1.0D3C execution-definition projection,
//  compatibility decisions and preview provenance/promotion eligibility.
//  The wrapper defines MAD_PASS/MAD_PASS_EQUAL before including this header.
//

#import <Foundation/Foundation.h>

#import <MAD/MADExecutionDefinition.h>
#import <MAD/MADHeadlessDocument.h>
#import <MAD/MADDocumentDataProtocol.h>
#import <MAD/MADDocumentObjectType.h>
#import <MAD/RptqDocument.h>
#import <MAD/RptqDocument+Extras.h>
#import <MAD/RptqDocumentElementLabelDataField.h>
#import <MAD/RptqDatabase.h>
#import <MAD/RptqDatabase+Extras.h>
#import <MAD/RptqDatabaseCredentals.h>
#import <MAD/RptqDatabaseSchemaTable.h>
#import <MAD/RptqDatabaseSchemaField.h>
#import <MAD/RptqQuery.h>
#import <MAD/RptqQueryTable.h>
#import <MAD/RptqQueryTable+Extras.h>
#import <MAD/RptqQueryField.h>
#import <MAD/RptqQueryField+Extras.h>
#import <MAD/RptqStoreContext.h>
#import <MADFoundation/MADSHA256.h>
#import <MADSqlite3/MADDatabaseConnectionSqlite3.h>

#if defined(__APPLE__)
#import <sqlite3.h>
#else
#import <MADSqlite3/sqlite3.h>
#endif

#include <stdio.h>
#include <string.h>

NS_ASSUME_NONNULL_BEGIN

static NSString *MADEDTNewDirectory(void) {
	NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat:@"mad-edt-%@", NSUUID.UUID.UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath:path
							  withIntermediateDirectories:YES
											   attributes:nil error:NULL];
	return path;
}

static BOOL MADEDTExecSQL(NSURL *url, NSString *sql) {
	sqlite3 *database = NULL;
	int flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX;
#if defined(_WIN32)
	const char *path = url.path.UTF8String;
#else
	const char *path = url.path.fileSystemRepresentation;
#endif
	if (sqlite3_open_v2(path, &database, flags, NULL) != SQLITE_OK) {
		if (database != NULL) sqlite3_close(database);
		return NO;
	}
	char *message = NULL;
	int status = sqlite3_exec(database, sql.UTF8String, NULL, NULL, &message);
	if (message != NULL) sqlite3_free(message);
	sqlite3_close(database);
	return status == SQLITE_OK;
}

/// Builds a small deterministic classic document with a sibling SQLite source.
/// `fieldOrder` controls query-field creation order (and therefore identifiers);
/// `activeFields` controls the dynamic layout labels, which drive the classic
/// active-field projection.  `labelText` changes only presentation text.
static MADHeadlessDocument * _Nullable MADEDTCreateClassicDocument(NSString *directory,
																  NSString *fileName,
																  NSArray<NSString *> *fieldOrder,
																  NSArray<NSString *> *activeFields,
																  NSString *labelText,
																  NSError * _Nullable * _Nullable outError) {
	NSURL *sourceURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"ledger.sqlite3"]];
	NSString *ddl = @"CREATE TABLE ledger(entry_id INTEGER PRIMARY KEY, label TEXT, note TEXT);";
	if (!MADEDTExecSQL(sourceURL, ddl)) {
		if (outError != NULL) *outError = [NSError errorWithDomain:@"MADEDT" code:1
														  userInfo:@{ NSLocalizedDescriptionKey: @"source setup failed" }];
		return nil;
	}
	NSURL *documentURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:fileName]];
	MADDatabaseConnectionSqlite3 *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:sourceURL];
	NSError *error = nil;
	MADHeadlessDocument *authored = [MADHeadlessDocument createDocumentAtURL:documentURL
													   withDatabaseConnection:connection
																 credentials:nil
																	   error:&error];
	if (authored == nil) {
		if (outError != NULL) *outError = error;
		return nil;
	}
	RptqStoreContext *context = authored.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext:context];
	RptqDatabase *database = model.hasDatabaseSchemas.anyObject;
	RptqDatabaseSchemaTable *schemaTable = nil;
	for (RptqDatabaseSchemaTable *candidate in database.hasTables) {
		if ([candidate.name isEqualToString:@"ledger"]) { schemaTable = candidate; break; }
	}
	if (schemaTable == nil) {
		if (outError != NULL) *outError = [NSError errorWithDomain:@"MADEDT" code:2
														  userInfo:@{ NSLocalizedDescriptionKey: @"schema missing" }];
		return nil;
	}
	NSMutableDictionary<NSString *, RptqDatabaseSchemaField *> *schemaByName = [NSMutableDictionary dictionary];
	for (RptqDatabaseSchemaField *schemaField in schemaTable.hasFields) {
		schemaByName[schemaField.name] = schemaField;
	}
	RptqQuery *query = database.defaultQuery;
	RptqQueryTable *queryTable = [RptqQueryTable newQueryTableForSchemaTable:schemaTable
																   database:database
												   forManagedObjectContext:context];
	NSMutableSet *queryFields = [NSMutableSet set];
	NSMutableDictionary<NSString *, RptqQueryField *> *fieldByName = [NSMutableDictionary dictionary];
	for (NSString *fieldName in fieldOrder) {
		RptqDatabaseSchemaField *schemaField = schemaByName[fieldName];
		if (schemaField == nil) continue;
		RptqQueryField *queryField = [RptqQueryField newQueryField:context];
		queryField.inQueryTable = queryTable;
		queryField.databaseSchemaField = schemaField;
		[queryFields addObject:queryField];
		fieldByName[fieldName] = queryField;
	}
	queryTable.hasQueryFields = queryFields;
	for (NSString *activeName in activeFields) {
		RptqQueryField *field = fieldByName[activeName];
		if (field == nil) continue;
		RptqDocumentElementLabelDataField *label =
			(RptqDocumentElementLabelDataField *)[context insertObjectForEntity:@"RptqDocumentElementLabelDataField"
																	 identifier:0];
		label.type = MADPrintPageElementTypeLabelDynamic;
		label.referencesQueryField = field;
		label.text = labelText.length > 0 ? labelText : activeName;
	}
	// Store the sibling SQLite source by relative filename so the definition
	// projection vector does not embed a machine-specific temporary path.
	RptqDatabaseCredentals *credential = database.ownedByUser;
	if (credential != nil) {
		credential.host = @"ledger.sqlite3";
		credential.dbname = @"ledger.sqlite3";
		credential.key = @"sqlite3://ledger.sqlite3";
	}
	if (query == nil || ![context save:&error] ||
		![authored writeToURL:documentURL reproducible:YES error:&error]) {
		if (outError != NULL) *outError = error;
		return nil;
	}
	(void)query;
	return authored;
}

static void testExecutionDefinitionProjectionFixedVectorsAndExclusions(void) {
	NSString *directory = MADEDTNewDirectory();
	NSError *error = nil;
	MADHeadlessDocument *document = MADEDTCreateClassicDocument(
		directory, @"Vector.mad", @[@"entry_id", @"label", @"note"],
		@[@"entry_id", @"label"], @"Original label", &error);
	MAD_PASS(document != nil, "classic test document was authored: %s", MADVRUTF8(error));
	if (document == nil) return;
	MADExecutionDefinitionSnapshot *snapshot =
		[MADExecutionDefinitionSnapshot snapshotForDocument:document error:&error];
	MAD_PASS(snapshot != nil, "classic definition snapshot captured: %s", MADVRUTF8(error));
	if (snapshot == nil) return;
	MAD_PASS_EQUAL(snapshot.scheme, MADExecutionDefinitionScheme, "projection scheme");
	MAD_PASS_EQUAL(snapshot.modeToken, @"classic", "classic mode token");
	MAD_PASS(snapshot.requiredNodeIdentifiers.count == 0, "classic has no non-root nodes");
	MAD_PASS(snapshot.parameterDeclared == NO, "classic declares no parameters");
	MAD_PASS(snapshot.parameterDeclarationDigest.length == 64, "declaration digest is SHA-256 hex");
	MAD_PASS(snapshot.digest.length == 64, "definition digest is SHA-256 hex");
	// Fixed vector: an independently written reference encoder of the documented
	// MAD-EXECUTION-DEFINITION-V1 byte grammar over this one-database, one-query,
	// two-active-field fixture produces this SHA-256 on every platform.
	// Presentation exclusions proven below: dynamic label display text and
	// document archive revision are not part of the execution definition.
	MAD_PASS_EQUAL(snapshot.digest,
				   @"02e9aa6dc9779b104ad8bb4584fa55185606475b32aa074c9e86e00e7802f1b4",
				   "fixed portable classic projection vector digest");

	// Equivalent save/reload: exactly the same definition bytes must produce the
	// same digest on every platform.
	NSData *documentBytesBefore = [NSData dataWithContentsOfURL:document.fileURL];
	MADHeadlessDocument *reloaded = [[MADHeadlessDocument alloc] initWithFileURL:document.fileURL];
	MAD_PASS([reloaded readFromURL:document.fileURL error:&error],
			 "reloaded classic document opened: %s", MADVRUTF8(error));
	MADExecutionDefinitionSnapshot *reloadedSnapshot =
		[MADExecutionDefinitionSnapshot snapshotForDocument:reloaded error:&error];
	MAD_PASS(reloadedSnapshot != nil && [reloadedSnapshot.digest isEqualToString:snapshot.digest],
			 "equivalent save/reload produces the identical projection digest");
	MAD_PASS([reloadedSnapshot.scheme isEqualToString:snapshot.scheme] &&
			 [reloadedSnapshot.modeToken isEqualToString:snapshot.modeToken] &&
			 [reloadedSnapshot.parameterDeclarationDigest isEqualToString:snapshot.parameterDeclarationDigest],
			 "save/reload keeps scheme, mode and declaration digest");

	// Presentation-only change: layout label display text is excluded from the
	// execution projection; the saved archive revision changes while the
	// definition digest does not.
	RptqStoreContext *context = reloaded.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext:context];
	RptqDatabase *database = model.hasDatabaseSchemas.anyObject;
	int64_t queryId = database.defaultQuery.identifier;
	NSArray *labels = [context objectsForEntity:@"RptqDocumentElementLabelDataField"];
	MAD_PASS(labels.count == 2, "two dynamic labels exist for the two active fields");
	for (RptqDocumentElementLabelDataField *label in labels) {
		label.text = @"Changed presentation text";
	}
	MAD_PASS([context save:&error], "presentation change saved to working store: %s", MADVRUTF8(error));
	MAD_PASS([reloaded writeToURL:reloaded.fileURL reproducible:YES error:&error],
			 "presentation change archived: %s", MADVRUTF8(error));
	NSData *documentBytesAfter = [NSData dataWithContentsOfURL:reloaded.fileURL];
	MAD_PASS(documentBytesBefore != nil && ![documentBytesBefore isEqualToData:documentBytesAfter],
			 "presentation-only edit changes saved document bytes");
	MADExecutionDefinitionSnapshot *presentationSnapshot =
		[MADExecutionDefinitionSnapshot snapshotForDocument:reloaded error:&error];
	MAD_PASS(presentationSnapshot != nil &&
			 [presentationSnapshot.digest isEqualToString:snapshot.digest],
			 "presentation-only edit is excluded from the execution definition digest");
	(void)queryId;

	// Order-sensitive change: reversing query-field creation order changes field
	// identities and therefore the projection digest.
	NSString *reversedDirectory = MADEDTNewDirectory();
	error = nil;
	MADHeadlessDocument *reversed = MADEDTCreateClassicDocument(
		reversedDirectory, @"Reversed.mad", @[@"note", @"label", @"entry_id"],
		@[@"entry_id", @"label"], @"Original label", &error);
	MAD_PASS(reversed != nil, "order-variant document authored: %s", MADVRUTF8(error));
	MADExecutionDefinitionSnapshot *reversedSnapshot =
		reversed != nil ? [MADExecutionDefinitionSnapshot snapshotForDocument:reversed error:&error] : nil;
	MAD_PASS(reversedSnapshot != nil &&
			 ![reversedSnapshot.digest isEqualToString:snapshot.digest],
			 "field creation order is order-sensitive in the projection digest");

	// Selected-field-set change (a projection difference) also changes the digest.
	NSString *subsetDirectory = MADEDTNewDirectory();
	error = nil;
	MADHeadlessDocument *subset = MADEDTCreateClassicDocument(
		subsetDirectory, @"Subset.mad", @[@"entry_id", @"label", @"note"],
		@[@"entry_id"], @"Original label", &error);
	MAD_PASS(subset != nil, "projection-subset document authored: %s", MADVRUTF8(error));
	MADExecutionDefinitionSnapshot *subsetSnapshot =
		subset != nil ? [MADExecutionDefinitionSnapshot snapshotForDocument:subset error:&error] : nil;
	MAD_PASS(subsetSnapshot != nil &&
			 ![subsetSnapshot.digest isEqualToString:snapshot.digest],
			 "selected active-field projection change is order-sensitive in the digest");
}

static MADReceiptV3Source *MADEDTSource(void) {
	return [[MADReceiptV3Source alloc] initWithDriver:@"sqlite3"
										identityScheme:@"MAD-SOURCE-IDENTITY-V1"
									 identityAlgorithm:@"hmac-sha256"
										  identityKeyId:@"1111111111111111111111111111111111111111111111111111111111111111"
										 identityDigest:@"2222222222222222222222222222222222222222222222222222222222222222"];
}

static void testExecutionCompatibilityAndPreviewEligibility(void) {
	NSString *directory = MADEDTNewDirectory();
	NSError *error = nil;
	MADHeadlessDocument *document = MADEDTCreateClassicDocument(
		directory, @"Compat.mad", @[@"entry_id", @"label", @"note"],
		@[@"entry_id", @"label"], @"Original label", &error);
	MAD_PASS(document != nil, "compatibility document authored: %s", MADVRUTF8(error));
	if (document == nil) return;
	MADExecutionDefinitionSnapshot *definition =
		[MADExecutionDefinitionSnapshot snapshotForDocument:document error:&error];
	MADExecutionSourceContextSnapshot *source =
		[MADExecutionSourceContextSnapshot snapshotForDocument:document
												   documentURL:document.fileURL
														 error:&error];
	MAD_PASS(definition != nil && source != nil, "definition and source snapshots captured: %s", MADVRUTF8(error));
	if (definition == nil || source == nil) return;
	NSString *revisionA = @"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
	NSString *revisionB = @"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";

	MADExecutionCompatibilityResult *same =
		[MADExecutionCompatibility evaluateCapturedDefinition:definition
											 currentDefinition:definition
										  currentDocumentRevision:revisionA
										 capturedDocumentRevision:revisionA];
	MAD_PASS(same.compatible && same.outcome == MADExecutionCompatibilityOutcomeCompatible &&
			 same.warnings.count == 0, "identical definition/revision is compatible");
	MADExecutionCompatibilityResult *revision =
		[MADExecutionCompatibility evaluateCapturedDefinition:definition
											 currentDefinition:definition
										  currentDocumentRevision:revisionB
										 capturedDocumentRevision:revisionA];
	MAD_PASS(revision.compatible &&
			 revision.outcome == MADExecutionCompatibilityOutcomeCompatibleRevisionDifference &&
			 [revision.warnings containsObject:@"presentation_only_revision_difference"],
			 "presentation-only revision difference is compatible with warning");
	MADExecutionCompatibilityResult *missingDefinition =
		[MADExecutionCompatibility evaluateCapturedDefinition:nil
											 currentDefinition:definition
										  currentDocumentRevision:revisionA
										 capturedDocumentRevision:revisionA];
	MAD_PASS(!missingDefinition.compatible &&
			 missingDefinition.outcome == MADExecutionCompatibilityOutcomeEvidenceUnavailable &&
			 [missingDefinition.reasonToken isEqualToString:@"execution_definition_evidence_unavailable"],
			 "missing definition evidence is unavailable, not a match");

	NSString *changedDirectory = MADEDTNewDirectory();
	error = nil;
	MADHeadlessDocument *changed = MADEDTCreateClassicDocument(
		changedDirectory, @"Changed.mad", @[@"entry_id", @"label", @"note"],
		@[@"entry_id"], @"Original label", &error);
	MADExecutionDefinitionSnapshot *changedDefinition =
		changed != nil ? [MADExecutionDefinitionSnapshot snapshotForDocument:changed error:&error] : nil;
	MAD_PASS(changedDefinition != nil, "changed definition captured: %s", MADVRUTF8(error));
	MADExecutionCompatibilityResult *incompatible =
		[MADExecutionCompatibility evaluateCapturedDefinition:definition
											 currentDefinition:changedDefinition
										  currentDocumentRevision:revisionA
										 capturedDocumentRevision:revisionA];
	MAD_PASS(!incompatible.compatible &&
			 incompatible.outcome == MADExecutionCompatibilityOutcomeDefinitionIncompatible &&
			 [incompatible.categoryToken isEqualToString:@"definition_incompatible"] &&
			 [incompatible.reasonToken isEqualToString:@"execution_definition_mismatch"],
			 "changed definition is incompatible");
	MADExecutionCompatibilityResult *sameSource =
		[MADExecutionCompatibility evaluateCapturedSourceContext:source currentSourceContext:source];
	MAD_PASS(sameSource.compatible && sameSource.outcome == MADExecutionCompatibilityOutcomeCompatible,
			 "identical source context is compatible");

	// Complete provenance preserves the execution identity/time; promotion only
	// creates a plan (no writer, no document or cache mutation).
	NSString *executionId = @"11111111-1111-4111-8111-111111111111";
	NSString *publicationId = @"22222222-2222-4222-8222-222222222222";
	NSString *executedAt = @"2026-01-01T00:00:00Z";
	NSArray<MADReceiptV3Source *> *sources = @[MADEDTSource()];
	MADExecutionProvenance *provenance =
		[MADExecutionProvenance provenanceForDocument:document
										  documentURL:document.fileURL
								 documentRevisionSha256:revisionA
									  executionIdentifier:executionId
											  executedAt:executedAt
								   executionContextKeyId:@"3333333333333333333333333333333333333333333333333333333333333333"
								executionContextBinding:@"4444444444444444444444444444444444444444444444444444444444444444"
										expectedSources:sources
									  parameterDeclared:@NO
							 parameterDeclarationDigest:definition.parameterDeclarationDigest
							 parameterValueFingerprint:nil
											 error:&error];
	MAD_PASS(provenance != nil && provenance.completeForPublication,
			 "complete preview provenance captures definition, source and execution facts: %s", MADVRUTF8(error));
	MAD_PASS([provenance.definitionSnapshot.digest isEqualToString:definition.digest] &&
			 [provenance.sourceContextSnapshot.digest isEqualToString:source.digest],
			 "provenance embeds the engine-captured definition and source snapshots");
	NSData *documentBytesBefore = [NSData dataWithContentsOfURL:document.fileURL];
	NSDate *publicationDate = [NSDate dateWithTimeIntervalSince1970:1767225660.0]; // 00:01:00Z
	error = nil;
	MADExecutionPreviewPromotionPlan *plan =
		MADExecutionPreviewPromotionCreate(provenance, document, document.fileURL,
										   publicationId, publicationDate, &error);
	MAD_PASS(plan != nil && error == nil, "complete preview promotion plan created: %s", MADVRUTF8(error));
	MAD_PASS([plan.executionIdentifier isEqualToString:executionId] &&
			 [plan.executedAt isEqualToString:executedAt] &&
			 [plan.publicationIdentifier isEqualToString:publicationId] &&
			 [plan.publishedAt isEqualToString:@"2026-01-01T00:01:00Z"],
			 "promotion plan keeps the original execution identity/time verbatim");
	MAD_PASS([documentBytesBefore isEqualToData:[NSData dataWithContentsOfURL:document.fileURL]],
			 "preview promotion eligibility writes nothing to the document");

	error = nil;
	MADExecutionPreviewPromotionPlan *missingProvenance =
		MADExecutionPreviewPromotionCreate(nil, document, document.fileURL,
										   publicationId, publicationDate, &error);
	MAD_PASS(missingProvenance == nil &&
			 [error.userInfo[MADExecutionDefinitionReasonErrorKey] isEqualToString:@"missing_execution_provenance"],
			 "missing provenance refuses and never fabricates an execution time");
	MADExecutionProvenance *missingTime =
		[MADExecutionProvenance provenanceForDocument:document
										  documentURL:document.fileURL
								 documentRevisionSha256:revisionA
									  executionIdentifier:executionId
											  executedAt:nil
								   executionContextKeyId:@"3333333333333333333333333333333333333333333333333333333333333333"
								executionContextBinding:@"4444444444444444444444444444444444444444444444444444444444444444"
										expectedSources:sources
									  parameterDeclared:@NO
							 parameterDeclarationDigest:definition.parameterDeclarationDigest
							 parameterValueFingerprint:nil
											 error:NULL];
	MAD_PASS(missingTime != nil && !missingTime.completeForPublication,
			 "provenance without execution time is incomplete");
	error = nil;
	MADExecutionPreviewPromotionPlan *noTimePlan =
		MADExecutionPreviewPromotionCreate(missingTime, document, document.fileURL,
										   publicationId, publicationDate, &error);
	MAD_PASS(noTimePlan == nil &&
			 [error.userInfo[MADExecutionDefinitionReasonErrorKey] isEqualToString:@"missing_execution_provenance"],
			 "incomplete provenance refuses promotion without acquiring a fabricated executedAt");

	// Publication time cannot precede the captured execution time.
	error = nil;
	MADExecutionPreviewPromotionPlan *earlyPlan =
		MADExecutionPreviewPromotionCreate(provenance, document, document.fileURL,
										   publicationId,
										   [NSDate dateWithTimeIntervalSince1970:1767225540.0], // 23:59:00Z
										   &error);
	MAD_PASS(earlyPlan == nil &&
			 [error.userInfo[MADExecutionDefinitionReasonErrorKey] isEqualToString:@"published_before_executed"],
			 "publication time before execution time is refused");
	// A publication identity must be new and valid.
	error = nil;
	MADExecutionPreviewPromotionPlan *sameIdPlan =
		MADExecutionPreviewPromotionCreate(provenance, document, document.fileURL,
										   executionId, publicationDate, &error);
	MAD_PASS(sameIdPlan == nil &&
			 [error.userInfo[MADExecutionDefinitionReasonErrorKey] isEqualToString:@"invalid_publication_identity"],
			 "reusing the execution identifier as publication identity is refused");
	// A changed definition no longer matches the captured preview execution.
	error = nil;
	MADExecutionPreviewPromotionPlan *changedPlan =
		MADExecutionPreviewPromotionCreate(missingTime == nil ? provenance : provenance,
										   changed, changed.fileURL, publicationId, publicationDate, &error);
	MAD_PASS(changedPlan == nil &&
			 [error.userInfo[MADExecutionDefinitionReasonErrorKey] isEqualToString:@"execution_definition_mismatch"],
			 "changed current definition refuses preview promotion");

	// An effective source resolution change is observed as a different source
	// context while the stored relative source definition stays unchanged.
	RptqStoreContext *context = document.storeContext;
	RptqDatabase *database = [RptqDocument newDocumentReadFromManagedObjectContext:context].hasDatabaseSchemas.anyObject;
	MAD_PASS(database != nil, "compatibility document has its source database");
	MADExecutionProvenance *relativeProvenance =
		[MADExecutionProvenance provenanceForDocument:document
										  documentURL:document.fileURL
								 documentRevisionSha256:revisionA
									  executionIdentifier:executionId
											  executedAt:executedAt
								   executionContextKeyId:@"3333333333333333333333333333333333333333333333333333333333333333"
								executionContextBinding:@"4444444444444444444444444444444444444444444444444444444444444444"
										expectedSources:sources
									  parameterDeclared:@NO
							 parameterDeclarationDigest:definition.parameterDeclarationDigest
							 parameterValueFingerprint:nil
											 error:NULL];
	NSURL *otherDirectoryURL = [[document.fileURL URLByDeletingLastPathComponent]
		URLByAppendingPathComponent:@"OtherDirectory/Compat.mad"];
	error = nil;
	MADExecutionPreviewPromotionPlan *sourcePlan =
		MADExecutionPreviewPromotionCreate(relativeProvenance, document, otherDirectoryURL,
										   publicationId, publicationDate, &error);
	MAD_PASS(sourcePlan == nil &&
			 [error.userInfo[MADExecutionDefinitionReasonErrorKey] isEqualToString:@"source_context_mismatch"],
			 "changed effective source context refuses preview promotion: %s", MADVRUTF8(error));

	// Parameter declarations must be complete when declared.
	MADExecutionProvenance *declaredMissing =
		[MADExecutionProvenance provenanceForDocument:document
										  documentURL:document.fileURL
								 documentRevisionSha256:revisionA
									  executionIdentifier:executionId
											  executedAt:executedAt
								   executionContextKeyId:@"3333333333333333333333333333333333333333333333333333333333333333"
								executionContextBinding:@"4444444444444444444444444444444444444444444444444444444444444444"
										expectedSources:sources
									  parameterDeclared:@YES
							 parameterDeclarationDigest:@"5555555555555555555555555555555555555555555555555555555555555555"
							 parameterValueFingerprint:nil
											 error:NULL];
	MAD_PASS(declaredMissing != nil && !declaredMissing.completeForPublication,
			 "declared parameters without a value fingerprint are incomplete provenance");
}

#define MAD_ED_FOR_EACH_TEST(X) \
	X(testExecutionDefinitionProjectionFixedVectorsAndExclusions) \
	X(testExecutionCompatibilityAndPreviewEligibility)

NS_ASSUME_NONNULL_END
