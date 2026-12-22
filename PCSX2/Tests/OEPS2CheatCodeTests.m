// Standalone test for OEPS2PnachLinesForCheatCode. Run with Scripts/test-ps2-cheat-code.sh.
#import "../OEPS2CheatCode.h"

static int failures = 0;
#define CHECK(cond, msg) do { if (!(cond)) { printf("FAIL: %s\n", msg); failures++; } else { printf("ok:   %s\n", msg); } } while (0)

static BOOL Converts(NSString *code, NSString *expected)
{
	NSString *got = OEPS2PnachLinesForCheatCode(code);
	if (![got isEqualToString:expected]) {
		printf("      got: %s\n", got ? got.UTF8String : "(nil)");
		return NO;
	}
	return YES;
}

int main(void)
{
	@autoreleasepool {
		CHECK(Converts(@"2032A4E4 00000063", @"patch=1,EE,2032A4E4,extended,00000063"),
			  "one raw pair becomes an extended line");
		CHECK(Converts(@"0032a4e4 000000ff", @"patch=1,EE,0032A4E4,extended,000000FF"),
			  "raw hex is uppercased");
		CHECK(Converts(@"1032A4E4 0000270F\n2032A4E8 00000063", @"patch=1,EE,1032A4E4,extended,0000270F\npatch=1,EE,2032A4E8,extended,00000063"),
			  "newline-separated pairs keep their order");
		CHECK(Converts(@"1032A4E4 0000270F+2032A4E8 00000063", @"patch=1,EE,1032A4E4,extended,0000270F\npatch=1,EE,2032A4E8,extended,00000063"),
			  "'+'-separated pairs, as cheat search stores them");
		CHECK(Converts(@"D0123456 0000FFFE 2032A4E8 00000063", @"patch=1,EE,D0123456,extended,0000FFFE\npatch=1,EE,2032A4E8,extended,00000063"),
			  "several pairs on one line (a conditional and its write)");
		CHECK(Converts(@"patch=1,EE,2032A4E4,word,00000063", @"patch=1,EE,2032A4E4,word,00000063"),
			  "a pnach line passes through");
		CHECK(Converts(@"  Patch = 0 , ee , 0010BC88 , Word , 48468800  // infinite health", @"patch=0,EE,0010BC88,word,48468800"),
			  "a pnach line is normalized and its comment dropped");
		CHECK(Converts(@"patch=1,IOP,00012345,bytes,DEADBEEF", @"patch=1,IOP,00012345,bytes,DEADBEEF"),
			  "IOP bytes patch passes through");
		CHECK(Converts(@"// header comment\n2032A4E4 00000063\n\n", @"patch=1,EE,2032A4E4,extended,00000063"),
			  "comment and blank lines are skipped");

		CHECK(OEPS2PnachLinesForCheatCode(@"") == nil, "empty code is rejected");
		CHECK(OEPS2PnachLinesForCheatCode(@"// only a comment") == nil, "a code with only comments is rejected");
		CHECK(OEPS2PnachLinesForCheatCode(@"2032A4E4") == nil, "an odd number of words is rejected");
		CHECK(OEPS2PnachLinesForCheatCode(@"2032A4E4 0063") == nil, "a short word is rejected");
		CHECK(OEPS2PnachLinesForCheatCode(@"0x2032A4E4 00000063") == nil, "a 0x prefix is rejected");
		CHECK(OEPS2PnachLinesForCheatCode(@"ABCD-EF01-23456") == nil, "an encrypted-looking code is rejected");
		CHECK(OEPS2PnachLinesForCheatCode(@"2032A4E4 00000063\nZZZZZZZZ 00000000") == nil,
			  "one bad line rejects the whole code");
		CHECK(OEPS2PnachLinesForCheatCode(@"patch=4,EE,2032A4E4,word,00000063") == nil, "an unknown place is rejected");
		CHECK(OEPS2PnachLinesForCheatCode(@"patch=1,VU,2032A4E4,word,00000063") == nil, "an unknown CPU is rejected");
		CHECK(OEPS2PnachLinesForCheatCode(@"patch=1,EE,2032A4E4,long,00000063") == nil, "an unknown type is rejected");
		CHECK(OEPS2PnachLinesForCheatCode(@"patch=1,EE,2032A4E4,word") == nil, "a short pnach line is rejected");
		CHECK(OEPS2PnachLinesForCheatCode(@"gsaspectratio=16:9") == nil, "other pnach commands are rejected");
		CHECK(OEPS2PnachLinesForCheatCode(@"[Group]\npatch=1,EE,2032A4E4,word,00000063") == nil,
			  "a group header cannot be smuggled in");
	}
	printf(failures ? "%d FAILED\n" : "all passed\n", failures);
	return failures ? 1 : 0;
}
