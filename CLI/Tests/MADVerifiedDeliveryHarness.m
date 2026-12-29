//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADVerifiedDeliveryHarness.m
//  Test-only compiled entry for R1.0D3B verified-result delivery tests.
//
//  This executable is never part of the shipping `mad` binary.  It provisions
//  synthetic receipt-v3 publication files into an isolated fixture cache using
//  the production owner-private storage helper, opens the production
//  MADVerifiedResult handle from independently supplied evidence in a JSON
//  fixture specification, wraps it in the shared MADCLIVerifiedDelivery
//  handoff, and invokes the real CLI parser/handlers/serve session through
//  MADCLIMainWithVerifiedDeliveryProvider.  It also writes a test-only JSON
//  report of handle counters, adapter/snapshot cleanup and open errors.
//

#import <Foundation/Foundation.h>

#import "MADCLIVerifiedDelivery.h"
#import "MADCLIDocument.h"
#import "MADCLIKit.h"
#import "MADCLIParser.h"
#import "MADCLIAuthoringSupport.h"

#import <MAD/MADDocumentDataProtocol.h>
#import <MADFoundation/MADPrivateStorage.h>
#import <MAD/MADPublicationReceipt.h>
#import <MAD/MADQLError.h>
#import <MAD/MADReceiptV3.h>
#import <MAD/MADVerifiedResult.h>
#import <MADSqlite3/MADDataTableFast.h>
#import <MADSqlite3/MADVerifiedRowAccess.h>

#include <stdatomic.h>
#include <stdio.h>
#if defined(_WIN32)
#include <fcntl.h>
#include <io.h>
#endif

static NSString * const MADHarnessErrorDomain = @"MADVerifiedDeliveryHarness";
static NSString * const MADHarnessStageKey = @"MADHarnessStage";

static NSString *MADHarnessString(id value) {
	return [value isKindOfClass: [NSString class]] ? (NSString *)value : nil;
}

static NSString *MADHarnessStateToken(MADVerifiedResultStructureState state) {
	switch (state) {
		case MADVerifiedResultStructureStateUnobserved: return @"unobserved";
		case MADVerifiedResultStructureStateValid: return @"valid";
		case MADVerifiedResultStructureStateInvalid: return @"invalid";
		case MADVerifiedResultStructureStateUnavailable: return @"unavailable";
	}
	return @"unobserved";
}

static NSString *MADHarnessContentToken(MADVerifiedResultContentState state) {
	switch (state) {
		case MADVerifiedResultContentStateUnchecked: return @"unchecked";
		case MADVerifiedResultContentStateVerified: return @"verified";
		case MADVerifiedResultContentStateInvalid: return @"invalid";
	}
	return @"unchecked";
}

static NSDictionary *MADHarnessErrorTokens(NSError *error) {
	if (error == nil) return @{};
	NSString *category = nil;
	NSString *reason = nil;
	NSError *current = error;
	for (NSUInteger depth = 0; depth < 6 && [current isKindOfClass: [NSError class]]; depth++) {
		NSDictionary *info = current.userInfo;
		if (category == nil) {
			for (NSString *key in @[ MADVerifiedResultFailureCategoryErrorKey, MADReceiptV3FailureCategoryErrorKey ]) {
				id value = info[key];
				if ([value isKindOfClass: [NSString class]]) { category = value; break; }
			}
		}
		if (reason == nil) {
			for (NSString *key in @[ MADVerifiedResultReasonErrorKey, MADReceiptV3ReasonErrorKey ]) {
				id value = info[key];
				if ([value isKindOfClass: [NSString class]]) { reason = value; break; }
			}
		}
		id underlying = info[NSUnderlyingErrorKey];
		if (![underlying isKindOfClass: [NSError class]]) break;
		current = (NSError *)underlying;
	}
	id diagnostic = error.userInfo[MADQLDiagnosticCodeErrorKey];
	NSMutableDictionary *tokens = [NSMutableDictionary dictionary];
	tokens[@"domain"] = error.domain ?: @"";
	tokens[@"code"] = @(error.code);
	if (category != nil) tokens[@"category"] = category;
	if (reason != nil) tokens[@"reason"] = reason;
	if ([diagnostic isKindOfClass: [NSString class]]) tokens[@"diagnostic"] = diagnostic;
	tokens[@"cancelled"] = @(MADCLIVerifiedErrorIsCancellation(error));
	return [tokens copy];
}

static void MADHarnessWriteJSON(NSString *path, id object) {
	if (path.length == 0 || object == nil) return;
	NSData *data = [NSJSONSerialization dataWithJSONObject: object options: 0 error: NULL];
	if (data == nil) return;
	[data writeToFile: path options: NSDataWritingAtomic error: NULL];
}

@interface MADHarnessInterlockRule : NSObject
@property (nonatomic, copy) NSString *stage;
@property (nonatomic, assign) NSInteger after;
@property (nonatomic, copy) NSString *action;
@property (nonatomic, assign) BOOL fired;
@end
@implementation MADHarnessInterlockRule
@end

@interface MADHarnessProvider : NSObject <MADCLIVerifiedDeliveryProviding>
@property (nonatomic, copy) NSDictionary *spec;
@property (nonatomic, copy) NSString *reportPath;
@property (nonatomic, copy) NSString *mode;
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *openAttempts;
@property (nonatomic, strong) NSMutableArray<MADVerifiedResult *> *reportedHandles;
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *deliveryInfo;
@property (nonatomic, strong) NSMutableArray<NSMutableDictionary *> *interlockEvents;
@property (nonatomic, strong) NSMutableArray<MADHarnessInterlockRule *> *rules;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *stageCounts;
@property (nonatomic, strong, nullable) MADVerifiedResult *lastHandle;
@property (nonatomic, assign) BOOL deliveryOpenedEarlyReport;
@property (nonatomic, strong) id projectionReport;
@property (nonatomic, assign) int exitStatus;
@end

@implementation MADHarnessProvider {
	_Atomic BOOL _cancelRequested;
}

- (instancetype)init {
	if (self = [super init]) {
		_openAttempts = [NSMutableArray array];
		_reportedHandles = [NSMutableArray array];
		_deliveryInfo = [NSMutableArray array];
		_interlockEvents = [NSMutableArray array];
		_rules = [NSMutableArray array];
		_stageCounts = [NSMutableDictionary dictionary];
		atomic_init(&_cancelRequested, NO);
	}
	return self;
}

- (void)installInterlocksFromSpec {
	NSArray *rawRules = self.spec[@"interlocks"];
	if (![rawRules isKindOfClass: [NSArray class]]) return;
	for (id raw in rawRules) {
		if (![raw isKindOfClass: [NSDictionary class]]) continue;
		MADHarnessInterlockRule *rule = [[MADHarnessInterlockRule alloc] init];
		rule.stage = MADHarnessString(raw[@"stage"]) ?: @"";
		rule.after = [raw[@"after"] isKindOfClass: [NSNumber class]] ? [raw[@"after"] integerValue] : 1;
		rule.action = MADHarnessString(raw[@"action"]) ?: @"";
		if (rule.stage.length == 0 || rule.action.length == 0) continue;
		[self.rules addObject: rule];
	}
	if (self.rules.count == 0) return;
	__weak MADHarnessProvider *weakSelf = self;
	void (^block)(NSString *) = ^(NSString *stage) {
		MADHarnessProvider *strongSelf = weakSelf;
		if (strongSelf == nil || ![stage isKindOfClass: [NSString class]]) return;
		[strongSelf handleInterlockStage: stage];
	};
	MADVerifiedResultSetTestInterlock(block);
	MADVerifiedRowAccessSetTestInterlock(block);
}

- (void)clearInterlocks {
	if (self.rules.count == 0) return;
	MADVerifiedResultSetTestInterlock(nil);
	MADVerifiedRowAccessSetTestInterlock(nil);
}

- (void)handleInterlockStage:(NSString *)stage {
	NSNumber *prior = self.stageCounts[stage] ?: @0;
	NSNumber *count = @(prior.integerValue + 1);
	self.stageCounts[stage] = count;
	for (MADHarnessInterlockRule *rule in self.rules) {
		if (rule.fired || ![rule.stage isEqualToString: stage] || count.integerValue != rule.after) continue;
		rule.fired = YES;
		[self.interlockEvents addObject: @{
			@"stage": stage,
			@"action": rule.action,
			@"count": count,
		}];
		[self performInterlockAction: rule.action];
	}
}

- (void)performInterlockAction:(NSString *)action {
	if ([action isEqualToString: @"cancel"]) {
		atomic_store(&_cancelRequested, YES);
		return;
	}
	MADVerifiedResult *handle = self.lastHandle;
	if (handle == nil) return;
	if ([action isEqualToString: @"invalidate"]) {
		[handle invalidateWithReason: @"harness_interlock_invalidation"];
		return;
	}
	if ([action isEqualToString: @"damage-snapshot"]) {
		NSURL *directory = handle.snapshotDirectoryURL;
		NSString *generation = handle.generation;
		if (directory == nil || generation.length == 0) return;
		NSString *path = [directory.path stringByAppendingPathComponent:
			[NSString stringWithFormat: @"%@.maddb", generation]];
		FILE *file = fopen(path.fileSystemRepresentation, "r+b");
		if (file == NULL) return;
		if (fseek(file, 0, SEEK_END) == 0) {
			long length = ftell(file);
			long offset = length > 256 ? 256 : (length > 16 ? length - 16 : 0);
			if (offset >= 0 && fseek(file, offset, SEEK_SET) == 0) {
				int byte = fgetc(file);
				if (byte != EOF && fseek(file, offset, SEEK_SET) == 0) {
					fputc(byte ^ 0xFF, file);
					fflush(file);
				}
			}
		}
		fclose(file);
	}
}

- (MADVerifiedResultEvidence *)evidenceFromSpecWithError:(NSError **)error {
	NSDictionary *evidenceSpec = self.spec[@"evidence"];
	if (![evidenceSpec isKindOfClass: [NSDictionary class]]) evidenceSpec = @{};
	NSArray *rawSources = evidenceSpec[@"sources"];
	NSArray<MADReceiptV3Source *> *sources = nil;
	if ([rawSources isKindOfClass: [NSArray class]]) {
		NSMutableArray *built = [NSMutableArray array];
		for (id raw in rawSources) {
			if (![raw isKindOfClass: [NSDictionary class]]) {
				if (error) *error = [NSError errorWithDomain: MADHarnessErrorDomain code: 1 userInfo: @{
					NSLocalizedDescriptionKey: @"Malformed source evidence." }];
				return nil;
			}
			MADReceiptV3Source *source = [[MADReceiptV3Source alloc]
				initWithDriver: MADHarnessString(raw[@"driver"]) ?: @""
				identityScheme: MADHarnessString(raw[@"identityScheme"]) ?: @""
			 identityAlgorithm: MADHarnessString(raw[@"identityAlgorithm"]) ?: @""
				  identityKeyId: MADHarnessString(raw[@"identityKeyId"]) ?: @""
				 identityDigest: MADHarnessString(raw[@"identityDigest"]) ?: @""];
			[built addObject: source];
		}
		sources = [built copy];
	}
	NSNumber *parameterDeclared = nil;
	id declaredRaw = evidenceSpec[@"parameterDeclared"];
	if ([declaredRaw isKindOfClass: [NSNumber class]]) parameterDeclared = declaredRaw;
	MADReceiptV3Fingerprint *fingerprint = nil;
	id rawFingerprint = evidenceSpec[@"parameterValueFingerprint"];
	if ([rawFingerprint isKindOfClass: [NSDictionary class]]) {
		fingerprint = [[MADReceiptV3Fingerprint alloc]
			initWithScheme: MADHarnessString(rawFingerprint[@"scheme"]) ?: @""
				 algorithm: MADHarnessString(rawFingerprint[@"algorithm"]) ?: @""
					 keyId: MADHarnessString(rawFingerprint[@"keyId"]) ?: @""
					digest: MADHarnessString(rawFingerprint[@"digest"]) ?: @""];
	}
	NSArray<NSString *> *nodeIdentifiers = @[];
	id rawNodes = evidenceSpec[@"requiredNodeIdentifiers"];
	if ([rawNodes isKindOfClass: [NSArray class]]) {
		NSMutableArray *nodes = [NSMutableArray array];
		for (id node in rawNodes) {
			if ([node isKindOfClass: [NSString class]]) [nodes addObject: node];
		}
		nodeIdentifiers = [nodes copy];
	}
	return [[MADVerifiedResultEvidence alloc]
		initWithExecutionDefinitionDigest: MADHarnessString(evidenceSpec[@"executionDefinitionDigest"])
				   executionContextKeyId: MADHarnessString(evidenceSpec[@"executionContextKeyId"])
				executionContextBinding: MADHarnessString(evidenceSpec[@"executionContextBinding"])
						  expectedSources: sources
				 requiredNodeIdentifiers: nodeIdentifiers
					   parameterDeclared: parameterDeclared
			  parameterDeclarationDigest: MADHarnessString(evidenceSpec[@"parameterDeclarationDigest"])
			  parameterValueFingerprint: fingerprint
			  currentDocumentRevision: MADHarnessString(evidenceSpec[@"currentDocumentRevision"])];
}

- (MADVerifiedResultOptions *)optionsFromSpec {
	MADVerifiedResultOptions *options = [[MADVerifiedResultOptions alloc] init];
	NSDictionary *optionsSpec = self.spec[@"options"];
	if (![optionsSpec isKindOfClass: [NSDictionary class]]) optionsSpec = @{};
	NSString *adapter = MADHarnessString(optionsSpec[@"adapter"]);
	if ([adapter isEqualToString: @"descriptor"]) options.adapter = MADVerifiedResultAdapterDescriptorPath;
	else if ([adapter isEqualToString: @"snapshot"]) options.adapter = MADVerifiedResultAdapterPrivateSnapshot;
	else options.adapter = MADVerifiedResultAdapterAutomatic;
	options.expectedPublicationId = MADHarnessString(optionsSpec[@"publicationId"]);
	NSDictionary *generations = optionsSpec[@"expectedGenerations"];
	if ([generations isKindOfClass: [NSDictionary class]]) options.expectedGenerationsByQueryIdentifier = generations;
	NSArray *selected = optionsSpec[@"selectedQueryIdentifiers"];
	if ([selected isKindOfClass: [NSArray class]] && selected.count > 0) {
		options.selectedQueryIdentifiers = selected;
	} else {
		options.selectedQueryIdentifiers = @[ @"0" ];
	}
	NSString *depth = MADHarnessString(optionsSpec[@"verificationDepth"]);
	options.verificationDepth = [depth isEqualToString: @"content-verified"]
		? MADVerifiedResultVerificationDepthContentVerified
		: MADVerifiedResultVerificationDepthMetadataOnly;
	if ([optionsSpec[@"lockTimeout"] isKindOfClass: [NSNumber class]]) {
		options.lockTimeout = [optionsSpec[@"lockTimeout"] doubleValue];
	}
	if ([optionsSpec[@"closeTimeout"] isKindOfClass: [NSNumber class]]) {
		options.closeTimeout = [optionsSpec[@"closeTimeout"] doubleValue];
	}
	return options;
}

- (nullable MADVerifiedResult *)openHandleForDocumentURL:(NSURL *)documentURL error:(NSError **)error {
	NSString *expectedPath = MADHarnessString(self.spec[@"document"]);
	NSString *requestedPath = documentURL.path.stringByStandardizingPath;
	if (expectedPath.length == 0 ||
		![requestedPath isEqualToString: expectedPath.stringByStandardizingPath]) {
		return nil;
	}
	NSString *expectedSHA = MADHarnessString(self.spec[@"documentSha256"]);
	NSString *actualSHA = MADPublicationDocumentFingerprint(documentURL, NULL);
	if (expectedSHA.length > 0 &&
		(actualSHA == nil || [actualSHA caseInsensitiveCompare: expectedSHA] != NSOrderedSame)) {
		if (error != NULL) {
			*error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
				@"The document changed after its verified result was provisioned.", @"read", nil, nil);
		}
		[self.openAttempts addObject: @{ @"error": MADHarnessErrorTokens(*error) }];
		return nil;
	}
	NSError *buildError = nil;
	MADVerifiedResultEvidence *evidence = nil;
	MADVerifiedResultOptions *options = nil;
	@try {
		evidence = [self evidenceFromSpecWithError: &buildError];
		options = [self optionsFromSpec];
	} @catch (NSException *exception) {
		buildError = [NSError errorWithDomain: MADHarnessErrorDomain code: 2 userInfo: @{
			NSLocalizedDescriptionKey: @"The verification evidence is malformed." }];
	}
	if (evidence == nil) {
		if (error != NULL) {
			*error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
				@"Required verification evidence is unavailable.", @"read", nil, nil);
		}
		[self.openAttempts addObject: @{ @"error": MADHarnessErrorTokens(*error) }];
		return nil;
	}
	NSURL *cacheDirectory = [documentURL URLByDeletingLastPathComponent];
	(void)cacheDirectory;
	NSURL *documentCache = nil;
	MADCLIDocument *document = [MADCLIDocument documentWithURL: documentURL error: &buildError];
	if (document != nil) {
		documentCache = document.document.urlDataTableCache.URLByDeletingLastPathComponent;
	}
	if (documentCache == nil) {
		if (error != NULL) {
			*error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
				@"The document's result cache location could not be located.", @"read", nil, nil);
		}
		[self.openAttempts addObject: @{ @"error": MADHarnessErrorTokens(*error) }];
		return nil;
	}
	__weak MADHarnessProvider *weakSelf = self;
	NSError *openError = nil;
	MADVerifiedResult *handle = nil;
	@try {
		handle = [MADVerifiedResult openVerifiedResultInCacheDirectory: documentCache
															  evidence: evidence
															   options: options
														  cancellation: ^BOOL{
			MADHarnessProvider *strongSelf = weakSelf;
			return strongSelf != nil && atomic_load(&strongSelf->_cancelRequested);
		} error: &openError];
	} @catch (NSException *exception) {
		(void)exception;
		openError = [NSError errorWithDomain: MADHarnessErrorDomain code: 3 userInfo: @{
			NSLocalizedDescriptionKey: @"The verified publication could not be opened." }];
	}
	if (handle == nil) {
		if (error != NULL) *error = openError;
		NSMutableDictionary *attempt = [NSMutableDictionary dictionary];
		attempt[@"error"] = MADHarnessErrorTokens(openError);
		[self.openAttempts addObject: [attempt copy]];
		[self writeReport];
		return nil;
	}
	[self.openAttempts addObject: @{ @"opened": @YES }];
	self.lastHandle = handle;
	return handle;
}

- (nullable MADCLIVerifiedDelivery *)verifiedDeliveryForDocumentAtURL:(NSURL *)documentURL
																error:(NSError **)error {
	@try {
		MADVerifiedResult *handle = [self openHandleForDocumentURL: documentURL error: error];
		if (handle == nil) return nil;
		NSDictionary *binding = self.spec[@"binding"];
		if (![binding isKindOfClass: [NSDictionary class]]) binding = @{};
		NSDictionary *normalized = binding[@"normalizedParameterValues"];
		if (![normalized isKindOfClass: [NSDictionary class]]) normalized = nil;
		NSError *deliveryError = nil;
		MADCLIVerifiedDelivery *delivery = [[MADCLIVerifiedDelivery alloc]
			initWithHandle: handle
			   documentURL: documentURL
		 documentFingerprint: MADHarnessString(self.spec[@"documentSha256"]) ?: @""
		parameterDeclarationDigest: MADHarnessString(binding[@"parameterDeclarationDigest"])
		normalizedParameterValues: normalized
					 error: &deliveryError];
		if (delivery == nil) {
			[handle closeWithError: NULL];
			if (error != NULL) *error = deliveryError;
			[self.openAttempts addObject: @{ @"deliveryError": MADHarnessErrorTokens(deliveryError) }];
			[self writeReport];
			return nil;
		}
		[self.reportedHandles addObject: handle];
		[self.deliveryInfo addObject: @{ @"publicationId": handle.publicationId ?: @"",
										 @"generation": handle.generation ?: @"" }];
		[self writeReport];
		return delivery;
	} @catch (NSException *exception) {
		if (error != NULL) {
			*error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
				@"The verification evidence is malformed.", @"read", nil, nil);
		}
		return nil;
	}
}

- (NSDictionary *)handleRecordForIndex:(NSUInteger)index {
	if (index >= self.reportedHandles.count) return @{};
	MADVerifiedResult *handle = self.reportedHandles[index];
	NSDictionary *info = self.deliveryInfo[index];
	NSString *adapter = handle.adapterUsed == MADVerifiedResultAdapterDescriptorPath ? @"descriptor"
		: (handle.adapterUsed == MADVerifiedResultAdapterPrivateSnapshot ? @"snapshot" : @"none");
	NSURL *snapshotDirectory = handle.snapshotDirectoryURL;
	BOOL snapshotExists = snapshotDirectory != nil &&
		[[NSFileManager defaultManager] fileExistsAtPath: snapshotDirectory.path];
	return @{
		@"publicationId": info[@"publicationId"] ?: @"",
		@"generation": info[@"generation"] ?: @"",
		@"publishedAt": handle.publishedAt ?: @"",
		@"adapterUsed": adapter,
		@"snapshotDirectoryURL": snapshotDirectory.path ?: [NSNull null],
		@"snapshotDirectoryExists": @(snapshotExists),
		@"isClosed": @(handle.isClosed),
		@"isInvalidated": @(handle.isInvalidated),
		@"totalMapBytesVerified": @(handle.totalMapBytesVerified),
		@"totalRowBytesVerified": @(handle.totalRowBytesVerified),
		@"totalSnapshotBytesCopied": @(handle.totalSnapshotBytesCopied),
		@"retainedMapBytes": @(handle.retainedMapBytes),
		@"peakRetainedMapBytes": @(handle.peakRetainedMapBytes),
		@"activeLeaseCount": @(handle.activeLeaseCount),
		@"leasedConnectionCount": @(handle.leasedConnectionCount),
		@"pendingConnectionCount": @(handle.pendingConnectionCount),
		@"hasActivePins": @(handle.hasActivePins),
	};
}

- (void)writeReport {
	if (self.reportPath.length == 0) return;
	NSMutableArray *handles = [NSMutableArray arrayWithCapacity: self.reportedHandles.count];
	for (NSUInteger index = 0; index < self.reportedHandles.count; index++) {
		[handles addObject: [self handleRecordForIndex: index]];
	}
	NSMutableDictionary *report = [NSMutableDictionary dictionary];
	report[@"mode"] = self.mode ?: @"";
	report[@"exitStatus"] = @(self.exitStatus);
	report[@"openAttempts"] = self.openAttempts;
	report[@"handles"] = handles;
	report[@"interlockEvents"] = self.interlockEvents;
	report[@"provisioning"] = self.spec[@"__provisionReport"] ?: @{};
	if (self.projectionReport != nil) report[@"projection"] = self.projectionReport;
	MADHarnessWriteJSON(self.reportPath, report);
}

@end

#pragma mark - Fixture provisioning

static BOOL MADHarnessProvisionFromSpec(NSDictionary *spec, NSMutableDictionary *reportOut) {
	NSDictionary *provision = spec[@"provision"];
	if (![provision isKindOfClass: [NSDictionary class]]) {
		reportOut[@"skipped"] = @YES;
		return YES;
	}
	NSString *docPath = MADHarnessString(spec[@"document"]);
	if (docPath.length == 0) {
		reportOut[@"error"] = @"missing document path";
		return NO;
	}
	NSURL *docURL = [NSURL fileURLWithPath: docPath];
	NSError *error = nil;
	MADCLIDocument *document = [MADCLIDocument documentWithURL: docURL error: &error];
	if (document == nil) {
		reportOut[@"error"] = @"document open failed";
		return NO;
	}
	NSURL *cacheDirectory = document.document.urlDataTableCache.URLByDeletingLastPathComponent;
	if (cacheDirectory == nil) {
		reportOut[@"error"] = @"document has no cache location";
		return NO;
	}
	NSString *declaredDirectory = MADHarnessString(provision[@"cacheDirectory"]);
	if (declaredDirectory.length > 0) reportOut[@"declaredCacheDirectory"] = declaredDirectory;
	reportOut[@"cacheDirectory"] = cacheDirectory.path ?: @"";
	if (![MADPrivateStorage prepareManagedDirectoryAtURL: cacheDirectory createIfMissing: YES error: &error]) {
		reportOut[@"error"] = @"managed cache directory preparation failed";
		return NO;
	}
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSSet *keep = [NSSet setWithArray: @[ @".publication.lock" ]];
	NSArray *keepRaw = provision[@"keep"];
	if ([keepRaw isKindOfClass: [NSArray class]]) {
		NSMutableSet *merged = [keep mutableCopy];
		for (id name in keepRaw) if ([name isKindOfClass: [NSString class]]) [merged addObject: name];
		keep = [merged copy];
	}
	NSArray *existing = [fileManager contentsOfDirectoryAtPath: cacheDirectory.path error: &error];
	if (existing == nil) {
		reportOut[@"error"] = @"cache directory listing failed";
		return NO;
	}
	for (NSString *name in existing) {
		if ([keep containsObject: name]) continue;
		[fileManager removeItemAtPath: [cacheDirectory.path stringByAppendingPathComponent: name] error: NULL];
	}
	NSArray *files = provision[@"files"];
	NSMutableArray *written = [NSMutableArray array];
	if ([files isKindOfClass: [NSArray class]]) {
		for (id raw in files) {
			if (![raw isKindOfClass: [NSDictionary class]]) continue;
			NSString *name = MADHarnessString(raw[@"name"]);
			NSString *source = MADHarnessString(raw[@"source"]);
			if (name.length == 0 || source.length == 0 || [name containsString: @"/"] || [name containsString: @"\\"]) {
				reportOut[@"error"] = @"invalid provision file entry";
				return NO;
			}
			NSData *data = [NSData dataWithContentsOfFile: source];
			if (data == nil) {
				reportOut[@"error"] = @"provision source read failed";
				return NO;
			}
			NSURL *destination = [cacheDirectory URLByAppendingPathComponent: name];
			if (![MADPrivateStorage writePrivateData: data toURL: destination error: &error]) {
				reportOut[@"error"] = @"private publication write failed";
				return NO;
			}
			[written addObject: name];
		}
	}
	reportOut[@"files"] = [written copy];
	return YES;
}

#pragma mark - Projection self-test

static NSDictionary *MADHarnessViewRecord(MADCLIVerifiedResultView *view, NSError *error) {
	NSMutableDictionary *record = [NSMutableDictionary dictionary];
	if (view == nil) {
		record[@"error"] = MADHarnessErrorTokens(error);
		return [record copy];
	}
	record[@"operation"] = view.operation == MADVerifiedResultOperationInspectMetadata ? @"inspect-metadata"
		: (view.operation == MADVerifiedResultOperationInspectStructure ? @"inspect-structure" : @"consume-rows");
	record[@"queryIdentifier"] = view.queryIdentifier ?: @"";
	record[@"generation"] = view.generation ?: @"";
	record[@"publishedAt"] = view.publishedAt ?: @"";
	record[@"metadataValidated"] = @(view.metadataValidated);
	record[@"declaredRowCount"] = view.declaredRowCount ?: [NSNull null];
	record[@"observedRowCount"] = view.observedRowCount ?: [NSNull null];
	record[@"structureState"] = MADHarnessStateToken(view.structureState);
	record[@"contentVerificationState"] = MADHarnessContentToken(view.contentVerificationState);
	record[@"structurallyAvailable"] = @(view.structurallyAvailable);
	record[@"contentVerified"] = @(view.contentVerified);
	record[@"mayConsumeRows"] = @(view.mayConsumeRows);
	record[@"rowConsumptionRefusalReason"] = view.rowConsumptionRefusalReason ?: [NSNull null];
	record[@"declaredOnly"] = @(view.declaredOnly);
	record[@"reusedCurrentVerification"] = @(view.reusedCurrentVerification);
	record[@"mapBytesVerifiedDuringObservation"] = @(view.mapBytesVerifiedDuringObservation);
	record[@"rowBytesHashedDuringObservation"] = @(view.rowBytesHashedDuringObservation);
	record[@"snapshotBytesCopiedDuringObservation"] = @(view.snapshotBytesCopiedDuringObservation);
	record[@"cancelled"] = @(view.cancelled);
	record[@"failureError"] = view.failureError != nil ? MADHarnessErrorTokens(view.failureError) : [NSNull null];
	if (error != nil) record[@"error"] = MADHarnessErrorTokens(error);
	return [record copy];
}

static NSDictionary *MADHarnessRawObservationRecord(MADVerifiedResultObservation *observation, NSString *queryIdentifier) {
	if (observation == nil) return @{};
	MADVerifiedResultEntryObservation *entry = [observation entryObservationForQueryIdentifier: queryIdentifier];
	NSMutableDictionary *record = [NSMutableDictionary dictionary];
	record[@"operation"] = observation.operation == MADVerifiedResultOperationInspectMetadata ? @"inspect-metadata"
		: (observation.operation == MADVerifiedResultOperationInspectStructure ? @"inspect-structure" : @"consume-rows");
	record[@"metadataValidated"] = @(observation.metadataValidated);
	record[@"selectionCurrent"] = @(observation.selectionCurrent);
	record[@"structurallyAvailable"] = @(observation.structurallyAvailable);
	record[@"contentVerified"] = @(observation.contentVerified);
	record[@"mayConsumeRows"] = @(observation.mayConsumeRows);
	record[@"rowConsumptionRefusalReason"] = observation.rowConsumptionRefusalReason ?: [NSNull null];
	record[@"mapBytesVerifiedDuringObservation"] = @(observation.mapBytesVerifiedDuringObservation);
	record[@"rowBytesHashedDuringObservation"] = @(observation.rowBytesHashedDuringObservation);
	record[@"snapshotBytesCopiedDuringObservation"] = @(observation.snapshotBytesCopiedDuringObservation);
	record[@"entry"] = entry != nil ? @{
		@"declaredRowCount": entry.declaredRowCount ?: [NSNull null],
		@"observedRowCount": entry.observedRowCount ?: [NSNull null],
		@"structureState": MADHarnessStateToken(entry.structureState),
		@"contentVerificationState": MADHarnessContentToken(entry.contentVerificationState),
		@"rowContentDigestVerified": @(entry.rowContentDigestVerified),
		@"structurallyAvailable": @(entry.structurallyAvailable),
		@"mayConsumeRows": @(entry.rowConsumptionPermitted),
		@"failureError": entry.failureError != nil ? MADHarnessErrorTokens(entry.failureError) : [NSNull null],
	} : [NSNull null];
	if (observation.failureError != nil) record[@"failureError"] = MADHarnessErrorTokens(observation.failureError);
	return [record copy];
}

static NSDictionary *MADHarnessTotals(MADVerifiedResult *handle) {
	return @{
		@"map": @(handle.totalMapBytesVerified),
		@"row": @(handle.totalRowBytesVerified),
		@"snapshot": @(handle.totalSnapshotBytesCopied),
	};
}

static NSDictionary *MADHarnessEntryRecord(MADVerifiedResultEntry *entry) {
	if (entry == nil) return @{};
	return @{
		@"declaredRowCount": @(entry.declaredRowCount),
		@"observedRowCount": entry.observedRowCount ?: [NSNull null],
		@"structureState": MADHarnessStateToken(entry.structureState),
		@"contentVerificationState": MADHarnessContentToken(entry.contentVerificationState),
		@"rowContentVerified": @(entry.rowContentVerified),
		@"rowContentDigestVerified": @(entry.rowContentDigestVerified),
	};
}

static int MADHarnessRunProjection(MADHarnessProvider *provider, NSDictionary *spec) {
	NSError *error = nil;
	NSString *docPath = MADHarnessString(spec[@"document"]);
	if (docPath.length == 0) return 2;
	NSURL *docURL = [NSURL fileURLWithPath: docPath];
	MADVerifiedResult *handle = [provider openHandleForDocumentURL: docURL error: &error];
	if (handle == nil) {
		provider.projectionReport = @{ @"openError": MADHarnessErrorTokens(error) };
		return 1;
	}
	provider.lastHandle = handle;
	[provider.reportedHandles addObject: handle];
	[provider.deliveryInfo addObject: @{ @"publicationId": handle.publicationId ?: @"",
										 @"generation": handle.generation ?: @"" }];
	NSDictionary *binding = spec[@"binding"];
	if (![binding isKindOfClass: [NSDictionary class]]) binding = @{};
	NSDictionary *normalized = binding[@"normalizedParameterValues"];
	if (![normalized isKindOfClass: [NSDictionary class]]) normalized = nil;
	NSError *deliveryError = nil;
	MADCLIVerifiedDelivery *delivery = [[MADCLIVerifiedDelivery alloc]
		initWithHandle: handle
		   documentURL: docURL
	 documentFingerprint: MADHarnessString(spec[@"documentSha256"]) ?: @""
parameterDeclarationDigest: MADHarnessString(binding[@"parameterDeclarationDigest"])
normalizedParameterValues: normalized
				 error: &deliveryError];
	if (delivery == nil) {
		provider.projectionReport = @{ @"deliveryError": MADHarnessErrorTokens(deliveryError) };
		[handle closeWithError: NULL];
		return 1;
	}
	NSArray *steps = spec[@"projection"];
	NSMutableArray *records = [NSMutableArray array];
	MADCLIVerifiedResultView *lastView = nil;
	for (id raw in [steps isKindOfClass: [NSArray class]] ? steps : @[]) {
		if (![raw isKindOfClass: [NSDictionary class]]) continue;
		NSString *op = MADHarnessString(raw[@"op"]) ?: @"";
		NSString *query = MADHarnessString(raw[@"query"]) ?: @"0";
		BOOL fresh = [raw[@"fresh"] isKindOfClass: [NSNumber class]] && [raw[@"fresh"] boolValue];
		NSMutableDictionary *record = [NSMutableDictionary dictionary];
		record[@"op"] = op;
		record[@"query"] = query;
		record[@"totalsBefore"] = MADHarnessTotals(handle);
		NSError *stepError = nil;
		if ([op isEqualToString: @"metadata"]) {
			MADCLIVerifiedResultView *view = [delivery metadataViewForQueryIdentifier: query error: &stepError];
			lastView = view;
			[record addEntriesFromDictionary: MADHarnessViewRecord(view, stepError)];
			record[@"op"] = @"metadata";
		} else if ([op isEqualToString: @"structure"] || [op isEqualToString: @"consume"]) {
			MADCLIVerifiedResultView *view = [op isEqualToString: @"structure"]
				? [delivery structureViewForQueryIdentifier: query freshContent: fresh error: &stepError]
				: [delivery consumeViewForQueryIdentifier: query freshContent: fresh error: &stepError];
			lastView = view;
			[record addEntriesFromDictionary: MADHarnessViewRecord(view, stepError)];
			record[@"op"] = op;
		} else if ([op isEqualToString: @"raw-metadata"] || [op isEqualToString: @"raw-structure"] ||
				   [op isEqualToString: @"raw-consume"]) {
			MADVerifiedResultOperation operation = [op isEqualToString: @"raw-metadata"]
				? MADVerifiedResultOperationInspectMetadata
				: ([op isEqualToString: @"raw-structure"]
				   ? MADVerifiedResultOperationInspectStructure : MADVerifiedResultOperationConsumeRows);
			MADVerifiedResultObservation *observation = [handle observeOperation: operation
															   queryIdentifiers: @[ query ]
																  freshContent: fresh
																		 error: NULL];
			[record addEntriesFromDictionary: MADHarnessRawObservationRecord(observation, query)];
			record[@"op"] = op;
		} else if ([op isEqualToString: @"revalidate-last"]) {
			NSDictionary *tokens = nil;
			BOOL ok = lastView != nil && [delivery revalidateView: lastView error: &stepError];
			tokens = stepError != nil ? MADHarnessErrorTokens(stepError) : nil;
			record[@"revalidated"] = @(ok);
			if (tokens != nil) record[@"error"] = tokens;
		} else if ([op isEqualToString: @"entry"]) {
			record[@"entry"] = MADHarnessEntryRecord([handle entryForQueryIdentifier: query]);
		} else if ([op isEqualToString: @"close"]) {
			BOOL ok = [delivery closeWithError: &stepError];
			record[@"closed"] = @(ok);
			if (stepError != nil) record[@"error"] = MADHarnessErrorTokens(stepError);
		} else {
			record[@"unknown"] = @YES;
		}
		record[@"totalsAfter"] = MADHarnessTotals(handle);
		record[@"entryAfter"] = MADHarnessEntryRecord([handle entryForQueryIdentifier: query]);
		[records addObject: [record copy]];
	}
	[delivery closeWithError: NULL];
	provider.projectionReport = @{ @"steps": [records copy] };
	return 0;
}

#pragma mark - Entry point

int main(int argc, const char *argv[]) {
	@autoreleasepool {
#if defined(_WIN32)
		// Match the public CLI entry: data formats and JSON framing are
		// byte-identical across platforms; keep the CRT from rewriting LF.
		_setmode(_fileno(stdout), _O_BINARY);
		_setmode(_fileno(stdin), _O_BINARY);
#endif
		NSString *specPath = nil;
		NSString *reportPath = nil;
		BOOL provisionOnly = NO;
		BOOL projectionMode = NO;
		NSMutableArray<NSString *> *cliArguments = [NSMutableArray array];
		BOOL afterTerminator = NO;
		for (int i = 1; i < argc; i++) {
			NSString *arg = [NSString stringWithUTF8String: argv[i]] ?: @"";
			if (afterTerminator) {
				[cliArguments addObject: arg];
				continue;
			}
			if ([arg isEqualToString: @"--"]) { afterTerminator = YES; continue; }
			if ([arg isEqualToString: @"--provision-only"]) { provisionOnly = YES; continue; }
			if ([arg isEqualToString: @"--projection"]) { projectionMode = YES; continue; }
			if ([arg isEqualToString: @"--spec"] && i + 1 < argc) {
				specPath = [NSString stringWithUTF8String: argv[++i]] ?: nil;
				continue;
			}
			if ([arg isEqualToString: @"--report"] && i + 1 < argc) {
				reportPath = [NSString stringWithUTF8String: argv[++i]] ?: nil;
				continue;
			}
			[cliArguments addObject: arg];
		}
		if (specPath.length == 0) {
			fprintf(stderr, "Usage: mad-verified-delivery-harness --spec FILE [--report FILE] [--provision-only | --projection | -- CLI-ARGS...]\n");
			return 2;
		}
		NSData *specData = [NSData dataWithContentsOfFile: specPath];
		id specObject = specData != nil
			? MADCLIStrictJSONObjectFromData(specData, NULL) : nil;
		if (![specObject isKindOfClass: [NSDictionary class]]) {
			fprintf(stderr, "harness: the fixture specification could not be read\n");
			return 2;
		}
		NSMutableDictionary *spec = [specObject mutableCopy];
		NSMutableDictionary *provisionReport = [NSMutableDictionary dictionary];
		BOOL provisioned = MADHarnessProvisionFromSpec(spec, provisionReport);
		spec[@"__provisionReport"] = [provisionReport copy];

		MADHarnessProvider *provider = [[MADHarnessProvider alloc] init];
		provider.spec = [spec copy];
		provider.reportPath = reportPath;
		if (provisionOnly) {
			provider.mode = @"provision";
			provider.exitStatus = provisioned ? 0 : 1;
			[provider writeReport];
			return provider.exitStatus;
		}
		if (!provisioned) {
			provider.mode = projectionMode ? @"projection" : @"cli";
			provider.exitStatus = 1;
			[provider writeReport];
			return 1;
		}
		[provider installInterlocksFromSpec];
		if (projectionMode) {
			provider.mode = @"projection";
			int status = MADHarnessRunProjection(provider, [spec copy]);
			provider.exitStatus = status;
			[provider clearInterlocks];
			[provider writeReport];
			return status;
		}
		provider.mode = ([cliArguments.firstObject isEqualToString: @"serve"]) ? @"serve" : @"cli";
		int status = MADCLIMainWithVerifiedDeliveryProvider([cliArguments copy], provider);
		provider.exitStatus = status;
		[provider clearInterlocks];
		[provider writeReport];
		return status;
	}
}
