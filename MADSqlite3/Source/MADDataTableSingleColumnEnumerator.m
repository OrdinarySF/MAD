//
//  MADDataTableSingleColumnEnumerator.m
//  MADSqlite3
//
//  Created by Michael on 5/9/25.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "MADDataTableSingleColumnEnumerator.h"
#import <Foundation/NSString.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSNull.h>
#import <Foundation/NSURL.h>
#import <Foundation/NSPathUtilities.h>
#import <Foundation/NSKeyValueCoding.h>
#import <Foundation/NSError.h>
#import <Foundation/NSBundle.h>

#import <MADFoundation/MADDataColumn.h>

#import <MADAPI/MADDatabaseConnection.h>
#import <MADAPI/MADQuery.h>
#import <MADAPI/MADDatabaseConnectionsPropertiesURLProtocol.h>

#import <MADSqlite3/sqlite3.h>
#import <MADSqlite3/MADDatabaseSqlite3.h>
#import <MADSqlite3/MADVerifiedRowAccess.h>

#import <MADFoundation/madlog.h>

// Windows GNUstep Clang does not capture method self in outlined @finally
// bodies; unlock through a captured lock local and a C helper.
static void MADVerifiedUnlockReaderLock(NSRecursiveLock *lock) {
	if (lock != nil) [lock unlock];
}

@interface MADDataTableSingleColumnEnumerator ()

@property (nonatomic, strong) NSDictionary <NSString *, MADDataColumn *> *columns;
@property (nonatomic, strong) NSArray <NSString *> *columnKeys;

@property (nonatomic, strong, nullable) MADDatabaseSqlite3 *databaseForQuery;
@property (nonatomic, strong) NSMutableArray *fastEnumerationObjects;
@property (nonatomic, readwrite, copy, nullable) NSError *error;
- (void)close;
- (void)releaseVerifiedLeaseIfNeeded;
- (void)lockVerifiedIfNeeded;
- (void)unlockVerifiedIfNeeded;
- (void)handleVerifiedLeaseInvalidation;
- (void)markVerifiedInvalidWithError:(NSError *)failure;
- (BOOL)revalidateVerifiedLeaseOutsideReaderLock:(id<MADVerifiedRowLease>)lease
										   error:(NSError **)failureOut;
- (NSUInteger)countByEnumeratingUnlockedWithState:(NSFastEnumerationState *)state
										  objects:(id __unsafe_unretained *)stackbuf
											count:(NSUInteger)len;
- (instancetype)initInternalWithDatabaseConnection:(MADDatabaseConnection *)databaseConnection
										   columns:(NSDictionary <NSString *, MADDataColumn *> *)columns
										columnKeys:(NSArray <NSString *> *)columnKeys
											 query:(MADQuery *)query
									 verifiedLease:(nullable id<MADVerifiedRowLease>)lease;

@end

static NSError *MADVerifiedEnumeratorError(Class cls, NSInteger code, NSString *message) {
	return [NSError errorWithDomain:NSStringFromClass(cls)
							   code:code
						   userInfo:@{ NSLocalizedDescriptionKey: message }];
}

@implementation MADDataTableSingleColumnEnumerator {
	sqlite3_stmt *_statement;
	BOOL _empty;
	BOOL _broken;
	BOOL _exhausted;
	id<MADVerifiedRowLease> _verifiedLease;
	NSRecursiveLock *_verifiedLock;
}

- (void)dealloc {
	[self close];
	[_fastEnumerationObjects removeAllObjects];
}

- (NSError *)errorForCode:(NSInteger)code message:(nullable NSString *)message {
	return [NSError errorWithDomain:NSStringFromClass([self class])
							   code:code
						   userInfo:@{ NSLocalizedDescriptionKey: message ?: @"The cached row could not be read." }];
}

- (void)lockVerifiedIfNeeded {
	if (_verifiedLock != nil) [_verifiedLock lock];
}

- (void)unlockVerifiedIfNeeded {
	if (_verifiedLock != nil) [_verifiedLock unlock];
}

- (void)markVerifiedInvalidWithError:(NSError *)failure {
	[self lockVerifiedIfNeeded];
	if (self.error == nil) self.error = failure ?: MADVerifiedEnumeratorError([self class], -790, @"The verified result was invalidated while reading rows.");
	_empty = YES;
	_broken = YES;
	_exhausted = YES;
	[self unlockVerifiedIfNeeded];
}

// Same lock order as MADDataTableObjectEnumerator: core locks are acquired only
// outside the reader lock, and invalidation callbacks run after core locks are
// released, so they can acquire the reader lock without inversion.
- (void)handleVerifiedLeaseInvalidation {
	MADVerifiedRowAccessRunTestInterlock(@"enumerator_invalidation_callback");
	[_verifiedLock lock];
	id<MADVerifiedRowLease> lease = _verifiedLease;
	[_verifiedLock unlock];
	NSError *failure = lease.failureError ?: MADVerifiedEnumeratorError([self class], -790, @"The verified result was invalidated while reading rows.");
	[self markVerifiedInvalidWithError:failure];
	[self close];
}

- (BOOL)revalidateVerifiedLeaseOutsideReaderLock:(id<MADVerifiedRowLease>)lease error:(NSError **)failureOut {
	if (lease == nil) return YES;
	NSError *leaseError = nil;
	if (!lease.isValid || ![lease revalidateWithFreshContentVerification:NO error:&leaseError]) {
		NSError *failure = leaseError ?: lease.failureError ?: MADVerifiedEnumeratorError([self class], -790, @"The verified result is no longer valid.");
		[self markVerifiedInvalidWithError:failure];
		[self close];
		if (failureOut != NULL) *failureOut = failure;
		return NO;
	}
	return YES;
}

- (instancetype)initWithVerifiedLease:(id<MADVerifiedRowLease>)lease
							  columns:(NSDictionary <NSString *, MADDataColumn *> *)columns
						   columnKeys:(NSArray <NSString *> *)columnKeys
								query:(MADQuery *)query {
	NSError *connectionError = nil;
	MADDatabaseConnection *databaseConnection = [lease newReadOnlyConnectionWithError:&connectionError];
	if (databaseConnection == nil) {
		if (!(self = [super init])) return nil;
		self.fastEnumerationObjects = [[NSMutableArray alloc] init];
		_verifiedLease = lease;
		_verifiedLock = [[NSRecursiveLock alloc] init];
		self.error = connectionError ?: MADVerifiedEnumeratorError([self class], -783, @"The verified row database could not be opened.");
		_statement = NULL;
		_empty = YES;
		_broken = YES;
		_exhausted = YES;
		[lease releaseLease];
		return self;
	}
	return [self initInternalWithDatabaseConnection:databaseConnection
											columns:columns
										 columnKeys:columnKeys
											  query:query
									  verifiedLease:lease];
}

- (instancetype)initWithDatabaseConnection:(MADDatabaseConnection *)databaseConnection
								   columns:(NSDictionary <NSString *, MADDataColumn *> *)columns
								columnKeys:(NSArray <NSString *> *)columnKeys
									 query:(MADQuery *)query {
	return [self initInternalWithDatabaseConnection:databaseConnection
											columns:columns
										 columnKeys:columnKeys
											  query:query
									  verifiedLease:nil];
}

- (instancetype)initInternalWithDatabaseConnection:(MADDatabaseConnection *)databaseConnection
										   columns:(NSDictionary <NSString *, MADDataColumn *> *)columns
										columnKeys:(NSArray <NSString *> *)columnKeys
											 query:(MADQuery *)query
									 verifiedLease:(nullable id<MADVerifiedRowLease>)lease {
	if (self = [super init]) {
		NSMutableArray *fastEnumerationObjects = [[NSMutableArray alloc] init];
		self.fastEnumerationObjects = fastEnumerationObjects;
		_broken = NO;
		_exhausted = NO;
		_empty = columnKeys.count == 0;
		if (_verifiedLock == nil) _verifiedLock = [[NSRecursiveLock alloc] init];
		if (lease != nil) {
			_verifiedLease = lease;
		}

		MADDatabaseSqlite3 *database = [[MADDatabaseSqlite3 alloc] init];
		[database setDatabaseConnection:databaseConnection];
		NSError *openError = nil;
		if (![database openDatabaseReadOnlyWithError: &openError]) {
			self.error = openError ?: [self errorForCode:-783 message:NSLocalizedString(@"The cached row database could not be opened.", @"Error when the cached row database cannot be opened.")];
			self.databaseForQuery = nil;
			_broken = YES;
			_empty = YES;
			[self releaseVerifiedLeaseIfNeeded];
			return self;
		}
		self.databaseForQuery = database;

		NSURL *databaseURL = nil;
		if ([databaseConnection conformsToProtocol:@protocol(MADDatabaseConnectionsPropertiesURL)]) {
			databaseURL = ((id <MADDatabaseConnectionsPropertiesURL>)databaseConnection).databaseUrl;
		}
		NSError *integrityError = nil;
		if (![MADDatabaseSqlite3 verifyRowDatabaseFileIntegrity: (void *)database->_database
															url: databaseURL
														  error: &integrityError]) {
			self.error = integrityError ?: [self errorForCode:-783 message:NSLocalizedString(@"The cached row database is damaged or incomplete.", @"Error when the cached row database file is inconsistent.")];
			_broken = YES;
			_empty = YES;
			[self close];
			return self;
		}

		if (!_empty) {
			self->_statement = NULL;
			NSError *queryError = nil;
			NSString *sql = [query getSql:&queryError];
			if (queryError != nil || sql.length == 0) {
				self.error = queryError ?: [self errorForCode:-782 message:NSLocalizedString(@"The cached row query produced no SQL.", @"Error when the cached row query has no SQL text.")];
				_broken = YES;
				_empty = YES;
				[self close];
				return self;
			}
			char *queryString = sqlite3_mprintf("%s", sql.UTF8String);
			if (queryString == NULL) {
				self.error = [self errorForCode:-782 message:NSLocalizedString(@"The cached row query could not be prepared.", @"Error when the cached row query cannot be allocated.")];
				_broken = YES;
				_empty = YES;
				[self close];
				return self;
			}
			int prepareResult = sqlite3_prepare_v2(self.databaseForQuery->_database, queryString, -1, &_statement, NULL);
			if (prepareResult != SQLITE_OK || _statement == NULL) {
				const char *detail = sqlite3_errmsg(self.databaseForQuery->_database);
				self.error = [self errorForCode:-782
					message:[NSString stringWithFormat:@"The cached row query could not be prepared: %s", detail ?: sqlite3_errstr(prepareResult)]];
				sqlite3_free(queryString);
				_broken = YES;
				_empty = YES;
				[self close];
				return self;
			}
			sqlite3_free(queryString);
		}

		NSArray <NSString *> *retainedColumKeys = [[NSArray alloc] initWithArray:columnKeys];
		self.columnKeys = retainedColumKeys;

		NSDictionary *retainedColumns = [[NSDictionary alloc] initWithDictionary:columns];
		self.columns = retainedColumns;

		if (_verifiedLease != nil) {
			if (!_verifiedLease.isValid) {
				self.error = _verifiedLease.failureError ?: MADVerifiedEnumeratorError([self class], -790, @"The verified result was invalidated before enumeration began.");
				_broken = YES;
				_empty = YES;
				[self close];
				return self;
			}
			__weak MADDataTableSingleColumnEnumerator *weakSelf = self;
			[_verifiedLease setCancellationHandler:^{
				MADDataTableSingleColumnEnumerator *strongSelf = weakSelf;
				if (strongSelf != nil) [strongSelf handleVerifiedLeaseInvalidation];
			}];
			if (!_verifiedLease.isValid) {
				self.error = _verifiedLease.failureError ?: MADVerifiedEnumeratorError([self class], -790, @"The verified result was invalidated before enumeration began.");
				_broken = YES;
				_empty = YES;
				[self close];
				return self;
			}
		}
	}
	return self;
}

- (void)releaseVerifiedLeaseIfNeeded {
	id<MADVerifiedRowLease> lease = _verifiedLease;
	_verifiedLease = nil;
	if (lease != nil) {
		[lease setCancellationHandler:nil];
		[lease releaseLease];
	}
}

- (instancetype)initWithError:(NSError *)failure {
	if (self = [super init]) {
		_verifiedLock = [[NSRecursiveLock alloc] init];
		_fastEnumerationObjects = [[NSMutableArray alloc] init];
		self.error = [failure copy];
		_statement = NULL;
		_empty = YES;
		_broken = YES;
		_exhausted = YES;
	}
	return self;
}

- (void)close {
	[_verifiedLock lock];
	sqlite3_stmt *statement = _statement;
	_statement = NULL;
	MADDatabaseSqlite3 *database = self.databaseForQuery;
	self.databaseForQuery = nil;
	id<MADVerifiedRowLease> lease = _verifiedLease;
	_verifiedLease = nil;
	[_verifiedLock unlock];
	NSError *finalizeError = nil;
	if (statement != NULL) {
		int finalizeResult = sqlite3_finalize(statement);
		if (finalizeResult != SQLITE_OK) {
			const char *detail = (database != nil && database->_database != NULL)
				? sqlite3_errmsg(database->_database) : sqlite3_errstr(finalizeResult);
			finalizeError = [self errorForCode:finalizeResult
				message:[NSString stringWithFormat:@"The cached row could not be read: %s", detail ?: sqlite3_errstr(finalizeResult)]];
		}
	}
	if (database != nil) {
		[database closeDatabaseConnectionIfOpen];
	}
	if (lease != nil) {
		[lease setCancellationHandler:nil];
		[lease releaseLease];
	}
	if (finalizeError != nil) {
		[_verifiedLock lock];
		if (self.error == nil) self.error = finalizeError;
		[_verifiedLock unlock];
	}
}

- (NSArray *)allObjects {
	NSMutableArray *results = [[NSMutableArray alloc] init];
	if (!_empty && !_broken) {
		id object = nil;
		while ((object = [self nextObject]) != nil) {
			[results addObject:object];
		}
	}
	return results;
}

- (id)nextObject {
	id<MADVerifiedRowLease> lease = nil;
	NSRecursiveLock *readerLock = _verifiedLock;
	[_verifiedLock lock];
	if (_empty || _broken || _exhausted || _statement == NULL) {
		[_verifiedLock unlock];
		return nil;
	}
	lease = _verifiedLease;
	[_verifiedLock unlock];
	if (lease != nil && ![self revalidateVerifiedLeaseOutsideReaderLock:lease error:NULL]) {
		return nil;
	}
	[_verifiedLock lock];
	@try {
		if (_empty || _broken || _exhausted || _statement == NULL) return nil;
		if (lease != nil && (_verifiedLease != lease || !lease.isValid)) return nil;
		MADVerifiedRowAccessRunTestInterlock(@"enumerator_next_locked");
		if (lease != nil && (_verifiedLease != lease || !lease.isValid)) {
			NSError *failure = lease.failureError ?: MADVerifiedEnumeratorError([self class], -790, @"The verified result was invalidated while reading rows.");
			[self markVerifiedInvalidWithError:failure];
			return nil;
		}
		int stepResult = sqlite3_step(_statement);
		if (stepResult == SQLITE_ROW) {
			NSError *rowError = nil;
			id object = [self currentObjectWithError:&rowError];
			if (object == nil) {
				self.error = rowError ?: [self errorForCode:-784 message:NSLocalizedString(@"The cached row could not be read.", @"Error when a cached row cannot be converted.")];
				_exhausted = YES;
				sqlite3_reset(_statement);
				return nil;
			}
			return object;
		}
		_exhausted = YES;
		if (stepResult != SQLITE_DONE) {
			const char *detail = self.databaseForQuery != nil
				? sqlite3_errmsg(self.databaseForQuery->_database) : NULL;
			self.error = [self errorForCode:stepResult
				message:[NSString stringWithFormat:@"The cached row could not be read: %s", detail ?: sqlite3_errstr(stepResult)]];
		}
		return nil;
	} @finally {
		MADVerifiedUnlockReaderLock(readerLock);
	}
}

- (NSUInteger)countByEnumeratingWithState:(NSFastEnumerationState *)state
								  objects:(id __unsafe_unretained *)stackbuf
									count:(NSUInteger)len {
	NSRecursiveLock *readerLock = _verifiedLock;
	[_verifiedLock lock];
	id<MADVerifiedRowLease> lease = _verifiedLease;
	[_verifiedLock unlock];
	if (lease != nil && state->state != 2) {
		if (![self revalidateVerifiedLeaseOutsideReaderLock:lease error:NULL]) {
			state->state = 2;
			return 0;
		}
	}
	[_verifiedLock lock];
	@try {
		if (_empty || _broken) {
			state->state = 2;
			return 0;
		}
		if (lease != nil && (_verifiedLease != lease || !lease.isValid)) {
			state->state = 2;
			return 0;
		}
		return [self countByEnumeratingUnlockedWithState:state objects:stackbuf count:len];
	} @finally {
		MADVerifiedUnlockReaderLock(readerLock);
	}
}

- (NSUInteger)countByEnumeratingUnlockedWithState:(NSFastEnumerationState *)state
										  objects:(id __unsafe_unretained *)stackbuf
											count:(NSUInteger)len {
	NSUInteger i = 0;
	int stepResult;

	if (_statement == NULL || _empty || _broken) {
		state->state = 2;
		return 0;
	}
	if (state->state == 0) {
		state->state = 1;
		state->mutationsPtr = &state->extra[0];
		state->itemsPtr = stackbuf;
		if (_statement == NULL || _empty || _broken) {
			state->state = 2;
			return 0;
		}
		if (self.error != nil) {
			// A previous step or conversion failure is sticky: do not reset the
			// statement and silently start the query over.
			state->state = 2;
			return 0;
		}
		int resetResult = sqlite3_reset(_statement);
		if (resetResult != SQLITE_OK) {
			const char *detail = self.databaseForQuery != nil
				? sqlite3_errmsg(self.databaseForQuery->_database) : NULL;
			self.error = [self errorForCode:resetResult
				message:[NSString stringWithFormat:@"The cached row could not be read: %s", detail ?: sqlite3_errstr(resetResult)]];
			_exhausted = YES;
			state->state = 2;
			return 0;
		}
		_exhausted = NO;
	}

	if (state->state != 2) {
		state->itemsPtr = stackbuf;

		[self.fastEnumerationObjects removeAllObjects];

		for (i = 0; i<len; i++) {
			@autoreleasepool {
				stepResult = sqlite3_step(_statement);
				if (stepResult == SQLITE_ROW) {
					NSError *rowError = nil;
					id co = [self currentObjectWithError:&rowError];
					if (co) {
						stackbuf[i] = co;
						[self.fastEnumerationObjects addObject:co];
					} else {
						self.error = rowError ?: [self errorForCode:-784 message:NSLocalizedString(@"The cached row could not be read.", @"Error when a cached row cannot be converted.")];
						sqlite3_reset(_statement);
						_exhausted = YES;
						stackbuf[i] = nil;
						state->state = 2;
						break;
					}
					co = nil;
				} else if (stepResult == SQLITE_DONE) {
					int resetResult = sqlite3_reset(_statement);
					if (resetResult != SQLITE_OK && self.error == nil) {
						const char *detail = self.databaseForQuery != nil
							? sqlite3_errmsg(self.databaseForQuery->_database) : NULL;
						self.error = [self errorForCode:resetResult
							message:[NSString stringWithFormat:@"The cached row could not be read: %s", detail ?: sqlite3_errstr(resetResult)]];
					}
					_exhausted = YES;
					stackbuf[i] = nil;
					state->state = 2;
					break;
				} else {
					const char *detail = self.databaseForQuery != nil
						? sqlite3_errmsg(self.databaseForQuery->_database) : NULL;
					self.error = [self errorForCode:stepResult
						message:[NSString stringWithFormat:@"The cached row could not be read: %s", detail ?: sqlite3_errstr(stepResult)]];
					sqlite3_reset(_statement);
					_exhausted = YES;
					stackbuf[i] = nil;
					state->state = 2;
					break;
				}
			}
		}
	}
	return i;
}

- (__kindof NSObject <NSCopying, NSSecureCoding> *)currentObject {
	return [self currentObjectWithError:NULL];
}

- (nullable id)currentObjectWithError:(NSError * _Nullable __autoreleasing *)error {
	NSError *valueError = nil;
	id value = [MADDatabaseSqlite3 databaseResultValue:_statement
										 columnNumber:0
											 dataType:MADDataTypeUnknown
												error:&valueError];
	if (valueError != nil || value == nil) {
		if (error != NULL) *error = valueError ?: [self errorForCode:-784 message:NSLocalizedString(@"The cached row could not be read.", @"Error when a cached row cannot be converted.")];
		return nil;
	}
	return value;
}

@end
