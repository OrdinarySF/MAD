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

@interface MADDataTableObjectEnumerator ()

	@property (nonatomic, strong) NSDictionary <NSString *, MADDataColumn *> *columns;
	@property (nonatomic, strong) NSArray <NSString *> *columnKeys;

	@property (nonatomic, strong, nullable) MADDatabaseSqlite3 *databaseForQuery;
	@property (nonatomic, strong) NSMutableArray *fastEnumerationObjects;
	@property (nonatomic, readwrite, copy, nullable) NSError *error;

- (nullable instancetype)initializationFailedWithError:(NSError *)failure
											callerError:(NSError * _Nullable __autoreleasing *)error;

@end

@implementation MADDataTableObjectEnumerator {
	sqlite3_stmt *_statement;
	BOOL _empty;
	BOOL _exhausted;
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
	self.error = failure;
	_empty = YES;
	_exhausted = YES;
	if (error != NULL) {
		*error = failure;
		return nil;
	}
	// A caller that did not supply an error pointer still receives an empty
	// enumerator carrying the preparation failure instead of a silent nil.
	return self;
}

- (nullable instancetype)initWithDatabaseConnection:(MADDatabaseConnection *)databaseConnection
											columns:(NSDictionary <NSString *, MADDataColumn *> *)columns
										 columnKeys:(NSArray <NSString *> *)columnKeys
											  query:(MADQuery *)query
											  error:(NSError * _Nullable __autoreleasing *)error {
	if (self = [super init]) {

		NSMutableArray *fastEnumerationObjects = [[NSMutableArray alloc] init];
		self.fastEnumerationObjects = fastEnumerationObjects;
		_exhausted = NO;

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
	}
	return self;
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

- (instancetype)initWithError:(NSError *)failure {
	if (self = [super init]) {
		_fastEnumerationObjects = [[NSMutableArray alloc] init];
		_error = [failure copy];
		_empty = YES;
		_exhausted = YES;
		_statement = NULL;
	}
	return self;
}

- (void)close {
	if (_statement != NULL) {
		sqlite3_stmt *statement = _statement;
		_statement = NULL;
		int finalizeResult = sqlite3_finalize(statement);
		if (finalizeResult != SQLITE_OK && self.error == nil) {
			const char *detail = self.databaseForQuery != nil
				? sqlite3_errmsg(self.databaseForQuery->_database) : NULL;
			self.error = [self errorForCode:finalizeResult
				message:[NSString stringWithFormat:@"The cached row could not be read: %s", detail ?: sqlite3_errstr(finalizeResult)]];
		}
	}
	MADDatabaseSqlite3 *database = self.databaseForQuery;
	if (database != nil) {
		[database closeDatabaseConnectionIfOpen];
		self.databaseForQuery = nil;
	}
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
	if (_empty || _exhausted || _statement == NULL) return nil;
	int stepResult = sqlite3_step(_statement);
	if (stepResult == SQLITE_ROW) {
		NSError *rowError = nil;
		NSDictionary *row = [self currentObjectWithError:&rowError];
		if (row == nil) {
			self.error = rowError ?: [self errorForCode:-784 message:NSLocalizedString(@"The cached row could not be read.", @"Error when a cached row cannot be converted.")];
			_exhausted = YES;
			sqlite3_reset(_statement);
			return nil;
		}
		return row;
	}
	_exhausted = YES;
	if (stepResult != SQLITE_DONE) {
		const char *detail = self.databaseForQuery != nil
			? sqlite3_errmsg(self.databaseForQuery->_database) : NULL;
		self.error = [self errorForCode:stepResult
			message:[NSString stringWithFormat:@"The cached row could not be read: %s", detail ?: sqlite3_errstr(stepResult)]];
	}
	return nil;
}

- (NSUInteger)countByEnumeratingWithState:(NSFastEnumerationState *)state
								  objects:(id __unsafe_unretained *)stackbuf
									count:(NSUInteger)len {

	NSUInteger i = 0;
	int stepResult;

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
