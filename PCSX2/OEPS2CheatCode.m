#import "OEPS2CheatCode.h"

static BOOL IsHex(NSString *s, NSUInteger minLength, NSUInteger maxLength)
{
	if (s.length < minLength || s.length > maxLength) {
		return NO;
	}
	NSCharacterSet *nonHex = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF"] invertedSet];
	return [s rangeOfCharacterFromSet:nonHex].location == NSNotFound;
}

/// A pnach `patch=place,cpu,address,type,value` line, checked against what the engine's parser
/// (Patch::PatchFunc::patch) accepts. Returns it without whitespace and with the names in the case
/// the engine needs, or nil.
static NSString *NormalizedPatchLine(NSString *line)
{
	NSString *compact = [[line componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet] componentsJoinedByString:@""];
	NSRange equals = [compact rangeOfString:@"="];
	if (equals.location == NSNotFound || [[compact substringToIndex:equals.location] caseInsensitiveCompare:@"patch"] != NSOrderedSame) {
		return nil;
	}
	NSArray<NSString *> *fields = [[compact substringFromIndex:NSMaxRange(equals)] componentsSeparatedByString:@","];
	if (fields.count != 5) {
		return nil;
	}

	NSString *place = fields[0];
	NSString *cpu = fields[1].uppercaseString;
	NSString *address = fields[2];
	NSString *type = fields[3].lowercaseString;
	NSString *value = fields[4];

	if (![@[@"0", @"1", @"2", @"3"] containsObject:place] || ![@[@"EE", @"IOP"] containsObject:cpu] || !IsHex(address, 1, 8)) {
		return nil;
	}
	if ([type isEqualToString:@"bytes"]) {
		if (!IsHex(value, 2, NSUIntegerMax) || value.length % 2 != 0) {
			return nil;
		}
	} else if (![@[@"byte", @"short", @"word", @"double", @"extended", @"beshort", @"beword", @"bedouble"] containsObject:type] || !IsHex(value, 1, 16)) {
		return nil;
	}
	return [NSString stringWithFormat:@"patch=%@,%@,%@,%@,%@", place, cpu, address, type, value];
}

NSString *OEPS2PnachLinesForCheatCode(NSString *code)
{
	NSMutableArray<NSString *> *lines = [NSMutableArray array];
	NSCharacterSet *lineSeparators = [NSCharacterSet characterSetWithCharactersInString:@"\n\r+"];
	for (NSString *rawLine in [code componentsSeparatedByCharactersInSet:lineSeparators]) {
		NSString *line = rawLine;
		NSRange comment = [line rangeOfString:@"//"];
		if (comment.location != NSNotFound) {
			line = [line substringToIndex:comment.location];
		}
		line = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
		if (line.length == 0) {
			continue;
		}

		if ([line rangeOfString:@"="].location != NSNotFound) {
			NSString *patch = NormalizedPatchLine(line);
			if (patch == nil) {
				return nil;
			}
			[lines addObject:patch];
			continue;
		}

		NSMutableArray<NSString *> *words = [NSMutableArray array];
		for (NSString *word in [line componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet]) {
			if (word.length == 0) {
				continue;
			}
			if (!IsHex(word, 8, 8)) {
				return nil;
			}
			[words addObject:word.uppercaseString];
		}
		if (words.count % 2 != 0) {
			return nil;
		}
		for (NSUInteger i = 0; i < words.count; i += 2) {
			[lines addObject:[NSString stringWithFormat:@"patch=1,EE,%@,extended,%@", words[i], words[i + 1]]];
		}
	}
	return lines.count > 0 ? [lines componentsJoinedByString:@"\n"] : nil;
}
