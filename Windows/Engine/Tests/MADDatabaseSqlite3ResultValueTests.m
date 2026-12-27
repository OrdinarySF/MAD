//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADDatabaseSqlite3ResultValueTests.m
//  Linux/Tests
//
//  Ported from MADSqlite3Tests/MADDatabaseSqlite3ResultValueTests.m: coverage for
//  the two result-value factories on MADDatabaseSqlite3, driven against a real
//  in-memory sqlite3 database.  The untyped factory is the hot path every fast
//  table and enumerator read goes through; the cast factory is its declared-type
//  sibling.
//
//  One case is deliberately NOT exercised: the cast factory's text-family branches
//  call free() on the pointer sqlite3_column_text hands back, which belongs to the
//  statement -- calling them would corrupt the heap rather than fail a test.  See
//  docs/project/registers/BUGS.md.
//
//  MADDatabaseResultValue (MADSqlite3/Source/MADDatabaseResultValue.m) is a dead
//  near-copy of these two methods: the file is in no target's Sources phase, so the
//  class is in no binary and cannot be linked against.  Also recorded in docs/project/registers/BUGS.md.
//
//  The XCTest setUp/tearDown pair is per-test fixture helpers here.  A fixture that
//  cannot be built fails its test and stops it there, rather than letting every
//  assertion below dereference a NULL statement.
//

#import "MADTestSupport.h"

#import <MADFoundation/MADDataType.h>
#import <Foundation/NSDecimalNumber.h>
#import <MADSqlite3/MADDatabaseSqlite3.h>
#import <MADSqlite3/sqlite3.h>

#import <math.h>

#pragma mark - Fixture

// The Xcode suite's -setUp: an in-memory database with one row of every column
// type the factories branch on, already stepped to that row.
typedef struct {
	sqlite3 *database;
	sqlite3_stmt *statement;
} MADResultValueFixture;

static BOOL MADResultValueFixtureOpen(MADResultValueFixture *fixture) {
	fixture->database = NULL;
	fixture->statement = NULL;
	if (sqlite3_open(":memory:", &fixture->database) != SQLITE_OK) {
		return NO;
	}
	if (sqlite3_exec(fixture->database,
					 "CREATE TABLE t (i INTEGER, r REAL, s TEXT, b BLOB, n TEXT);"
					 "INSERT INTO t VALUES (42, 1.5, 'hello', x'0102', NULL);",
					 NULL, NULL, NULL) != SQLITE_OK) {
		return NO;
	}
	if (sqlite3_prepare_v2(fixture->database, "SELECT i, r, s, b, n FROM t", -1, &fixture->statement, NULL) != SQLITE_OK) {
		return NO;
	}
	return sqlite3_step(fixture->statement) == SQLITE_ROW;
}

static void MADResultValueFixtureClose(MADResultValueFixture *fixture) {
	sqlite3_finalize(fixture->statement);
	fixture->statement = NULL;
	sqlite3_close(fixture->database);
	fixture->database = NULL;
}

#pragma mark - Untyped factory (the hot path)

static void testUntypedFactoryMapsEverySqliteColumnType(void) {
	MADResultValueFixture fixture;
	MAD_PASS(MADResultValueFixtureOpen(&fixture), "the in-memory database with one mixed row is available");
	if (fixture.statement == NULL) {
		return;
	}

	NSObject *integer = [MADDatabaseSqlite3 databaseResultValue:fixture.statement columnNumber:0];
	MAD_PASS([integer isKindOfClass:[NSNumber class]], "the integer column is a number");
	MAD_PASS_EQUAL(integer, @42, "the integer column's value");

	NSObject *real = [MADDatabaseSqlite3 databaseResultValue:fixture.statement columnNumber:1];
	MAD_PASS([real isKindOfClass:[NSNumber class]], "the real column is a number");
	MAD_PASS(fabs([(NSNumber *)real doubleValue] - 1.5) < 0.0001, "the real column's value");

	NSObject *text = [MADDatabaseSqlite3 databaseResultValue:fixture.statement columnNumber:2];
	MAD_PASS([text isKindOfClass:[NSString class]], "the text column is a string");
	MAD_PASS_EQUAL(text, @"hello", "the text column's value");

	NSObject *blob = [MADDatabaseSqlite3 databaseResultValue:fixture.statement columnNumber:3];
	MAD_PASS([blob isKindOfClass:[NSData class]], "the blob column is data");
	MAD_PASS(((NSData *)blob).length == (NSUInteger)2, "the blob column's length");

	NSObject *null = [MADDatabaseSqlite3 databaseResultValue:fixture.statement columnNumber:4];
	MAD_PASS_EQUAL(null, [NSNull null], "the null column is NSNull");

	MADResultValueFixtureClose(&fixture);
}

#pragma mark - Declared-type factory, numeric and blob branches

static void testCastFactoryMapsTheNumericFamily(void) {
	MADResultValueFixture fixture;
	MAD_PASS(MADResultValueFixtureOpen(&fixture), "the in-memory database with one mixed row is available");
	if (fixture.statement == NULL) {
		return;
	}

	NSNumber *integer = (NSNumber *)[MADDatabaseSqlite3 databaseResultValueCast:fixture.statement
																forColumnNumber:0
																	   withType:MADDataTypeInteger];
	MAD_PASS_EQUAL(integer, @42, "the declared integer's value");

	NSNumber *asLong = (NSNumber *)[MADDatabaseSqlite3 databaseResultValueCast:fixture.statement
															   forColumnNumber:0
																	  withType:MADDataTypeLong];
	MAD_PASS_EQUAL(asLong, @42, "the declared long's value");

	NSNumber *asShort = (NSNumber *)[MADDatabaseSqlite3 databaseResultValueCast:fixture.statement
																forColumnNumber:0
																	   withType:MADDataTypeShort];
	MAD_PASS(asShort.intValue == 42, "the declared short's value");

	NSNumber *real = (NSNumber *)[MADDatabaseSqlite3 databaseResultValueCast:fixture.statement
															 forColumnNumber:1
																	withType:MADDataTypeDouble];
	MAD_PASS(fabs(real.doubleValue - 1.5) < 0.0001, "the declared double's value");

	NSNumber *asDecimal = (NSNumber *)[MADDatabaseSqlite3 databaseResultValueCast:fixture.statement
																  forColumnNumber:1
																		 withType:MADDataTypeDecimal];
	MAD_PASS(fabs(asDecimal.doubleValue - 1.5) < 0.0001, "the declared decimal's value");

	MADResultValueFixtureClose(&fixture);
}

static void testCastFactoryReadsBlobs(void) {
	MADResultValueFixture fixture;
	MAD_PASS(MADResultValueFixtureOpen(&fixture), "the in-memory database with one mixed row is available");
	if (fixture.statement == NULL) {
		return;
	}

	NSData *blob = (NSData *)[MADDatabaseSqlite3 databaseResultValueCast:fixture.statement
														 forColumnNumber:3
																withType:MADDataTypeBlob];
	MAD_PASS([blob isKindOfClass:[NSData class]], "the declared blob is data");
	MAD_PASS(blob.length == (NSUInteger)2, "the declared blob's length");

	NSData *asImage = (NSData *)[MADDatabaseSqlite3 databaseResultValueCast:fixture.statement
															forColumnNumber:3
																   withType:MADDataTypeImage];
	MAD_PASS(asImage.length == (NSUInteger)2, "the declared image's length");

	MADResultValueFixtureClose(&fixture);
}

static void testCastFactoryAnswersNullForUnknownAndNullTypes(void) {
	MADResultValueFixture fixture;
	MAD_PASS(MADResultValueFixtureOpen(&fixture), "the in-memory database with one mixed row is available");
	if (fixture.statement == NULL) {
		return;
	}

	NSObject *unknown = [MADDatabaseSqlite3 databaseResultValueCast:fixture.statement
													forColumnNumber:2
														   withType:MADDataTypeUnknown];
	MAD_PASS_EQUAL(unknown, [NSNull null], "an unknown declared type is NSNull");

	NSObject *nullType = [MADDatabaseSqlite3 databaseResultValueCast:fixture.statement
													 forColumnNumber:4
															withType:MADDataTypeNull];
	MAD_PASS_EQUAL(nullType, [NSNull null], "a null declared type is NSNull");

	MADResultValueFixtureClose(&fixture);
}

#pragma mark - Declared-type factory, exact decimal

static void testCastFactoryReadsExactDecimalTextWithoutDoubleRounding(void) {
	sqlite3 *database = NULL;
	sqlite3_stmt *statement = NULL;
	MAD_PASS(sqlite3_open(":memory:", &database) == SQLITE_OK, "the in-memory database opens");
	MAD_PASS(sqlite3_exec(database,
		"CREATE TABLE d (v TEXT);"
		"INSERT INTO d VALUES ('1234567890123456789012345678.0123456789'), ('not-a-number');",
		NULL, NULL, NULL) == SQLITE_OK, "the decimal fixture inserts");
	MAD_PASS(sqlite3_prepare_v2(database, "SELECT v FROM d", -1, &statement, NULL) == SQLITE_OK, "the select prepares");
	MAD_PASS(sqlite3_step(statement) == SQLITE_ROW, "the first row is ready");
	NSObject *exact = (NSObject *)[MADDatabaseSqlite3 databaseResultValueCast:statement
															  forColumnNumber:0
																	 withType:MADDataTypeDecimal];
	MAD_PASS([exact isKindOfClass:[NSDecimalNumber class]], "exact decimal text becomes NSDecimalNumber");
	MAD_PASS_EQUAL(MADDecimalCanonicalString([(NSDecimalNumber *)exact stringValue]),
				   @"1234567890123456789012345678.0123456789", "the exact digits survive the cast");
	MAD_PASS(sqlite3_step(statement) == SQLITE_ROW, "the second row is ready");
	NSObject *malformed = (NSObject *)[MADDatabaseSqlite3 databaseResultValueCast:statement
																   forColumnNumber:0
																		  withType:MADDataTypeDecimal];
	MAD_PASS([malformed isKindOfClass:[NSString class]], "malformed decimal text must not become a number");
	MAD_PASS_EQUAL(malformed, @"not-a-number", "the malformed token is preserved");
	sqlite3_finalize(statement);
	sqlite3_close(database);
}

#pragma mark - Declared-type factory, date/time fall-through

static void testCastFactoryDateFamilyOnANonTextColumnAnswersNothing(void) {
	MADResultValueFixture fixture;
	MAD_PASS(MADResultValueFixtureOpen(&fixture), "the in-memory database with one mixed row is available");
	if (fixture.statement == NULL) {
		return;
	}

	// The date/time family falls to the default branch, which only answers when the
	// column actually holds text; on anything else the strong local stays nil.  The
	// header declares the return nonnull, so this documents the gap.
	NSObject *dateOnInteger = [MADDatabaseSqlite3 databaseResultValueCast:fixture.statement
														  forColumnNumber:0
																 withType:MADDataTypeDate];
	MAD_PASS(dateOnInteger == nil, "the date family on a non-text column answers nothing");

	MADResultValueFixtureClose(&fixture);
}


#pragma mark - Exact text and blob boundaries

static void testUntypedAndCastFactoriesPreserveEmbeddedNulTextEmptyBlobAndZeroBytes(void) {
	sqlite3 *database = NULL;
	sqlite3_stmt *statement = NULL;
	MAD_PASS(sqlite3_open(":memory:", &database) == SQLITE_OK, "in-memory database opens");
	MAD_PASS(sqlite3_exec(database,
		"CREATE TABLE v (s TEXT, e BLOB, b BLOB, n TEXT);", NULL, NULL, NULL) == SQLITE_OK,
		"exact-value table is created");
	MAD_PASS(sqlite3_prepare_v2(database,
		"INSERT INTO v VALUES (?, ?, ?, ?);", -1, &statement, NULL) == SQLITE_OK,
		"insert prepares");
	const char textBytes[] = {'A', '\0', 'B'};
	MAD_PASS(sqlite3_bind_text(statement, 1, textBytes, 3, SQLITE_TRANSIENT) == SQLITE_OK,
		"embedded NUL text binds");
	MAD_PASS(sqlite3_bind_blob(statement, 2, "", 0, SQLITE_TRANSIENT) == SQLITE_OK,
		"empty blob binds");
	const unsigned char blobBytes[] = {0x00, 0x01, 0x00, 0xFF, 0x00};
	MAD_PASS(sqlite3_bind_blob(statement, 3, blobBytes, 5, SQLITE_TRANSIENT) == SQLITE_OK,
		"zero-byte blob binds");
	MAD_PASS(sqlite3_bind_text(statement, 4, "", 0, SQLITE_TRANSIENT) == SQLITE_OK,
		"empty text binds");
	MAD_PASS(sqlite3_step(statement) == SQLITE_DONE, "exact-value row is inserted");
	sqlite3_finalize(statement);
	statement = NULL;
	MAD_PASS(sqlite3_prepare_v2(database, "SELECT s, e, b, n FROM v;", -1, &statement, NULL) == SQLITE_OK,
		"select prepares");
	MAD_PASS(sqlite3_step(statement) == SQLITE_ROW, "exact-value row is read");

	NSString *embedded = [MADDatabaseSqlite3 databaseResultValue:statement columnNumber:0];
	MAD_PASS([embedded isKindOfClass:[NSString class]], "embedded-NUL value is text");
	MAD_PASS_EQUAL(embedded, @"A\0B", "embedded-NUL value keeps all three characters");
	MAD_PASS(embedded.length == (NSUInteger)3, "embedded-NUL text has length three");

	NSData *empty = [MADDatabaseSqlite3 databaseResultValue:statement columnNumber:1];
	MAD_PASS([empty isKindOfClass:[NSData class]], "a zero-length blob is not SQL NULL");
	MAD_PASS(empty.length == (NSUInteger)0, "empty blob has length zero");

	NSData *zeroBytes = [MADDatabaseSqlite3 databaseResultValue:statement columnNumber:2];
	MAD_PASS([zeroBytes isKindOfClass:[NSData class]], "zero-byte blob is data");
	MAD_PASS_EQUAL(zeroBytes, [NSData dataWithBytes:blobBytes length:sizeof(blobBytes)],
		"zero-byte blob keeps its exact bytes");

	NSString *emptyText = [MADDatabaseSqlite3 databaseResultValue:statement columnNumber:3];
	MAD_PASS([emptyText isKindOfClass:[NSString class]], "empty text is a string");
	MAD_PASS_EQUAL(emptyText, @"", "empty text stays empty");

	NSString *castText = (NSString *)[MADDatabaseSqlite3 databaseResultValueCast:statement
																  forColumnNumber:0
																		 withType:MADDataTypeString];
	MAD_PASS_EQUAL(castText, embedded, "cast text keeps embedded NUL");
	NSData *castEmpty = (NSData *)[MADDatabaseSqlite3 databaseResultValueCast:statement
																forColumnNumber:1
																	 withType:MADDataTypeBlob];
	MAD_PASS([castEmpty isKindOfClass:[NSData class]], "cast empty blob is data");
	MAD_PASS(castEmpty.length == (NSUInteger)0, "cast empty blob has length zero");
	NSData *castZero = (NSData *)[MADDatabaseSqlite3 databaseResultValueCast:statement
															   forColumnNumber:2
																	withType:MADDataTypeBlob];
	MAD_PASS_EQUAL(castZero, zeroBytes, "cast zero-byte blob keeps exact bytes");
	sqlite3_finalize(statement);
	sqlite3_close(database);
}

static void testUntypedFactoryKeepsNullDistinctFromEmptyTextAndBlob(void) {
	sqlite3 *database = NULL;
	sqlite3_stmt *statement = NULL;
	MAD_PASS(sqlite3_open(":memory:", &database) == SQLITE_OK, "in-memory database opens");
	MAD_PASS(sqlite3_exec(database,
		"CREATE TABLE v (t TEXT, b BLOB); INSERT INTO v VALUES (NULL, NULL), ('', x'');",
		NULL, NULL, NULL) == SQLITE_OK, "NULL and empty fixture is created");
	MAD_PASS(sqlite3_prepare_v2(database, "SELECT t, b FROM v ORDER BY rowid;", -1, &statement, NULL) == SQLITE_OK,
		"select prepares");
	MAD_PASS(sqlite3_step(statement) == SQLITE_ROW, "NULL row is ready");
	MAD_PASS_EQUAL([MADDatabaseSqlite3 databaseResultValue:statement columnNumber:0], [NSNull null],
		"NULL text stays NSNull");
	MAD_PASS_EQUAL([MADDatabaseSqlite3 databaseResultValue:statement columnNumber:1], [NSNull null],
		"NULL blob stays NSNull");
	MAD_PASS(sqlite3_step(statement) == SQLITE_ROW, "empty row is ready");
	MAD_PASS_EQUAL([MADDatabaseSqlite3 databaseResultValue:statement columnNumber:0], @"",
		"empty text is not NULL");
	NSData *emptyBlob = [MADDatabaseSqlite3 databaseResultValue:statement columnNumber:1];
	MAD_PASS([emptyBlob isKindOfClass:[NSData class]], "empty blob is not NULL");
	MAD_PASS(emptyBlob.length == (NSUInteger)0, "empty blob has zero length");
	sqlite3_finalize(statement);
	sqlite3_close(database);
}

static void testErrorAwareDecoderDistinguishesNullEmptyAndFailedConversion(void) {
	sqlite3 *database = NULL;
	sqlite3_stmt *statement = NULL;
	MAD_PASS(sqlite3_open(":memory:", &database) == SQLITE_OK, "in-memory database opens");
	MAD_PASS(sqlite3_exec(database,
		"CREATE TABLE v (t TEXT, b BLOB);"
		"INSERT INTO v VALUES (NULL, NULL), ('', x''), ('A' || char(0) || 'B', x'000100FF00'), "
		"('Ünïcode 日本語', x'0102'), (CAST(X'FF' AS TEXT), x'03');",
		NULL, NULL, NULL) == SQLITE_OK, "error-aware decoder fixture is created");
	MAD_PASS(sqlite3_prepare_v2(database, "SELECT t, b FROM v ORDER BY rowid;", -1, &statement, NULL) == SQLITE_OK,
		"error-aware select prepares");
	NSError *error = nil;
	MAD_PASS(sqlite3_step(statement) == SQLITE_ROW, "NULL row is ready");
	MAD_PASS_EQUAL([MADDatabaseSqlite3 databaseResultValue:statement columnNumber:0 dataType:MADDataTypeUnknown error:&error], [NSNull null], "SQL NULL stays NSNull");
	MAD_PASS(error == nil, "SQL NULL has no error");
	MAD_PASS(sqlite3_step(statement) == SQLITE_ROW, "empty row is ready");
	MAD_PASS_EQUAL([MADDatabaseSqlite3 databaseResultValue:statement columnNumber:0 dataType:MADDataTypeUnknown error:&error], @"", "empty text stays empty");
	NSData *emptyBlob = [MADDatabaseSqlite3 databaseResultValue:statement columnNumber:1 dataType:MADDataTypeUnknown error:&error];
	MAD_PASS([emptyBlob isKindOfClass:[NSData class]] && [emptyBlob length] == (NSUInteger)0, "empty blob stays zero-length data");
	MAD_PASS(error == nil, "empty text and blob have no error");
	const unsigned char blobBytes[] = {0x00, 0x01, 0x00, 0xFF, 0x00};
	MAD_PASS(sqlite3_step(statement) == SQLITE_ROW, "embedded row is ready");
	NSString *embedded = [MADDatabaseSqlite3 databaseResultValue:statement columnNumber:0 dataType:MADDataTypeUnknown error:&error];
	MAD_PASS_EQUAL(embedded, @"A\0B", "embedded NUL text preserved");
	NSData *blob = [MADDatabaseSqlite3 databaseResultValue:statement columnNumber:1 dataType:MADDataTypeUnknown error:&error];
	MAD_PASS_EQUAL(blob, [NSData dataWithBytes:blobBytes length:sizeof(blobBytes)], "zero-byte blob preserved");
	MAD_PASS(error == nil, "valid values have no error");
	MAD_PASS(sqlite3_step(statement) == SQLITE_ROW, "unicode row is ready");
	MAD_PASS_EQUAL([MADDatabaseSqlite3 databaseResultValue:statement columnNumber:0 dataType:MADDataTypeUnknown error:&error], @"Ünïcode 日本語", "valid Unicode preserved");
	MAD_PASS(error == nil, "Unicode has no error");
	MAD_PASS(sqlite3_step(statement) == SQLITE_ROW, "invalid row is ready");
	error = nil;
	id invalidText = [MADDatabaseSqlite3 databaseResultValue:statement columnNumber:0 dataType:MADDataTypeUnknown error:&error];
	MAD_PASS(invalidText == nil, "invalid UTF-8 text is refused");
	MAD_PASS(error != nil && [error.domain isEqualToString:MADDatabaseSqlite3ErrorDomain]
			 && error.code == MADDatabaseSqlite3ErrorValueUnrepresentable, "invalid text reports a conversion error");
	error = nil;
	id validBlob = [MADDatabaseSqlite3 databaseResultValue:statement columnNumber:1 dataType:MADDataTypeUnknown error:&error];
	MAD_PASS_EQUAL(validBlob, [NSData dataWithBytes:"\x03" length:1], "a valid blob on the same row still decodes");
	MAD_PASS(error == nil, "a valid blob has no error");
	sqlite3_finalize(statement);
	sqlite3_close(database);
}


static void testErrorAwareDecoderRefusesStorageClassContradictingLogicalType(void) {
	sqlite3 *database = NULL;
	sqlite3_stmt *statement = NULL;
	NSError *error = nil;
	MAD_PASS(sqlite3_open(":memory:", &database) == SQLITE_OK, "in-memory database opens");
	MAD_PASS(sqlite3_exec(database,
		"CREATE TABLE v (d TEXT, n NUMERIC, i INTEGER, t TEXT, b BLOB, r REAL, dn REAL, di INTEGER, db BLOB, legacy NUMERIC);"
		"INSERT INTO v VALUES ('1250.00', 5, 42, 'Café', x'0102', 1.5, 1767225600.0, 1767225600, x'01', 1250.5);"
		"INSERT INTO v VALUES (NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL);",
		NULL, NULL, NULL) == SQLITE_OK, "typed rows created");
	MAD_PASS(sqlite3_prepare_v2(database, "SELECT d, n, i, t, b, r, dn, di, db, legacy FROM v ORDER BY rowid;", -1, &statement, NULL) == SQLITE_OK, "select prepares");
	MAD_PASS(sqlite3_step(statement) == SQLITE_ROW, "first row ready");

	// Canonical and historical representations that agree with the logical type.
	NSArray *accepted = @[
		@[@"decimal text", @0, @(MADDataTypeDecimal)],
		@[@"number integer", @1, @(MADDataTypeNumber)],
		@[@"integer cell", @2, @(MADDataTypeInteger)],
		@[@"string text", @3, @(MADDataTypeString)],
		@[@"blob cell", @4, @(MADDataTypeBlob)],
		@[@"real cell", @5, @(MADDataTypeDouble)],
		@[@"date epoch real", @6, @(MADDataTypeDate)],
		@[@"date epoch integer", @7, @(MADDataTypeDate)],
		@[@"legacy numeric decimal", @9, @(MADDataTypeDecimal)],
	];
	for (NSArray *entry in accepted) {
		NSString *label = entry[0];
		error = nil;
		id value = [MADDatabaseSqlite3 databaseResultValue: statement
											 columnNumber: [entry[1] intValue]
												  dataType: (MADDataType)[entry[2] intValue]
													 error: &error];
		MAD_PASS(value != nil && error == nil, "accepted storage class: %s", [label UTF8String]);
	}

	// A storage class that contradicts the logical column type is refused.
	NSArray *refused = @[
		@[@"decimal cell as integer", @0, @(MADDataTypeInteger)],
		@[@"text cell as blob", @3, @(MADDataTypeBlob)],
		@[@"blob cell as decimal", @4, @(MADDataTypeDecimal)],
		@[@"blob cell as date", @8, @(MADDataTypeDate)],
		@[@"real cell as integer", @5, @(MADDataTypeInteger)],
	];
	for (NSArray *entry in refused) {
		NSString *label = entry[0];
		error = nil;
		id value = [MADDatabaseSqlite3 databaseResultValue: statement
											 columnNumber: [entry[1] intValue]
												  dataType: (MADDataType)[entry[2] intValue]
													 error: &error];
		(void)value; MAD_PASS(value == nil && error != nil, "%s refuses", [label UTF8String]);
		MAD_PASS([error.domain isEqualToString:MADDatabaseSqlite3ErrorDomain] && error.code == MADDatabaseSqlite3ErrorValueUnrepresentable, "%s conversion error", [label UTF8String]);
	}

	// SQL NULL is valid for every logical type.
	MAD_PASS(sqlite3_step(statement) == SQLITE_ROW, "null row ready");
	for (NSNumber *type in @[@(MADDataTypeDecimal), @(MADDataTypeInteger), @(MADDataTypeString), @(MADDataTypeBlob), @(MADDataTypeDate)]) {
		error = nil;
		id value = [MADDatabaseSqlite3 databaseResultValue: statement
											 columnNumber: 4
												  dataType: (MADDataType)type.intValue
													 error: &error];
		MAD_PASS_EQUAL(value, [NSNull null], "NULL accepted for any logical type"); MAD_PASS(error == nil, "NULL has no error");
	}
	sqlite3_finalize(statement);
	sqlite3_close(database);
}

static void testVerifyResultTableSchemaChecksIdentityColumnsOrderAndDeclaredTypes(void) {
	sqlite3 *database = NULL;
	MAD_PASS(sqlite3_open(":memory:", &database) == SQLITE_OK, "in-memory schema database opens");
	MAD_PASS(sqlite3_exec(database,
		"CREATE TABLE t42 (\"c1\" TEXT, \"c2\" INTEGER, \"c3\" TEXT MAD_DECIMAL, \"c4\" NUMERIC, \"c5\" NONE);"
		"CREATE TABLE hist (\"a\" NUMERIC, \"b\" TEXT, \"c\" TEXT MAD_DECIMAL);"
		"CREATE TABLE realcols (\"f\" REAL, \"d\" REAL);"
		"CREATE VIEW tview AS SELECT c1, c2 FROM t42;",
		NULL, NULL, NULL) == SQLITE_OK, "schema fixture created");
	NSArray *names = @[@"c1", @"c2", @"c3", @"c4", @"c5"];
	NSArray *types = @[@(MADDataTypeString), @(MADDataTypeInteger), @(MADDataTypeDecimal), @(MADDataTypeNumber), @(MADDataTypeBlob)];
	NSError *error = nil;
	BOOL ok = [MADDatabaseSqlite3 verifyResultTableSchema:(void *)database tableName:@"t42"
											  columnNames:names logicalColumnTypes:types error:&error];
	MAD_PASS(ok && error == nil, "schema check succeeds: %s", [[error description] UTF8String]);
	error = nil;
	ok = [MADDatabaseSqlite3 verifyResultTableSchema:(void *)database tableName:@"hist"
										 columnNames:@[@"a", @"b", @"c"]
								  logicalColumnTypes:@[@(MADDataTypeDecimal), @(MADDataTypeDecimal), @(MADDataTypeDecimal)]
											  error:&error];
	MAD_PASS(ok && error == nil, "historical decimal declarations accepted: %s", [[error description] UTF8String]);
	error = nil;
	ok = [MADDatabaseSqlite3 verifyResultTableSchema:(void *)database tableName:@"realcols"
										 columnNames:@[@"f", @"d"]
								  logicalColumnTypes:@[@(MADDataTypeFloat), @(MADDataTypeDouble)]
											  error:&error];
	MAD_PASS(ok && error == nil, "float/double declarations accepted: %s", [[error description] UTF8String]);
	struct { NSString *label; NSString *table; NSArray *names; NSArray *types; NSInteger code; NSString *reason; } bad[] = {
		{@"missing table", @"absent", names, types, MADDatabaseSqlite3ErrorExecuteFailed, @"no such table: absent"},
		{@"missing column", @"t42", @[@"c1", @"c2", @"c3", @"c4"], @[@(MADDataTypeString), @(MADDataTypeInteger), @(MADDataTypeDecimal), @(MADDataTypeNumber)], MADDatabaseSqlite3ErrorRowSchemaMismatch, @"columns"},
		{@"unexpected column", @"t42", @[@"c1", @"c2", @"c3", @"c4", @"c5", @"c6"], [types arrayByAddingObject:@(MADDataTypeString)], MADDatabaseSqlite3ErrorRowSchemaMismatch, @"columns"},
		{@"wrong order", @"t42", @[@"c2", @"c1", @"c3", @"c4", @"c5"], @[@(MADDataTypeInteger), @(MADDataTypeString), @(MADDataTypeDecimal), @(MADDataTypeNumber), @(MADDataTypeBlob)], MADDatabaseSqlite3ErrorRowSchemaMismatch, @"column 1"},
		{@"declared type contradiction", @"t42", names, @[@(MADDataTypeString), @(MADDataTypeString), @(MADDataTypeDecimal), @(MADDataTypeNumber), @(MADDataTypeBlob)], MADDatabaseSqlite3ErrorRowSchemaMismatch, @"requires TEXT"},
		{@"view instead of table", @"tview", @[@"c1", @"c2"], @[@(MADDataTypeString), @(MADDataTypeInteger)], MADDatabaseSqlite3ErrorRowSchemaMismatch, @"not an ordinary table"},
		{@"mismatched logical list", @"t42", names, @[@(MADDataTypeString)], MADDatabaseSqlite3ErrorRowSchemaMismatch, @"type list disagree"},
	};
	for (size_t index = 0; index < sizeof(bad) / sizeof(bad[0]); index++) {
		error = nil;
		ok = [MADDatabaseSqlite3 verifyResultTableSchema:(void *)database tableName:bad[index].table
											 columnNames:bad[index].names logicalColumnTypes:bad[index].types error:&error];
		MAD_PASS(!ok && error != nil, "%s refuses", [bad[index].label UTF8String]);
		MAD_PASS(error != nil && [error.domain isEqualToString:MADDatabaseSqlite3ErrorDomain] && error.code == bad[index].code,
				 "%s error classification", [bad[index].label UTF8String]);
		NSString *reason = error.userInfo[NSLocalizedFailureReasonErrorKey] ?: error.localizedDescription ?: @"";
		MAD_PASS([reason rangeOfString:bad[index].reason].location != NSNotFound, "%s reason: %s",
				 [bad[index].label UTF8String], [reason UTF8String]);
	}
	sqlite3_close(database);
}

static void testVerifyResultTableSchemaRefusesNonRowidGeneratedAndHiddenPhysicalSchemas(void) {
	sqlite3 *database = NULL;
	MAD_PASS(sqlite3_open(":memory:", &database) == SQLITE_OK, "in-memory non-rowid schema database opens");
	MAD_PASS(sqlite3_exec(database,
		"CREATE TABLE ordinary_pk (\"c1\" INTEGER PRIMARY KEY, \"c2\" TEXT, \"c3\" TEXT);"
		"CREATE TABLE ordinary_str (\"c1\" TEXT, \"c2\" INTEGER, \"c3\" NUMERIC);"
		"CREATE TABLE strict_t (\"c1\" TEXT, \"c2\" INTEGER) STRICT;"
		"CREATE TABLE zero_hist (\"c1\" TEXT, \"c2\" TEXT);"
		"CREATE TABLE wr (\"c1\" TEXT PRIMARY KEY, \"c2\" INTEGER) WITHOUT ROWID;"
		"CREATE TABLE gen_v (\"c1\" TEXT, \"c2\" TEXT, \"g\" INTEGER GENERATED ALWAYS AS (1) VIRTUAL);"
		"CREATE TABLE gen_s (\"c1\" TEXT, \"c2\" TEXT, \"g\" INTEGER GENERATED ALWAYS AS (1) STORED);"
		"CREATE TABLE gen_rowid (\"c1\" TEXT, \"c2\" TEXT, \"rowid\" INTEGER GENERATED ALWAYS AS (1) VIRTUAL);"
		"CREATE TABLE col_rowid (\"c1\" TEXT, \"c2\" TEXT, \"rowid\" TEXT);"
		"CREATE TABLE alias_upper (\"c1\" TEXT, \"c2\" TEXT, \"ROWID\" TEXT);"
		"CREATE TABLE alias_mixed (\"c1\" TEXT, \"c2\" TEXT, \"RoWiD\" TEXT);"
		"CREATE TABLE alias_under (\"c1\" TEXT, \"c2\" TEXT, \"_rowid_\" TEXT);"
		"CREATE TABLE alias_oid (\"c1\" TEXT, \"c2\" TEXT, \"oid\" TEXT);"
		"CREATE VIRTUAL TABLE fts_v USING fts5(c1, c2);",
		NULL, NULL, NULL) == SQLITE_OK, "non-rowid schema fixture created");

	struct { NSString *label; NSString *table; NSArray *names; NSArray *types; } accepted[] = {
		{@"ordinary integer primary key", @"ordinary_pk", @[@"c1", @"c2", @"c3"], @[@(MADDataTypeInteger), @(MADDataTypeString), @(MADDataTypeString)]},
		{@"ordinary table with historical decimal", @"ordinary_str", @[@"c1", @"c2", @"c3"], @[@(MADDataTypeString), @(MADDataTypeInteger), @(MADDataTypeDecimal)]},
		{@"strict ordinary rowid table", @"strict_t", @[@"c1", @"c2"], @[@(MADDataTypeString), @(MADDataTypeInteger)]},
		{@"zero-row historical table", @"zero_hist", @[@"c1", @"c2"], @[@(MADDataTypeString), @(MADDataTypeDecimal)]},
	};
	for (size_t index = 0; index < sizeof(accepted) / sizeof(accepted[0]); index++) {
		NSError *error = nil;
		BOOL ok = [MADDatabaseSqlite3 verifyResultTableSchema:(void *)database tableName:accepted[index].table
												  columnNames:accepted[index].names logicalColumnTypes:accepted[index].types error:&error];
		MAD_PASS(ok && error == nil, "accepted schema: %s", [accepted[index].label UTF8String]);
	}

	struct { NSString *label; NSString *table; NSArray *names; NSArray *types; NSString *reason; } refused[] = {
		{@"WITHOUT ROWID", @"wr", @[@"c1", @"c2"], @[@(MADDataTypeString), @(MADDataTypeInteger)], @"WITHOUT ROWID"},
		{@"generated virtual extra", @"gen_v", @[@"c1", @"c2"], @[@(MADDataTypeString), @(MADDataTypeString)], @"generated virtual"},
		{@"generated stored extra", @"gen_s", @[@"c1", @"c2"], @[@(MADDataTypeString), @(MADDataTypeString)], @"generated stored"},
		{@"generated rowid", @"gen_rowid", @[@"c1", @"c2"], @[@(MADDataTypeString), @(MADDataTypeString)], @"generated"},
		{@"explicit rowid", @"col_rowid", @[@"c1", @"c2", @"rowid"], @[@(MADDataTypeString), @(MADDataTypeString), @(MADDataTypeString)], @"shadows SQLite's rowid identity"},
		{@"explicit ROWID", @"alias_upper", @[@"c1", @"c2", @"ROWID"], @[@(MADDataTypeString), @(MADDataTypeString), @(MADDataTypeString)], @"shadows SQLite's rowid identity"},
		{@"explicit RoWiD", @"alias_mixed", @[@"c1", @"c2", @"RoWiD"], @[@(MADDataTypeString), @(MADDataTypeString), @(MADDataTypeString)], @"shadows SQLite's rowid identity"},
		{@"explicit _rowid_", @"alias_under", @[@"c1", @"c2", @"_rowid_"], @[@(MADDataTypeString), @(MADDataTypeString), @(MADDataTypeString)], @"shadows SQLite's rowid identity"},
		{@"explicit oid", @"alias_oid", @[@"c1", @"c2", @"oid"], @[@(MADDataTypeString), @(MADDataTypeString), @(MADDataTypeString)], @"shadows SQLite's rowid identity"},
		{@"virtual FTS5 table", @"fts_v", @[@"c1", @"c2"], @[@(MADDataTypeString), @(MADDataTypeString)], @"virtual tables are not supported"},
		{@"virtual table shadow", @"fts_v_data", @[], @[], @"shadow tables are not supported"},
	};
	for (size_t index = 0; index < sizeof(refused) / sizeof(refused[0]); index++) {
		NSError *error = nil;
		BOOL ok = [MADDatabaseSqlite3 verifyResultTableSchema:(void *)database tableName:refused[index].table
												  columnNames:refused[index].names logicalColumnTypes:refused[index].types error:&error];
		MAD_PASS(!ok && error != nil, "refused schema: %s", [refused[index].label UTF8String]);
		MAD_PASS(error != nil && [error.domain isEqualToString:MADDatabaseSqlite3ErrorDomain] && error.code == MADDatabaseSqlite3ErrorRowSchemaMismatch,
				 "refused schema classification: %s", [refused[index].label UTF8String]);
		NSString *reason = error.userInfo[NSLocalizedFailureReasonErrorKey] ?: error.localizedDescription ?: @"";
		MAD_PASS([reason rangeOfString:refused[index].reason].location != NSNotFound, "refused schema reason: %s: %s",
				 [refused[index].label UTF8String], [reason UTF8String]);
	}
	sqlite3_close(database);
}

MAD_TEST_MAIN("MADDatabaseSqlite3ResultValueTests",
	MAD_TEST(testUntypedFactoryMapsEverySqliteColumnType),
	MAD_TEST(testCastFactoryMapsTheNumericFamily),
	MAD_TEST(testCastFactoryReadsBlobs),
	MAD_TEST(testCastFactoryAnswersNullForUnknownAndNullTypes),
	MAD_TEST(testCastFactoryReadsExactDecimalTextWithoutDoubleRounding),
	MAD_TEST(testCastFactoryDateFamilyOnANonTextColumnAnswersNothing),
	MAD_TEST(testUntypedAndCastFactoriesPreserveEmbeddedNulTextEmptyBlobAndZeroBytes),
	MAD_TEST(testUntypedFactoryKeepsNullDistinctFromEmptyTextAndBlob),
	MAD_TEST(testErrorAwareDecoderDistinguishesNullEmptyAndFailedConversion),
	MAD_TEST(testErrorAwareDecoderRefusesStorageClassContradictingLogicalType),
	MAD_TEST(testVerifyResultTableSchemaChecksIdentityColumnsOrderAndDeclaredTypes),
	MAD_TEST(testVerifyResultTableSchemaRefusesNonRowidGeneratedAndHiddenPhysicalSchemas));
