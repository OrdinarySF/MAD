//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADFileUtilitiesTests.m
//  Linux/Tests
//
//  Ported from MADFileManagerTests/MADFileUtilitiesTests.m: the pure
//  filesystem helpers on MADFileUtilities, surfaced through the same
//  test-only category the Xcode suite uses.
//

#import "MADTestSupport.h"
#import <MADFileManager/MADFileUtilities.h>
#import <MADFoundation/MADURLFactory.h>
#if defined(_WIN32)
#include <windows.h>
#include <stdlib.h>
#include <wchar.h>
#include <string.h>
#else
#include <unistd.h>
#endif

@interface MADFileUtilities (TestAccess)
+ (BOOL)createDirectoryForUrlIfItDoesNotExist:(NSURL *)url;
+ (NSArray <NSURL *> *)contentsOfDirectory:(NSURL *)directory withPathExtension:(NSString *)extension;
+ (BOOL)removeContentsOfDirectory:(NSURL *)directory;
+ (void)removeCachedFileForDocumentUrl:(NSURL *)documentUrl;
@end

static NSURL *uniqueTempDirectoryURL(void) {
	NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
	return [NSURL fileURLWithPath:path];
}

static void testQueueIsSingleton(void) {
	MAD_PASS([MADFileUtilities queue] != nil, "the queue exists");
	MAD_PASS([MADFileUtilities queue] == [MADFileUtilities queue], "the queue is a singleton");
}

static void testCreateDirectoryForUrlIfItDoesNotExist(void) {
	NSURL *directory = uniqueTempDirectoryURL();
	MAD_PASS([MADFileUtilities createDirectoryForUrlIfItDoesNotExist:directory], "the directory is created");

	BOOL isDirectory = NO;
	MAD_PASS([[NSFileManager defaultManager] fileExistsAtPath:directory.path isDirectory:&isDirectory],
			 "the directory exists");
	MAD_PASS(isDirectory, "the path is a directory");

	MAD_PASS([MADFileUtilities createDirectoryForUrlIfItDoesNotExist:directory],
			 "creating an existing directory still reports success");

	[[NSFileManager defaultManager] removeItemAtURL:directory error:nil];
}

static void testContentsOfDirectoryFiltersByExtension(void) {
	NSURL *directory = uniqueTempDirectoryURL();
	MAD_PASS([MADFileUtilities createDirectoryForUrlIfItDoesNotExist:directory], "the directory is created");
	[@"a" writeToURL:[directory URLByAppendingPathComponent:@"a.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
	[@"b" writeToURL:[directory URLByAppendingPathComponent:@"b.mad"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
	[@"c" writeToURL:[directory URLByAppendingPathComponent:@"c.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
	[@"d" writeToURL:[directory URLByAppendingPathComponent:@"d"] atomically:YES encoding:NSUTF8StringEncoding error:nil];

	NSArray *txt = [MADFileUtilities contentsOfDirectory:directory withPathExtension:@"txt"];
	MAD_PASS(txt.count == 2, "two txt files");
	NSArray *mad = [MADFileUtilities contentsOfDirectory:directory withPathExtension:@"mad"];
	MAD_PASS(mad.count == 1, "one mad file");
	NSArray *none = [MADFileUtilities contentsOfDirectory:directory withPathExtension:@"zzz"];
	MAD_PASS(none.count == 0, "no zzz files");

	[[NSFileManager defaultManager] removeItemAtURL:directory error:nil];
}

static void testRemoveContentsOfDirectoryAlsoRemovesDirectory(void) {
	// The method name promises to remove only the contents, but it also
	// deletes the directory itself (as the Xcode suite documents).
	NSURL *directory = uniqueTempDirectoryURL();
	MAD_PASS([MADFileUtilities createDirectoryForUrlIfItDoesNotExist:directory], "the directory is created");
	[@"a" writeToURL:[directory URLByAppendingPathComponent:@"a.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];

	MAD_PASS([MADFileUtilities removeContentsOfDirectory:directory], "the removal reports success");
	MAD_PASS(![[NSFileManager defaultManager] fileExistsAtPath:directory.path], "the directory itself is gone");
}

static void testRemoveMissingFileReportsAnError(void) {
	// A missing file never reaches the coordinator's accessor; the helper must
	// answer the error rather than leave the completion uncalled.
	NSURL *url = [uniqueTempDirectoryURL() URLByAppendingPathComponent:@"missing.mad"];
	__block BOOL called = NO;
	__block NSError *error = nil;

	[MADFileUtilities removeFileAtURL:url completion:^(NSError *e) {
		called = YES;
		error = [e retain];
	}];

	MAD_PASS(called, "the completion is called");
	MAD_PASS(error != nil, "an error is reported");
	MAD_PASS([error.domain isEqualToString:NSCocoaErrorDomain], "the domain is Cocoa");
	MAD_PASS(error.code == NSFileNoSuchFileError, "the code is no-such-file");
	[error release];
}

static void testRemoveNilFileReportsAnError(void) {
	__block BOOL called = NO;
	__block NSError *error = nil;

	[MADFileUtilities removeFileAtURL:nil completion:^(NSError *e) {
		called = YES;
		error = [e retain];
	}];

	MAD_PASS(called, "the completion is called");
	MAD_PASS(error != nil, "an error is reported");
	[error release];
}


static BOOL MADFileUtilitiesTestCreateSymlink(NSString *target, NSString *link) {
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
	DWORD flags = 0x1 | 0x2;
	BOOL ok = CreateSymbolicLinkW(linkWide, targetWide, flags) != 0;
	free(targetWide);
	free(linkWide);
	return ok;
#else
	return symlink(target.fileSystemRepresentation, link.fileSystemRepresentation) == 0;
#endif
}

static void testRemoveCachedFileRefusesFailedNamespace(void) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSString *suffix = NSUUID.UUID.UUIDString;
	NSURL *documentURL = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat:@"FileUtilities-ns-%@.mad", suffix]]];
	NSURL *target = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat:@"FileUtilities-target-%@", suffix]] isDirectory:YES];
	NSError *error = nil;
	MAD_PASS([fileManager createDirectoryAtURL:target withIntermediateDirectories:YES attributes:nil error:&error],
			 "removal fixture target created: %s", [[error description] UTF8String]);
	NSURL *sentinel = [target URLByAppendingPathComponent:@"keep.txt"];
	NSData *sentinelData = [@"keep-target" dataUsingEncoding:NSUTF8StringEncoding];
	MAD_PASS([sentinelData writeToURL:sentinel options:NSDataWritingAtomic error:&error], "removal sentinel written");
	NSURL *namespaceURL = [MADURLFactory newURLForLocalCachedDirectoryForFileUrl:documentURL];
	if (namespaceURL == nil) {
		[fileManager removeItemAtURL:target error:NULL];
		return;
	}
	[fileManager removeItemAtURL:namespaceURL error:NULL];
	if (MADFileUtilitiesTestCreateSymlink(target.path, namespaceURL.path)) {
		[MADFileUtilities removeCachedFileForDocumentUrl:documentURL];
		MAD_PASS([fileManager fileExistsAtPath:sentinel.path], "failed namespace removal did not delete the symlink target");
		MAD_PASS_EQUAL([NSData dataWithContentsOfURL:sentinel], sentinelData, "failed namespace removal preserved target contents");
		[fileManager removeItemAtPath:namespaceURL.path error:NULL];
	}
	[fileManager removeItemAtURL:target error:NULL];
}

MAD_TEST_MAIN("MADFileUtilitiesTests",
	MAD_TEST(testQueueIsSingleton),
	MAD_TEST(testCreateDirectoryForUrlIfItDoesNotExist),
	MAD_TEST(testContentsOfDirectoryFiltersByExtension),
	MAD_TEST(testRemoveContentsOfDirectoryAlsoRemovesDirectory),
	MAD_TEST(testRemoveMissingFileReportsAnError),
	MAD_TEST(testRemoveNilFileReportsAnError),
	MAD_TEST(testRemoveCachedFileRefusesFailedNamespace));
