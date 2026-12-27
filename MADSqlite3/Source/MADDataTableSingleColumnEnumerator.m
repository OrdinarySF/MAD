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

#import <MADFoundation/madlog.h>

@interface MADDataTableSingleColumnEnumerator ()

@property (nonatomic, strong) NSDictionary <NSString *, MADDataColumn *> *columns;
@property (nonatomic, strong) NSArray <NSString *> *columnKeys;

@property (nonatomic, strong, nullable) MADDatabaseSqlite3 *databaseForQuery;
@property (nonatomic, strong) NSMutableArray *fastEnumerationObjects;
@property (nonatomic, readwrite, copy, nullable) NSError *error;

@end

@implementation MADDataTableSingleColumnEnumerator {
	sqlite3_stmt *_statement;
	BOOL _empty;
	BOOL _broken;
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

- (instancetype)initWithDatabaseConnection:(MADDatabaseConnection *)databaseConnection
								   columns:(NSDictionary <NSString *, MADDataColumn *> *)columns
								columnKeys:(NSArray <NSString *> *)columnKeys
									 query:(MADQuery *)query {
	if (self = [super init]) {
		NSMutableArray *fastEnumerationObjects = [[NSMutableArray alloc] init];
		self.fastEnumerationObjects = fastEnumerationObjects;
		_broken = NO;
		_exhausted = NO;
		_empty = columnKeys.count == 0;

		MADDatabaseSqlite3 *database = [[MADDatabaseSqlite3 alloc] init];
		[database setDatabaseConnection:databaseConnection];
		NSError *openError = nil;
		if (![database openDatabaseReadOnlyWithError: &openError]) {
			self.error = openError ?: [self errorForCode:-783 message:NSLocalizedString(@"The cached row database could not be opened.", @"Error when the cached row database cannot be opened.")];
			self.databaseForQuery = nil;
			_broken = YES;
			_empty = YES;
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
	}
	return self;
}

- (instancetype)initWithError:(NSError *)failure {
	if (self = [super init]) {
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
	if (!_empty && !_broken) {
		id object = nil;
		while ((object = [self nextObject]) != nil) {
			[results addObject:object];
		}
	}
	return results;
}

- (id)nextObject {
	if (_empty || _broken || _exhausted || _statement == NULL) return nil;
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
