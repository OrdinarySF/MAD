//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADPublicationIntegrityTests.m
//  MAD
//
//  Focused coverage for the shared publication lock/pin contract and the
//  parameter declaration/value identity used by version-2 generation receipts.
//

#import <XCTest/XCTest.h>
#import <MAD/MADPublication.h>
#import <MAD/MADPublicationReceipt.h>
#import <MAD/MADHeadlessDocument.h>
#import <MAD/MADQLStatement.h>
#import <MAD/MADQLDocumentPersistence.h>
#import <MADFoundation/MADPrivateStorage.h>

#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#if defined(__APPLE__)
#include <membership.h>
#include <sys/acl.h>
#include <uuid/uuid.h>
#endif

@interface MADPITestCacheDocument : MADHeadlessDocument
@property (nonatomic, copy) NSURL *testCacheURL;
@end

@implementation MADPITestCacheDocument
@synthesize testCacheURL = _testCacheURL;
- (NSURL *)urlDataTableCache {
	return _testCacheURL;
}
@end

@interface MADPublicationIntegrityTests : XCTestCase
@end

@implementation MADPublicationIntegrityTests

- (MADQLStatement *)parameterStatement {
	NSString *text =
		@"PARAMETER i INTEGER NULL;\n"
		@"PARAMETER n DECIMAL(10, 2) NULL;\n"
		@"PARAMETER t TEXT NULL;\n"
		@"PARAMETER b BOOLEAN NULL;\n"
		@"PARAMETER d DATE NULL;\n"
		@"PARAMETER tm TIME NULL;\n"
		@"PARAMETER ts TIMESTAMP NULL;\n"
		@"PARAMETER tz TIMESTAMPTZ NULL;\n"
		@"SELECT :i AS i FROM alpha.Orders AS o;";
	MADQLStatementParseResult *parsed = MADQLParseStatement(text);
	XCTAssertTrue(parsed.succeeded, @"%@", parsed.diagnostics);
	return parsed.statement;
}

- (NSDictionary<NSString *, id> *)baseValues {
	return @{
		@"i": @0,
		@"n": @"0.00",
		@"t": @"",
		@"b": @NO,
		@"d": @"2026-02-28",
		@"tm": @"23:59:59.120",
		@"ts": @"2026-02-28T23:59:59.000",
		@"tz": @"2026-02-28T23:59:59+05:30",
	};
}

- (void)testParameterIdentityCanonicalizationAndDistinctions {
	MADQLStatement *statement = [self parameterStatement];
	XCTAssertNotNil(statement);
	NSURL *directory = [NSURL fileURLWithPath: [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat: @"mad-param-identity-%@", NSUUID.UUID.UUIDString]] isDirectory: YES];
	XCTAssertTrue([[NSFileManager defaultManager] createDirectoryAtURL: directory
													withIntermediateDirectories: YES attributes: nil error: NULL]);
	NSError *error = nil;
	NSDictionary *normalized = nil;
	XCTAssertTrue(MADPublicationNormalizeParameterValues(statement.parameters, [self baseValues], YES, &normalized, &error), @"%@", error);
	XCTAssertEqualObjects(normalized[@"n"], @"0.00");
	XCTAssertEqualObjects(normalized[@"tm"], @"23:59:59.12");
	XCTAssertEqualObjects(normalized[@"ts"], @"2026-02-28T23:59:59");
	XCTAssertEqualObjects(normalized[@"tz"], @"2026-02-28T18:29:59Z");
	MADPublicationParameterIdentity *first = MADPublicationParameterIdentityForDeclarations(
		statement.parameters, normalized, directory, YES, YES, &error);
	XCTAssertNotNil(first, @"%@", error);
	XCTAssertTrue(first.parameterized);
	XCTAssertEqualObjects(first.valueFingerprint[@"scheme"], @"MAD-PARAM-VALUES-V1");
	XCTAssertEqualObjects(first.valueFingerprint[@"algorithm"], @"hmac-sha256");
	XCTAssertEqual([first.valueFingerprint allKeys].count, (NSUInteger)4);
	NSDictionary *attributes = [[NSFileManager defaultManager] attributesOfItemAtPath:
		[directory.path stringByAppendingPathComponent: @".publication-param.key"] error: NULL];
	XCTAssertEqual([attributes[NSFilePosixPermissions] unsignedShortValue] & 077, 0);

	// Equivalent spellings canonicalize to the same keyed fingerprint.
	NSMutableDictionary *equivalent = [[self baseValues] mutableCopy];
	equivalent[@"n"] = @"000.00";
	equivalent[@"tm"] = @"23:59:59.12";
	equivalent[@"ts"] = @"2026-02-28T23:59:59";
	equivalent[@"tz"] = @"2026-02-28T18:29:59Z";
	NSDictionary *equivalentNormalized = nil;
	XCTAssertTrue(MADPublicationNormalizeParameterValues(statement.parameters, equivalent, YES,
																	  &equivalentNormalized, &error), @"%@", error);
	MADPublicationParameterIdentity *same = MADPublicationParameterIdentityForDeclarations(
		statement.parameters, equivalentNormalized, directory, NO, YES, &error);
	XCTAssertNotNil(same, @"%@", error);
	XCTAssertEqualObjects(first.valueFingerprint[@"digest"], same.valueFingerprint[@"digest"]);
	XCTAssertEqualObjects(first.declarationDigest, same.declarationDigest);

	// NULL, empty text, zero, false and a changed decimal are distinct.
	for (NSString *key in @[@"i", @"n", @"t", @"b", @"tz"]) {
		NSMutableDictionary *changed = [[self baseValues] mutableCopy];
		if ([key isEqualToString: @"i"]) changed[key] = @1;
		else if ([key isEqualToString: @"n"]) changed[key] = @"0.01";
		else if ([key isEqualToString: @"t"]) changed[key] = [NSNull null];
		else if ([key isEqualToString: @"b"]) changed[key] = @YES;
		else changed[key] = @"2026-02-28T18:29:58Z";
		MADPublicationParameterIdentity *other = MADPublicationParameterIdentityForDeclarations(
			statement.parameters, changed, directory, NO, YES, &error);
		XCTAssertNotNil(other, @"%@", error);
		XCTAssertNotEqualObjects(first.valueFingerprint[@"digest"], other.valueFingerprint[@"digest"], @"%@", key);
	}

	// Missing verified key fails closed and never echoes a value.
	NSString *keyPath = [directory.path stringByAppendingPathComponent: @".publication-param.key"];
	NSString *movedPath = [directory.path stringByAppendingPathComponent: @"key.moved"];
	XCTAssertTrue([[NSFileManager defaultManager] moveItemAtPath: keyPath toPath: movedPath error: NULL]);
	NSMutableDictionary *secret = [[self baseValues] mutableCopy];
	secret[@"t"] = @"do-not-echo-this-value";
	NSError *missingKeyError = nil;
	MADPublicationParameterIdentity *missing = MADPublicationParameterIdentityForDeclarations(
		statement.parameters, secret, directory, NO, YES, &missingKeyError);
	XCTAssertNil(missing);
	XCTAssertNotNil(missingKeyError);
	XCTAssertFalse([missingKeyError.localizedDescription containsString: @"do-not-echo-this-value"]);
	[[NSFileManager defaultManager] removeItemAtURL: directory error: NULL];
}

- (void)testDeclarationDigestDependsOnOrderAndTypes {
	NSString *firstText = @"PARAMETER a INTEGER;\nPARAMETER b TEXT NULL;\nSELECT :a AS a FROM alpha.Orders AS o;";
	NSString *secondText = @"PARAMETER b TEXT NULL;\nPARAMETER a INTEGER;\nSELECT :a AS a FROM alpha.Orders AS o;";
	MADQLStatement *first = MADQLParseStatement(firstText).statement;
	MADQLStatement *second = MADQLParseStatement(secondText).statement;
	XCTAssertNotNil(first);
	XCTAssertNotNil(second);
	XCTAssertNotEqualObjects(MADPublicationParameterDeclarationDigest(first.parameters),
							 MADPublicationParameterDeclarationDigest(second.parameters));
	XCTAssertEqualObjects(MADPublicationParameterDeclarationDigest(first.parameters),
						  MADPublicationParameterDeclarationDigest(first.parameters));
}

- (void)testDurablePinProtectsPruneAndDeadMarkerIsReclaimed {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *directory = [NSURL fileURLWithPath: [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat: @"mad-pin-test-%@", NSUUID.UUID.UUIDString]] isDirectory: YES];
	XCTAssertTrue([fileManager createDirectoryAtURL: directory withIntermediateDirectories: YES attributes: nil error: NULL]);
	NSString *generation = NSUUID.UUID.UUIDString;
	NSString *rowName = [generation stringByAppendingPathExtension: @"maddb"];
	NSString *mapName = [generation stringByAppendingPathExtension: @"mdcache"];
	NSString *rowPath = [directory.path stringByAppendingPathComponent: rowName];
	NSString *mapPath = [directory.path stringByAppendingPathComponent: mapName];
	XCTAssertTrue([fileManager createFileAtPath: rowPath contents: [NSData data] attributes: nil]);
	XCTAssertTrue([fileManager createFileAtPath: mapPath contents: [NSData data] attributes: nil]);
	NSError *error = nil;
	MADPublicationPin *pin = [MADPublicationPin pinGeneration: generation
											  inCacheDirectory: directory
												 alreadyLocked: NO
														 error: &error];
	XCTAssertNotNil(pin, @"%@", error);
	XCTAssertTrue([fileManager fileExistsAtPath: pin.markerPath]);
	MADPublicationPruneCache(directory, nil, nil, nil, nil, nil, NO);
	XCTAssertTrue([fileManager fileExistsAtPath: rowPath], @"a live pin protects its generation");
	[pin releasePin];
	MADPublicationPruneCache(directory, nil, nil, nil, nil, nil, NO);
	XCTAssertFalse([fileManager fileExistsAtPath: rowPath], @"releasing the pin allows prune");
	XCTAssertFalse([fileManager fileExistsAtPath: mapPath]);

	// A legacy PID-only marker for a dead process is reclaimed.
	NSString *deadGeneration = NSUUID.UUID.UUIDString;
	NSString *deadRow = [directory.path stringByAppendingPathComponent:
		[deadGeneration stringByAppendingPathExtension: @"maddb"]];
	XCTAssertTrue([fileManager createFileAtPath: deadRow contents: [NSData data] attributes: nil]);
	NSString *deadMarker = [directory.path stringByAppendingPathComponent:
		[NSString stringWithFormat: @".mad-serve-pin-%@-999999", deadGeneration]];
	XCTAssertTrue([fileManager createFileAtPath: deadMarker contents: [NSData data] attributes: nil]);
	MADPublicationPruneCache(directory, nil, nil, nil, nil, nil, NO);
	XCTAssertFalse([fileManager fileExistsAtPath: deadMarker]);
	XCTAssertFalse([fileManager fileExistsAtPath: deadRow]);

	// The lock file is advisory and never unlinked.
	XCTAssertTrue(MADPublicationWithLock(directory, 0, &error, ^BOOL(NSError **lockError) { (void)lockError; return YES; }));
	XCTAssertTrue([fileManager fileExistsAtPath: [directory.path stringByAppendingPathComponent: @".publication.lock"]]);
	[fileManager removeItemAtURL: directory error: NULL];
}

- (void)testOwnPendingMapIsIgnoredOnlyByExactNameWhileForeignGenerationsStillCount {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *directory = [NSURL fileURLWithPath: [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat: @"mad-pending-map-%@", NSUUID.UUID.UUIDString]] isDirectory: YES];
	XCTAssertTrue([fileManager createDirectoryAtURL: directory withIntermediateDirectories: YES attributes: nil error: NULL]);
	NSURL *stableMapURL = [directory URLByAppendingPathComponent: @"stable.mdcache"];
	XCTAssertTrue([fileManager createFileAtPath: stableMapURL.path contents: [NSData data] attributes: nil]);
	MADPITestCacheDocument *document = [[MADPITestCacheDocument alloc] initWithFileURL:
		[directory URLByAppendingPathComponent: @"fixture.mad"]];
	document.testCacheURL = stableMapURL;

	// Only the stable map: no retained modern generation.
	XCTAssertFalse(MADPublicationCacheHasRetainedModernGeneration(document));
	XCTAssertFalse(MADPublicationCacheHasRetainedModernGenerationIgnoring(document, nil));

	NSString *ownMap = [NSUUID.UUID.UUIDString stringByAppendingPathExtension: @"mdcache"];
	XCTAssertTrue([fileManager createFileAtPath: [directory.path stringByAppendingPathComponent: ownMap]
									   contents: [NSData data] attributes: nil]);
	// Without naming it, a UUID map looks like a foreign retained modern generation.
	XCTAssertTrue(MADPublicationCacheHasRetainedModernGeneration(document));
	// Naming the transaction's exact own leaf ignores only it.
	XCTAssertFalse(MADPublicationCacheHasRetainedModernGenerationIgnoring(document, [NSSet setWithObject: ownMap]));
	XCTAssertTrue(MADPublicationCacheHasRetainedModernGenerationIgnoring(document, [NSSet setWithObject: @"different.mdcache"]));
	XCTAssertTrue(MADPublicationCacheHasRetainedModernGenerationIgnoring(document,
		[NSSet setWithObject: [@"prefix" stringByAppendingString: ownMap]]));

	// A concurrent/foreign generation map is never ignored, even when it is an
	// empty or incomplete file: the scan is about ownership, not readability.
	NSString *foreignMap = [NSUUID.UUID.UUIDString stringByAppendingPathExtension: @"mdcache"];
	XCTAssertTrue([fileManager createFileAtPath: [directory.path stringByAppendingPathComponent: foreignMap]
									   contents: [NSData data] attributes: nil]);
	XCTAssertTrue(MADPublicationCacheHasRetainedModernGenerationIgnoring(document, [NSSet setWithObject: ownMap]));
	XCTAssertFalse(MADPublicationCacheHasRetainedModernGenerationIgnoring(document,
		[NSSet setWithObjects: ownMap, foreignMap, nil]));
	// Removing the own map leaves the foreign one counted with no ignore set.
	XCTAssertTrue([fileManager removeItemAtPath: [directory.path stringByAppendingPathComponent: ownMap] error: NULL]);
	XCTAssertTrue(MADPublicationCacheHasRetainedModernGeneration(document));
	XCTAssertTrue(MADPublicationCacheHasRetainedModernGenerationIgnoring(document, [NSSet setWithObject: ownMap]),
				  @"ignoring a missing own map does not hide a foreign generation");
	[fileManager removeItemAtURL: directory error: NULL];
}

#pragma mark - Owner-private result storage (BUG-083)

static NSURL *MADPIPrivateTestRoot(NSString *tag) {
	NSURL *url = [NSURL fileURLWithPath: [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat: @"mad-private-%@-%@", tag, NSUUID.UUID.UUIDString]] isDirectory: YES];
	[[NSFileManager defaultManager] createDirectoryAtURL: url withIntermediateDirectories: YES attributes: nil error: NULL];
	return url;
}

static unsigned short MADPIPrivateTestMode(NSString *path) {
	NSDictionary *attributes = [[NSFileManager defaultManager] attributesOfItemAtPath: path error: NULL];
	return [attributes[NSFilePosixPermissions] unsignedShortValue] & 0777;
}

static void MADPIPrivateTestChmod(NSString *path, mode_t mode) {
#if !defined(_WIN32)
	(void)chmod(path.fileSystemRepresentation, mode);
#else
	(void)path;
	(void)mode;
#endif
}

static BOOL MADPIPrivateTestCreateSymlink(NSString *target, NSString *link) {
#if defined(_WIN32)
	return NO;
#else
	return symlink(target.fileSystemRepresentation, link.fileSystemRepresentation) == 0;
#endif
}

#if defined(__APPLE__)
static BOOL MADPIPrivateTestAddAllowACL(NSString *path, uid_t uid) {
	acl_t acl = acl_get_file(path.fileSystemRepresentation, ACL_TYPE_EXTENDED);
	if (acl == NULL) acl = acl_init(4);
	if (acl == NULL) return NO;
	uuid_t guid;
	if (mbr_uid_to_uuid(uid, guid) != 0) { acl_free(acl); return NO; }
	acl_entry_t entry = NULL;
	BOOL ok = acl_create_entry(&acl, &entry) == 0 &&
			  acl_set_tag_type(entry, ACL_EXTENDED_ALLOW) == 0 &&
			  acl_set_qualifier(entry, guid) == 0;
	acl_permset_t perms = NULL;
	if (ok) ok = acl_get_permset(entry, &perms) == 0 && acl_clear_perms(perms) == 0;
	if (ok) ok = acl_add_perm(perms, ACL_READ_DATA) == 0 &&
				 acl_add_perm(perms, ACL_LIST_DIRECTORY) == 0 &&
				 acl_add_perm(perms, ACL_SEARCH) == 0 &&
				 acl_set_permset(entry, perms) == 0;
	if (ok) ok = acl_set_file(path.fileSystemRepresentation, ACL_TYPE_EXTENDED, acl) == 0;
	acl_free(acl);
	return ok;
}

static BOOL MADPIPrivateTestHasAllowACL(NSString *path, uid_t uid) {
	acl_t acl = acl_get_file(path.fileSystemRepresentation, ACL_TYPE_EXTENDED);
	if (acl == NULL) return NO;
	uuid_t guid;
	if (mbr_uid_to_uuid(uid, guid) != 0) { acl_free(acl); return NO; }
	BOOL found = NO;
	acl_entry_t entry = NULL;
	int mode = ACL_FIRST_ENTRY;
	while (acl_get_entry(acl, mode, &entry) == 0) {
		mode = ACL_NEXT_ENTRY;
		acl_tag_t tag = ACL_UNDEFINED_TAG;
		if (acl_get_tag_type(entry, &tag) != 0 || tag != ACL_EXTENDED_ALLOW) continue;
		void *qualifier = acl_get_qualifier(entry);
		if (qualifier == NULL) continue;
		if (memcmp(qualifier, guid, sizeof(uuid_t)) == 0) found = YES;
		acl_free(qualifier);
		if (found) break;
	}
	acl_free(acl);
	return found;
}
#endif

- (void)testPrivateStorageDirectoryCreationRepairAndPreservation {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *root = MADPIPrivateTestRoot(@"dir");
	NSURL *namespace = [root URLByAppendingPathComponent: @"123456789" isDirectory: YES];
	NSError *error = nil;
	XCTAssertTrue([MADPrivateStorage prepareManagedDirectoryAtURL: namespace createIfMissing: YES error: &error], @"%@", error);
	XCTAssertNil(error);
	XCTAssertTrue([MADPrivateStorage managedDirectoryIsPrivateAtURL: namespace]);
#if !defined(_WIN32)
	XCTAssertEqual(MADPIPrivateTestMode(namespace.path), (unsigned short)0700);
#endif

	NSData *receipt = [@"receipt" dataUsingEncoding: NSUTF8StringEncoding];
	NSURL *receiptURL = [namespace URLByAppendingPathComponent: @"generation.json"];
	XCTAssertTrue([MADPrivateStorage writePrivateData: receipt toURL: receiptURL error: &error], @"%@", error);
	XCTAssertTrue([MADPrivateStorage managedFileIsPrivateAtURL: receiptURL]);
#if !defined(_WIN32)
	XCTAssertEqual(MADPIPrivateTestMode(receiptURL.path), (unsigned short)0600);
#endif

	NSURL *oldRow = [namespace URLByAppendingPathComponent: @"old.maddb"];
	NSData *oldData = [@"row-data" dataUsingEncoding: NSUTF8StringEncoding];
	XCTAssertTrue([oldData writeToURL: oldRow options: NSDataWritingAtomic error: &error], @"%@", error);
	NSURL *oldLayout = [namespace URLByAppendingPathComponent: @"derived.madac"];
	NSData *layoutData = [@"layout-data" dataUsingEncoding: NSUTF8StringEncoding];
	XCTAssertTrue([layoutData writeToURL: oldLayout options: NSDataWritingAtomic error: &error], @"%@", error);
	NSURL *sidecar = [namespace URLByAppendingPathComponent: @"old.maddb-wal"];
	NSData *sidecarData = [@"wal-data" dataUsingEncoding: NSUTF8StringEncoding];
	XCTAssertTrue([sidecarData writeToURL: sidecar options: NSDataWritingAtomic error: &error], @"%@", error);
	NSURL *unrelated = [namespace URLByAppendingPathComponent: @"unrelated.txt"];
	NSData *unrelatedData = [@"keep-me" dataUsingEncoding: NSUTF8StringEncoding];
	XCTAssertTrue([unrelatedData writeToURL: unrelated options: NSDataWritingAtomic error: &error], @"%@", error);
	NSURL *otherDirectory = [namespace URLByAppendingPathComponent: @"other" isDirectory: YES];
	XCTAssertTrue([fileManager createDirectoryAtURL: otherDirectory withIntermediateDirectories: YES attributes: nil error: &error], @"%@", error);
	NSURL *sibling = [root URLByAppendingPathComponent: @"sibling" isDirectory: YES];
	XCTAssertTrue([fileManager createDirectoryAtURL: sibling withIntermediateDirectories: YES attributes: nil error: &error], @"%@", error);
	MADPIPrivateTestChmod(root.path, 0755);
	MADPIPrivateTestChmod(sibling.path, 0755);
	MADPIPrivateTestChmod(namespace.path, 0755);
	MADPIPrivateTestChmod(receiptURL.path, 0644);
	MADPIPrivateTestChmod(oldRow.path, 0644);
	MADPIPrivateTestChmod(oldLayout.path, 0644);
	MADPIPrivateTestChmod(sidecar.path, 0644);
	MADPIPrivateTestChmod(unrelated.path, 0644);
	MADPIPrivateTestChmod(otherDirectory.path, 0755);
#if !defined(_WIN32)
	XCTAssertFalse([MADPrivateStorage managedDirectoryIsPrivateAtURL: namespace]);
#endif
	XCTAssertTrue([MADPrivateStorage prepareManagedDirectoryAtURL: namespace createIfMissing: NO error: &error], @"%@", error);
	XCTAssertTrue([MADPrivateStorage managedDirectoryIsPrivateAtURL: namespace]);
	XCTAssertTrue([MADPrivateStorage managedFileIsPrivateAtURL: receiptURL]);
	XCTAssertTrue([MADPrivateStorage managedFileIsPrivateAtURL: oldRow]);
	XCTAssertTrue([MADPrivateStorage managedFileIsPrivateAtURL: oldLayout]);
	XCTAssertTrue([MADPrivateStorage managedFileIsPrivateAtURL: sidecar]);
#if !defined(_WIN32)
	XCTAssertEqual(MADPIPrivateTestMode(namespace.path), (unsigned short)0700);
	XCTAssertEqual(MADPIPrivateTestMode(receiptURL.path), (unsigned short)0600);
	XCTAssertEqual(MADPIPrivateTestMode(oldRow.path), (unsigned short)0600);
	XCTAssertEqual(MADPIPrivateTestMode(oldLayout.path), (unsigned short)0600);
	XCTAssertEqual(MADPIPrivateTestMode(sidecar.path), (unsigned short)0600);
	XCTAssertEqual(MADPIPrivateTestMode(unrelated.path), (unsigned short)0644);
	XCTAssertEqual(MADPIPrivateTestMode(otherDirectory.path), (unsigned short)0755);
	XCTAssertEqual(MADPIPrivateTestMode(root.path), (unsigned short)0755);
	XCTAssertEqual(MADPIPrivateTestMode(sibling.path), (unsigned short)0755);
#endif
	XCTAssertEqualObjects([NSData dataWithContentsOfURL: unrelated], unrelatedData);
	XCTAssertEqualObjects([NSData dataWithContentsOfURL: receiptURL], receipt);
	XCTAssertEqualObjects([NSData dataWithContentsOfURL: oldRow], oldData);
	XCTAssertEqualObjects([NSData dataWithContentsOfURL: oldLayout], layoutData);
	XCTAssertEqualObjects([NSData dataWithContentsOfURL: sidecar], sidecarData);
	[fileManager removeItemAtURL: root error: NULL];
}

- (void)testPrivateStorageRefusesLinksUnexpectedTypesAndProtectedContainers {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *root = MADPIPrivateTestRoot(@"refuse");
	NSError *error = nil;

	NSURL *notDirectory = [root URLByAppendingPathComponent: @"not-a-directory"];
	NSData *marker = [@"plain-file" dataUsingEncoding: NSUTF8StringEncoding];
	XCTAssertTrue([marker writeToURL: notDirectory options: NSDataWritingAtomic error: &error], @"%@", error);
	MADPIPrivateTestChmod(notDirectory.path, 0644);
	error = nil;
	XCTAssertFalse([MADPrivateStorage prepareManagedDirectoryAtURL: notDirectory createIfMissing: YES error: &error]);
	XCTAssertEqualObjects(error.domain, MADPrivateStorageErrorDomain);
	XCTAssertEqual(error.code, MADPrivateStorageErrorUnexpectedFileType);
	XCTAssertFalse([MADPrivateStorage prepareManagedDirectoryAtURL: notDirectory createIfMissing: YES error: NULL]);
	XCTAssertEqualObjects([NSData dataWithContentsOfURL: notDirectory], marker);
#if !defined(_WIN32)
	XCTAssertEqual(MADPIPrivateTestMode(notDirectory.path), (unsigned short)0644);
#endif

	// Protected, independently owned containers are refused without changing
	// their permissions.
	NSURL *temporary = [NSURL fileURLWithPath: NSTemporaryDirectory() isDirectory: YES];
	unsigned short temporaryMode = MADPIPrivateTestMode(temporary.path);
	error = nil;
	XCTAssertFalse([MADPrivateStorage prepareManagedDirectoryAtURL: temporary createIfMissing: NO error: &error]);
	XCTAssertEqualObjects(error.domain, MADPrivateStorageErrorDomain);
	XCTAssertEqual(error.code, MADPrivateStorageErrorInvalidPath);
	XCTAssertEqual(MADPIPrivateTestMode(temporary.path), temporaryMode);
	XCTAssertFalse([MADPrivateStorage prepareManagedDirectoryAtURL: [NSURL fileURLWithPath: NSHomeDirectory() isDirectory: YES]
													createIfMissing: NO error: NULL]);

	NSURL *target = [root URLByAppendingPathComponent: @"target" isDirectory: YES];
	XCTAssertTrue([fileManager createDirectoryAtURL: target withIntermediateDirectories: YES attributes: nil error: &error], @"%@", error);
	MADPIPrivateTestChmod(target.path, 0755);
	NSURL *targetSentinel = [target URLByAppendingPathComponent: @"sentinel.txt"];
	XCTAssertTrue([marker writeToURL: targetSentinel options: NSDataWritingAtomic error: &error], @"%@", error);
	NSURL *link = [root URLByAppendingPathComponent: @"link"];
	if (MADPIPrivateTestCreateSymlink(target.path, link.path)) {
		error = nil;
		XCTAssertFalse([MADPrivateStorage prepareManagedDirectoryAtURL: link createIfMissing: NO error: &error]);
		XCTAssertEqualObjects(error.domain, MADPrivateStorageErrorDomain);
		XCTAssertEqual(error.code, MADPrivateStorageErrorSymbolicLink);
		XCTAssertEqualObjects([NSData dataWithContentsOfURL: targetSentinel], marker);
#if !defined(_WIN32)
		XCTAssertEqual(MADPIPrivateTestMode(target.path), (unsigned short)0755);
		struct stat linkInfo;
		XCTAssertEqual(lstat(link.path.fileSystemRepresentation, &linkInfo), 0);
		XCTAssertTrue(S_ISLNK(linkInfo.st_mode));
#endif
	}

	NSURL *source = [root URLByAppendingPathComponent: @"source.maddb"];
	NSData *data = [@"private-row" dataUsingEncoding: NSUTF8StringEncoding];
	XCTAssertTrue([MADPrivateStorage writePrivateData: data toURL: source error: &error], @"%@", error);
	NSURL *fileLink = [root URLByAppendingPathComponent: @"link.mdcache"];
	if (MADPIPrivateTestCreateSymlink(source.path, fileLink.path)) {
		error = nil;
		XCTAssertFalse([MADPrivateStorage prepareManagedFileAtURL: fileLink createIfMissing: NO error: &error]);
		XCTAssertEqual(error.code, MADPrivateStorageErrorSymbolicLink);
		error = nil;
		XCTAssertFalse([MADPrivateStorage writePrivateData: data toURL: fileLink error: &error]);
		XCTAssertEqual(error.code, MADPrivateStorageErrorSymbolicLink);
		XCTAssertEqualObjects([NSData dataWithContentsOfURL: source], data);
	}

	NSURL *directoryAtFile = [root URLByAppendingPathComponent: @"directory.maddb" isDirectory: YES];
	XCTAssertTrue([fileManager createDirectoryAtURL: directoryAtFile withIntermediateDirectories: YES attributes: nil error: &error], @"%@", error);
	error = nil;
	XCTAssertFalse([MADPrivateStorage prepareManagedFileAtURL: directoryAtFile createIfMissing: NO error: &error]);
	XCTAssertEqual(error.code, MADPrivateStorageErrorUnexpectedFileType);
	XCTAssertFalse([MADPrivateStorage writePrivateData: data toURL: directoryAtFile error: NULL]);
	XCTAssertTrue([fileManager fileExistsAtPath: directoryAtFile.path isDirectory: NULL]);

	NSURL *unrecognized = [root URLByAppendingPathComponent: @"not-a-managed-namespace" isDirectory: YES];
	XCTAssertTrue([fileManager createDirectoryAtURL: unrecognized withIntermediateDirectories: YES attributes: nil error: &error], @"%@", error);
	MADPIPrivateTestChmod(unrecognized.path, 0755);
	error = nil;
	XCTAssertFalse([MADPrivateStorage prepareManagedDirectoryAtURL: unrecognized createIfMissing: NO error: &error]);
	XCTAssertEqualObjects(error.domain, MADPrivateStorageErrorDomain);
	XCTAssertEqual(error.code, MADPrivateStorageErrorUnsupportedLocation);
#if !defined(_WIN32)
	XCTAssertEqual(MADPIPrivateTestMode(unrecognized.path), (unsigned short)0755);
#endif

	[fileManager removeItemAtURL: root error: NULL];
}

- (void)testPrivateStorageFileWriteCopyAndModes {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *root = MADPIPrivateTestRoot(@"file");
	NSError *error = nil;
	NSURL *row = [root URLByAppendingPathComponent: @"row.maddb"];
	XCTAssertTrue([MADPrivateStorage prepareManagedFileAtURL: row createIfMissing: YES error: &error], @"%@", error);
	XCTAssertTrue([fileManager fileExistsAtPath: row.path]);
	XCTAssertTrue([MADPrivateStorage managedFileIsPrivateAtURL: row]);
#if !defined(_WIN32)
	XCTAssertEqual(MADPIPrivateTestMode(row.path), (unsigned short)0600);
#endif
	NSData *first = [@"first" dataUsingEncoding: NSUTF8StringEncoding];
	NSData *second = [@"second" dataUsingEncoding: NSUTF8StringEncoding];
	XCTAssertTrue([MADPrivateStorage writePrivateData: first toURL: row error: &error], @"%@", error);
	XCTAssertEqualObjects([NSData dataWithContentsOfURL: row], first);
	XCTAssertTrue([MADPrivateStorage writePrivateData: second toURL: row error: &error], @"%@", error);
	XCTAssertEqualObjects([NSData dataWithContentsOfURL: row], second);
#if !defined(_WIN32)
	XCTAssertEqual(MADPIPrivateTestMode(row.path), (unsigned short)0600);
#endif
	for (NSString *name in [fileManager contentsOfDirectoryAtPath: root.path error: NULL]) {
		XCTAssertFalse([name hasPrefix: @".mad-private-"], @"a temporary file was left behind: %@", name);
	}

	NSURL *existing = [root URLByAppendingPathComponent: @"existing.mdcache"];
	XCTAssertTrue([first writeToURL: existing options: NSDataWritingAtomic error: &error], @"%@", error);
	MADPIPrivateTestChmod(existing.path, 0644);
	XCTAssertTrue([MADPrivateStorage prepareManagedFileAtURL: existing createIfMissing: NO error: &error], @"%@", error);
	XCTAssertTrue([MADPrivateStorage managedFileIsPrivateAtURL: existing]);
#if !defined(_WIN32)
	XCTAssertEqual(MADPIPrivateTestMode(existing.path), (unsigned short)0600);
#endif

	// An already more restrictive owner mode is never widened by tightening.
	NSURL *restricted = [root URLByAppendingPathComponent: @"restricted.mdcache"];
	XCTAssertTrue([first writeToURL: restricted options: NSDataWritingAtomic error: &error], @"%@", error);
	MADPIPrivateTestChmod(restricted.path, 0400);
	XCTAssertTrue([MADPrivateStorage prepareManagedFileAtURL: restricted createIfMissing: NO error: &error], @"%@", error);
#if !defined(_WIN32)
	XCTAssertEqual(MADPIPrivateTestMode(restricted.path), (unsigned short)0400);
#endif
	XCTAssertTrue([MADPrivateStorage writePrivateData: second toURL: restricted error: &error], @"%@", error);
	XCTAssertEqualObjects([NSData dataWithContentsOfURL: restricted], second);
#if !defined(_WIN32)
	XCTAssertEqual(MADPIPrivateTestMode(restricted.path), (unsigned short)0600);
#endif

	NSURL *copyDestination = [root URLByAppendingPathComponent: @"copied.maddb"];
	XCTAssertTrue([MADPrivateStorage copyPrivateFileAtURL: row toURL: copyDestination durable: YES error: &error], @"%@", error);
	XCTAssertEqualObjects([NSData dataWithContentsOfURL: copyDestination], second);
	XCTAssertTrue([MADPrivateStorage managedFileIsPrivateAtURL: copyDestination]);
#if !defined(_WIN32)
	XCTAssertEqual(MADPIPrivateTestMode(copyDestination.path), (unsigned short)0600);
#endif
	error = nil;
	XCTAssertFalse([MADPrivateStorage copyPrivateFileAtURL: [root URLByAppendingPathComponent: @"missing.maddb"]
													 toURL: [root URLByAppendingPathComponent: @"missing-copy.maddb"]
													 error: &error]);
	XCTAssertNotNil(error);
	error = nil;
	XCTAssertFalse([MADPrivateStorage copyPrivateFileAtURL: root toURL: copyDestination error: &error]);
	XCTAssertNotNil(error);
	[fileManager removeItemAtURL: root error: NULL];
}

- (void)testPrivateStorageNSErrorOutParameterContract {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *root = MADPIPrivateTestRoot(@"errors");
	NSURL *invalid = [NSURL URLWithString: @"https://example.invalid/cache"];
	XCTAssertFalse([MADPrivateStorage prepareManagedDirectoryAtURL: invalid createIfMissing: YES error: NULL]);
	NSError *error = nil;
	XCTAssertFalse([MADPrivateStorage prepareManagedDirectoryAtURL: invalid createIfMissing: YES error: &error]);
	XCTAssertEqualObjects(error.domain, MADPrivateStorageErrorDomain);
	XCTAssertEqual(error.code, MADPrivateStorageErrorInvalidPath);
	XCTAssertFalse([MADPrivateStorage managedDirectoryIsPrivateAtURL: invalid]);
	XCTAssertFalse([MADPrivateStorage managedFileIsPrivateAtURL: invalid]);
	NSURL *home = [NSURL fileURLWithPath: NSHomeDirectory() isDirectory: YES];
	XCTAssertFalse([MADPrivateStorage prepareManagedDirectoryAtURL: home createIfMissing: YES error: NULL]);
	error = nil;
	XCTAssertFalse([MADPrivateStorage prepareManagedDirectoryAtURL: home createIfMissing: NO error: &error]);
	XCTAssertEqualObjects(error.domain, MADPrivateStorageErrorDomain);
	XCTAssertEqual(error.code, MADPrivateStorageErrorInvalidPath);
	NSURL *absent = [root URLByAppendingPathComponent: @"absent.maddb"];
	XCTAssertTrue([MADPrivateStorage prepareManagedFileAtURL: absent createIfMissing: NO error: NULL]);
	XCTAssertFalse([fileManager fileExistsAtPath: absent.path]);
	NSData *targetData = [@"target-bytes" dataUsingEncoding: NSUTF8StringEncoding];
	NSURL *target = [root URLByAppendingPathComponent: @"target.maddb"];
	XCTAssertTrue([MADPrivateStorage writePrivateData: targetData toURL: target error: NULL]);
	NSURL *link = [root URLByAppendingPathComponent: @"link.maddb"];
	if (MADPIPrivateTestCreateSymlink(target.path, link.path)) {
		XCTAssertFalse([MADPrivateStorage prepareManagedFileAtURL: link createIfMissing: NO error: NULL]);
		error = nil;
		XCTAssertFalse([MADPrivateStorage prepareManagedFileAtURL: link createIfMissing: NO error: &error]);
		XCTAssertEqualObjects(error.domain, MADPrivateStorageErrorDomain);
		XCTAssertEqual(error.code, MADPrivateStorageErrorSymbolicLink);
		XCTAssertFalse([MADPrivateStorage writePrivateData: targetData toURL: link error: NULL]);
		XCTAssertFalse([MADPrivateStorage copyPrivateFileAtURL: target toURL: link durable: YES error: NULL]);
		XCTAssertEqualObjects([NSData dataWithContentsOfURL: target], targetData);
		[fileManager removeItemAtPath: link.path error: NULL];
	}
	[fileManager removeItemAtURL: root error: NULL];
}

- (void)testPrivateStorageUnrepairableDirectoryFailsClosed {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *root = MADPIPrivateTestRoot(@"unrepairable");
	NSURL *directory = [root URLByAppendingPathComponent: @"123456789" isDirectory: YES];
	NSError *error = nil;
	XCTAssertTrue([fileManager createDirectoryAtURL: directory withIntermediateDirectories: YES attributes: nil error: &error], @"%@", error);
	MADPIPrivateTestChmod(directory.path, 0755);
	NSURL *sentinel = [directory URLByAppendingPathComponent: @"sentinel.txt"];
	NSData *sentinelData = [@"preserve" dataUsingEncoding: NSUTF8StringEncoding];
	XCTAssertTrue([sentinelData writeToURL: sentinel options: NSDataWritingAtomic error: &error], @"%@", error);
#if defined(__APPLE__)
	XCTAssertEqual(chflags(directory.path.fileSystemRepresentation, UF_IMMUTABLE), 0, @"immutable flag set");
	error = nil;
	XCTAssertFalse([MADPrivateStorage prepareManagedDirectoryAtURL: directory createIfMissing: NO error: &error]);
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(error.domain, MADPrivateStorageErrorDomain);
	XCTAssertEqual(MADPIPrivateTestMode(directory.path), (unsigned short)0755);
	XCTAssertEqualObjects([NSData dataWithContentsOfURL: sentinel], sentinelData);
	(void)chflags(directory.path.fileSystemRepresentation, 0);
#elif defined(__linux__)
	if (geteuid() == 0) {
		XCTAssertEqual(chown(directory.path.fileSystemRepresentation, 65534, 65534), 0, @"fixture owner changed");
		error = nil;
		XCTAssertFalse([MADPrivateStorage prepareManagedDirectoryAtURL: directory createIfMissing: NO error: &error]);
		XCTAssertEqualObjects(error.domain, MADPrivateStorageErrorDomain);
		XCTAssertEqual(error.code, MADPrivateStorageErrorOwnershipMismatch);
		XCTAssertEqual(MADPIPrivateTestMode(directory.path), (unsigned short)0755);
		XCTAssertEqualObjects([NSData dataWithContentsOfURL: sentinel], sentinelData);
		(void)chown(directory.path.fileSystemRepresentation, geteuid(), getegid());
	}
#endif
	[fileManager removeItemAtURL: root error: NULL];
}

#if defined(__APPLE__)
- (void)testPrivateStorageStripsForeignACLAndPreservesUnrelatedACL {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *root = MADPIPrivateTestRoot(@"acl");
	uid_t other = geteuid() == 0 ? 1 : 0;
	NSURL *directory = [root URLByAppendingPathComponent: @"123456789" isDirectory: YES];
	NSURL *sibling = [root URLByAppendingPathComponent: @"sibling" isDirectory: YES];
	NSError *error = nil;
	XCTAssertTrue([fileManager createDirectoryAtURL: directory withIntermediateDirectories: YES attributes: nil error: &error], @"%@", error);
	XCTAssertTrue([fileManager createDirectoryAtURL: sibling withIntermediateDirectories: YES attributes: nil error: &error], @"%@", error);
	MADPIPrivateTestChmod(directory.path, 0700);
	MADPIPrivateTestChmod(sibling.path, 0700);
	XCTAssertTrue(MADPIPrivateTestAddAllowACL(directory.path, other), @"explicit foreign allow ACE added");
	XCTAssertTrue(MADPIPrivateTestAddAllowACL(sibling.path, other), @"sibling foreign allow ACE added");
	XCTAssertTrue(MADPIPrivateTestHasAllowACL(directory.path, other));
	XCTAssertFalse([MADPrivateStorage managedDirectoryIsPrivateAtURL: directory],
				   @"mode 0700 with a foreign allow ACL is not private");
	XCTAssertTrue([MADPrivateStorage prepareManagedDirectoryAtURL: directory createIfMissing: NO error: &error], @"%@", error);
	XCTAssertTrue([MADPrivateStorage managedDirectoryIsPrivateAtURL: directory]);
	XCTAssertFalse(MADPIPrivateTestHasAllowACL(directory.path, other), @"foreign allow ACE removed");
	XCTAssertTrue(MADPIPrivateTestHasAllowACL(sibling.path, other), @"unrelated sibling ACL preserved");
	XCTAssertEqual(MADPIPrivateTestMode(sibling.path), (unsigned short)0700);
	XCTAssertEqual(MADPIPrivateTestMode(directory.path), (unsigned short)0700);

	NSURL *file = [directory URLByAppendingPathComponent: @"row.maddb"];
	NSData *data = [@"row" dataUsingEncoding: NSUTF8StringEncoding];
	XCTAssertTrue([MADPrivateStorage writePrivateData: data toURL: file error: &error], @"%@", error);
	XCTAssertTrue(MADPIPrivateTestAddAllowACL(file.path, other), @"file foreign allow ACE added");
	XCTAssertFalse([MADPrivateStorage managedFileIsPrivateAtURL: file]);
	XCTAssertTrue([MADPrivateStorage prepareManagedFileAtURL: file createIfMissing: NO error: &error], @"%@", error);
	XCTAssertTrue([MADPrivateStorage managedFileIsPrivateAtURL: file]);
	XCTAssertFalse(MADPIPrivateTestHasAllowACL(file.path, other));
	XCTAssertEqual(MADPIPrivateTestMode(file.path), (unsigned short)0600);
	XCTAssertEqualObjects([NSData dataWithContentsOfURL: file], data);
	[fileManager removeItemAtURL: root error: NULL];
}
#endif

- (void)testPrivateStorageIsIntegratedWithParameterKeyAndPins {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *directory = MADPIPrivateTestRoot(@"integrated");
	NSError *error = nil;
	MADQLStatement *statement = [self parameterStatement];
	XCTAssertNotNil(statement);
#if !defined(_WIN32)
	XCTAssertEqual(MADPIPrivateTestMode(directory.path), (unsigned short)0755);
#endif
	NSDictionary *normalized = nil;
	XCTAssertTrue(MADPublicationNormalizeParameterValues(statement.parameters, [self baseValues], YES, &normalized, &error), @"%@", error);
	MADPublicationParameterIdentity *identity = MADPublicationParameterIdentityForDeclarations(
		statement.parameters, normalized, directory, YES, YES, &error);
	XCTAssertNotNil(identity, @"%@", error);
	XCTAssertTrue([MADPrivateStorage managedDirectoryIsPrivateAtURL: directory]);
	NSURL *keyURL = [directory URLByAppendingPathComponent: @".publication-param.key"];
	XCTAssertTrue([MADPrivateStorage managedFileIsPrivateAtURL: keyURL]);
#if !defined(_WIN32)
	XCTAssertEqual(MADPIPrivateTestMode(directory.path), (unsigned short)0700);
	XCTAssertEqual(MADPIPrivateTestMode(keyURL.path), (unsigned short)0600);
	// An existing owner-owned key with prior permissive bits is tightened.
	MADPIPrivateTestChmod(keyURL.path, 0644);
	XCTAssertFalse([MADPrivateStorage managedFileIsPrivateAtURL: keyURL]);
	MADPublicationParameterIdentity *again = MADPublicationParameterIdentityForDeclarations(
		statement.parameters, normalized, directory, NO, YES, &error);
	XCTAssertNotNil(again, @"%@", error);
	XCTAssertTrue([MADPrivateStorage managedFileIsPrivateAtURL: keyURL]);
	XCTAssertEqual(MADPIPrivateTestMode(keyURL.path), (unsigned short)0600);
	XCTAssertEqualObjects(identity.valueFingerprint[@"digest"], again.valueFingerprint[@"digest"]);
#endif
	NSString *generation = NSUUID.UUID.UUIDString;
	MADPublicationPin *pin = [MADPublicationPin pinGeneration: generation
											  inCacheDirectory: directory
												 alreadyLocked: NO
														 error: &error];
	XCTAssertNotNil(pin, @"%@", error);
	if (pin.markerPath.length > 0) {
		XCTAssertTrue([MADPrivateStorage managedFileIsPrivateAtURL: [NSURL fileURLWithPath: pin.markerPath]]);
	}
	NSURL *lockURL = [directory URLByAppendingPathComponent: @".publication.lock"];
	XCTAssertTrue([MADPrivateStorage managedFileIsPrivateAtURL: lockURL]);
	[pin releasePin];

	// A symlinked cache namespace is refused before any lock/pin target use.
	NSURL *target = MADPIPrivateTestRoot(@"integrated-target");
	MADPIPrivateTestChmod(target.path, 0755);
	NSURL *link = [NSURL fileURLWithPath: [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat: @"mad-private-link-%@", NSUUID.UUID.UUIDString]] isDirectory: YES];
	if (MADPIPrivateTestCreateSymlink(target.path, link.path)) {
		error = nil;
		MADPublicationPin *refused = [MADPublicationPin pinGeneration: generation
													  inCacheDirectory: link
														 alreadyLocked: NO
																 error: &error];
		XCTAssertNil(refused);
		XCTAssertNotNil(error);
#if !defined(_WIN32)
		XCTAssertEqual(MADPIPrivateTestMode(target.path), (unsigned short)0755);
#endif
		[fileManager removeItemAtPath: link.path error: NULL];
	}
	[fileManager removeItemAtURL: target error: NULL];
	[fileManager removeItemAtURL: directory error: NULL];
}

@end
