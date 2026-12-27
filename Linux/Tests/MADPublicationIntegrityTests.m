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
#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>
#if defined(_WIN32)
#include <windows.h>
#include <aclapi.h>
#include <io.h>
#include <sddl.h>
#include <stdlib.h>
#include <wchar.h>
#else
#include <unistd.h>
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
	MADPITestPrivateChmod(keyURL.path, 0644);
	MAD_PASS(![MADPrivateStorage managedFileIsPrivateAtURL: keyURL],
			 "permissive parameter key is not private before tightening");
#else
	MAD_PASS(MADPITestPrivateAddEveryoneAccess(keyURL.path, NO), "permissive parameter key ACL fixture");
	MAD_PASS(![MADPrivateStorage managedFileIsPrivateAtURL: keyURL], "permissive parameter key is not private");
#endif
	MADPublicationParameterIdentity *again = nil;
	if (identity != nil) {
		error = nil;
		again = MADPublicationParameterIdentityForDeclarations(statement.parameters, normalized, directory, NO, YES, &error);
		MAD_PASS(again != nil, "existing parameter key identity reads: %s", [[error description] UTF8String]);
		MAD_PASS([MADPrivateStorage managedFileIsPrivateAtURL: keyURL], "existing parameter key was tightened");
#if !defined(_WIN32)
		MAD_PASS(MADPITestPrivateMode(keyURL.path) == (unsigned short)0600, "existing key mode is 0600");
#endif
		if (again != nil) {
			MAD_PASS_EQUAL(identity.valueFingerprint[@"digest"], again.valueFingerprint[@"digest"],
						   "tightening does not change the parameter identity");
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
#if !defined(_WIN32)
		MAD_PASS(MADPITestPrivateMode(target.path) == (unsigned short)0755, "symlink target mode unchanged");
#endif
		[fileManager removeItemAtPath: link.path error: NULL];
	}
	[fileManager removeItemAtURL: target error: NULL];
	[fileManager removeItemAtURL: directory error: NULL];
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


MAD_TEST_MAIN("MADPublicationIntegrityTests",
			  MAD_TEST(testParameterIdentityCanonicalizationAndDistinctions),
			  MAD_TEST(testDeclarationDigestDependsOnOrderAndTypes),
			  MAD_TEST(testDurablePinProtectsPruneAndDeadMarkerIsReclaimed),
			  MAD_TEST(testOwnPendingMapIsIgnoredOnlyByExactNameWhileForeignGenerationsStillCount),
			  MAD_TEST(testWindowsOpenHandleLeavesRowForNextPrune),
			  MAD_TEST(testPrivateStorageDirectoryCreationRepairAndPreservation),
			  MAD_TEST(testPrivateStorageFileWriteCopyAndModes),
			  MAD_TEST(testPrivateStorageErrorOutParameterContract),
			  MAD_TEST(testPrivateStorageRefusesLinksUnexpectedTypesAndProtectedContainers),
			  MAD_TEST(testPrivateStorageUnrepairableDirectoryFailsClosed),
			  MAD_TEST(testPrivateStorageIsIntegratedWithParameterKeyAndPins),
			  MAD_TEST(testPrivateStorageStripsForeignACLAndPreservesUnrelatedACL),
			  MAD_TEST(testPrivateStorageWindowsACLAndInheritance));
