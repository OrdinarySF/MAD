//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADPublicationIntegrityTests.m
//  Linux/Tests (ported identically to Windows/Engine/Tests)
//
//  Focused coverage for the shared publication lock/pin contract and the
//  parameter declaration/value identity used by version-2 generation receipts.
//

#import "MADTestSupport.h"
#import <MAD/MADPublication.h>
#import <MADFoundation/MADPrivateStorage.h>
#import <MADSqlite3/MADDatabaseSqlite3.h>
#import <MADSqlite3/MADDatabaseConnectionSqlite3.h>
#import <MADSqlite3/sqlite3.h>
#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>
#if defined(_WIN32)
#include <windows.h>
#include <aclapi.h>
#include <io.h>
#include <sddl.h>
#include <string.h>
#include <stdlib.h>
#include <wchar.h>
#else
#include <unistd.h>
#include <sys/wait.h>
#include <signal.h>
#if defined(__APPLE__)
#include <membership.h>
#include <sys/acl.h>
#include <uuid/uuid.h>
#endif
#endif
#import <MAD/MADPublicationReceipt.h>
#import <MAD/MADHeadlessDocument.h>
#import <MAD/MADQLStatement.h>
#import <MAD/MADQLDocumentPersistence.h>

static MADQLStatement *MADPITestParameterStatement(void) {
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
	MAD_PASS(parsed.succeeded, "parameter declaration program parses: %s", [[parsed.diagnostics description] UTF8String]);
	return parsed.statement;
}

static NSDictionary<NSString *, id> *MADPITestBaseValues(void) {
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

static void testParameterIdentityCanonicalizationAndDistinctions(void) {
	MADQLStatement *statement = MADPITestParameterStatement();
	MAD_PASS(statement != nil, "parameter statement exists");
	if (statement == nil) return;
	NSString *directoryPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat: @"mad-param-identity-%@", NSUUID.UUID.UUIDString]];
	NSURL *directory = [NSURL fileURLWithPath: directoryPath];
	MAD_PASS([[NSFileManager defaultManager] createDirectoryAtURL: directory
									  withIntermediateDirectories: YES attributes: nil error: NULL],
			 "parameter identity temp directory created");
	NSError *error = nil;
	NSDictionary *normalized = nil;
	BOOL ok = MADPublicationNormalizeParameterValues(statement.parameters, MADPITestBaseValues(), YES, &normalized, &error);
	MAD_PASS(ok, "base parameter values normalize: %s", [[error description] UTF8String]);
	if (ok) {
		MAD_PASS_EQUAL(normalized[@"n"], @"0.00", "decimal value preserves declared scale");
		MAD_PASS_EQUAL(normalized[@"tm"], @"23:59:59.12", "time canonicalizes trailing fractional zeros");
		MAD_PASS_EQUAL(normalized[@"ts"], @"2026-02-28T23:59:59", "timestamp canonicalizes");
		MAD_PASS_EQUAL(normalized[@"tz"], @"2026-02-28T18:29:59Z", "timestamptz normalizes to UTC");
	}
	MADPublicationParameterIdentity *first = MADPublicationParameterIdentityForDeclarations(
		statement.parameters, normalized, directory, YES, YES, &error);
	MAD_PASS(first != nil, "first keyed identity computes: %s", [[error description] UTF8String]);
	if (first == nil) {
		[[NSFileManager defaultManager] removeItemAtURL: directory error: NULL];
		return;
	}
	MAD_PASS(first.parameterized, "parameterized identity flagged");
	MAD_PASS_EQUAL(first.valueFingerprint[@"scheme"], @"MAD-PARAM-VALUES-V1", "fingerprint scheme");
	MAD_PASS_EQUAL(first.valueFingerprint[@"algorithm"], @"hmac-sha256", "fingerprint algorithm");
	MAD_PASS([first.valueFingerprint allKeys].count == 4, "fingerprint has exactly four members");
#if !defined(_WIN32)
	NSDictionary *attributes = [[NSFileManager defaultManager] attributesOfItemAtPath:
		[directory.path stringByAppendingPathComponent: @".publication-param.key"] error: NULL];
	MAD_PASS(([attributes[NSFilePosixPermissions] unsignedShortValue] & 077) == 0,
			 "parameter key is owner-only");
#endif

	NSMutableDictionary *equivalent = [MADPITestBaseValues() mutableCopy];
	equivalent[@"n"] = @"000.00";
	equivalent[@"tm"] = @"23:59:59.12";
	equivalent[@"ts"] = @"2026-02-28T23:59:59";
	equivalent[@"tz"] = @"2026-02-28T18:29:59Z";
	NSDictionary *equivalentNormalized = nil;
	ok = MADPublicationNormalizeParameterValues(statement.parameters, equivalent, YES, &equivalentNormalized, &error);
	MAD_PASS(ok, "equivalent parameter spellings normalize: %s", [[error description] UTF8String]);
	MADPublicationParameterIdentity *same = MADPublicationParameterIdentityForDeclarations(
		statement.parameters, equivalentNormalized, directory, NO, YES, &error);
	MAD_PASS(same != nil, "equivalent identity computes");
	if (same != nil) {
		MAD_PASS_EQUAL(first.valueFingerprint[@"digest"], same.valueFingerprint[@"digest"],
					   "equivalent spellings produce the same keyed digest");
		MAD_PASS_EQUAL(first.declarationDigest, same.declarationDigest, "declaration digest matches");
	}
	[equivalent release];

	for (NSString *key in @[@"i", @"n", @"t", @"b", @"tz"]) {
		NSMutableDictionary *changed = [MADPITestBaseValues() mutableCopy];
		if ([key isEqualToString: @"i"]) changed[key] = @1;
		else if ([key isEqualToString: @"n"]) changed[key] = @"0.01";
		else if ([key isEqualToString: @"t"]) changed[key] = [NSNull null];
		else if ([key isEqualToString: @"b"]) changed[key] = @YES;
		else changed[key] = @"2026-02-28T18:29:58Z";
		MADPublicationParameterIdentity *other = MADPublicationParameterIdentityForDeclarations(
			statement.parameters, changed, directory, NO, YES, &error);
		MAD_PASS(other != nil, "changed identity computes");
		if (other != nil) {
			MAD_PASS(![first.valueFingerprint[@"digest"] isEqual: other.valueFingerprint[@"digest"]],
					 "parameter distinction '%s' changes the keyed digest", [key UTF8String]);
		}
		[changed release];
	}

	NSString *keyPath = [directory.path stringByAppendingPathComponent: @".publication-param.key"];
	NSString *movedPath = [directory.path stringByAppendingPathComponent: @"key.moved"];
	MAD_PASS([[NSFileManager defaultManager] moveItemAtPath: keyPath toPath: movedPath error: NULL],
			 "parameter key can be moved aside");
	NSMutableDictionary *secret = [MADPITestBaseValues() mutableCopy];
	secret[@"t"] = @"do-not-echo-this-value";
	NSError *missingKeyError = nil;
	MADPublicationParameterIdentity *missing = MADPublicationParameterIdentityForDeclarations(
		statement.parameters, secret, directory, NO, YES, &missingKeyError);
	MAD_PASS(missing == nil, "missing parameter key fails closed");
	MAD_PASS(missingKeyError != nil, "missing key reports an error");
	if (missingKeyError != nil) {
		MAD_PASS(![missingKeyError.localizedDescription containsString: @"do-not-echo-this-value"],
				 "missing-key error does not echo the secret parameter value");
	}
	[secret release];
	[[NSFileManager defaultManager] removeItemAtURL: directory error: NULL];
}

static void testDeclarationDigestDependsOnOrderAndTypes(void) {
	NSString *firstText = @"PARAMETER a INTEGER;\nPARAMETER b TEXT NULL;\nSELECT :a AS a FROM alpha.Orders AS o;";
	NSString *secondText = @"PARAMETER b TEXT NULL;\nPARAMETER a INTEGER;\nSELECT :a AS a FROM alpha.Orders AS o;";
	MADQLStatement *first = MADQLParseStatement(firstText).statement;
	MADQLStatement *second = MADQLParseStatement(secondText).statement;
	MAD_PASS(first != nil && second != nil, "both parameter statements parse");
	if (first == nil || second == nil) return;
	NSString *firstDigest = MADPublicationParameterDeclarationDigest(first.parameters);
	MAD_PASS(![firstDigest isEqual: MADPublicationParameterDeclarationDigest(second.parameters)],
			 "declaration digest depends on declaration order");
	MAD_PASS_EQUAL(firstDigest, MADPublicationParameterDeclarationDigest(first.parameters),
				   "declaration digest is deterministic");
}


@interface MADPITestCacheDocument : MADHeadlessDocument
@property (nonatomic, copy) NSURL *testCacheURL;
@end

@implementation MADPITestCacheDocument
@synthesize testCacheURL = _testCacheURL;
- (NSURL *)urlDataTableCache {
	return _testCacheURL;
}
@end

static void testOwnPendingMapIsIgnoredOnlyByExactNameWhileForeignGenerationsStillCount(void) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSString *directoryPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat: @"mad-pending-map-%@", NSUUID.UUID.UUIDString]];
	NSURL *directory = [NSURL fileURLWithPath: directoryPath isDirectory: YES];
	MAD_PASS([fileManager createDirectoryAtURL: directory withIntermediateDirectories: YES attributes: nil error: NULL],
			 "pending-map temp directory created");
	NSURL *stableMapURL = [directory URLByAppendingPathComponent: @"stable.mdcache"];
	MAD_PASS([fileManager createFileAtPath: stableMapURL.path contents: [NSData data] attributes: nil], "stable map created");
	MADPITestCacheDocument *document = [[MADPITestCacheDocument alloc] initWithFileURL:
		[directory URLByAppendingPathComponent: @"fixture.mad"]];
	document.testCacheURL = stableMapURL;

	MAD_PASS(!MADPublicationCacheHasRetainedModernGeneration(document), "only the stable map is not a retained modern generation");
	MAD_PASS(!MADPublicationCacheHasRetainedModernGenerationIgnoring(document, nil), "nil ignore set matches the plain scan");

	NSString *ownMap = [NSUUID.UUID.UUIDString stringByAppendingPathExtension: @"mdcache"];
	MAD_PASS([fileManager createFileAtPath: [directoryPath stringByAppendingPathComponent: ownMap]
								  contents: [NSData data] attributes: nil], "own pending map created");
	MAD_PASS(MADPublicationCacheHasRetainedModernGeneration(document), "a UUID map counts as foreign without an ignore set");
	MAD_PASS(!MADPublicationCacheHasRetainedModernGenerationIgnoring(document, [NSSet setWithObject: ownMap]),
			 "the exact own pending map is ignored");
	MAD_PASS(MADPublicationCacheHasRetainedModernGenerationIgnoring(document, [NSSet setWithObject: @"different.mdcache"]),
			 "a different ignored name does not hide the own map");
	MAD_PASS(MADPublicationCacheHasRetainedModernGenerationIgnoring(document,
		[NSSet setWithObject: [@"prefix" stringByAppendingString: ownMap]]),
			 "a prefix of the own name does not ignore it");

	NSString *foreignMap = [NSUUID.UUID.UUIDString stringByAppendingPathExtension: @"mdcache"];
	MAD_PASS([fileManager createFileAtPath: [directoryPath stringByAppendingPathComponent: foreignMap]
								  contents: [NSData data] attributes: nil], "foreign generation map created");
	MAD_PASS(MADPublicationCacheHasRetainedModernGenerationIgnoring(document, [NSSet setWithObject: ownMap]),
			 "a concurrent foreign generation still counts while only the own map is ignored");
	MAD_PASS(!MADPublicationCacheHasRetainedModernGenerationIgnoring(document,
		[NSSet setWithObjects: ownMap, foreignMap, nil]),
			 "passing both exact names leaves only the stable map");
	MAD_PASS([fileManager removeItemAtPath: [directoryPath stringByAppendingPathComponent: ownMap] error: NULL],
			 "own pending map removed");
	MAD_PASS(MADPublicationCacheHasRetainedModernGeneration(document),
			 "the foreign generation remains retained");
	MAD_PASS(MADPublicationCacheHasRetainedModernGenerationIgnoring(document, [NSSet setWithObject: ownMap]),
			 "ignoring an absent own map does not hide a foreign generation");
	[document release];
	[fileManager removeItemAtURL: directory error: NULL];
}

static void testDurablePinProtectsPruneAndDeadMarkerIsReclaimed(void) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSString *directoryPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat: @"mad-pin-test-%@", NSUUID.UUID.UUIDString]];
	NSURL *directory = [NSURL fileURLWithPath: directoryPath isDirectory: YES];
	MAD_PASS([fileManager createDirectoryAtURL: directory withIntermediateDirectories: YES attributes: nil error: NULL],
			 "pin temp directory created");
	NSString *generation = NSUUID.UUID.UUIDString;
	NSString *rowName = [generation stringByAppendingPathExtension: @"maddb"];
	NSString *mapName = [generation stringByAppendingPathExtension: @"mdcache"];
	NSString *rowPath = [directory.path stringByAppendingPathComponent: rowName];
	NSString *mapPath = [directory.path stringByAppendingPathComponent: mapName];
	MAD_PASS([fileManager createFileAtPath: rowPath contents: [NSData data] attributes: nil], "row file created");
	MAD_PASS([fileManager createFileAtPath: mapPath contents: [NSData data] attributes: nil], "map file created");
	NSError *error = nil;
	MADPublicationPin *pin = [MADPublicationPin pinGeneration: generation
											  inCacheDirectory: directory
												 alreadyLocked: NO
														 error: &error];
	MAD_PASS(pin != nil, "durable pin acquired: %s", [[error description] UTF8String]);
	if (pin != nil) {
		MAD_PASS([fileManager fileExistsAtPath: pin.markerPath], "pin marker exists");
		MADPublicationPruneCache(directory, nil, nil, nil, nil, nil, NO);
		MAD_PASS([fileManager fileExistsAtPath: rowPath], "a live pin protects its generation");
		[pin releasePin];
		MADPublicationPruneCache(directory, nil, nil, nil, nil, nil, NO);
		MAD_PASS(![fileManager fileExistsAtPath: rowPath], "releasing the pin allows prune");
		MAD_PASS(![fileManager fileExistsAtPath: mapPath], "prune removes the retained map");
	}

	NSString *deadGeneration = NSUUID.UUID.UUIDString;
	NSString *deadRow = [directory.path stringByAppendingPathComponent:
		[deadGeneration stringByAppendingPathExtension: @"maddb"]];
	MAD_PASS([fileManager createFileAtPath: deadRow contents: [NSData data] attributes: nil], "dead row file created");
	NSString *deadMarker = [directory.path stringByAppendingPathComponent:
		[NSString stringWithFormat: @".mad-serve-pin-%@-999999", deadGeneration]];
	MAD_PASS([fileManager createFileAtPath: deadMarker contents: [NSData data] attributes: nil], "dead pin marker created");
	MADPublicationPruneCache(directory, nil, nil, nil, nil, nil, NO);
	MAD_PASS(![fileManager fileExistsAtPath: deadMarker], "dead PID-only marker is reclaimed");
	MAD_PASS(![fileManager fileExistsAtPath: deadRow], "dead marker's generation is pruned");

	MAD_PASS(MADPublicationWithLock(directory, 0, &error, ^BOOL(NSError **lockError) { (void)lockError; return YES; }),
			 "shared lock acquires");
	MAD_PASS([fileManager fileExistsAtPath: [directory.path stringByAppendingPathComponent: @".publication.lock"]],
			 "lock file is present");
	[fileManager removeItemAtURL: directory error: NULL];
}

static void testWindowsOpenHandleLeavesRowForNextPrune(void) {
#if defined(_WIN32)
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSString *directoryPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat: @"mad-win-handle-%@", NSUUID.UUID.UUIDString]];
	NSURL *directory = [NSURL fileURLWithPath: directoryPath isDirectory: YES];
	MAD_PASS([fileManager createDirectoryAtURL: directory withIntermediateDirectories: YES attributes: nil error: NULL],
			 "Windows handle temp directory created");
	NSString *generation = NSUUID.UUID.UUIDString;
	NSString *rowPath = [directory.path stringByAppendingPathComponent:
		[generation stringByAppendingPathExtension: @"maddb"]];
	NSString *mapPath = [directory.path stringByAppendingPathComponent:
		[generation stringByAppendingPathExtension: @"mdcache"]];
	MAD_PASS([fileManager createFileAtPath: rowPath contents: [NSData data] attributes: nil], "row file created");
	MAD_PASS([fileManager createFileAtPath: mapPath contents: [NSData data] attributes: nil], "map file created");
	const char *utf8 = rowPath.UTF8String;
	int wideLength = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, NULL, 0);
	HANDLE handle = INVALID_HANDLE_VALUE;
	if (wideLength > 0) {
		wchar_t *wide = malloc((size_t)wideLength * sizeof(wchar_t));
		if (wide != NULL && MultiByteToWideChar(CP_UTF8, 0, utf8, -1, wide, wideLength) > 0) {
			handle = CreateFileW(wide, GENERIC_READ, FILE_SHARE_READ, NULL,
								 OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
		}
		free(wide);
	}
	MAD_PASS(handle != INVALID_HANDLE_VALUE, "row file opened without delete sharing");
	if (handle != INVALID_HANDLE_VALUE) {
		MADPublicationPruneCache(directory, nil, nil, nil, nil, nil, NO);
		MAD_PASS([fileManager fileExistsAtPath: rowPath],
				 "an open Windows handle keeps its row file for a later prune");
		CloseHandle(handle);
	}
	MADPublicationPruneCache(directory, nil, nil, nil, nil, nil, NO);
	MAD_PASS(![fileManager fileExistsAtPath: rowPath], "closing the handle lets the next prune remove the row");
	MAD_PASS(![fileManager fileExistsAtPath: mapPath], "the unreferenced map is removed");
	[fileManager removeItemAtURL: directory error: NULL];
#else
	return;
#endif
}


#pragma mark - Owner-private result storage (BUG-083)

static NSURL *MADPITestPrivateRoot(NSString *tag) {
	NSURL *url = [NSURL fileURLWithPath: [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat: @"mad-private-%@-%@", tag, NSUUID.UUID.UUIDString]] isDirectory: YES];
	[[NSFileManager defaultManager] createDirectoryAtURL: url withIntermediateDirectories: YES attributes: nil error: NULL];
	return url;
}

#define MADPITestPrivateMode(path) \
	((unsigned short)([[[NSFileManager defaultManager] attributesOfItemAtPath: (path) error: NULL][NSFilePosixPermissions] unsignedShortValue] & 0777))

static void MADPITestPrivateChmod(NSString *path, unsigned short mode) {
#if !defined(_WIN32)
	(void)chmod(path.fileSystemRepresentation, mode);
#else
	(void)path;
	(void)mode;
#endif
}

static BOOL MADPITestPrivateCreateSymlink(NSString *target, NSString *link) {
#if defined(_WIN32)
	const char *targetUTF8 = target.UTF8String;
	const char *linkUTF8 = link.UTF8String;
	if (targetUTF8 == NULL || linkUTF8 == NULL) return NO;
	int targetLength = MultiByteToWideChar(CP_UTF8, 0, targetUTF8, -1, NULL, 0);
	int linkLength = MultiByteToWideChar(CP_UTF8, 0, linkUTF8, -1, NULL, 0);
	if (targetLength <= 0 || linkLength <= 0) return NO;
	wchar_t *targetWide = calloc((size_t)targetLength, sizeof(wchar_t));
	wchar_t *linkWide = calloc((size_t)linkLength, sizeof(wchar_t));
	if (targetWide == NULL || linkWide == NULL) { free(targetWide); free(linkWide); return NO; }
	MultiByteToWideChar(CP_UTF8, 0, targetUTF8, -1, targetWide, targetLength);
	MultiByteToWideChar(CP_UTF8, 0, linkUTF8, -1, linkWide, linkLength);
	DWORD flags = 0;
	DWORD targetAttributes = GetFileAttributesW(targetWide);
	if (targetAttributes != INVALID_FILE_ATTRIBUTES &&
		(targetAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0) {
		flags = 0x1; // SYMBOLIC_LINK_FLAG_DIRECTORY
	}
	flags |= 0x2; // SYMBOLIC_LINK_FLAG_ALLOW_UNPRIVILEGED_CREATE
	BOOL ok = CreateSymbolicLinkW(linkWide, targetWide, flags) != 0;
	free(targetWide);
	free(linkWide);
	return ok;
#else
	return symlink(target.fileSystemRepresentation, link.fileSystemRepresentation) == 0;
#endif
}

#if defined(_WIN32)
static NSString *MADPITestPrivateSDDL(NSString *path) {
	const char *utf8 = path.UTF8String;
	if (utf8 == NULL) return nil;
	int length = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, NULL, 0);
	if (length <= 0) return nil;
	wchar_t *wide = calloc((size_t)length, sizeof(wchar_t));
	if (wide == NULL) return nil;
	MultiByteToWideChar(CP_UTF8, 0, utf8, -1, wide, length);
	PSECURITY_DESCRIPTOR descriptor = NULL;
	PSID owner = NULL;
	PACL dacl = NULL;
	DWORD status = GetNamedSecurityInfoW(wide, SE_FILE_OBJECT,
		OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION,
		&owner, NULL, &dacl, NULL, &descriptor);
	free(wide);
	if (status != ERROR_SUCCESS) return nil;
	LPWSTR text = NULL;
	BOOL ok = ConvertSecurityDescriptorToStringSecurityDescriptorW(descriptor, SDDL_REVISION_1, OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION, &text, NULL);
	NSString *result = ok && text != NULL
		? [NSString stringWithCharacters: text length: wcslen(text)] : nil;
	if (text != NULL) LocalFree(text);
	if (descriptor != NULL) LocalFree(descriptor);
	return result;
}

static BOOL MADPITestPrivateAddEveryoneAccess(NSString *path, BOOL isDirectory) {
	const char *utf8 = path.UTF8String;
	if (utf8 == NULL) return NO;
	int length = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, NULL, 0);
	if (length <= 0) return NO;
	wchar_t *wide = calloc((size_t)length, sizeof(wchar_t));
	if (wide == NULL) return NO;
	MultiByteToWideChar(CP_UTF8, 0, utf8, -1, wide, length);
	PSECURITY_DESCRIPTOR descriptor = NULL;
	PSID owner = NULL;
	PACL dacl = NULL;
	DWORD status = GetNamedSecurityInfoW(wide, SE_FILE_OBJECT,
		OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION,
		&owner, NULL, &dacl, NULL, &descriptor);
	if (status != ERROR_SUCCESS) { free(wide); return NO; }
	BYTE sidBuffer[SECURITY_MAX_SID_SIZE];
	PSID everyone = sidBuffer;
	DWORD sidSize = (DWORD)sizeof(sidBuffer);
	BOOL ok = CreateWellKnownSid(WinWorldSid, NULL, everyone, &sidSize) != 0;
	PACL newDACL = NULL;
	if (ok) {
		EXPLICIT_ACCESS_W entry;
		memset(&entry, 0, sizeof(entry));
		entry.grfAccessPermissions = FILE_ALL_ACCESS;
		entry.grfAccessMode = GRANT_ACCESS;
		entry.grfInheritance = isDirectory ? (OBJECT_INHERIT_ACE | CONTAINER_INHERIT_ACE) : NO_INHERITANCE;
		entry.Trustee.TrusteeForm = TRUSTEE_IS_SID;
		entry.Trustee.TrusteeType = TRUSTEE_IS_WELL_KNOWN_GROUP;
		entry.Trustee.ptstrName = (LPWSTR)everyone;
		ok = SetEntriesInAclW(1, &entry, dacl, &newDACL) == ERROR_SUCCESS;
	}
	if (ok) {
		ok = SetNamedSecurityInfoW(wide, SE_FILE_OBJECT, DACL_SECURITY_INFORMATION,
			NULL, NULL, newDACL, NULL) == ERROR_SUCCESS;
	}
	if (newDACL != NULL) LocalFree(newDACL);
	if (descriptor != NULL) LocalFree(descriptor);
	free(wide);
	return ok;
}

static BOOL MADPITestPrivateRestoreOwnerOnlyACL(NSString *path) {
	const char *utf8 = path.UTF8String;
	if (utf8 == NULL) return NO;
	int length = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, NULL, 0);
	if (length <= 0) return NO;
	wchar_t *wide = calloc((size_t)length, sizeof(wchar_t));
	if (wide == NULL) return NO;
	MultiByteToWideChar(CP_UTF8, 0, utf8, -1, wide, length);
	PSECURITY_DESCRIPTOR descriptor = NULL;
	PSID owner = NULL;
	DWORD status = GetNamedSecurityInfoW(wide, SE_FILE_OBJECT,
		OWNER_SECURITY_INFORMATION, &owner, NULL, NULL, NULL, &descriptor);
	BOOL ok = status == ERROR_SUCCESS && owner != NULL;
	PACL newDACL = NULL;
	if (ok) {
		EXPLICIT_ACCESS_W entry;
		memset(&entry, 0, sizeof(entry));
		entry.grfAccessPermissions = FILE_ALL_ACCESS;
		entry.grfAccessMode = SET_ACCESS;
		entry.grfInheritance = NO_INHERITANCE;
		entry.Trustee.TrusteeForm = TRUSTEE_IS_SID;
		entry.Trustee.TrusteeType = TRUSTEE_IS_USER;
		entry.Trustee.ptstrName = (LPWSTR)owner;
		ok = SetEntriesInAclW(1, &entry, NULL, &newDACL) == ERROR_SUCCESS;
	}
	if (ok) {
		ok = SetNamedSecurityInfoW(wide, SE_FILE_OBJECT,
			DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION,
			NULL, NULL, newDACL, NULL) == ERROR_SUCCESS;
	}
	if (newDACL != NULL) LocalFree(newDACL);
	if (descriptor != NULL) LocalFree(descriptor);
	free(wide);
	return ok;
}

static BOOL MADPITestPrivateEnablePrivilege(const wchar_t *name) {
	HANDLE token = NULL;
	if (!OpenProcessToken(GetCurrentProcess(), TOKEN_ADJUST_PRIVILEGES | TOKEN_QUERY, &token)) return NO;
	LUID luid;
	BOOL ok = LookupPrivilegeValueW(NULL, name, &luid) != 0;
	if (ok) {
		TOKEN_PRIVILEGES privileges;
		memset(&privileges, 0, sizeof(privileges));
		privileges.PrivilegeCount = 1;
		privileges.Privileges[0].Luid = luid;
		privileges.Privileges[0].Attributes = SE_PRIVILEGE_ENABLED;
		ok = AdjustTokenPrivileges(token, FALSE, &privileges, sizeof(privileges), NULL, NULL) != 0 &&
			 GetLastError() == ERROR_SUCCESS;
	}
	CloseHandle(token);
	return ok;
}

static BOOL MADPITestPrivateSetOwner(NSString *path, WELL_KNOWN_SID_TYPE type) {
	const char *utf8 = path.UTF8String;
	if (utf8 == NULL) return NO;
	int length = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, NULL, 0);
	if (length <= 0) return NO;
	wchar_t *wide = calloc((size_t)length, sizeof(wchar_t));
	if (wide == NULL) return NO;
	MultiByteToWideChar(CP_UTF8, 0, utf8, -1, wide, length);
	BYTE sidBuffer[SECURITY_MAX_SID_SIZE];
	DWORD sidSize = (DWORD)sizeof(sidBuffer);
	BOOL ok = CreateWellKnownSid(type, NULL, sidBuffer, &sidSize) != 0;
	if (ok) {
		ok = SetNamedSecurityInfoW(wide, SE_FILE_OBJECT, OWNER_SECURITY_INFORMATION,
			sidBuffer, NULL, NULL, NULL) == ERROR_SUCCESS;
	}
	free(wide);
	return ok;
}

static BOOL MADPITestPrivateRestoreOwnerToCurrentUser(NSString *path) {
	HANDLE token = NULL;
	if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) return NO;
	DWORD needed = 0;
	GetTokenInformation(token, TokenUser, NULL, 0, &needed);
	BYTE *buffer = needed > 0 ? calloc(1, needed) : NULL;
	PSID user = NULL;
	if (buffer != NULL && GetTokenInformation(token, TokenUser, buffer, needed, &needed)) {
		user = ((TOKEN_USER *)buffer)->User.Sid;
	}
	CloseHandle(token);
	if (user == NULL) { free(buffer); return NO; }
	const char *utf8 = path.UTF8String;
	int length = utf8 != NULL ? MultiByteToWideChar(CP_UTF8, 0, utf8, -1, NULL, 0) : 0;
	BOOL ok = NO;
	if (length > 0) {
		wchar_t *wide = calloc((size_t)length, sizeof(wchar_t));
		if (wide != NULL) {
			MultiByteToWideChar(CP_UTF8, 0, utf8, -1, wide, length);
			ok = SetNamedSecurityInfoW(wide, SE_FILE_OBJECT, OWNER_SECURITY_INFORMATION,
				user, NULL, NULL, NULL) == ERROR_SUCCESS;
			free(wide);
		}
	}
	free(buffer);
	return ok;
}
#endif

#if defined(__APPLE__)
static BOOL MADPITestPrivateAddAllowACL(NSString *path, uid_t uid) {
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

static BOOL MADPITestPrivateHasAllowACL(NSString *path, uid_t uid) {
	acl_t acl = acl_get_file(path.fileSystemRepresentation, ACL_TYPE_EXTENDED);
	if (acl == NULL) return NO;
	uuid_t guid;
	if (mbr_uid_to_uuid(uid, guid) != 0) { acl_free(acl); return NO; }
	BOOL found = NO;
	acl_entry_t entry = NULL;
	int index = 0;
	int result = 0;
	while ((result = acl_get_entry(acl, index == 0 ? ACL_FIRST_ENTRY : ACL_NEXT_ENTRY, &entry)) == 1) {
		index++;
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

static void testPrivateStorageDirectoryCreationRepairAndPreservation(void) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *root = MADPITestPrivateRoot(@"dir");
	NSURL *namespace = [root URLByAppendingPathComponent: @"123456789" isDirectory: YES];
	NSError *error = nil;
	MAD_PASS([MADPrivateStorage prepareManagedDirectoryAtURL: namespace createIfMissing: YES error: &error],
			 "managed directory created: %s", [[error description] UTF8String]);
	MAD_PASS(error == nil, "creating the directory reports no error");
	MAD_PASS([MADPrivateStorage managedDirectoryIsPrivateAtURL: namespace], "new namespace is owner-private");
#if !defined(_WIN32)
	MAD_PASS(MADPITestPrivateMode(namespace.path) == (unsigned short)0700, "new namespace mode is 0700");
#endif
	NSData *receipt = [@"receipt" dataUsingEncoding: NSUTF8StringEncoding];
	NSURL *receiptURL = [namespace URLByAppendingPathComponent: @"generation.json"];
	MAD_PASS([MADPrivateStorage writePrivateData: receipt toURL: receiptURL error: &error],
			 "receipt written privately: %s", [[error description] UTF8String]);
	MAD_PASS([MADPrivateStorage managedFileIsPrivateAtURL: receiptURL], "written receipt is owner-private");
#if !defined(_WIN32)
	MAD_PASS(MADPITestPrivateMode(receiptURL.path) == (unsigned short)0600, "written receipt mode is 0600");
#endif
	NSURL *oldRow = [namespace URLByAppendingPathComponent: @"old.maddb"];
	NSData *oldData = [@"row-data" dataUsingEncoding: NSUTF8StringEncoding];
	MAD_PASS([oldData writeToURL: oldRow options: NSDataWritingAtomic error: &error], "legacy row fixture written");
	NSURL *oldLayout = [namespace URLByAppendingPathComponent: @"derived.madac"];
	NSData *layoutData = [@"layout-data" dataUsingEncoding: NSUTF8StringEncoding];
	MAD_PASS([layoutData writeToURL: oldLayout options: NSDataWritingAtomic error: &error], "legacy layout fixture written");
	NSURL *sidecar = [namespace URLByAppendingPathComponent: @"old.maddb-wal"];
	NSData *sidecarData = [@"wal-data" dataUsingEncoding: NSUTF8StringEncoding];
	MAD_PASS([sidecarData writeToURL: sidecar options: NSDataWritingAtomic error: &error], "legacy sqlite sidecar fixture written");
	NSURL *unrelated = [namespace URLByAppendingPathComponent: @"unrelated.txt"];
	NSData *unrelatedData = [@"keep-me" dataUsingEncoding: NSUTF8StringEncoding];
	MAD_PASS([unrelatedData writeToURL: unrelated options: NSDataWritingAtomic error: &error], "unrelated file written");
	NSURL *otherDirectory = [namespace URLByAppendingPathComponent: @"other" isDirectory: YES];
	MAD_PASS([fileManager createDirectoryAtURL: otherDirectory withIntermediateDirectories: YES attributes: nil error: &error], "unrelated directory created");
	NSURL *sibling = [root URLByAppendingPathComponent: @"sibling" isDirectory: YES];
	MAD_PASS([fileManager createDirectoryAtURL: sibling withIntermediateDirectories: YES attributes: nil error: &error], "sibling directory created");
	MADPITestPrivateChmod(root.path, 0755);
	MADPITestPrivateChmod(sibling.path, 0755);
	MADPITestPrivateChmod(namespace.path, 0755);
	MADPITestPrivateChmod(receiptURL.path, 0644);
	MADPITestPrivateChmod(oldRow.path, 0644);
	MADPITestPrivateChmod(oldLayout.path, 0644);
	MADPITestPrivateChmod(sidecar.path, 0644);
	MADPITestPrivateChmod(unrelated.path, 0644);
	MADPITestPrivateChmod(otherDirectory.path, 0755);
#if defined(_WIN32)
	MAD_PASS(MADPITestPrivateAddEveryoneAccess(namespace.path, YES), "permissive Everyone ACE added to namespace");
	MAD_PASS(MADPITestPrivateAddEveryoneAccess(receiptURL.path, NO), "permissive Everyone ACE added to receipt");
	MAD_PASS(MADPITestPrivateAddEveryoneAccess(oldLayout.path, NO), "permissive Everyone ACE added to layout");
	MAD_PASS(MADPITestPrivateAddEveryoneAccess(sidecar.path, NO), "permissive Everyone ACE added to sidecar");
	NSString *unrelatedBefore = [MADPITestPrivateSDDL(unrelated.path) copy];
	MAD_PASS(MADPITestPrivateAddEveryoneAccess(unrelated.path, NO), "unrelated file Everyone ACE added");
	unrelatedBefore = [MADPITestPrivateSDDL(unrelated.path) copy];
	MAD_PASS([unrelatedBefore rangeOfString: @"WD"].location != NSNotFound, "permissive fixture has an Everyone ACE");
	MAD_PASS(![MADPrivateStorage managedDirectoryIsPrivateAtURL: namespace], "permissive namespace is not private");
#else
	MAD_PASS(![MADPrivateStorage managedDirectoryIsPrivateAtURL: namespace], "permissive namespace is not private");
#endif
	MAD_PASS([MADPrivateStorage prepareManagedDirectoryAtURL: namespace createIfMissing: NO error: &error],
			 "permissive namespace repaired: %s", [[error description] UTF8String]);
	MAD_PASS([MADPrivateStorage managedDirectoryIsPrivateAtURL: namespace], "repaired namespace is owner-private");
	MAD_PASS([MADPrivateStorage managedFileIsPrivateAtURL: receiptURL], "permissive receipt tightened");
	MAD_PASS([MADPrivateStorage managedFileIsPrivateAtURL: oldRow], "permissive row tightened");
	MAD_PASS([MADPrivateStorage managedFileIsPrivateAtURL: oldLayout], "permissive derived layout tightened");
	MAD_PASS([MADPrivateStorage managedFileIsPrivateAtURL: sidecar], "permissive sqlite sidecar tightened");
	MAD_PASS([MADPrivateStorage managedFileIsPrivateAtURL: unrelated] == NO,
			 "unrelated file was not rewritten by the namespace repair");
#if !defined(_WIN32)
	MAD_PASS(MADPITestPrivateMode(namespace.path) == (unsigned short)0700, "repaired namespace mode is 0700");
	MAD_PASS(MADPITestPrivateMode(receiptURL.path) == (unsigned short)0600, "repaired receipt mode is 0600");
	MAD_PASS(MADPITestPrivateMode(oldRow.path) == (unsigned short)0600, "repaired row mode is 0600");
	MAD_PASS(MADPITestPrivateMode(oldLayout.path) == (unsigned short)0600, "repaired layout mode is 0600");
	MAD_PASS(MADPITestPrivateMode(sidecar.path) == (unsigned short)0600, "repaired sidecar mode is 0600");
	MAD_PASS(MADPITestPrivateMode(unrelated.path) == (unsigned short)0644, "unrelated file mode is preserved");
	MAD_PASS(MADPITestPrivateMode(otherDirectory.path) == (unsigned short)0755, "unrelated directory mode is preserved");
	MAD_PASS(MADPITestPrivateMode(root.path) == (unsigned short)0755, "root directory mode is preserved");
	MAD_PASS(MADPITestPrivateMode(sibling.path) == (unsigned short)0755, "sibling directory mode is preserved");
#else
	NSString *unrelatedAfter = MADPITestPrivateSDDL(unrelated.path);
	MAD_PASS_EQUAL(unrelatedAfter, unrelatedBefore, "unrelated file ACL is preserved");
#endif
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL: unrelated], unrelatedData, "unrelated file contents are preserved");
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL: receiptURL], receipt, "receipt contents are preserved");
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL: oldRow], oldData, "row contents are preserved");
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL: oldLayout], layoutData, "layout contents are preserved");
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL: sidecar], sidecarData, "sidecar contents are preserved");
	[fileManager removeItemAtURL: root error: NULL];
}

static void testPrivateStorageFileWriteCopyAndModes(void) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *root = MADPITestPrivateRoot(@"file");
	NSError *error = nil;
	NSURL *row = [root URLByAppendingPathComponent: @"row.maddb"];
	MAD_PASS([MADPrivateStorage prepareManagedFileAtURL: row createIfMissing: YES error: &error],
			 "private row file created: %s", [[error description] UTF8String]);
	MAD_PASS([fileManager fileExistsAtPath: row.path], "row file exists");
	MAD_PASS([MADPrivateStorage managedFileIsPrivateAtURL: row], "new row file is private");
#if !defined(_WIN32)
	MAD_PASS(MADPITestPrivateMode(row.path) == (unsigned short)0600, "new row file mode is 0600");
#endif
	NSData *first = [@"first" dataUsingEncoding: NSUTF8StringEncoding];
	NSData *second = [@"second" dataUsingEncoding: NSUTF8StringEncoding];
	MAD_PASS([MADPrivateStorage writePrivateData: first toURL: row error: &error], "first write succeeds");
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL: row], first, "first write contents");
	MAD_PASS([MADPrivateStorage writePrivateData: second toURL: row error: &error], "second write succeeds");
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL: row], second, "second write contents");
#if !defined(_WIN32)
	MAD_PASS(MADPITestPrivateMode(row.path) == (unsigned short)0600, "replaced row file mode is 0600");
#endif
	for (NSString *name in [fileManager contentsOfDirectoryAtPath: root.path error: NULL]) {
		MAD_PASS(![name hasPrefix: @".mad-private-"], "no private temporary file left behind (%s)", [name UTF8String]);
	}
	NSURL *existing = [root URLByAppendingPathComponent: @"existing.mdcache"];
	MAD_PASS([first writeToURL: existing options: NSDataWritingAtomic error: &error], "existing map fixture written");
	MADPITestPrivateChmod(existing.path, 0644);
	MAD_PASS([MADPrivateStorage prepareManagedFileAtURL: existing createIfMissing: NO error: &error],
			 "permissive existing file tightened: %s", [[error description] UTF8String]);
	MAD_PASS([MADPrivateStorage managedFileIsPrivateAtURL: existing], "existing file now private");
#if !defined(_WIN32)
	MAD_PASS(MADPITestPrivateMode(existing.path) == (unsigned short)0600, "existing file mode tightened to 0600");
#endif
	NSURL *restricted = [root URLByAppendingPathComponent: @"restricted.mdcache"];
	MAD_PASS([first writeToURL: restricted options: NSDataWritingAtomic error: &error], "restricted fixture written");
	MADPITestPrivateChmod(restricted.path, 0400);
	MAD_PASS([MADPrivateStorage prepareManagedFileAtURL: restricted createIfMissing: NO error: &error],
			 "restrictive existing file accepted: %s", [[error description] UTF8String]);
#if !defined(_WIN32)
	MAD_PASS(MADPITestPrivateMode(restricted.path) == (unsigned short)0400,
			 "tightening does not widen an owner mode");
#endif
	MAD_PASS([MADPrivateStorage writePrivateData: second toURL: restricted error: &error],
			 "atomic replacement of a restrictive file succeeds");
#if !defined(_WIN32)
	MAD_PASS(MADPITestPrivateMode(restricted.path) == (unsigned short)0600,
			 "replacement file is created 0600");
#endif
	NSURL *copyDestination = [root URLByAppendingPathComponent: @"copied.maddb"];
	MAD_PASS([MADPrivateStorage copyPrivateFileAtURL: row toURL: copyDestination durable: YES error: &error],
			 "private copy succeeds: %s", [[error description] UTF8String]);
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL: copyDestination], second, "copied file contents");
	MAD_PASS([MADPrivateStorage managedFileIsPrivateAtURL: copyDestination], "copied file is private");
#if !defined(_WIN32)
	MAD_PASS(MADPITestPrivateMode(copyDestination.path) == (unsigned short)0600, "copied file mode is 0600");
#endif
	error = nil;
	MAD_PASS(![MADPrivateStorage copyPrivateFileAtURL: [root URLByAppendingPathComponent: @"missing.maddb"]
												  toURL: [root URLByAppendingPathComponent: @"missing-copy.maddb"]
												  error: &error], "copy of missing source fails");
	MAD_PASS(error != nil, "missing source copy has an error");
	error = nil;
	MAD_PASS(![MADPrivateStorage copyPrivateFileAtURL: root toURL: copyDestination error: &error],
			 "copy of a directory source fails");
	MAD_PASS(error != nil, "directory source copy has an error");
	[fileManager removeItemAtURL: root error: NULL];
}

static void MADPIConcurrentOpenSentinel(int *closedDescriptors, int *openFailures) {
#if defined(_WIN32)
	HANDLE handle = CreateFileW(L"NUL", GENERIC_READ,
		FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING,
		FILE_ATTRIBUTE_NORMAL, NULL);
	if (handle == INVALID_HANDLE_VALUE) {
		__sync_fetch_and_add(openFailures, 1);
		return;
	}
	DWORD flags = 0;
	if (!GetHandleInformation(handle, &flags)) {
		__sync_fetch_and_add(closedDescriptors, 1);
		return;
	}
	CloseHandle(handle);
#else
	int fd = open("/dev/null", O_RDONLY | O_CLOEXEC);
	if (fd < 0) {
		if (errno != EINTR) __sync_fetch_and_add(openFailures, 1);
		return;
	}
	if (fcntl(fd, F_GETFD) == -1) {
		__sync_fetch_and_add(closedDescriptors, 1);
		return;
	}
	if (close(fd) != 0) {
		int code = errno;
		if (code == EBADF) __sync_fetch_and_add(closedDescriptors, 1);
		else if (code != EINTR) __sync_fetch_and_add(openFailures, 1);
	}
#endif
}

// Kept outside the dispatch block: Clang 20.1.8 on Windows crashes while
// generating IR for @try/@finally directly inside an Objective-C block.
static void MADPIConcurrentRunWriter(NSData *payload, NSURL *source, NSURL *target, NSURL *copy,
	NSUInteger iterations, int *operationFailures, int *writersDone) {
	@autoreleasepool {
		@try {
			NSError *operationError = nil;
			for (NSUInteger iteration = 0; iteration < iterations; iteration++) {
				if (![MADPrivateStorage writePrivateData:payload toURL:target error:&operationError] ||
					![MADPrivateStorage copyPrivateFileAtURL:source toURL:copy durable:NO error:&operationError]) {
					__sync_fetch_and_add(operationFailures, 1);
					break;
				}
			}
		} @finally {
			__sync_fetch_and_add(writersDone, 1);
		}
	}
}

static void testPrivateStorageConcurrentWritesAndCopiesKeepOpenDescriptors(void) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *root = MADPITestPrivateRoot(@"fd-integrity");
	NSError *error = nil;
	MAD_PASS([MADPrivateStorage prepareManagedDirectoryAtURL:root createIfMissing:YES error:&error],
			 "managed directory prepared: %s", [[error description] UTF8String]);
	NSData *payload = [@"concurrent-private-storage-payload" dataUsingEncoding:NSUTF8StringEncoding];
	NSURL *source = [root URLByAppendingPathComponent:@"source.maddb"];
	MAD_PASS([MADPrivateStorage writePrivateData:payload toURL:source error:&error],
			 "source file written: %s", [[error description] UTF8String]);
	const NSUInteger writerCount = 4;
	const NSUInteger sentinelCount = 2;
	const NSUInteger iterations = 256;
	int *writersDone = calloc(1, sizeof(int));
	int *operationFailures = calloc(1, sizeof(int));
	int *closedDescriptors = calloc(1, sizeof(int));
	int *sentinelFailures = calloc(1, sizeof(int));
	MAD_PASS(writersDone != NULL && operationFailures != NULL &&
			 closedDescriptors != NULL && sentinelFailures != NULL,
			 "concurrent counter allocation succeeded");
	if (writersDone == NULL || operationFailures == NULL ||
		closedDescriptors == NULL || sentinelFailures == NULL) {
		free(writersDone); free(operationFailures);
		free(closedDescriptors); free(sentinelFailures);
		[fileManager removeItemAtURL:root error:NULL];
		return;
	}
	dispatch_semaphore_t gate = dispatch_semaphore_create(0);
	dispatch_group_t group = dispatch_group_create();
	dispatch_queue_t queue = dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0);
	for (NSUInteger writer = 0; writer < writerCount; writer++) {
		NSURL *target = [root URLByAppendingPathComponent:
			[NSString stringWithFormat:@"target-%lu.maddb", (unsigned long)writer]];
		NSURL *copy = [root URLByAppendingPathComponent:
			[NSString stringWithFormat:@"copy-%lu.maddb", (unsigned long)writer]];
		dispatch_group_async(group, queue, ^{
			dispatch_semaphore_wait(gate, DISPATCH_TIME_FOREVER);
			MADPIConcurrentRunWriter(payload, source, target, copy, iterations,
				operationFailures, writersDone);
		});
	}
	for (NSUInteger sentinel = 0; sentinel < sentinelCount; sentinel++) {
		dispatch_group_async(group, queue, ^{
			@autoreleasepool {
				dispatch_semaphore_wait(gate, DISPATCH_TIME_FOREVER);
				while (__sync_fetch_and_add(writersDone, 0) < (int)writerCount) {
					MADPIConcurrentOpenSentinel(closedDescriptors, sentinelFailures);
				}
			}
		});
	}
	for (NSUInteger index = 0; index < writerCount + sentinelCount; index++) {
		dispatch_semaphore_signal(gate);
	}
	dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
	int failures = __sync_fetch_and_add(operationFailures, 0);
	int closed = __sync_fetch_and_add(closedDescriptors, 0);
	int sentinelFailuresObserved = __sync_fetch_and_add(sentinelFailures, 0);
	MAD_PASS(failures == 0, "concurrent private writes and copies completed");
	MAD_PASS(closed == 0, "another thread's open descriptor was closed by private storage");
	MAD_PASS(sentinelFailuresObserved == 0, "sentinel descriptor operations completed");
	for (NSUInteger writer = 0; writer < writerCount; writer++) {
		NSURL *target = [root URLByAppendingPathComponent:
			[NSString stringWithFormat:@"target-%lu.maddb", (unsigned long)writer]];
		NSURL *copy = [root URLByAppendingPathComponent:
			[NSString stringWithFormat:@"copy-%lu.maddb", (unsigned long)writer]];
		MAD_PASS_EQUAL([NSData dataWithContentsOfURL:target], payload, "final private write contents");
		MAD_PASS_EQUAL([NSData dataWithContentsOfURL:copy], payload, "final private copy contents");
	}
	free(writersDone); free(operationFailures);
	free(closedDescriptors); free(sentinelFailures);
	[fileManager removeItemAtURL:root error:NULL];
}

static void testPrivateStorageErrorOutParameterContract(void) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *root = MADPITestPrivateRoot(@"errors");
	NSURL *invalid = [NSURL URLWithString: @"https://example.invalid/cache"];
	MAD_PASS(![MADPrivateStorage prepareManagedDirectoryAtURL: invalid createIfMissing: YES error: NULL],
			 "non-file URL with error:NULL fails without crashing");
	NSError *error = nil;
	MAD_PASS(![MADPrivateStorage prepareManagedDirectoryAtURL: invalid createIfMissing: YES error: &error],
			 "non-file URL with an error slot fails");
	MAD_PASS(error != nil && [error.domain isEqualToString: MADPrivateStorageErrorDomain] &&
			 error.code == MADPrivateStorageErrorInvalidPath, "invalid path error domain/code");
	MAD_PASS(![MADPrivateStorage managedDirectoryIsPrivateAtURL: invalid], "non-file URL is not private");
	MAD_PASS(![MADPrivateStorage managedFileIsPrivateAtURL: invalid], "non-file file URL is not private");

	NSURL *home = [NSURL fileURLWithPath: NSHomeDirectory() isDirectory: YES];
	MAD_PASS(![MADPrivateStorage prepareManagedDirectoryAtURL: home createIfMissing: YES error: NULL],
			 "protected home container with error:NULL is refused");
	error = nil;
	MAD_PASS(![MADPrivateStorage prepareManagedDirectoryAtURL: home createIfMissing: NO error: &error],
			 "protected home container with an error slot is refused");
	MAD_PASS(error != nil && error.code == MADPrivateStorageErrorInvalidPath,
			 "protected container error code is InvalidPath");

	NSURL *absent = [root URLByAppendingPathComponent: @"absent.maddb"];
	MAD_PASS([MADPrivateStorage prepareManagedFileAtURL: absent createIfMissing: NO error: NULL],
			 "expected absence with createIfMissing:NO and error:NULL succeeds");
	MAD_PASS(![fileManager fileExistsAtPath: absent.path], "expected absence creates nothing");

	NSData *targetData = [@"target-bytes" dataUsingEncoding: NSUTF8StringEncoding];
	NSURL *target = [root URLByAppendingPathComponent: @"target.maddb"];
	MAD_PASS([MADPrivateStorage writePrivateData: targetData toURL: target error: NULL],
			 "private write with error:NULL succeeds");
	NSURL *link = [root URLByAppendingPathComponent: @"link.maddb"];
	if (MADPITestPrivateCreateSymlink(target.path, link.path)) {
		MAD_PASS(![MADPrivateStorage prepareManagedFileAtURL: link createIfMissing: NO error: NULL],
				 "symlink file preparation with error:NULL is refused");
		error = nil;
		MAD_PASS(![MADPrivateStorage prepareManagedFileAtURL: link createIfMissing: NO error: &error],
				 "symlink file preparation with an error slot is refused");
		MAD_PASS(error != nil && error.code == MADPrivateStorageErrorSymbolicLink,
				 "symlink refusal carries SymbolicLink");
		MAD_PASS(![MADPrivateStorage writePrivateData: targetData toURL: link error: NULL],
				 "private write to a symlink with error:NULL is refused");
		MAD_PASS(![MADPrivateStorage copyPrivateFileAtURL: target toURL: link durable: YES error: NULL],
				 "private copy to a symlink with error:NULL is refused");
		MAD_PASS_EQUAL([NSData dataWithContentsOfURL: target], targetData,
					   "refused symlink writes preserve the target bytes");
		[fileManager removeItemAtPath: link.path error: NULL];
	}
	[fileManager removeItemAtURL: root error: NULL];
}

static void testPrivateStorageRefusesLinksUnexpectedTypesAndProtectedContainers(void) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *root = MADPITestPrivateRoot(@"refuse");
	NSError *error = nil;
	NSURL *notDirectory = [root URLByAppendingPathComponent: @"not-a-directory"];
	NSData *marker = [@"plain-file" dataUsingEncoding: NSUTF8StringEncoding];
	MAD_PASS([marker writeToURL: notDirectory options: NSDataWritingAtomic error: &error], "non-directory fixture written");
	MADPITestPrivateChmod(notDirectory.path, 0644);
	error = nil;
	MAD_PASS(![MADPrivateStorage prepareManagedDirectoryAtURL: notDirectory createIfMissing: YES error: &error],
			 "a regular file at the namespace path is refused");
	MAD_PASS_EQUAL(error.domain, MADPrivateStorageErrorDomain, "namespace refusal domain");
	MAD_PASS(error.code == MADPrivateStorageErrorUnexpectedFileType, "namespace refusal code");
	MAD_PASS(![MADPrivateStorage prepareManagedDirectoryAtURL: notDirectory createIfMissing: YES error: NULL],
			 "namespace refusal works with error:NULL");
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL: notDirectory], marker, "regular file contents preserved");
#if !defined(_WIN32)
	MAD_PASS(MADPITestPrivateMode(notDirectory.path) == (unsigned short)0644, "regular file mode preserved");
#endif
	NSURL *temporary = [NSURL fileURLWithPath: NSTemporaryDirectory() isDirectory: YES];
	unsigned short temporaryMode = MADPITestPrivateMode(temporary.path);
	error = nil;
	MAD_PASS(![MADPrivateStorage prepareManagedDirectoryAtURL: temporary createIfMissing: NO error: &error],
			 "the system temporary directory is a protected container");
	MAD_PASS_EQUAL(error.domain, MADPrivateStorageErrorDomain, "protected container refusal domain");
	MAD_PASS(error.code == MADPrivateStorageErrorInvalidPath, "protected container refusal code");
	MAD_PASS(MADPITestPrivateMode(temporary.path) == temporaryMode, "temporary directory mode unchanged");
	MAD_PASS(![MADPrivateStorage prepareManagedDirectoryAtURL: [NSURL fileURLWithPath: NSHomeDirectory() isDirectory: YES]
											   createIfMissing: NO error: NULL], "the home directory is refused");

	NSURL *target = [root URLByAppendingPathComponent: @"target" isDirectory: YES];
	MAD_PASS([fileManager createDirectoryAtURL: target withIntermediateDirectories: YES attributes: nil error: &error], "symlink target created");
	MADPITestPrivateChmod(target.path, 0755);
	NSURL *targetSentinel = [target URLByAppendingPathComponent: @"sentinel.txt"];
	MAD_PASS([marker writeToURL: targetSentinel options: NSDataWritingAtomic error: &error], "target sentinel written");
	NSURL *link = [root URLByAppendingPathComponent: @"link"];
	if (MADPITestPrivateCreateSymlink(target.path, link.path)) {
		error = nil;
		MAD_PASS(![MADPrivateStorage prepareManagedDirectoryAtURL: link createIfMissing: NO error: &error],
				 "a symlinked namespace directory is refused");
		MAD_PASS_EQUAL(error.domain, MADPrivateStorageErrorDomain, "symlink refusal domain");
		MAD_PASS(error.code == MADPrivateStorageErrorSymbolicLink, "symlink refusal code");
		MAD_PASS_EQUAL([NSData dataWithContentsOfURL: targetSentinel], marker, "symlink target file unchanged");
#if !defined(_WIN32)
		MAD_PASS(MADPITestPrivateMode(target.path) == (unsigned short)0755, "symlink target mode unchanged");
		struct stat linkInfo;
		MAD_PASS(lstat(link.path.fileSystemRepresentation, &linkInfo) == 0 && S_ISLNK(linkInfo.st_mode),
				 "symlink was not replaced or followed");
#endif
	}

	NSURL *source = [root URLByAppendingPathComponent: @"source.maddb"];
	NSData *data = [@"private-row" dataUsingEncoding: NSUTF8StringEncoding];
	MAD_PASS([MADPrivateStorage writePrivateData: data toURL: source error: &error], "private source written");
	NSURL *fileLink = [root URLByAppendingPathComponent: @"link.mdcache"];
	if (MADPITestPrivateCreateSymlink(source.path, fileLink.path)) {
		error = nil;
		MAD_PASS(![MADPrivateStorage prepareManagedFileAtURL: fileLink createIfMissing: NO error: &error],
				 "a symlinked managed file is refused");
		MAD_PASS(error.code == MADPrivateStorageErrorSymbolicLink, "symlink file refusal code");
		error = nil;
		MAD_PASS(![MADPrivateStorage writePrivateData: data toURL: fileLink error: &error],
				 "writing through a symlinked managed file is refused");
		MAD_PASS(error.code == MADPrivateStorageErrorSymbolicLink, "symlink write refusal code");
		MAD_PASS_EQUAL([NSData dataWithContentsOfURL: source], data, "symlink file target unchanged");
	}
	NSURL *directoryAtFile = [root URLByAppendingPathComponent: @"directory.maddb" isDirectory: YES];
	MAD_PASS([fileManager createDirectoryAtURL: directoryAtFile withIntermediateDirectories: YES attributes: nil error: &error], "directory at file path created");
	error = nil;
	MAD_PASS(![MADPrivateStorage prepareManagedFileAtURL: directoryAtFile createIfMissing: NO error: &error],
			 "a directory at a managed file path is refused");
	MAD_PASS(error.code == MADPrivateStorageErrorUnexpectedFileType, "directory at file refusal code");
	MAD_PASS(![MADPrivateStorage writePrivateData: data toURL: directoryAtFile error: NULL],
			 "writing to a directory at a managed file path is refused with error:NULL");
	MAD_PASS([fileManager fileExistsAtPath: directoryAtFile.path isDirectory: NULL], "directory at file path preserved");
	NSURL *unrecognized = [root URLByAppendingPathComponent: @"not-a-managed-namespace" isDirectory: YES];
	MAD_PASS([fileManager createDirectoryAtURL: unrecognized withIntermediateDirectories: YES attributes: nil error: &error],
			 "unrecognized directory fixture created");
	MADPITestPrivateChmod(unrecognized.path, 0755);
	error = nil;
	MAD_PASS(![MADPrivateStorage prepareManagedDirectoryAtURL: unrecognized createIfMissing: NO error: &error],
			 "an unrecognized existing directory is refused");
	MAD_PASS_EQUAL(error.domain, MADPrivateStorageErrorDomain, "unrecognized directory refusal domain");
	MAD_PASS(error.code == MADPrivateStorageErrorUnsupportedLocation, "unrecognized directory refusal code");
#if !defined(_WIN32)
	MAD_PASS(MADPITestPrivateMode(unrecognized.path) == (unsigned short)0755, "unrecognized directory mode unchanged");
#endif
	[fileManager removeItemAtURL: root error: NULL];
}

static void testPrivateStorageUnrepairableDirectoryFailsClosed(void) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *root = MADPITestPrivateRoot(@"unrepairable");
	NSURL *directory = [root URLByAppendingPathComponent: @"123456789" isDirectory: YES];
	NSError *error = nil;
	MAD_PASS([fileManager createDirectoryAtURL: directory withIntermediateDirectories: YES attributes: nil error: &error], "fixture directory created");
	MADPITestPrivateChmod(directory.path, 0755);
	NSURL *sentinel = [directory URLByAppendingPathComponent: @"sentinel.txt"];
	NSData *sentinelData = [@"preserve" dataUsingEncoding: NSUTF8StringEncoding];
	MAD_PASS([sentinelData writeToURL: sentinel options: NSDataWritingAtomic error: &error], "sentinel written");
#if defined(__APPLE__)
	MAD_PASS(chflags(directory.path.fileSystemRepresentation, UF_IMMUTABLE) == 0, "immutable flag set");
	error = nil;
	MAD_PASS(![MADPrivateStorage prepareManagedDirectoryAtURL: directory createIfMissing: NO error: &error],
			 "an immutable directory cannot be repaired");
	MAD_PASS(error != nil && [error.domain isEqualToString: MADPrivateStorageErrorDomain], "immutable refusal error");
	MAD_PASS(MADPITestPrivateMode(directory.path) == (unsigned short)0755, "immutable directory mode unchanged");
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL: sentinel], sentinelData, "immutable directory sentinel unchanged");
	(void)chflags(directory.path.fileSystemRepresentation, 0);
#elif defined(__linux__)
	if (geteuid() == 0) {
		MAD_PASS(chown(directory.path.fileSystemRepresentation, 65534, 65534) == 0, "fixture owner changed");
		error = nil;
		MAD_PASS(![MADPrivateStorage prepareManagedDirectoryAtURL: directory createIfMissing: NO error: &error],
				 "a directory owned by another user cannot be repaired");
		MAD_PASS_EQUAL(error.domain, MADPrivateStorageErrorDomain, "ownership refusal domain");
		MAD_PASS(error.code == MADPrivateStorageErrorOwnershipMismatch, "ownership refusal code");
		MAD_PASS(MADPITestPrivateMode(directory.path) == (unsigned short)0755, "foreign-owned directory mode unchanged");
		MAD_PASS_EQUAL([NSData dataWithContentsOfURL: sentinel], sentinelData, "foreign-owned directory sentinel unchanged");
		(void)chown(directory.path.fileSystemRepresentation, geteuid(), getegid());
	}
#elif defined(_WIN32)
	if (MADPITestPrivateEnablePrivilege(L"SeRestorePrivilege")) {
		if (MADPITestPrivateSetOwner(directory.path, WinLocalSystemSid)) {
			error = nil;
			MAD_PASS(![MADPrivateStorage prepareManagedDirectoryAtURL: directory createIfMissing: NO error: &error],
					 "a directory owned by SYSTEM cannot be repaired");
			MAD_PASS_EQUAL(error.domain, MADPrivateStorageErrorDomain, "Windows ownership refusal domain");
			MAD_PASS(error.code == MADPrivateStorageErrorOwnershipMismatch, "Windows ownership refusal code");
			MAD_PASS_EQUAL([NSData dataWithContentsOfURL: sentinel], sentinelData, "SYSTEM-owned directory sentinel unchanged");
			(void)MADPITestPrivateRestoreOwnerToCurrentUser(directory.path);
		}
	}
#endif
	[fileManager removeItemAtURL: root error: NULL];
}

#if defined(__APPLE__)
static void testPrivateStorageStripsForeignACLAndPreservesUnrelatedACL(void) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *root = MADPITestPrivateRoot(@"acl");
	uid_t other = geteuid() == 0 ? 1 : 0;
	NSURL *directory = [root URLByAppendingPathComponent: @"123456789" isDirectory: YES];
	NSURL *sibling = [root URLByAppendingPathComponent: @"sibling" isDirectory: YES];
	NSError *error = nil;
	MAD_PASS([fileManager createDirectoryAtURL: directory withIntermediateDirectories: YES attributes: nil error: &error], "ACL namespace created");
	MAD_PASS([fileManager createDirectoryAtURL: sibling withIntermediateDirectories: YES attributes: nil error: &error], "ACL sibling created");
	MADPITestPrivateChmod(directory.path, 0700);
	MADPITestPrivateChmod(sibling.path, 0700);
	MAD_PASS(MADPITestPrivateAddAllowACL(directory.path, other), "foreign allow ACE added to namespace");
	MAD_PASS(MADPITestPrivateAddAllowACL(sibling.path, other), "foreign allow ACE added to sibling");
	MAD_PASS(MADPITestPrivateHasAllowACL(directory.path, other), "namespace fixture has foreign ACL");
	MAD_PASS(![MADPrivateStorage managedDirectoryIsPrivateAtURL: directory],
			 "mode 0700 with a foreign allow ACL is not private");
	MAD_PASS([MADPrivateStorage prepareManagedDirectoryAtURL: directory createIfMissing: NO error: &error],
			 "foreign ACL namespace repaired: %s", [[error description] UTF8String]);
	MAD_PASS([MADPrivateStorage managedDirectoryIsPrivateAtURL: directory], "ACL namespace now private");
	MAD_PASS(!MADPITestPrivateHasAllowACL(directory.path, other), "foreign allow ACE removed");
	MAD_PASS(MADPITestPrivateHasAllowACL(sibling.path, other), "unrelated sibling ACL preserved");
	MAD_PASS(MADPITestPrivateMode(sibling.path) == (unsigned short)0700, "sibling mode preserved");
	MAD_PASS(MADPITestPrivateMode(directory.path) == (unsigned short)0700, "namespace mode remains 0700");
	NSURL *file = [directory URLByAppendingPathComponent: @"row.maddb"];
	NSData *data = [@"row" dataUsingEncoding: NSUTF8StringEncoding];
	MAD_PASS([MADPrivateStorage writePrivateData: data toURL: file error: &error], "private file written");
	MAD_PASS(MADPITestPrivateAddAllowACL(file.path, other), "foreign allow ACE added to file");
	MAD_PASS(![MADPrivateStorage managedFileIsPrivateAtURL: file], "file with foreign ACL is not private");
	MAD_PASS([MADPrivateStorage prepareManagedFileAtURL: file createIfMissing: NO error: &error],
			 "foreign ACL file repaired: %s", [[error description] UTF8String]);
	MAD_PASS([MADPrivateStorage managedFileIsPrivateAtURL: file], "ACL file now private");
	MAD_PASS(!MADPITestPrivateHasAllowACL(file.path, other), "file foreign allow ACE removed");
	MAD_PASS(MADPITestPrivateMode(file.path) == (unsigned short)0600, "file mode remains 0600");
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL: file], data, "ACL file contents preserved");
	[fileManager removeItemAtURL: root error: NULL];
}
#endif

#if defined(_WIN32)
static void testPrivateStorageWindowsACLAndInheritance(void) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *root = MADPITestPrivateRoot(@"winacl");
	NSURL *namespace = [root URLByAppendingPathComponent: @"123456789" isDirectory: YES];
	NSError *error = nil;
	MAD_PASS([MADPrivateStorage prepareManagedDirectoryAtURL: namespace createIfMissing: YES error: &error],
			 "Windows managed directory created: %s", [[error description] UTF8String]);
	NSString *directorySDDL = MADPITestPrivateSDDL(namespace.path);
	MAD_PASS(directorySDDL != nil, "directory SDDL readable");
	MAD_PASS([directorySDDL rangeOfString: @"D:P"].location != NSNotFound, "directory DACL is protected");
	MAD_PASS([directorySDDL rangeOfString: @";;;WD"].location == NSNotFound, "directory grants no Everyone access");
	MAD_PASS([directorySDDL rangeOfString: @";;;BU"].location == NSNotFound, "directory grants no Builtin Users access");
	MAD_PASS([directorySDDL rangeOfString: @";;;AU"].location == NSNotFound, "directory grants no Authenticated Users access");
	MAD_PASS([directorySDDL rangeOfString: @";;;SY"].location != NSNotFound, "SYSTEM remains allowed");
	MAD_PASS([directorySDDL rangeOfString: @";;;BA"].location != NSNotFound, "Administrators remains allowed");
	// A plain child created through the OS (as SQLite sidecars are) inherits
	// only the owner/system/administrators access.
	NSURL *child = [namespace URLByAppendingPathComponent: @"plain-child.tmp"];
	const char *childUTF8 = child.path.UTF8String;
	int childLength = childUTF8 != NULL ? MultiByteToWideChar(CP_UTF8, 0, childUTF8, -1, NULL, 0) : 0;
	HANDLE childHandle = INVALID_HANDLE_VALUE;
	if (childLength > 0) {
		wchar_t *childWide = calloc((size_t)childLength, sizeof(wchar_t));
		if (childWide != NULL) {
			MultiByteToWideChar(CP_UTF8, 0, childUTF8, -1, childWide, childLength);
			childHandle = CreateFileW(childWide, GENERIC_READ | GENERIC_WRITE,
				FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, CREATE_NEW,
				FILE_ATTRIBUTE_NORMAL, NULL);
			free(childWide);
		}
	}
	MAD_PASS(childHandle != INVALID_HANDLE_VALUE, "plain child file created through OS");
	if (childHandle != INVALID_HANDLE_VALUE) CloseHandle(childHandle);
	NSString *childSDDL = MADPITestPrivateSDDL(child.path);
	MAD_PASS(childSDDL != nil, "child SDDL readable");
	MAD_PASS([childSDDL rangeOfString: @";;;WD"].location == NSNotFound, "inherited child grants no Everyone access");
	MAD_PASS([childSDDL rangeOfString: @";;;BU"].location == NSNotFound, "inherited child grants no Builtin Users access");
	MAD_PASS([childSDDL rangeOfString: @";;;AU"].location == NSNotFound, "inherited child grants no Authenticated Users access");
	MAD_PASS([MADPrivateStorage managedFileIsPrivateAtURL: child], "inherited child is private");

	// A permissive directory with an Everyone ACE is tightened in place; an
	// unrelated file keeps its own ACL.
	NSURL *repair = [root URLByAppendingPathComponent: @"987654321" isDirectory: YES];
	MAD_PASS([fileManager createDirectoryAtURL: repair withIntermediateDirectories: YES attributes: nil error: &error], "repair directory created");
	MAD_PASS(MADPITestPrivateAddEveryoneAccess(repair.path, YES), "Everyone ACE added to repair directory");
	NSURL *unrelated = [repair URLByAppendingPathComponent: @"unrelated.txt"];
	MAD_PASS([[@"keep" dataUsingEncoding: NSUTF8StringEncoding] writeToURL: unrelated options: NSDataWritingAtomic error: &error], "unrelated file created");
	MAD_PASS(MADPITestPrivateAddEveryoneAccess(unrelated.path, NO), "Everyone ACE added to unrelated file");
	NSString *unrelatedBefore = [MADPITestPrivateSDDL(unrelated.path) copy];
	MAD_PASS([unrelatedBefore rangeOfString: @";;;WD"].location != NSNotFound, "unrelated fixture has Everyone ACE");
	MAD_PASS(![MADPrivateStorage managedDirectoryIsPrivateAtURL: repair], "permissive directory is not private");
	MAD_PASS([MADPrivateStorage prepareManagedDirectoryAtURL: repair createIfMissing: NO error: &error],
			 "permissive Windows directory repaired: %s", [[error description] UTF8String]);
	NSString *repairedSDDL = MADPITestPrivateSDDL(repair.path);
	MAD_PASS(repairedSDDL != nil && [repairedSDDL rangeOfString: @";;;WD"].location == NSNotFound,
			 "Everyone ACE removed from repaired directory");
	MAD_PASS([MADPrivateStorage managedDirectoryIsPrivateAtURL: repair], "repaired Windows directory is private");
	MAD_PASS_EQUAL(MADPITestPrivateSDDL(unrelated.path), unrelatedBefore, "unrelated Windows file ACL preserved");
	NSURL *repairedChild = [repair URLByAppendingPathComponent: @"new-child.tmp"];
	MAD_PASS([[@"new" dataUsingEncoding: NSUTF8StringEncoding] writeToURL: repairedChild options: NSDataWritingAtomic error: &error],
			 "new child under repaired directory created");
	NSString *repairedChildSDDL = MADPITestPrivateSDDL(repairedChild.path);
	MAD_PASS(repairedChildSDDL != nil && [repairedChildSDDL rangeOfString: @";;;WD"].location == NSNotFound,
			 "new child under repaired directory inherits no Everyone access");
	MAD_PASS([MADPrivateStorage managedFileIsPrivateAtURL: repairedChild],
			 "new child under repaired directory inherits private ACL");
	[fileManager removeItemAtURL: root error: NULL];
}
#endif

static void testPrivateStorageIsIntegratedWithParameterKeyAndPins(void) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *directory = MADPITestPrivateRoot(@"integrated");
	NSError *error = nil;
	MADQLStatement *statement = MADPITestParameterStatement();
	MAD_PASS(statement != nil, "parameter statement exists");
	if (statement == nil) return;
#if !defined(_WIN32)
	MAD_PASS(MADPITestPrivateMode(directory.path) == (unsigned short)0755, "fixture starts permissive");
#endif
	NSDictionary *normalized = nil;
	MAD_PASS(MADPublicationNormalizeParameterValues(statement.parameters, MADPITestBaseValues(), YES, &normalized, &error),
			 "parameters normalize: %s", [[error description] UTF8String]);
	MADPublicationParameterIdentity *identity = MADPublicationParameterIdentityForDeclarations(
		statement.parameters, normalized, directory, YES, YES, &error);
	MAD_PASS(identity != nil, "parameter identity computes: %s", [[error description] UTF8String]);
	MAD_PASS([MADPrivateStorage managedDirectoryIsPrivateAtURL: directory],
			 "parameter identity tightened the cache directory");
	NSURL *keyURL = [directory URLByAppendingPathComponent: @".publication-param.key"];
	MAD_PASS([MADPrivateStorage managedFileIsPrivateAtURL: keyURL], "parameter key is owner-private");
#if !defined(_WIN32)
	MAD_PASS(MADPITestPrivateMode(directory.path) == (unsigned short)0700, "cache directory mode is 0700");
	MAD_PASS(MADPITestPrivateMode(keyURL.path) == (unsigned short)0600, "parameter key mode is 0600");
	MADPITestPrivateChmod(directory.path, 0755);
	MADPITestPrivateChmod(keyURL.path, 0644);
	MAD_PASS(![MADPrivateStorage managedFileIsPrivateAtURL: keyURL],
			 "permissive parameter key is not private before any repair");
#else
	MAD_PASS(MADPITestPrivateAddEveryoneAccess(directory.path, YES), "permissive directory ACL fixture");
	MAD_PASS(MADPITestPrivateAddEveryoneAccess(keyURL.path, NO), "permissive parameter key ACL fixture");
	MAD_PASS(![MADPrivateStorage managedFileIsPrivateAtURL: keyURL], "permissive parameter key is not private");
#endif
	NSData *originalKey = [NSData dataWithContentsOfURL: keyURL];
	MAD_PASS(originalKey.length == 32, "parameter key bytes available");
	error = nil;
	BOOL repairOK = [MADPrivateStorage prepareManagedDirectoryAtURL: directory createIfMissing: NO error: &error];
	MAD_PASS(repairOK, "generic directory repair completes: %s", [[error description] UTF8String]);
	MAD_PASS([MADPrivateStorage managedDirectoryIsPrivateAtURL: directory], "directory is private after repair");
#if !defined(_WIN32)
	MAD_PASS(MADPITestPrivateMode(keyURL.path) == (unsigned short)0644,
			 "generic directory repair did not tighten or conceal the untrusted key");
#else
	MAD_PASS(![MADPrivateStorage managedFileIsPrivateAtURL: keyURL],
			 "generic directory repair did not tighten or conceal the untrusted key ACL");
#endif
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL: keyURL], originalKey, "untrusted key bytes preserved");
	if (identity != nil) {
		error = nil;
		MADPublicationParameterIdentity *refusedRead = MADPublicationParameterIdentityForDeclarations(
			statement.parameters, normalized, directory, NO, YES, &error);
		MAD_PASS(refusedRead == nil, "verified consumption with an untrusted key is refused");
		MAD_PASS(error != nil, "untrusted key refusal reports an error");
		if (error != nil) {
			MAD_PASS([[error description] rangeOfString: @"owner-private"].location != NSNotFound,
					 "untrusted key error explains the ownership-protection requirement");
		}
		error = nil;
		MADPublicationParameterIdentity *refusedCreate = MADPublicationParameterIdentityForDeclarations(
			statement.parameters, normalized, directory, YES, YES, &error);
		MAD_PASS(refusedCreate == nil, "key creation path refuses an existing untrusted key");
		MAD_PASS(error != nil, "untrusted key create refusal reports an error");
#if !defined(_WIN32)
		MAD_PASS(MADPITestPrivateMode(keyURL.path) == (unsigned short)0644, "untrusted key mode unchanged after refusal");
#else
		MAD_PASS(![MADPrivateStorage managedFileIsPrivateAtURL: keyURL], "untrusted key ACL unchanged after refusal");
#endif
		MAD_PASS_EQUAL([NSData dataWithContentsOfURL: keyURL], originalKey, "untrusted key bytes unchanged after refusal");
	}
	// Deliberate owner recovery restores protection on the same key bytes and
	// therefore preserves the publication parameter identity.
#if !defined(_WIN32)
	MADPITestPrivateChmod(keyURL.path, 0600);
#else
	// Deliberate owner action: restore an explicit owner-only DACL through the
	// Windows ACL API rather than asking MAD's managed repair to overwrite the
	// untrusted key.
	MAD_PASS(MADPITestPrivateRestoreOwnerOnlyACL(keyURL.path),
			 "parameter key owner-only ACL restored deliberately");
#endif
	MAD_PASS([MADPrivateStorage managedFileIsPrivateAtURL: keyURL], "restored parameter key is owner-private");
	MADPublicationParameterIdentity *again = nil;
	if (identity != nil) {
		error = nil;
		again = MADPublicationParameterIdentityForDeclarations(statement.parameters, normalized, directory, NO, YES, &error);
		MAD_PASS(again != nil, "restored parameter key identity reads: %s", [[error description] UTF8String]);
		if (again != nil) {
			MAD_PASS_EQUAL(identity.valueFingerprint[@"digest"], again.valueFingerprint[@"digest"],
						   "deliberate recovery does not change the parameter identity");
		}
	}
	NSString *generation = NSUUID.UUID.UUIDString;
	MADPublicationPin *pin = [MADPublicationPin pinGeneration: generation
											  inCacheDirectory: directory
												 alreadyLocked: NO
														 error: &error];
	MAD_PASS(pin != nil, "durable pin acquired: %s", [[error description] UTF8String]);
	if (pin != nil) {
		if (pin.markerPath.length > 0) {
			MAD_PASS([MADPrivateStorage managedFileIsPrivateAtURL: [NSURL fileURLWithPath: pin.markerPath]],
					 "pin marker is owner-private");
		}
		NSURL *lockURL = [directory URLByAppendingPathComponent: @".publication.lock"];
		MAD_PASS([MADPrivateStorage managedFileIsPrivateAtURL: lockURL], "publication lock is owner-private");
		[pin releasePin];
	}
	NSURL *target = MADPITestPrivateRoot(@"integrated-target");
	MADPITestPrivateChmod(target.path, 0755);
	NSString *linkPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat: @"mad-private-link-%@", NSUUID.UUID.UUIDString]];
	NSURL *link = [NSURL fileURLWithPath: linkPath isDirectory: YES];
	if (MADPITestPrivateCreateSymlink(target.path, link.path)) {
		error = nil;
		MADPublicationPin *refused = [MADPublicationPin pinGeneration: generation
													  inCacheDirectory: link
														 alreadyLocked: NO
																 error: &error];
		MAD_PASS(refused == nil, "pin refuses a symlinked cache namespace");
		MAD_PASS(error != nil, "symlinked namespace pin has an error");
		MAD_PASS_EQUAL(error.userInfo[@"MADQLDiagnosticCode"], @"E_GENERATION",
					   "pin refusal carries its generation diagnostic code");
		MAD_PASS_EQUAL(error.userInfo[@"MADQLReason"], @"pin_write_failed",
					   "pin refusal carries its stable phase reason");
		MAD_PASS(error.userInfo[NSUnderlyingErrorKey] != nil,
				 "pin refusal preserves the underlying lock or storage failure");
#if !defined(_WIN32)
		MAD_PASS(MADPITestPrivateMode(target.path) == (unsigned short)0755, "symlink target mode unchanged");
#endif
		[fileManager removeItemAtPath: link.path error: NULL];
	}
	[fileManager removeItemAtURL: target error: NULL];
	[fileManager removeItemAtURL: directory error: NULL];
}

#pragma mark - BUG-083 correction: active SQLite lock preservation

static BOOL MADPITestSQLExec(sqlite3 *database, const char *sql, int *outCode) {
	char *message = NULL;
	int code = sqlite3_exec(database, sql, NULL, NULL, &message);
	if (message != NULL) sqlite3_free(message);
	if (outCode != NULL) *outCode = code;
	return code == SQLITE_OK;
}

static BOOL MADPITestSQLSetJournalMode(sqlite3 *database, const char *mode) {
	char sql[64];
	snprintf(sql, sizeof(sql), "PRAGMA journal_mode=%s;", mode);
	sqlite3_stmt *statement = NULL;
	if (sqlite3_prepare_v2(database, sql, -1, &statement, NULL) != SQLITE_OK) return NO;
	int step = sqlite3_step(statement);
	BOOL ok = NO;
	if (step == SQLITE_ROW) {
		const unsigned char *value = sqlite3_column_text(statement, 0);
		ok = value != NULL && strcasecmp((const char *)value, mode) == 0;
	}
	sqlite3_finalize(statement);
	return ok;
}

static BOOL MADPITestSQLReadValue(sqlite3 *database, const char *sql, NSString **outValue) {
	sqlite3_stmt *statement = NULL;
	if (sqlite3_prepare_v2(database, sql, -1, &statement, NULL) != SQLITE_OK) return NO;
	int step = sqlite3_step(statement);
	BOOL ok = NO;
	if (step == SQLITE_ROW) {
		const unsigned char *text = sqlite3_column_text(statement, 0);
		if (text != NULL) {
			if (outValue != NULL) *outValue = [NSString stringWithUTF8String:(const char *)text];
			ok = YES;
		}
	}
	sqlite3_finalize(statement);
	return ok;
}

static int MADPITestSQLBeginCompetitor(sqlite3 *database, const char *statementText) {
	sqlite3_busy_timeout(database, 0);
	char *message = NULL;
	int code = sqlite3_exec(database, statementText, NULL, NULL, &message);
	if (message != NULL) sqlite3_free(message);
	return code;
}

static void MADPITestRunActiveLockCase(const char *mode, BOOL writeTransaction) {
	NSString *tag = [NSString stringWithFormat:@"lock-%s-%@", mode, writeTransaction ? @"write" : @"read"];
	NSURL *root = MADPITestPrivateRoot(tag);
	NSURL *databaseURL = [root URLByAppendingPathComponent:@"cache.maddb" isDirectory:NO];
	NSURL *copyDestination = [root URLByAppendingPathComponent:@"copy.maddb" isDirectory:NO];
	NSURL *backupDestination = [root URLByAppendingPathComponent:@"backup.maddb" isDirectory:NO];
	NSError *error = nil;
	MAD_PASS([MADPrivateStorage prepareManagedDirectoryAtURL:root createIfMissing:NO error:&error],
			 "%s: managed directory protected: %s", mode, [[error description] UTF8String]);
	error = nil;
	MAD_PASS([MADPrivateStorage prepareManagedFileAtURL:databaseURL createIfMissing:YES error:&error],
			 "%s: managed database path prepared: %s", mode, [[error description] UTF8String]);

	MADDatabaseConnectionSqlite3 *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:databaseURL];
	MADDatabaseSqlite3 *holder = [[MADDatabaseSqlite3 alloc] init];
	holder.databaseConnection = connection;
	error = nil;
	MAD_PASS([holder openDatabaseWithFlags:SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX error:&error],
			 "%s: active database opens through MADDatabaseSqlite3: %s", mode, [[error description] UTF8String]);
	sqlite3 *handle = (sqlite3 *)holder.databaseHandle;
	MAD_PASS(handle != NULL, "%s: active handle exists", mode);
	if (handle == NULL) {
		[holder closeDatabaseConnectionIfOpen];
		[[NSFileManager defaultManager] removeItemAtURL:root error:NULL];
		return;
	}
	MAD_PASS(MADPITestSQLSetJournalMode(handle, mode), "%s: journal mode selected", mode);
	MAD_PASS(MADPITestSQLExec(handle, "CREATE TABLE t (v TEXT); INSERT INTO t VALUES('before');", NULL),
			 "%s: fixture table created", mode);
	if (writeTransaction) {
		MAD_PASS(MADPITestSQLExec(handle, "BEGIN IMMEDIATE; INSERT INTO t VALUES('held');", NULL),
				 "%s: holder write transaction active", mode);
	} else {
		MAD_PASS(MADPITestSQLExec(handle, "BEGIN;", NULL), "%s: holder read transaction active", mode);
		NSString *firstValue = nil;
		MAD_PASS(MADPITestSQLReadValue(handle, "SELECT v FROM t ORDER BY rowid LIMIT 1;", &firstValue),
				 "%s: holder read transaction reads snapshot", mode);
		MAD_PASS_EQUAL(firstValue, @"before", "%s: holder sees committed value", mode);
	}

	// Privacy inspection/validation while the connection is active must be
	// metadata-only and must never close a descriptor for the active database.
	error = nil;
	MAD_PASS([MADPrivateStorage validateManagedFileAtURL:databaseURL error:&error],
			 "%s: active database validates read-only: %s", mode, [[error description] UTF8String]);
	error = nil;
	MAD_PASS([MADPrivateStorage prepareManagedFileAtURL:databaseURL createIfMissing:NO error:&error],
			 "%s: active private database preparation succeeds without repair: %s",
			 mode, [[error description] UTF8String]);
	MAD_PASS([MADPrivateStorage managedFileIsPrivateAtURL:databaseURL],
			 "%s: active database diagnostics report private", mode);

	// Permission-transition operations must refuse an active SQLite file
	// rather than opening/replacing it.
	error = nil;
	BOOL wrote = [MADPrivateStorage writePrivateData:[@"replacement" dataUsingEncoding:NSUTF8StringEncoding]
											   toURL:databaseURL
											   error:&error];
	MAD_PASS(!wrote, "%s: writing over an active database is refused", mode);
	MAD_PASS(error != nil && [error.domain isEqualToString:MADPrivateStorageErrorDomain] &&
			 error.code == MADPrivateStorageErrorDatabaseInUse,
			 "%s: active write refusal uses DatabaseInUse: %s", mode, [[error description] UTF8String]);
	error = nil;
	BOOL copied = [MADPrivateStorage copyPrivateFileAtURL:databaseURL toURL:copyDestination error:&error];
	MAD_PASS(!copied, "%s: copying an active database as a plain file is refused", mode);
	MAD_PASS(error != nil && [error.domain isEqualToString:MADPrivateStorageErrorDomain] &&
			 error.code == MADPrivateStorageErrorDatabaseInUse,
			 "%s: active copy refusal uses DatabaseInUse: %s", mode, [[error description] UTF8String]);
	MAD_PASS(![[NSFileManager defaultManager] fileExistsAtPath:copyDestination.path],
			 "%s: refused plain copy created no destination", mode);

	// SQLite online backup is the supported database copy path and must also
	// preserve the active connection's locks.
	error = nil;
	BOOL backedUp = [MADDatabaseSqlite3 copyDatabaseAtURL:databaseURL
													toURL:backupDestination
												  durable:YES
													error:&error];
	MAD_PASS(backedUp, "%s: SQLite backup copy succeeds while the transaction is active: %s",
			 mode, [[error description] UTF8String]);
	if (backedUp) {
		MAD_PASS([MADPrivateStorage validateManagedFileAtURL:backupDestination error:NULL],
				 "%s: SQLite backup destination is owner-private", mode);
	}

#if !defined(_WIN32)
	// Sidecars created by SQLite start permissive under a normal umask.  A
	// directory repair must not repair them by opening/closing an active
	// sidecar; it refuses with DatabaseInUse and leaves them unchanged.
	NSMutableArray<NSString *> *sidecars = [NSMutableArray array];
	NSArray<NSString *> *suffixes = [NSString stringWithUTF8String:mode].length > 0 &&
		strcmp(mode, "wal") == 0 ? @[@"-wal", @"-shm"] : @[@"-journal"];
	for (NSString *suffix in suffixes) {
		NSString *candidate = [databaseURL.path stringByAppendingString:suffix];
		if ([[NSFileManager defaultManager] fileExistsAtPath:candidate]) [sidecars addObject:candidate];
	}
	if (sidecars.count > 0) {
		for (NSString *sidecar in sidecars) MADPITestPrivateChmod(sidecar, 0644);
		// Make the parent non-private so directory repair actually scans its
		// children; an already-private parent takes the validation shortcut.
		MADPITestPrivateChmod(root.path, 0755);
		error = nil;
		BOOL repaired = [MADPrivateStorage prepareManagedDirectoryAtURL:root createIfMissing:NO error:&error];
		MAD_PASS(!repaired, "%s: directory repair refuses permissive active sidecars", mode);
		MAD_PASS(error != nil && [error.domain isEqualToString:MADPrivateStorageErrorDomain] &&
				 error.code == MADPrivateStorageErrorDatabaseInUse,
				 "%s: active sidecar repair refusal uses DatabaseInUse: %s", mode, [[error description] UTF8String]);
		MAD_PASS_EQUAL(@(MADPITestPrivateMode(root.path)), @0755,
					   "%s: failed child repair left the parent directory unchanged", mode);
		for (NSString *sidecar in sidecars) {
			MAD_PASS_EQUAL(@(MADPITestPrivateMode(sidecar)), @0644,
						   "%s: active sidecar mode remained unchanged", mode);
			MADPITestPrivateChmod(sidecar, 0600);
		}
		error = nil;
		MAD_PASS([MADPrivateStorage prepareManagedDirectoryAtURL:root createIfMissing:NO error:&error],
				 "%s: directory validation succeeds once active sidecars are private: %s",
				 mode, [[error description] UTF8String]);
		MAD_PASS_EQUAL(@(MADPITestPrivateMode(root.path)), @0700,
					   "%s: parent directory is tightened only after children succeed", mode);
	}
#endif

	BOOL walRead = !writeTransaction && strcmp(mode, "wal") == 0;
	if (walRead) {
		// In WAL a reader does not block a writer, but the reader's snapshot and
		// read mark must survive every privacy helper and backup above.
		sqlite3 *competitor = NULL;
		MAD_PASS(sqlite3_open_v2(databaseURL.path.UTF8String, &competitor,
								 SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, NULL) == SQLITE_OK,
				 "%s: WAL writer opens during active reader", mode);
		int code = MADPITestSQLBeginCompetitor(competitor,
			"BEGIN IMMEDIATE; INSERT INTO t VALUES('other'); COMMIT;");
		MAD_PASS(code == SQLITE_OK, "%s: WAL writer commits while reader active (code %d)", mode, code);
		sqlite3_stmt *checkpoint = NULL;
		int checkpointBusy = 0;
		if (sqlite3_prepare_v2(competitor, "PRAGMA wal_checkpoint(TRUNCATE);", -1, &checkpoint, NULL) == SQLITE_OK &&
			sqlite3_step(checkpoint) == SQLITE_ROW) {
			checkpointBusy = sqlite3_column_int(checkpoint, 0);
		}
		if (checkpoint != NULL) sqlite3_finalize(checkpoint);
		MAD_PASS(checkpointBusy != 0, "%s: WAL checkpoint remains blocked by the active reader", mode);
		if (competitor != NULL) sqlite3_close(competitor);
		NSString *snapshot = nil;
		MAD_PASS(MADPITestSQLReadValue(handle, "SELECT v FROM t ORDER BY rowid LIMIT 1;", &snapshot),
				 "%s: holder snapshot read still succeeds", mode);
		MAD_PASS_EQUAL(snapshot, @"before", "%s: holder snapshot was not changed by WAL writer", mode);
	} else {
		sqlite3 *competitor = NULL;
		int openCode = sqlite3_open_v2(databaseURL.path.UTF8String, &competitor,
									   SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, NULL);
		MAD_PASS(openCode == SQLITE_OK, "%s: competitor connection opens (code %d)", mode, openCode);
		if (competitor != NULL) {
			int code = MADPITestSQLBeginCompetitor(competitor,
				writeTransaction ? "BEGIN IMMEDIATE;" : "BEGIN EXCLUSIVE;");
			MAD_PASS(code == SQLITE_BUSY || code == SQLITE_LOCKED,
					 "%s: competing %s remains blocked (code %d)",
					 mode, writeTransaction ? "writer" : "exclusive reader", code);
			sqlite3_close(competitor);
		}
	}

	// The holder's transaction must still be healthy and commit/rollback.
	if (writeTransaction) {
		MAD_PASS(MADPITestSQLExec(handle, "ROLLBACK;", NULL),
				 "%s: holder transaction remains healthy and rolls back", mode);
	} else {
		MAD_PASS(MADPITestSQLExec(handle, "COMMIT;", NULL),
				 "%s: holder read transaction remains healthy and commits", mode);
	}
	[holder closeDatabaseConnectionIfOpen];

	// Once the legitimate holder closed, a new writer is no longer blocked.
	sqlite3 *after = NULL;
	int afterOpen = sqlite3_open_v2(databaseURL.path.UTF8String, &after,
									SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, NULL);
	MAD_PASS(afterOpen == SQLITE_OK, "%s: connection after holder close opens", mode);
	if (after != NULL) {
		int code = MADPITestSQLBeginCompetitor(after, "BEGIN IMMEDIATE;");
		MAD_PASS(code == SQLITE_OK, "%s: writer proceeds after legitimate completion (code %d)", mode, code);
		if (code == SQLITE_OK) MADPITestSQLExec(after, "ROLLBACK;", NULL);
		sqlite3_close(after);
	}
	NSString *finalValue = nil;
	if (MADPITestSQLExec(handle, "SELECT 1;", NULL)) {
		// handle is closed; this branch is unreachable and documents intent.
	}
	[[NSFileManager defaultManager] removeItemAtURL:root error:NULL];
	(void)finalValue;
}

static void testPrivateStoragePreservesActiveSQLiteLocks(void) {
	MADPITestRunActiveLockCase("delete", YES);
	MADPITestRunActiveLockCase("truncate", YES);
	MADPITestRunActiveLockCase("persist", YES);
	MADPITestRunActiveLockCase("wal", YES);
	MADPITestRunActiveLockCase("delete", NO);
	MADPITestRunActiveLockCase("wal", NO);
}

#if !defined(_WIN32)
static int MADPITestWriteStatusFile(const char *statusPath, const char *text) {
	char temporaryPath[2200];
	if (snprintf(temporaryPath, sizeof(temporaryPath), "%s.tmp", statusPath) >= (int)sizeof(temporaryPath)) return -1;
	int fd = open(temporaryPath, O_WRONLY | O_CREAT | O_TRUNC, 0600);
	if (fd < 0) return -1;
	size_t length = strlen(text);
	ssize_t written = write(fd, text, length);
	int closeResult = close(fd);
	if (written != (ssize_t)length || closeResult != 0) {
		unlink(temporaryPath);
		return -1;
	}
	return rename(temporaryPath, statusPath) == 0 ? 0 : -1;
}

static int MADPITestLockProbeChildMain(const char *databasePath, const char *statusPath, BOOL exclusive) {
	if (MADPITestWriteStatusFile(statusPath, "starting\n") != 0) return 3;
	sqlite3 *database = NULL;
	if (sqlite3_open_v2(databasePath, &database,
						SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, NULL) != SQLITE_OK) {
		MADPITestWriteStatusFile(statusPath, "error open\n");
		if (database != NULL) sqlite3_close(database);
		return 4;
	}
	sqlite3_busy_timeout(database, 0);
	const char *beginSQL = exclusive ? "BEGIN EXCLUSIVE;" : "BEGIN IMMEDIATE;";
	int attempts = 0;
	char status[96];
	for (int i = 0; i < 5000; i++) {
		int code = sqlite3_exec(database, beginSQL, NULL, NULL, NULL);
		if (code == SQLITE_OK) {
			snprintf(status, sizeof(status), "acquired %d\n", attempts);
			MADPITestWriteStatusFile(statusPath, status);
			MADPITestSQLExec(database, "ROLLBACK;", NULL);
			sqlite3_close(database);
			return 0;
		}
		if (code != SQLITE_BUSY && code != SQLITE_LOCKED) {
			snprintf(status, sizeof(status), "error %d\n", code);
			MADPITestWriteStatusFile(statusPath, status);
			sqlite3_close(database);
			return 5;
		}
		attempts++;
		if (attempts == 1 || attempts % 5 == 0) {
			snprintf(status, sizeof(status), "waiting %d\n", attempts);
			MADPITestWriteStatusFile(statusPath, status);
		}
		usleep(2000);
	}
	MADPITestWriteStatusFile(statusPath, "timeout\n");
	sqlite3_close(database);
	return 6;
}

static NSString *MADPITestReadStatusFile(NSString *path) {
	return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL] ?: @"";
}

static void MADPITestRunMultiProcessLockCase(const char *mode, BOOL writeTransaction) {
	NSURL *root = MADPITestPrivateRoot([NSString stringWithFormat:@"mp-lock-%s-%@", mode,
										writeTransaction ? @"write" : @"read"]);
	NSURL *databaseURL = [root URLByAppendingPathComponent:@"cache.maddb" isDirectory:NO];
	NSString *statusPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat:@"mad-lock-status-%@", NSUUID.UUID.UUIDString]];
	NSError *error = nil;
	MAD_PASS([MADPrivateStorage prepareManagedDirectoryAtURL:root createIfMissing:NO error:&error],
			 "mp %s: managed directory protected: %s", mode, [[error description] UTF8String]);
	error = nil;
	MAD_PASS([MADPrivateStorage prepareManagedFileAtURL:databaseURL createIfMissing:YES error:&error],
			 "mp %s: managed database prepared: %s", mode, [[error description] UTF8String]);
	MAD_PASS([[NSFileManager defaultManager] removeItemAtPath:statusPath error:NULL] ||
			 ![[NSFileManager defaultManager] fileExistsAtPath:statusPath],
			 "mp %s: status path is absent before the probe", mode);

	char databasePathBuffer[2048];
	char statusPathBuffer[2048];
	snprintf(databasePathBuffer, sizeof(databasePathBuffer), "%s", databaseURL.path.fileSystemRepresentation);
	snprintf(statusPathBuffer, sizeof(statusPathBuffer), "%s", statusPath.fileSystemRepresentation);

	// Fork before this process opens any SQLite connection: a child forked
	// while a SQLite connection is live inherits SQLite's process-local lock
	// bookkeeping and cannot act as an independent competitor.
	int startPipe[2] = { -1, -1 };
	BOOL havePipe = pipe(startPipe) == 0;
	MAD_PASS(havePipe, "mp %s: synchronization pipe created", mode);
	if (!havePipe) {
		[[NSFileManager defaultManager] removeItemAtURL:root error:NULL];
		return;
	}
	pid_t child = fork();
	MAD_PASS(child >= 0, "mp %s: competitor process forks", mode);
	if (child == 0) {
		close(startPipe[1]);
		for (int fd = 3; fd < 1024; fd++) {
			if (fd != startPipe[0]) close(fd);
		}
		char startByte = 0;
		ssize_t readResult = read(startPipe[0], &startByte, 1);
		close(startPipe[0]);
		if (readResult != 1) _exit(7);
		_exit(MADPITestLockProbeChildMain(databasePathBuffer, statusPathBuffer, !writeTransaction));
	}
	close(startPipe[0]);
	if (child < 0) {
		close(startPipe[1]);
		[[NSFileManager defaultManager] removeItemAtPath:statusPath error:NULL];
		[[NSFileManager defaultManager] removeItemAtURL:root error:NULL];
		return;
	}

	MADDatabaseConnectionSqlite3 *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:databaseURL];
	MADDatabaseSqlite3 *holder = [[MADDatabaseSqlite3 alloc] init];
	holder.databaseConnection = connection;
	error = nil;
	MAD_PASS([holder openDatabaseWithFlags:SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX error:&error],
			 "mp %s: holder opens: %s", mode, [[error description] UTF8String]);
	sqlite3 *handle = (sqlite3 *)holder.databaseHandle;
	MAD_PASS(handle != NULL, "mp %s: holder handle", mode);
	if (handle == NULL) {
		close(startPipe[1]);
		kill(child, SIGKILL);
		waitpid(child, NULL, 0);
		[holder closeDatabaseConnectionIfOpen];
		[[NSFileManager defaultManager] removeItemAtPath:statusPath error:NULL];
		[[NSFileManager defaultManager] removeItemAtURL:root error:NULL];
		return;
	}
	MAD_PASS(MADPITestSQLSetJournalMode(handle, mode), "mp %s: journal mode selected", mode);
	MAD_PASS(MADPITestSQLExec(handle, "CREATE TABLE t (v TEXT); INSERT INTO t VALUES('before');", NULL),
			 "mp %s: fixture table created", mode);
	if (writeTransaction) {
		MAD_PASS(MADPITestSQLExec(handle, "BEGIN IMMEDIATE; INSERT INTO t VALUES('held');", NULL),
				 "mp %s: holder write transaction active", mode);
	} else {
		MAD_PASS(MADPITestSQLExec(handle, "BEGIN;", NULL), "mp %s: holder read transaction active", mode);
		NSString *value = nil;
		MAD_PASS(MADPITestSQLReadValue(handle, "SELECT v FROM t ORDER BY rowid LIMIT 1;", &value),
				 "mp %s: holder snapshot read", mode);
	}

	// Keep the parent directory non-private with permissive active sidecars so
	// the storage helpers exercise repair refusal as well as validation and copy.
	MADPITestPrivateChmod(root.path, 0755);
#if defined(__linux__) || defined(__APPLE__)
	if (strcmp(mode, "wal") == 0) {
		MADPITestPrivateChmod([databaseURL.path stringByAppendingString:@"-wal"], 0644);
		MADPITestPrivateChmod([databaseURL.path stringByAppendingString:@"-shm"], 0644);
	} else if (writeTransaction) {
		MADPITestPrivateChmod([databaseURL.path stringByAppendingString:@"-journal"], 0644);
	}
#endif

	// Release the competitor only after the holder's transaction is active.
	char startByte = 'x';
	ssize_t wroteStart = write(startPipe[1], &startByte, 1);
	close(startPipe[1]);
	MAD_PASS(wroteStart == 1, "mp %s: competitor start signal sent", mode);

	// Wait deterministically for the competing process to attempt and be
	// refused the lock while the holder transaction is active.
	NSString *status = @"";
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5.0];
	while (deadline.timeIntervalSinceNow > 0) {
		status = MADPITestReadStatusFile(statusPath);
		if ([status hasPrefix:@"waiting"] || [status hasPrefix:@"acquired"] ||
			[status hasPrefix:@"error"] || [status hasPrefix:@"timeout"]) break;
		usleep(2000);
	}
	MAD_PASS([status hasPrefix:@"waiting"],
			 "mp %s: competitor started and reported a refused lock attempt: %s", mode, [status UTF8String]);

	BOOL sidecarExists = NO;
	if (strcmp(mode, "wal") == 0) {
		sidecarExists = [[NSFileManager defaultManager] fileExistsAtPath:
			[databaseURL.path stringByAppendingString:@"-wal"]];
	} else if (writeTransaction) {
		sidecarExists = [[NSFileManager defaultManager] fileExistsAtPath:
			[databaseURL.path stringByAppendingString:@"-journal"]];
	}
	NSArray<NSString *> *operations = sidecarExists
		? @[@"validate", @"prepare", @"directoryRepair", @"plainCopyRefusal", @"writeRefusal", @"sqliteBackup"]
		: @[@"validate", @"prepare", @"plainCopyRefusal", @"writeRefusal", @"sqliteBackup"];
	for (NSString *operation in operations) {
		NSError *operationError = nil;
		if ([operation isEqualToString:@"validate"]) {
			MAD_PASS([MADPrivateStorage validateManagedFileAtURL:databaseURL error:&operationError],
					 "mp %s: validate succeeds during active transaction: %s", mode, [[operationError description] UTF8String]);
		} else if ([operation isEqualToString:@"prepare"]) {
			MAD_PASS([MADPrivateStorage prepareManagedFileAtURL:databaseURL createIfMissing:NO error:&operationError],
					 "mp %s: prepare file succeeds during active transaction: %s", mode, [[operationError description] UTF8String]);
		} else if ([operation isEqualToString:@"directoryRepair"]) {
			BOOL repaired = [MADPrivateStorage prepareManagedDirectoryAtURL:root createIfMissing:NO error:&operationError];
			MAD_PASS(!repaired && operationError != nil &&
					 operationError.code == MADPrivateStorageErrorDatabaseInUse,
					 "mp %s: directory repair refuses active permissive sidecar: %s", mode, [[operationError description] UTF8String]);
		} else if ([operation isEqualToString:@"plainCopyRefusal"]) {
			NSURL *copyURL = [root URLByAppendingPathComponent:@"plain-copy.maddb"];
			BOOL copied = [MADPrivateStorage copyPrivateFileAtURL:databaseURL toURL:copyURL error:&operationError];
			MAD_PASS(!copied && operationError != nil &&
					 operationError.code == MADPrivateStorageErrorDatabaseInUse,
					 "mp %s: plain copy refuses active database: %s", mode, [[operationError description] UTF8String]);
		} else if ([operation isEqualToString:@"writeRefusal"]) {
			BOOL wrote = [MADPrivateStorage writePrivateData:[@"x" dataUsingEncoding:NSUTF8StringEncoding]
													   toURL:databaseURL error:&operationError];
			MAD_PASS(!wrote && operationError != nil &&
					 operationError.code == MADPrivateStorageErrorDatabaseInUse,
					 "mp %s: write refuses active database: %s", mode, [[operationError description] UTF8String]);
		} else if ([operation isEqualToString:@"sqliteBackup"]) {
			NSURL *backupURL = [root URLByAppendingPathComponent:@"backup.maddb"];
			MAD_PASS([MADDatabaseSqlite3 copyDatabaseAtURL:databaseURL toURL:backupURL durable:YES error:&operationError],
					 "mp %s: SQLite backup succeeds during active transaction: %s", mode, [[operationError description] UTF8String]);
		}
		// Give the child several retry cycles to steal the lock if a helper
		// incorrectly released it.
		usleep(12000);
		status = MADPITestReadStatusFile(statusPath);
		if (![status hasPrefix:@"waiting"]) break;
	}
	MAD_PASS([status hasPrefix:@"waiting"],
			 "mp %s: competitor remained blocked throughout privacy inspection: %s", mode, [status UTF8String]);

	if (writeTransaction) {
		MAD_PASS(MADPITestSQLExec(handle, "ROLLBACK;", NULL), "mp %s: holder rollback succeeds", mode);
	} else {
		MAD_PASS(MADPITestSQLExec(handle, "COMMIT;", NULL), "mp %s: holder commit succeeds", mode);
	}
	[holder closeDatabaseConnectionIfOpen];

	int childStatus = 0;
	pid_t waited = 0;
	NSDate *waitDeadline = [NSDate dateWithTimeIntervalSinceNow:5.0];
	while (waitDeadline.timeIntervalSinceNow > 0) {
		waited = waitpid(child, &childStatus, WNOHANG);
		if (waited == child) break;
		usleep(5000);
	}
	if (waited == 0) {
		kill(child, SIGKILL);
		waitpid(child, &childStatus, 0);
	}
	status = MADPITestReadStatusFile(statusPath);
	MAD_PASS(waited == child && WIFEXITED(childStatus) && WEXITSTATUS(childStatus) == 0,
			 "mp %s: competitor exits normally after completion", mode);
	MAD_PASS([status hasPrefix:@"acquired"],
			 "mp %s: competitor acquires the lock only after legitimate completion: %s",
			 mode, [status UTF8String]);
	[[NSFileManager defaultManager] removeItemAtPath:statusPath error:NULL];
	[[NSFileManager defaultManager] removeItemAtURL:root error:NULL];
}

static void testPrivateStorageMultiProcessLockPreservation(void) {
	MADPITestRunMultiProcessLockCase("delete", YES);
	MADPITestRunMultiProcessLockCase("truncate", YES);
	MADPITestRunMultiProcessLockCase("persist", YES);
	MADPITestRunMultiProcessLockCase("wal", YES);
	MADPITestRunMultiProcessLockCase("delete", NO);
}
#endif


#if defined(_WIN32)
static NSString *MADPITestReadStatusFile(NSString *path) {
	return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL] ?: @"";
}

static int MADPITestWindowsLockProbeChild(const char *databasePath,
										  const char *statusPath,
										  const char *startPath,
										  BOOL exclusive) {
	@autoreleasepool {
		NSString *status = [NSString stringWithUTF8String:statusPath];
		NSString *start = [NSString stringWithUTF8String:startPath];
		if (status.length == 0 || start.length == 0) return 3;
		NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:10.0];
		while (![[NSFileManager defaultManager] fileExistsAtPath:start] && deadline.timeIntervalSinceNow > 0) {
			Sleep(2);
		}
		if (![[NSFileManager defaultManager] fileExistsAtPath:start]) {
			[@"start timeout\n" writeToFile:status atomically:YES encoding:NSUTF8StringEncoding error:NULL];
			return 7;
		}
		sqlite3 *database = NULL;
		if (sqlite3_open_v2(databasePath, &database,
							SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, NULL) != SQLITE_OK) {
			[@"error open\n" writeToFile:status atomically:YES encoding:NSUTF8StringEncoding error:NULL];
			if (database != NULL) sqlite3_close(database);
			return 4;
		}
		sqlite3_busy_timeout(database, 0);
		const char *beginSQL = exclusive ? "BEGIN EXCLUSIVE;" : "BEGIN IMMEDIATE;";
		int attempts = 0;
		for (int i = 0; i < 5000; i++) {
			int code = sqlite3_exec(database, beginSQL, NULL, NULL, NULL);
			if (code == SQLITE_OK) {
				NSString *text = [NSString stringWithFormat:@"acquired %d\n", attempts];
				[text writeToFile:status atomically:YES encoding:NSUTF8StringEncoding error:NULL];
				MADPITestSQLExec(database, "ROLLBACK;", NULL);
				sqlite3_close(database);
				return 0;
			}
			if (code != SQLITE_BUSY && code != SQLITE_LOCKED) {
				NSString *text = [NSString stringWithFormat:@"error %d\n", code];
				[text writeToFile:status atomically:YES encoding:NSUTF8StringEncoding error:NULL];
				sqlite3_close(database);
				return 5;
			}
			attempts++;
			if (attempts == 1 || attempts % 5 == 0) {
				NSString *text = [NSString stringWithFormat:@"waiting %d\n", attempts];
				[text writeToFile:status atomically:YES encoding:NSUTF8StringEncoding error:NULL];
			}
			Sleep(2);
		}
		[@"timeout\n" writeToFile:status atomically:YES encoding:NSUTF8StringEncoding error:NULL];
		sqlite3_close(database);
		return 6;
	}
}

static wchar_t *MADPITestWideString(NSString *string) {
	if (string == nil) return NULL;
	NSUInteger length = string.length;
	wchar_t *buffer = calloc(length + 1, sizeof(wchar_t));
	if (buffer == NULL) return NULL;
	for (NSUInteger i = 0; i < length; i++) buffer[i] = (wchar_t)[string characterAtIndex:i];
	buffer[length] = 0;
	return buffer;
}

static void MADPITestRunWindowsMultiProcessLockCase(NSString *mode, BOOL writeTransaction) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *root = MADPITestPrivateRoot([NSString stringWithFormat:@"mp-lock-%@-%@", mode,
										writeTransaction ? @"write" : @"read"]);
	NSURL *databaseURL = [root URLByAppendingPathComponent:@"cache.maddb" isDirectory:NO];
	NSString *suffix = [NSString stringWithFormat:@"%@", NSUUID.UUID.UUIDString];
	NSString *statusPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat:@"mad-lock-status-%@", suffix]];
	NSString *startPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat:@"mad-lock-start-%@", suffix]];
	NSError *error = nil;
	MAD_PASS([MADPrivateStorage prepareManagedDirectoryAtURL:root createIfMissing:NO error:&error],
			 "mp %s: managed directory protected: %s", mode.UTF8String, [[error description] UTF8String]);
	error = nil;
	MAD_PASS([MADPrivateStorage prepareManagedFileAtURL:databaseURL createIfMissing:YES error:&error],
			 "mp %s: managed database prepared: %s", mode.UTF8String, [[error description] UTF8String]);
	[fileManager removeItemAtPath:statusPath error:NULL];
	[fileManager removeItemAtPath:startPath error:NULL];

	wchar_t executable[MAX_PATH * 4];
	DWORD executableLength = GetModuleFileNameW(NULL, executable, (DWORD)(sizeof(executable) / sizeof(executable[0])));
	MAD_PASS(executableLength > 0 && executableLength < sizeof(executable) / sizeof(executable[0]),
			 "mp %s: test executable path resolved", mode.UTF8String);
	NSString *executableString = executableLength > 0
		? [NSString stringWithCharacters:(const unichar *)executable length:executableLength] : @"";
	NSString *commandString = [NSString stringWithFormat:@"\"%@\" --mad-lock-probe \"%@\" \"%@\" \"%@\" %@",
		executableString, databaseURL.path, statusPath, startPath,
		writeTransaction ? @"write" : @"exclusive"];
	wchar_t *commandWide = MADPITestWideString(commandString);
	STARTUPINFOW startup;
	memset(&startup, 0, sizeof(startup));
	startup.cb = sizeof(startup);
	PROCESS_INFORMATION processInfo;
	memset(&processInfo, 0, sizeof(processInfo));
	BOOL spawned = commandWide != NULL &&
		CreateProcessW(NULL, commandWide, NULL, NULL, FALSE, CREATE_NO_WINDOW,
					   NULL, NULL, &startup, &processInfo) != 0;
	free(commandWide);
	MAD_PASS(spawned, "mp %s: competitor process starts", mode.UTF8String);
	if (!spawned) {
		[fileManager removeItemAtURL:root error:NULL];
		return;
	}

	MADDatabaseConnectionSqlite3 *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:databaseURL];
	MADDatabaseSqlite3 *holder = [[MADDatabaseSqlite3 alloc] init];
	holder.databaseConnection = connection;
	error = nil;
	MAD_PASS([holder openDatabaseWithFlags:SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX error:&error],
			 "mp %s: holder opens: %s", mode.UTF8String, [[error description] UTF8String]);
	sqlite3 *handle = (sqlite3 *)holder.databaseHandle;
	MAD_PASS(handle != NULL, "mp %s: holder handle", mode.UTF8String);
	if (handle == NULL) {
		TerminateProcess(processInfo.hProcess, 9);
		CloseHandle(processInfo.hProcess);
		CloseHandle(processInfo.hThread);
		[holder closeDatabaseConnectionIfOpen];
		[fileManager removeItemAtURL:root error:NULL];
		return;
	}
	MAD_PASS(MADPITestSQLSetJournalMode(handle, mode.UTF8String), "mp %s: journal mode selected", mode.UTF8String);
	MAD_PASS(MADPITestSQLExec(handle, "CREATE TABLE t (v TEXT); INSERT INTO t VALUES('before');", NULL),
			 "mp %s: fixture table created", mode.UTF8String);
	if (writeTransaction) {
		MAD_PASS(MADPITestSQLExec(handle, "BEGIN IMMEDIATE; INSERT INTO t VALUES('held');", NULL),
				 "mp %s: holder write transaction active", mode.UTF8String);
	} else {
		MAD_PASS(MADPITestSQLExec(handle, "BEGIN;", NULL), "mp %s: holder read transaction active", mode.UTF8String);
		NSString *value = nil;
		MAD_PASS(MADPITestSQLReadValue(handle, "SELECT v FROM t ORDER BY rowid LIMIT 1;", &value),
				 "mp %s: holder snapshot read", mode.UTF8String);
	}
	// Let the child start attempting the lock only now that the holder's
	// transaction is active.
	[@"start" writeToFile:startPath atomically:YES encoding:NSUTF8StringEncoding error:NULL];
	NSString *status = @"";
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5.0];
	while (deadline.timeIntervalSinceNow > 0) {
		status = MADPITestReadStatusFile(statusPath);
		if ([status hasPrefix:@"waiting"] || [status hasPrefix:@"acquired"] ||
			[status hasPrefix:@"error"] || [status hasPrefix:@"timeout"]) break;
		Sleep(2);
	}
	MAD_PASS([status hasPrefix:@"waiting"],
			 "mp %s: competitor started and reported a refused lock attempt: %s", mode.UTF8String, [status UTF8String]);

	// Make the parent directory and any active SQLite sidecars permissive so
	// directory repair actually scans the active artifacts.  Metadata-only
	// validation/repair refusal and SQLite backup must not disturb the active
	// connections' Windows byte-range locks.
	BOOL permissive = MADPITestPrivateAddEveryoneAccess(root.path, YES);
	MAD_PASS(permissive, "mp %s: managed directory made permissive for repair test", mode.UTF8String);
	NSMutableArray<NSString *> *activeSidecars = [NSMutableArray array];
	for (NSString *sidecarSuffix in @[@"-journal", @"-wal", @"-shm"]) {
		NSString *candidate = [databaseURL.path stringByAppendingString:sidecarSuffix];
		if ([fileManager fileExistsAtPath:candidate]) {
			MAD_PASS(MADPITestPrivateAddEveryoneAccess(candidate, NO),
					 "mp %s: active sidecar %s made permissive", mode.UTF8String, sidecarSuffix.UTF8String);
			[activeSidecars addObject:candidate];
		}
	}
	NSError *operationError = nil;
	if (activeSidecars.count > 0) {
		MAD_PASS(![MADPrivateStorage prepareManagedDirectoryAtURL:root createIfMissing:NO error:&operationError] &&
				 operationError != nil &&
				 operationError.code == MADPrivateStorageErrorDatabaseInUse,
				 "mp %s: directory repair refuses permissive active sidecars: %s",
				 mode.UTF8String, [[operationError description] UTF8String]);
		MAD_PASS(![MADPrivateStorage managedDirectoryIsPrivateAtURL:root],
				 "mp %s: refused child repair left the parent directory unchanged", mode.UTF8String);
		for (NSString *sidecar in activeSidecars) {
			MAD_PASS(![MADPrivateStorage managedFileIsPrivateAtURL:[NSURL fileURLWithPath:sidecar]],
					 "mp %s: refused active sidecar remained unchanged", mode.UTF8String);
			MAD_PASS(MADPITestPrivateRestoreOwnerOnlyACL(sidecar),
					 "mp %s: active sidecar ACL restored deliberately", mode.UTF8String);
		}
		operationError = nil;
		MAD_PASS([MADPrivateStorage prepareManagedDirectoryAtURL:root createIfMissing:NO error:&operationError],
				 "mp %s: directory validation succeeds once active sidecars are private: %s",
				 mode.UTF8String, [[operationError description] UTF8String]);
		MAD_PASS([MADPrivateStorage managedDirectoryIsPrivateAtURL:root],
				 "mp %s: parent directory tightened only after active children succeeded", mode.UTF8String);
	} else {
		operationError = nil;
		MAD_PASS([MADPrivateStorage prepareManagedDirectoryAtURL:root createIfMissing:NO error:&operationError],
				 "mp %s: directory repair succeeds with a private active database: %s",
				 mode.UTF8String, [[operationError description] UTF8String]);
		MAD_PASS([MADPrivateStorage managedDirectoryIsPrivateAtURL:root],
				 "mp %s: parent directory tightened after private active database", mode.UTF8String);
	}
	NSArray<NSString *> *operations = @[@"validate", @"prepare",
									   @"plainCopyRefusal", @"writeRefusal", @"sqliteBackup"];
	for (NSString *operation in operations) {
		operationError = nil;
		if ([operation isEqualToString:@"validate"]) {
			MAD_PASS([MADPrivateStorage validateManagedFileAtURL:databaseURL error:&operationError],
					 "mp %s: validate succeeds during active transaction: %s", mode.UTF8String, [[operationError description] UTF8String]);
		} else if ([operation isEqualToString:@"prepare"]) {
			MAD_PASS([MADPrivateStorage prepareManagedFileAtURL:databaseURL createIfMissing:NO error:&operationError],
					 "mp %s: prepare file succeeds during active transaction: %s", mode.UTF8String, [[operationError description] UTF8String]);
		} else if ([operation isEqualToString:@"plainCopyRefusal"]) {
			NSURL *copyURL = [root URLByAppendingPathComponent:@"plain-copy.maddb"];
			BOOL copied = [MADPrivateStorage copyPrivateFileAtURL:databaseURL toURL:copyURL error:&operationError];
			MAD_PASS(!copied && operationError != nil &&
					 operationError.code == MADPrivateStorageErrorDatabaseInUse,
					 "mp %s: plain copy refuses active database: %s", mode.UTF8String, [[operationError description] UTF8String]);
		} else if ([operation isEqualToString:@"writeRefusal"]) {
			BOOL wrote = [MADPrivateStorage writePrivateData:[@"x" dataUsingEncoding:NSUTF8StringEncoding]
													   toURL:databaseURL error:&operationError];
			MAD_PASS(!wrote && operationError != nil &&
					 operationError.code == MADPrivateStorageErrorDatabaseInUse,
					 "mp %s: write refuses active database: %s", mode.UTF8String, [[operationError description] UTF8String]);
		} else if ([operation isEqualToString:@"sqliteBackup"]) {
			NSURL *backupURL = [root URLByAppendingPathComponent:@"backup.maddb"];
			MAD_PASS([MADDatabaseSqlite3 copyDatabaseAtURL:databaseURL toURL:backupURL durable:YES error:&operationError],
					 "mp %s: SQLite backup succeeds during active transaction: %s", mode.UTF8String, [[operationError description] UTF8String]);
		}
		Sleep(12);
		status = MADPITestReadStatusFile(statusPath);
		if (![status hasPrefix:@"waiting"]) break;
	}
	MAD_PASS([status hasPrefix:@"waiting"],
			 "mp %s: competitor remained blocked throughout privacy inspection: %s", mode.UTF8String, [status UTF8String]);
	if (writeTransaction) {
		MAD_PASS(MADPITestSQLExec(handle, "ROLLBACK;", NULL), "mp %s: holder rollback succeeds", mode.UTF8String);
	} else {
		MAD_PASS(MADPITestSQLExec(handle, "COMMIT;", NULL), "mp %s: holder commit succeeds", mode.UTF8String);
	}
	[holder closeDatabaseConnectionIfOpen];
	DWORD wait = WaitForSingleObject(processInfo.hProcess, 5000);
	if (wait == WAIT_TIMEOUT) TerminateProcess(processInfo.hProcess, 9);
	DWORD exitCode = 99;
	GetExitCodeProcess(processInfo.hProcess, &exitCode);
	CloseHandle(processInfo.hProcess);
	CloseHandle(processInfo.hThread);
	status = MADPITestReadStatusFile(statusPath);
	MAD_PASS(wait != WAIT_TIMEOUT && exitCode == 0, "mp %s: competitor exits normally after completion (wait %lu exit %lu)",
			 mode.UTF8String, (unsigned long)wait, (unsigned long)exitCode);
	MAD_PASS([status hasPrefix:@"acquired"],
			 "mp %s: competitor acquires the lock only after legitimate completion: %s",
			 mode.UTF8String, [status UTF8String]);
	[fileManager removeItemAtPath:statusPath error:NULL];
	[fileManager removeItemAtPath:startPath error:NULL];
	[fileManager removeItemAtURL:root error:NULL];
}

static void testPrivateStorageMultiProcessLockPreservation(void) {
	MADPITestRunWindowsMultiProcessLockCase(@"delete", YES);
	MADPITestRunWindowsMultiProcessLockCase(@"truncate", YES);
	MADPITestRunWindowsMultiProcessLockCase(@"persist", YES);
	MADPITestRunWindowsMultiProcessLockCase(@"wal", YES);
	MADPITestRunWindowsMultiProcessLockCase(@"delete", NO);
}

static void testPrivateStorageOutstandingStatementLockPreservation(void) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *root = MADPITestPrivateRoot(@"mp-outstanding-statement");
	NSURL *databaseURL = [root URLByAppendingPathComponent:@"cache.maddb" isDirectory:NO];
	NSString *suffix = NSUUID.UUID.UUIDString;
	NSString *statusPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat:@"mad-lock-status-%@", suffix]];
	NSString *startPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat:@"mad-lock-start-%@", suffix]];
	NSError *error = nil;
	MAD_PASS([MADPrivateStorage prepareManagedDirectoryAtURL:root createIfMissing:NO error:&error],
			 "outstanding statement: managed directory protected: %s", [[error description] UTF8String]);
	error = nil;
	MAD_PASS([MADPrivateStorage prepareManagedFileAtURL:databaseURL createIfMissing:YES error:&error],
			 "outstanding statement: managed database prepared: %s", [[error description] UTF8String]);
	[fileManager removeItemAtPath:statusPath error:NULL];
	[fileManager removeItemAtPath:startPath error:NULL];

	wchar_t executable[MAX_PATH * 4];
	DWORD executableLength = GetModuleFileNameW(NULL, executable, (DWORD)(sizeof(executable) / sizeof(executable[0])));
	MAD_PASS(executableLength > 0 && executableLength < sizeof(executable) / sizeof(executable[0]),
			 "outstanding statement: test executable path resolved");
	NSString *executableString = executableLength > 0
		? [NSString stringWithCharacters:(const unichar *)executable length:executableLength] : @"";
	NSString *commandString = [NSString stringWithFormat:@"\"%@\" --mad-lock-probe \"%@\" \"%@\" \"%@\" exclusive",
		executableString, databaseURL.path, statusPath, startPath];
	wchar_t *commandWide = MADPITestWideString(commandString);
	STARTUPINFOW startup;
	memset(&startup, 0, sizeof(startup));
	startup.cb = sizeof(startup);
	PROCESS_INFORMATION processInfo;
	memset(&processInfo, 0, sizeof(processInfo));
	BOOL spawned = commandWide != NULL &&
		CreateProcessW(NULL, commandWide, NULL, NULL, FALSE, CREATE_NO_WINDOW,
					   NULL, NULL, &startup, &processInfo) != 0;
	free(commandWide);
	MAD_PASS(spawned, "outstanding statement: competitor process starts");
	if (!spawned) {
		[fileManager removeItemAtURL:root error:NULL];
		return;
	}

	MADDatabaseConnectionSqlite3 *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:databaseURL];
	MADDatabaseSqlite3 *holder = [[MADDatabaseSqlite3 alloc] init];
	holder.databaseConnection = connection;
	error = nil;
	MAD_PASS([holder openDatabaseWithFlags:SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX error:&error],
			 "outstanding statement: holder opens: %s", [[error description] UTF8String]);
	sqlite3 *handle = (sqlite3 *)holder.databaseHandle;
	MAD_PASS(handle != NULL, "outstanding statement: holder handle exists");
	if (handle == NULL) {
		TerminateProcess(processInfo.hProcess, 9);
		CloseHandle(processInfo.hProcess);
		CloseHandle(processInfo.hThread);
		[holder closeDatabaseConnectionIfOpen];
		[fileManager removeItemAtPath:statusPath error:NULL];
		[fileManager removeItemAtPath:startPath error:NULL];
		[fileManager removeItemAtURL:root error:NULL];
		return;
	}
	MAD_PASS(MADPITestSQLExec(handle, "CREATE TABLE t (v TEXT); INSERT INTO t VALUES('before');", NULL),
			 "outstanding statement: fixture table created");
	sqlite3_stmt *statement = NULL;
	MAD_PASS(sqlite3_prepare_v2(handle, "SELECT v FROM t ORDER BY rowid LIMIT 1;", -1, &statement, NULL) == SQLITE_OK &&
			 statement != NULL, "outstanding statement: SELECT prepares");
	MAD_PASS(statement != NULL && sqlite3_step(statement) == SQLITE_ROW,
			 "outstanding statement: stepped SELECT holds its read lock");
	MAD_PASS(statement != NULL && sqlite3_column_text(statement, 0) != NULL &&
			 strcmp((const char *)sqlite3_column_text(statement, 0), "before") == 0,
			 "outstanding statement: fixture value read");
	[@"start" writeToFile:startPath atomically:YES encoding:NSUTF8StringEncoding error:NULL];
	NSString *status = @"";
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5.0];
	while (deadline.timeIntervalSinceNow > 0) {
		status = MADPITestReadStatusFile(statusPath);
		if ([status hasPrefix:@"waiting"] || [status hasPrefix:@"acquired"] ||
			[status hasPrefix:@"error"] || [status hasPrefix:@"timeout"]) break;
		Sleep(2);
	}
	MAD_PASS([status hasPrefix:@"waiting"],
			 "outstanding statement: competitor initially blocked: %s", [status UTF8String]);

	// Close the wrapper while the unrelated external statement still owns the
	// SQLite connection.  Registration must remain active while the statement
	// is live, and the wrapper must not finalize that statement.
	[holder closeDatabaseConnectionIfOpen];
	NSURL *copyWhileLiveURL = [root URLByAppendingPathComponent:@"copy-while-live.maddb"];
	error = nil;
	BOOL copiedWhileLive = [MADPrivateStorage copyPrivateFileAtURL:databaseURL toURL:copyWhileLiveURL error:&error];
	MAD_PASS(!copiedWhileLive && error != nil && error.code == MADPrivateStorageErrorDatabaseInUse,
			 "outstanding statement: registration remains active after wrapper close: %s",
			 [[error description] UTF8String]);
	Sleep(30);
	status = MADPITestReadStatusFile(statusPath);
	MAD_PASS([status hasPrefix:@"waiting"],
			 "outstanding statement: competitor remains blocked while statement is live: %s", [status UTF8String]);
	MAD_PASS(statement != NULL && sqlite3_column_text(statement, 0) != NULL &&
			 strcmp((const char *)sqlite3_column_text(statement, 0), "before") == 0,
			 "outstanding statement: external statement remains usable");
	MAD_PASS(sqlite3_finalize(statement) == SQLITE_OK,
			 "outstanding statement: external statement finalizes");
	DWORD wait = WaitForSingleObject(processInfo.hProcess, 5000);
	if (wait == WAIT_TIMEOUT) TerminateProcess(processInfo.hProcess, 9);
	DWORD exitCode = 99;
	GetExitCodeProcess(processInfo.hProcess, &exitCode);
	CloseHandle(processInfo.hProcess);
	CloseHandle(processInfo.hThread);
	status = MADPITestReadStatusFile(statusPath);
	MAD_PASS(wait != WAIT_TIMEOUT && exitCode == 0,
			 "outstanding statement: competitor exits normally after statement finalization (wait %lu exit %lu)",
			 (unsigned long)wait, (unsigned long)exitCode);
	MAD_PASS([status hasPrefix:@"acquired"],
			 "outstanding statement: competitor acquires only after legitimate statement completion: %s",
			 [status UTF8String]);
	NSURL *copyAfterReleaseURL = [root URLByAppendingPathComponent:@"copy-after-release.maddb"];
	error = nil;
	MAD_PASS([MADPrivateStorage copyPrivateFileAtURL:databaseURL toURL:copyAfterReleaseURL error:&error],
			 "outstanding statement: legitimate private-storage operation succeeds after release: %s",
			 [[error description] UTF8String]);
	[fileManager removeItemAtPath:statusPath error:NULL];
	[fileManager removeItemAtPath:startPath error:NULL];
	[fileManager removeItemAtURL:root error:NULL];
}
#endif

#pragma mark - BUG-083 correction: ownership boundaries, links and partial repair

static BOOL MADPITestPrivateCreateHardLink(NSString *existingPath, NSString *linkPath) {
#if defined(_WIN32)
	const char *existingUTF8 = existingPath.UTF8String;
	const char *linkUTF8 = linkPath.UTF8String;
	if (existingUTF8 == NULL || linkUTF8 == NULL) return NO;
	int existingLength = MultiByteToWideChar(CP_UTF8, 0, existingUTF8, -1, NULL, 0);
	int linkLength = MultiByteToWideChar(CP_UTF8, 0, linkUTF8, -1, NULL, 0);
	if (existingLength <= 0 || linkLength <= 0) return NO;
	wchar_t *existingWide = calloc((size_t)existingLength, sizeof(wchar_t));
	wchar_t *linkWide = calloc((size_t)linkLength, sizeof(wchar_t));
	if (existingWide == NULL || linkWide == NULL) { free(existingWide); free(linkWide); return NO; }
	MultiByteToWideChar(CP_UTF8, 0, existingUTF8, -1, existingWide, existingLength);
	MultiByteToWideChar(CP_UTF8, 0, linkUTF8, -1, linkWide, linkLength);
	BOOL ok = CreateHardLinkW(linkWide, existingWide, NULL) != 0;
	free(existingWide);
	free(linkWide);
	return ok;
#else
	return link(existingPath.fileSystemRepresentation, linkPath.fileSystemRepresentation) == 0;
#endif
}

static void testPrivateStorageBoundaryProvenanceAndLinks(void) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSError *error = nil;
	NSData *marker = [@"unrelated-marker" dataUsingEncoding:NSUTF8StringEncoding];

	// A regular current-user file under a supported root but outside a
	// recognized managed namespace is not authorized for automatic repair.
	NSURL *plainDirectory = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat:@"plain-unrelated-%@", NSUUID.UUID.UUIDString]] isDirectory:YES];
	MAD_PASS([fileManager createDirectoryAtURL:plainDirectory withIntermediateDirectories:YES attributes:nil error:&error],
			 "unrelated plain directory created: %s", [[error description] UTF8String]);
	MADPITestPrivateChmod(plainDirectory.path, 0755);
	NSURL *plainFile = [plainDirectory URLByAppendingPathComponent:@"data.maddb"];
	MAD_PASS([marker writeToURL:plainFile options:NSDataWritingAtomic error:&error], "unrelated plain file written");
	MADPITestPrivateChmod(plainFile.path, 0644);
#if defined(_WIN32)
	MAD_PASS(MADPITestPrivateAddEveryoneAccess(plainDirectory.path, YES), "unrelated plain directory made permissive");
	MAD_PASS(MADPITestPrivateAddEveryoneAccess(plainFile.path, NO), "unrelated plain file made permissive");
#endif
	error = nil;
	MAD_PASS(![MADPrivateStorage validateManagedFileAtURL:plainFile error:&error],
			 "a permissive unrelated file does not validate as private");
	MAD_PASS(error != nil && error.code == MADPrivateStorageErrorInsecurePermissions,
			 "unrelated file validation reports InsecurePermissions: %s", [[error description] UTF8String]);
	error = nil;
	MAD_PASS(![MADPrivateStorage prepareManagedFileAtURL:plainFile createIfMissing:NO error:&error],
			 "prepare refuses to repair an unrelated file outside managed provenance");
	MAD_PASS(error != nil && error.code == MADPrivateStorageErrorUnsupportedLocation,
			 "unrelated file repair refusal uses UnsupportedLocation: %s", [[error description] UTF8String]);
	error = nil;
	MAD_PASS(![MADPrivateStorage prepareManagedFileAtURL:plainFile createIfMissing:YES error:&error],
			 "create-if-missing refusal preserves the unrelated file");
	error = nil;
	MAD_PASS(![MADPrivateStorage writePrivateData:[@"replacement" dataUsingEncoding:NSUTF8StringEncoding]
											   toURL:plainFile error:&error] &&
			 error != nil && error.code == MADPrivateStorageErrorUnsupportedLocation,
			 "writing over a permissive unrelated file is refused: %s", [[error description] UTF8String]);
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL:plainFile], marker, "unrelated file contents preserved");
#if !defined(_WIN32)
	MAD_PASS(MADPITestPrivateMode(plainFile.path) == (unsigned short)0644, "unrelated file mode preserved");
	MAD_PASS(MADPITestPrivateMode(plainDirectory.path) == (unsigned short)0755, "unrelated directory mode preserved");
#endif
	error = nil;
	MAD_PASS(![MADPrivateStorage prepareManagedDirectoryAtURL:plainDirectory createIfMissing:NO error:&error],
			 "unrecognized directory is not automatically repaired");
	MAD_PASS(error != nil && error.code == MADPrivateStorageErrorUnsupportedLocation,
			 "unrecognized directory refusal uses UnsupportedLocation");
#if !defined(_WIN32)
	MAD_PASS(MADPITestPrivateMode(plainDirectory.path) == (unsigned short)0755, "unrelated directory mode unchanged");
#endif

	// Existing private unrelated files are validation-only: accepted without
	// modifying them, and never tightened or rewritten by inspection.
	MAD_PASS([fileManager removeItemAtURL:plainFile error:&error], "permissive unrelated fixture removed for private fixture");
	error = nil;
	MAD_PASS([MADPrivateStorage writePrivateData:marker toURL:plainFile error:&error],
			 "new private unrelated fixture written: %s", [[error description] UTF8String]);
	error = nil;
	MAD_PASS([MADPrivateStorage validateManagedFileAtURL:plainFile error:&error],
			 "an already-private file can be validated read-only: %s", [[error description] UTF8String]);
	MAD_PASS([MADPrivateStorage prepareManagedFileAtURL:plainFile createIfMissing:NO error:&error],
			 "an already-private unrelated file remains valid without permission changes");
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL:plainFile], marker, "private unrelated contents preserved");

	NSURL *root = MADPITestPrivateRoot(@"boundary");
	NSURL *notes = [root URLByAppendingPathComponent:@"notes.txt"];
	MAD_PASS([marker writeToURL:notes options:NSDataWritingAtomic error:&error], "unrelated namespace file written");
	MADPITestPrivateChmod(notes.path, 0644);
#if defined(_WIN32)
	MAD_PASS(MADPITestPrivateAddEveryoneAccess(notes.path, NO), "unrelated namespace file made permissive");
#endif
	error = nil;
	MAD_PASS(![MADPrivateStorage prepareManagedFileAtURL:notes createIfMissing:NO error:&error] &&
			 error != nil && error.code == MADPrivateStorageErrorUnsupportedLocation,
			 "unrelated file inside a managed directory is not tightened: %s", [[error description] UTF8String]);
#if !defined(_WIN32)
	MAD_PASS(MADPITestPrivateMode(notes.path) == (unsigned short)0644, "unrelated namespace file mode preserved");
#endif

	// Intermediate symlink in a managed path must not be followed.
	NSURL *targetDirectory = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat:@"plain-target-%@", NSUUID.UUID.UUIDString]] isDirectory:YES];
	MAD_PASS([fileManager createDirectoryAtURL:targetDirectory withIntermediateDirectories:YES attributes:nil error:&error],
			 "intermediate symlink target created");
	MADPITestPrivateChmod(targetDirectory.path, 0755);
	NSURL *targetFile = [targetDirectory URLByAppendingPathComponent:@"target.maddb"];
	MAD_PASS([marker writeToURL:targetFile options:NSDataWritingAtomic error:&error], "symlink target file written");
	MADPITestPrivateChmod(targetFile.path, 0644);
	NSURL *intermediateLink = [root URLByAppendingPathComponent:@"linked-dir"];
	if (MADPITestPrivateCreateSymlink(targetDirectory.path, intermediateLink.path)) {
		NSURL *throughLink = [intermediateLink URLByAppendingPathComponent:@"target.maddb"];
		error = nil;
		MAD_PASS(![MADPrivateStorage validateManagedFileAtURL:throughLink error:&error] &&
				 error != nil && error.code == MADPrivateStorageErrorSymbolicLink,
				 "intermediate symlink validation refused: %s", [[error description] UTF8String]);
		error = nil;
		MAD_PASS(![MADPrivateStorage prepareManagedFileAtURL:throughLink createIfMissing:NO error:&error] &&
				 error != nil && error.code == MADPrivateStorageErrorSymbolicLink,
				 "intermediate symlink repair refused: %s", [[error description] UTF8String]);
		error = nil;
		MAD_PASS(![MADPrivateStorage writePrivateData:marker toURL:throughLink error:&error] &&
				 error != nil && error.code == MADPrivateStorageErrorSymbolicLink,
				 "write through intermediate symlink refused: %s", [[error description] UTF8String]);
		MAD_PASS_EQUAL([NSData dataWithContentsOfURL:targetFile], marker, "intermediate symlink target contents unchanged");
#if !defined(_WIN32)
		MAD_PASS(MADPITestPrivateMode(targetFile.path) == (unsigned short)0644, "intermediate symlink target mode unchanged");
#endif
	}

	// Unexpected hard links are neither validated, repaired nor overwritten.
	NSURL *source = [root URLByAppendingPathComponent:@"source.maddb"];
	MAD_PASS([MADPrivateStorage writePrivateData:marker toURL:source error:&error],
			 "hard-link source written privately: %s", [[error description] UTF8String]);
	MADPITestPrivateChmod(plainFile.path, 0644);
#if defined(_WIN32)
	MAD_PASS(MADPITestPrivateAddEveryoneAccess(plainFile.path, NO), "unrelated destination made permissive for copy refusal");
#endif
	error = nil;
	MAD_PASS(![MADPrivateStorage copyPrivateFileAtURL:source toURL:plainFile durable:YES error:&error] &&
			 error != nil && error.code == MADPrivateStorageErrorUnsupportedLocation,
			 "copying over a permissive unrelated destination is refused: %s", [[error description] UTF8String]);
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL:plainFile], marker, "unrelated destination preserved after refused copy");
	NSURL *hardLink = [root URLByAppendingPathComponent:@"hard.maddb"];
	if (MADPITestPrivateCreateHardLink(source.path, hardLink.path)) {
		error = nil;
		MAD_PASS(![MADPrivateStorage validateManagedFileAtURL:hardLink error:&error] &&
				 error != nil && error.code == MADPrivateStorageErrorUnexpectedHardLink,
				 "hard link validation refused: %s", [[error description] UTF8String]);
		error = nil;
		MAD_PASS(![MADPrivateStorage prepareManagedFileAtURL:hardLink createIfMissing:NO error:&error] &&
				 error != nil && error.code == MADPrivateStorageErrorUnexpectedHardLink,
				 "hard link repair refused: %s", [[error description] UTF8String]);
		error = nil;
		MAD_PASS(![MADPrivateStorage writePrivateData:[@"replacement" dataUsingEncoding:NSUTF8StringEncoding]
												   toURL:hardLink error:&error] &&
				 error != nil && error.code == MADPrivateStorageErrorUnexpectedHardLink,
				 "hard link overwrite refused: %s", [[error description] UTF8String]);
		MAD_PASS_EQUAL([NSData dataWithContentsOfURL:source], marker, "hard-linked source contents unchanged");
#if !defined(_WIN32)
		MAD_PASS(MADPITestPrivateMode(source.path) == (unsigned short)0600, "hard-linked source mode unchanged");
		struct stat linkInfo;
		MAD_PASS(stat(hardLink.path.fileSystemRepresentation, &linkInfo) == 0 && linkInfo.st_nlink == 2,
				 "hard link was neither removed nor replaced");
#endif
	}

	// Nil and non-file URLs are refused with structured errors and no crash.
	NSURL *nilURL = nil;
	error = nil;
	MAD_PASS(![MADPrivateStorage prepareManagedDirectoryAtURL:nilURL createIfMissing:YES error:&error] &&
			 error != nil && error.code == MADPrivateStorageErrorInvalidPath,
			 "nil directory URL is refused with InvalidPath");
	error = nil;
	MAD_PASS(![MADPrivateStorage validateManagedFileAtURL:nilURL error:&error] &&
			 error != nil && error.code == MADPrivateStorageErrorInvalidPath,
			 "nil file URL is refused with InvalidPath");
	MAD_PASS(![MADPrivateStorage managedDirectoryIsPrivateAtURL:nilURL], "nil directory diagnostics are false");
	MAD_PASS(![MADPrivateStorage managedFileIsPrivateAtURL:nilURL], "nil file diagnostics are false");
	error = nil;
	MAD_PASS(![MADPrivateStorage prepareManagedFileAtURL:nilURL createIfMissing:YES error:&error] &&
			 error != nil && error.code == MADPrivateStorageErrorInvalidPath,
			 "nil prepare file URL is refused with InvalidPath");

	[fileManager removeItemAtURL:root error:NULL];
	[fileManager removeItemAtURL:plainDirectory error:NULL];
	[fileManager removeItemAtURL:targetDirectory error:NULL];
}

static void testPrivateStoragePartialDirectoryRepairAndRetry(void) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSError *error = nil;
	NSURL *root = MADPITestPrivateRoot(@"partial");
	NSURL *namespace = [root URLByAppendingPathComponent:@"123456789" isDirectory:YES];
	MAD_PASS([fileManager createDirectoryAtURL:namespace withIntermediateDirectories:YES attributes:nil error:&error],
			 "partial repair namespace created");
	NSURL *nested = [namespace URLByAppendingPathComponent:@"mac-designer" isDirectory:YES];
	MAD_PASS([fileManager createDirectoryAtURL:nested withIntermediateDirectories:YES attributes:nil error:&error],
			 "nested managed directory created");
	NSURL *unrelated = [nested URLByAppendingPathComponent:@"notes.txt"];
	NSData *notesData = [@"keep-notes" dataUsingEncoding:NSUTF8StringEncoding];
	MAD_PASS([notesData writeToURL:unrelated options:NSDataWritingAtomic error:&error], "nested unrelated file written");
	NSURL *source = [root URLByAppendingPathComponent:@"hard-source.maddb"];
	NSData *sourceData = [@"hard-source-later" dataUsingEncoding:NSUTF8StringEncoding];
	MAD_PASS([sourceData writeToURL:source options:NSDataWritingAtomic error:&error], "partial repair hard source written");
	NSURL *brokenArtifact = [nested URLByAppendingPathComponent:@"generation.json"];
	BOOL haveHardLink = MADPITestPrivateCreateHardLink(source.path, brokenArtifact.path);
	MAD_PASS(haveHardLink, "partial repair fixture hard link created");
	if (haveHardLink) {
		MADPITestPrivateChmod(root.path, 0755);
		MADPITestPrivateChmod(namespace.path, 0755);
		MADPITestPrivateChmod(nested.path, 0755);
		MADPITestPrivateChmod(unrelated.path, 0644);
		MADPITestPrivateChmod(brokenArtifact.path, 0644);
		MADPITestPrivateChmod(source.path, 0644);
#if defined(_WIN32)
		MAD_PASS(MADPITestPrivateAddEveryoneAccess(namespace.path, YES), "partial repair namespace made permissive");
		MAD_PASS(MADPITestPrivateAddEveryoneAccess(nested.path, YES), "nested directory made permissive");
		MAD_PASS(MADPITestPrivateAddEveryoneAccess(unrelated.path, NO), "nested unrelated file made permissive");
		MAD_PASS(MADPITestPrivateAddEveryoneAccess(brokenArtifact.path, NO), "nested artifact made permissive");
#endif
		error = nil;
		MAD_PASS(![MADPrivateStorage prepareManagedDirectoryAtURL:namespace createIfMissing:NO error:&error],
				 "partial repair fails on unrepairable nested child");
		MAD_PASS(error != nil && error.code == MADPrivateStorageErrorUnexpectedHardLink,
				 "partial repair reports the first hard-link error: %s", [[error description] UTF8String]);
#if !defined(_WIN32)
		MAD_PASS(MADPITestPrivateMode(namespace.path) == (unsigned short)0755,
				 "failed child repair leaves the parent non-private");
		MAD_PASS(MADPITestPrivateMode(nested.path) == (unsigned short)0755,
				 "failed nested repair leaves the nested parent non-private");
		MAD_PASS(MADPITestPrivateMode(unrelated.path) == (unsigned short)0644,
				 "nested unrelated file mode preserved after failure");
#endif
		MAD_PASS_EQUAL([NSData dataWithContentsOfURL:unrelated], notesData, "nested unrelated contents preserved");
		// A retry must still fail rather than treating the next pass as success.
		error = nil;
		MAD_PASS(![MADPrivateStorage prepareManagedDirectoryAtURL:namespace createIfMissing:NO error:&error] &&
				 error != nil && error.code == MADPrivateStorageErrorUnexpectedHardLink,
				 "repeat repair still refuses the incomplete child");
#if !defined(_WIN32)
		MAD_PASS(MADPITestPrivateMode(namespace.path) == (unsigned short)0755,
				 "repeat failure still leaves the parent non-private");
#endif
		MAD_PASS([fileManager removeItemAtURL:brokenArtifact error:NULL], "broken hard link removed");
		// Leave a regular permissive artifact to prove the retry scans and
		// repairs the previously skipped nested child before the parent.
		NSData *artifactData = [@"artifact" dataUsingEncoding:NSUTF8StringEncoding];
		MAD_PASS([artifactData writeToURL:brokenArtifact options:NSDataWritingAtomic error:&error],
				 "regular nested artifact written for retry");
		MADPITestPrivateChmod(brokenArtifact.path, 0644);
#if defined(_WIN32)
		MAD_PASS(MADPITestPrivateAddEveryoneAccess(brokenArtifact.path, NO), "regular nested artifact made permissive");
#endif
		error = nil;
		MAD_PASS([MADPrivateStorage prepareManagedDirectoryAtURL:namespace createIfMissing:NO error:&error],
				 "retry succeeds after the broken child is fixed: %s", [[error description] UTF8String]);
		MAD_PASS([MADPrivateStorage managedDirectoryIsPrivateAtURL:namespace], "repaired namespace is private");
		MAD_PASS([MADPrivateStorage managedDirectoryIsPrivateAtURL:nested], "nested directory is private");
		MAD_PASS([MADPrivateStorage managedFileIsPrivateAtURL:brokenArtifact], "nested artifact is private");
#if !defined(_WIN32)
		MAD_PASS(MADPITestPrivateMode(namespace.path) == (unsigned short)0700, "repaired namespace mode is 0700");
		MAD_PASS(MADPITestPrivateMode(nested.path) == (unsigned short)0700, "repaired nested directory mode is 0700");
		MAD_PASS(MADPITestPrivateMode(brokenArtifact.path) == (unsigned short)0600, "repaired artifact mode is 0600");
		MAD_PASS(MADPITestPrivateMode(unrelated.path) == (unsigned short)0644, "nested unrelated file mode still preserved");
		MAD_PASS(MADPITestPrivateMode(source.path) == (unsigned short)0644, "outside source mode still preserved");
#endif
		MAD_PASS_EQUAL([NSData dataWithContentsOfURL:unrelated], notesData, "nested unrelated contents still preserved");
		MAD_PASS_EQUAL([NSData dataWithContentsOfURL:brokenArtifact], artifactData, "retried artifact contents preserved");
	}
	[fileManager removeItemAtURL:root error:NULL];
}

#if !defined(__APPLE__)
static void testPrivateStorageStripsForeignACLAndPreservesUnrelatedACL(void) {
	return;
}
#endif

#if !defined(_WIN32)
static void testPrivateStorageWindowsACLAndInheritance(void) {
	return;
}
#endif


static const MADTestEntry gMadTests[] = {
	MAD_TEST(testParameterIdentityCanonicalizationAndDistinctions),
	MAD_TEST(testDeclarationDigestDependsOnOrderAndTypes),
	MAD_TEST(testDurablePinProtectsPruneAndDeadMarkerIsReclaimed),
	MAD_TEST(testOwnPendingMapIsIgnoredOnlyByExactNameWhileForeignGenerationsStillCount),
	MAD_TEST(testWindowsOpenHandleLeavesRowForNextPrune),
	MAD_TEST(testPrivateStorageDirectoryCreationRepairAndPreservation),
	MAD_TEST(testPrivateStorageFileWriteCopyAndModes),
	MAD_TEST(testPrivateStorageConcurrentWritesAndCopiesKeepOpenDescriptors),
	MAD_TEST(testPrivateStorageErrorOutParameterContract),
	MAD_TEST(testPrivateStorageRefusesLinksUnexpectedTypesAndProtectedContainers),
	MAD_TEST(testPrivateStorageUnrepairableDirectoryFailsClosed),
	MAD_TEST(testPrivateStorageIsIntegratedWithParameterKeyAndPins),
	MAD_TEST(testPrivateStorageStripsForeignACLAndPreservesUnrelatedACL),
	MAD_TEST(testPrivateStorageWindowsACLAndInheritance),
	MAD_TEST(testPrivateStoragePreservesActiveSQLiteLocks),
	MAD_TEST(testPrivateStorageMultiProcessLockPreservation),
	MAD_TEST(testPrivateStorageOutstandingStatementLockPreservation),
	MAD_TEST(testPrivateStorageBoundaryProvenanceAndLinks),
	MAD_TEST(testPrivateStoragePartialDirectoryRepairAndRetry)
};

int main(int argc, char **argv) {
#if defined(_WIN32)
	if (argc == 6 && strcmp(argv[1], "--mad-lock-probe") == 0) {
		return MADPITestWindowsLockProbeChild(argv[2], argv[3], argv[4], strcmp(argv[5], "exclusive") == 0);
	}
#else
	(void)argc;
	(void)argv;
#endif
	@autoreleasepool {
		return MADTestMain("MADPublicationIntegrityTests", gMadTests,
						   sizeof(gMadTests) / sizeof(gMadTests[0]));
	}
}
