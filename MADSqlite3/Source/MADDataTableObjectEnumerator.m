//
//  MADDataTableObjectEnumerator.m
//  MAD
//
//  Created by Michael Thomason on 4/21/14.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "MADDataTableObjectEnumerator.h"
#import <Foundation/NSString.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSNull.h>
#import <Foundation/NSURL.h>
#import <Foundation/NSPathUtilities.h>
#import <Foundation/NSKeyValueCoding.h>
#import <Foundation/NSValue.h>
#import <Foundation/NSError.h>
#import <Foundation/NSBundle.h>
#import <Foundation/NSDecimalNumber.h>

#import <MADFoundation/MADDataColumn.h>
#import <MADFoundation/MADDataType.h>

#import <MADAPI/MADDatabaseConnection.h>
#import <MADAPI/MADQuery.h>
#import <MADAPI/MADDatabaseConnectionsPropertiesURLProtocol.h>

#import <MADSqlite3/sqlite3.h>
#import <MADSqlite3/MADDatabaseSqlite3.h>
#import <MADSqlite3/MADVerifiedRowAccess.h>

#import <MADFoundation/madlog.h>
#include <math.h>

static BOOL MADObjectEnumeratorValueIsUnrepresentable(id value, MADDataType type) {
	if (value == nil) return YES;
	if (type == MADDataTypeDecimal && [value isKindOfClass:[NSString class]]) return YES;
	if ([value isKindOfClass:[NSNumber class]]) {
		// NSDecimalNumber values from the cache are built only from finite decimal
		// text; skip the expensive double conversion that would also overflow
		// valid large decades.
		if ([value isKindOfClass:[NSDecimalNumber class]]) return NO;
		const char *type = [(NSNumber *)value objCType];
		if (type != NULL && (type[0] == 'd' || type[0] == 'f')) {
			double numeric = [(NSNumber *)value doubleValue];
			if (!isfinite(numeric)) return YES;
		}
	}
	return NO;
}

static NSError *MADObjectEnumeratorValueError(NSString *columnIdentifier) {
	return [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
							   code:MADDatabaseSqlite3ErrorValueUnrepresentable
						   userInfo:@{
		NSLocalizedDescriptionKey: NSLocalizedString(@"The cached row value could not be converted.", @"Error when a cached result row value cannot be converted."),
		NSLocalizedFailureReasonErrorKey: [NSString stringWithFormat:
			NSLocalizedString(@"The value for column '%@' could not be converted.", @"Failure reason naming the column whose group-key value could not be represented."),
			columnIdentifier ?: @"?"],
	}];
}

// Windows GNUstep Clang does not capture method self in outlined @finally
// bodies; unlock through a captured lock local and a C helper.
static void MADVerifiedUnlockReaderLock(NSRecursiveLock *lock) {
	if (lock != nil) [lock unlock];
}

@interface MADDataTableObjectEnumerator ()

	@property (nonatomic, strong) NSDictionary <NSString *, MADDataColumn *> *columns;
	@property (nonatomic, strong) NSArray <NSString *> *columnKeys;

	@property (nonatomic, strong, nullable) MADDatabaseSqlite3 *databaseForQuery;
	@property (nonatomic, strong) NSMutableArray *fastEnumerationObjects;
	@property (nonatomic, readwrite, copy, nullable) NSError *error;

- (nullable instancetype)initializationFailedWithError:(NSError *)failure
											callerError:(NSError * _Nullable __autoreleasing *)error;
- (nullable instancetype)initInternalWithDatabaseConnection:(MADDatabaseConnection *)databaseConnection
													columns:(NSDictionary <NSString *, MADDataColumn *> *)columns
												 columnKeys:(NSArray <NSString *> *)columnKeys
													  query:(MADQuery *)query
											  verifiedLease:(nullable id<MADVerifiedRowLease>)lease
													  error:(NSError * _Nullable __autoreleasing *)error;
- (void)lockVerifiedIfNeeded;
- (void)unlockVerifiedIfNeeded;
- (void)handleVerifiedLeaseInvalidation;
- (void)markVerifiedInvalidWithError:(NSError *)failure;
- (void)closeUnderNoLock;
- (BOOL)revalidateVerifiedLeaseOutsideReaderLock:(id<MADVerifiedRowLease>)lease
										   error:(NSError **)failureOut;
- (NSUInteger)countByEnumeratingUnlockedWithState:(NSFastEnumerationState *)state
										  objects:(id __unsafe_unretained *)stackbuf
											count:(NSUInteger)len;

@end

static NSError *MADVerifiedEnumeratorError(Class cls, NSInteger code, NSString *message) {
	return [NSError errorWithDomain:NSStringFromClass(cls)
							   code:code
						   userInfo:@{ NSLocalizedDescriptionKey: message }];
}

@implementation MADDataTableObjectEnumerator {
	sqlite3_stmt *_statement;
	BOOL _empty;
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

- (nullable instancetype)initializationFailedWithError:(NSError *)failure
											callerError:(NSError * _Nullable __autoreleasing *)error {
	[self close];
	if (self.error == nil) self.error = failure;
	_empty = YES;
	_exhausted = YES;
	if (error != NULL) {
		*error = self.error ?: failure;
		return nil;
	}
	// A caller that did not supply an error pointer still receives an empty
	// enumerator carrying the preparation failure instead of a silent nil.
	return self;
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
	_exhausted = YES;
	[self unlockVerifiedIfNeeded];
}

// Lease invalidation callback.  It is invoked by the verified-result owner only
// after the owner released its verification/handle/lease locks.  Acquire the
// reader lock only to publish the terminal state, then close detached SQLite
// resources outside that lock; never call back into lease validation here.
- (void)handleVerifiedLeaseInvalidation {
	MADVerifiedRowAccessRunTestInterlock(@"enumerator_invalidation_callback");
	[_verifiedLock lock];
	id<MADVerifiedRowLease> lease = _verifiedLease;
	[_verifiedLock unlock];
	NSError *failure = lease.failureError ?: MADVerifiedEnumeratorError([self class], -790, @"The verified result was invalidated while reading rows.");
	[self markVerifiedInvalidWithError:failure];
	[self close];
}

// Validates outside the reader lock.  Lock order is:
//   lease validation/core locks (state.verificationLock -> handle._lock -> lease._leaseLock)
//   reader lock (_verifiedLock) -> SQLite statement/database and leaf lease state checks.
// A reader never holds _verifiedLock while acquiring state.verificationLock or
// handle._lock or while performing full lease revalidation; short state checks
// (lease.isValid/failureError) take only the leaf lease._leaseLock.  Callbacks
// run after core locks are released, so invalidation can always make progress.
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

// Detach resources while holding the reader lock; finalize/close/release after
// unlocking so a concurrent invalidation callback can take the reader lock and
// so releasing the lease cannot run handle cleanup under the reader lock.
- (void)closeUnderNoLock {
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

- (nullable instancetype)initWithDatabaseConnection:(MADDatabaseConnection *)databaseConnection
											columns:(NSDictionary <NSString *, MADDataColumn *> *)columns
										 columnKeys:(NSArray <NSString *> *)columnKeys
											  query:(MADQuery *)query
											  error:(NSError * _Nullable __autoreleasing *)error {
	return [self initInternalWithDatabaseConnection:databaseConnection
											columns:columns
										 columnKeys:columnKeys
											  query:query
									  verifiedLease:nil
											  error:error];
}

- (nullable instancetype)initWithDatabaseConnection:(MADDatabaseConnection *)databaseConnection
											columns:(NSDictionary <NSString *, MADDataColumn *> *)columns
										 columnKeys:(NSArray <NSString *> *)columnKeys
											  query:(MADQuery *)query {
	return [self initWithDatabaseConnection:databaseConnection
									columns:columns
								 columnKeys:columnKeys
									  query:query
									  error:NULL];
}

- (nullable instancetype)initWithVerifiedLease:(id<MADVerifiedRowLease>)lease
									   columns:(NSDictionary <NSString *, MADDataColumn *> *)columns
									columnKeys:(NSArray <NSString *> *)columnKeys
										 query:(MADQuery *)query
										 error:(NSError * _Nullable __autoreleasing *)error {
	NSError *connectionError = nil;
	MADDatabaseConnection *databaseConnection = [lease newReadOnlyConnectionWithError:&connectionError];
	if (databaseConnection == nil) {
		if (!(self = [super init])) return nil;
		self.fastEnumerationObjects = [[NSMutableArray alloc] init];
		_verifiedLease = lease;
		if (_verifiedLock == nil) _verifiedLock = [[NSRecursiveLock alloc] init];
		NSError *failure = connectionError ?: MADVerifiedEnumeratorError([self class], -783, @"The verified row database could not be opened.");
		return [self initializationFailedWithError:failure callerError:error];
	}
	return [self initInternalWithDatabaseConnection:databaseConnection
											columns:columns
										 columnKeys:columnKeys
											  query:query
									  verifiedLease:lease
											  error:error];
}

- (nullable instancetype)initInternalWithDatabaseConnection:(MADDatabaseConnection *)databaseConnection
													columns:(NSDictionary <NSString *, MADDataColumn *> *)columns
												 columnKeys:(NSArray <NSString *> *)columnKeys
													  query:(MADQuery *)query
											  verifiedLease:(nullable id<MADVerifiedRowLease>)lease
													  error:(NSError * _Nullable __autoreleasing *)error {
	if (self = [super init]) {

		NSMutableArray *fastEnumerationObjects = [[NSMutableArray alloc] init];
		self.fastEnumerationObjects = fastEnumerationObjects;
		_exhausted = NO;
		if (_verifiedLock == nil) _verifiedLock = [[NSRecursiveLock alloc] init];
		if (lease != nil) {
			_verifiedLease = lease;
		}

		MADDatabaseSqlite3 *database = [[MADDatabaseSqlite3 alloc] init];
		[database setDatabaseConnection:databaseConnection];
		NSError *openError = nil;
		if (![database openDatabaseReadOnlyWithError: &openError]) {
			NSError *failure = openError ?: [self errorForCode:-783 message:NSLocalizedString(@"The cached row database could not be opened.", @"Error when the cached row database cannot be opened.")];
			return [self initializationFailedWithError:failure callerError:error];
		}
		self.databaseForQuery = database;

		// A truncated or partially written row database makes SQLite zero-fill
		// missing pages and report rows of SQL NULL.  Verify the physical file size
		// against the SQLite header before any row is acquired from it.
		NSURL *databaseURL = nil;
		if ([databaseConnection conformsToProtocol:@protocol(MADDatabaseConnectionsPropertiesURL)]) {
			databaseURL = ((id <MADDatabaseConnectionsPropertiesURL>)databaseConnection).databaseUrl;
		}
		NSError *integrityError = nil;
		if (![MADDatabaseSqlite3 verifyRowDatabaseFileIntegrity: (void *)self.databaseForQuery->_database
															url: databaseURL
														  error: &integrityError]) {
			NSError *failure = integrityError ?: [self errorForCode:-783 message:NSLocalizedString(@"The cached row database is damaged or incomplete.", @"Error when the cached row database file is inconsistent.")];
			return [self initializationFailedWithError:failure callerError:error];
		}

		_empty = columnKeys.count == 0 || columns.count == 0;
		if (!_empty) {
			self->_statement = NULL;
			NSError *queryError = nil;
			NSString *sql = [query getSql:&queryError];
			if (queryError != nil || sql.length == 0) {
				NSError *sqlError = queryError ?: [self errorForCode:-782 message:NSLocalizedString(@"The cached row query produced no SQL.", @"Error when the cached row query has no SQL text.")];
				return [self initializationFailedWithError:sqlError callerError:error];
			}
			char *queryString = sqlite3_mprintf("%s", sql.UTF8String);
			if (queryString == NULL) {
				NSError *memoryError = [self errorForCode:-782 message:NSLocalizedString(@"The cached row query could not be prepared.", @"Error when the cached row query cannot be allocated.")];
				return [self initializationFailedWithError:memoryError callerError:error];
			}
			int prepareResult = sqlite3_prepare_v2(self.databaseForQuery->_database, queryString, -1, &_statement, NULL);
			if (prepareResult != SQLITE_OK || _statement == NULL) {
				const char *detail = sqlite3_errmsg(self.databaseForQuery->_database);
				NSError *prepareError = [self errorForCode:-782
					message:[NSString stringWithFormat:@"The cached row query could not be prepared: %s", detail ?: sqlite3_errstr(prepareResult)]];
				sqlite3_free(queryString);
				return [self initializationFailedWithError:prepareError callerError:error];
			}
			sqlite3_free(queryString);
		}

		NSArray <NSString *> *retainedColumKeys = [[NSArray alloc] initWithArray:columnKeys];
		self.columnKeys = retainedColumKeys;

		NSDictionary *retainedColumns = [[NSDictionary alloc] initWithDictionary:columns];
		self.columns = retainedColumns;

		if (_verifiedLease != nil) {
			if (!_verifiedLease.isValid) {
				NSError *failure = _verifiedLease.failureError ?: MADVerifiedEnumeratorError([self class], -790, @"The verified result was invalidated before enumeration began.");
				return [self initializationFailedWithError:failure callerError:error];
			}
			__weak MADDataTableObjectEnumerator *weakSelf = self;
			[_verifiedLease setCancellationHandler:^{
				MADDataTableObjectEnumerator *strongSelf = weakSelf;
				if (strongSelf != nil) [strongSelf handleVerifiedLeaseInvalidation];
			}];
			if (!_verifiedLease.isValid) {
				NSError *failure = _verifiedLease.failureError ?: MADVerifiedEnumeratorError([self class], -790, @"The verified result was invalidated before enumeration began.");
				return [self initializationFailedWithError:failure callerError:error];
			}
		}
	}
	return self;
}

- (instancetype)initWithError:(NSError *)failure {
	if (self = [super init]) {
		_verifiedLock = [[NSRecursiveLock alloc] init];
		_fastEnumerationObjects = [[NSMutableArray alloc] init];
		_error = [failure copy];
		_empty = YES;
		_exhausted = YES;
		_statement = NULL;
	}
	return self;
}

- (void)close {
	[self closeUnderNoLock];
}

- (NSArray *)allObjects {
	NSMutableArray *results = [[NSMutableArray alloc] init];
	id object = nil;
	while ((object = [self nextObject]) != nil) {
		[results addObject: object];
	}
	return results;
}

- (id)nextObject {
	id<MADVerifiedRowLease> lease = nil;
	NSRecursiveLock *readerLock = _verifiedLock;
	[_verifiedLock lock];
	if (_empty || _exhausted || _statement == NULL) {
		[_verifiedLock unlock];
		return nil;
	}
	lease = _verifiedLease;
	[_verifiedLock unlock];
	if (lease != nil && ![self revalidateVerifiedLeaseOutsideReaderLock:lease error:NULL]) {
		return nil;
	}
	id result = nil;
	[_verifiedLock lock];
	@try {
		if (_empty || _exhausted || _statement == NULL) return nil;
		if (lease != nil) {
			if (_verifiedLease != lease || !lease.isValid) return nil;
		}
		MADVerifiedRowAccessRunTestInterlock(@"enumerator_next_locked");
		if (lease != nil && (_verifiedLease != lease || !lease.isValid)) {
			NSError *failure = lease.failureError ?: MADVerifiedEnumeratorError([self class], -790, @"The verified result was invalidated while reading rows.");
			[self markVerifiedInvalidWithError:failure];
			return nil;
		}
		int stepResult = sqlite3_step(_statement);
		if (stepResult == SQLITE_ROW) {
			NSError *rowError = nil;
			NSDictionary *row = [self currentObjectWithError:&rowError];
			if (row == nil) {
				self.error = rowError ?: [self errorForCode:-784 message:NSLocalizedString(@"The cached row could not be read.", @"Error when a cached row cannot be converted.")];
				_exhausted = YES;
				sqlite3_reset(_statement);
				result = nil;
			} else {
				result = row;
			}
			return result;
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
		if (_empty) {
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

	if (_statement == NULL || _empty) {
		state->state = 2;
		return 0;
	}
	if (state->state == 0) {
		state->state = 1;
		state->mutationsPtr = &state->extra[0];
		state->itemsPtr = stackbuf;
		if (_statement == NULL || _empty) {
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
		[self.fastEnumerationObjects removeAllObjects];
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
	return (id)[self currentObjectWithError:NULL];
}

- (nullable NSDictionary *)currentObjectWithError:(NSError * _Nullable __autoreleasing *)error {
	//os_log_debug(GetSqlite3Log(), "Getting current object");
	NSMutableDictionary *currentObject = [[NSMutableDictionary alloc] initWithCapacity:_columns.count];
	int columnCount = sqlite3_column_count(_statement);
	int rowidColumn = (int)_columnKeys.count;
	if (rowidColumn >= 0 && rowidColumn < columnCount) {
		// The query projects rowid as the explicit column after the selected keys;
		// read the signed 64-bit value at that validated position before the key
		// fields so a column literally named MADIdentifierROWID keeps its value.
		NSNumber *rowid = [[NSNumber alloc] initWithLongLong: sqlite3_column_int64(_statement, rowidColumn)];
		[currentObject setValue:rowid forKey:MADIdentifierROWID];
		rowid = nil;
	}
	int columnCounter = 0;
	for (NSString *key in _columnKeys) {
		MADDataColumn *dataColumn = [_columns objectForKey:key];
		if (dataColumn == nil) {
			if (error != NULL) *error = [self errorForCode:-785 message:NSLocalizedString(@"The cached row column metadata is missing.", @"Error when a cached row column has no metadata.")];
			return nil;
		}
		NSError *columnFailure = nil;
		BOOL unrepresentable = NO;
		@autoreleasepool {
			NSError *valueError = nil;
			__kindof NSObject <NSCopying, NSSecureCoding> *columnValue = [MADDatabaseSqlite3 databaseResultValue:_statement
																												columnNumber:columnCounter
																													dataType:dataColumn.type
																													   error:&valueError];
			if (valueError != nil || columnValue == nil) {
				columnFailure = valueError ?: MADObjectEnumeratorValueError(dataColumn.identifier ?: key);
			} else if (MADObjectEnumeratorValueIsUnrepresentable(columnValue, dataColumn.type)) {
				unrepresentable = YES;
			} else {
				[currentObject setValue:columnValue forKey:dataColumn.identifier];
			}
		}
		if (columnFailure != nil || unrepresentable) {
			if (error != NULL) {
				*error = columnFailure ?: MADObjectEnumeratorValueError(dataColumn.identifier ?: key);
			}
			return nil;
		}
		columnCounter++;
	}
	//os_log_debug(GetSqlite3Log(), "Current object: %@", currentObject);
	return currentObject;
}

@end
