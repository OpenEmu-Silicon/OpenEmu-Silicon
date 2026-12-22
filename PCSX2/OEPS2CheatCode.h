#import <Foundation/Foundation.h>

#ifdef __cplusplus
extern "C" {
#endif

NS_ASSUME_NONNULL_BEGIN

/// Turns a cheat code as OpenEmu stores it into the engine's pnach lines, one per line.
///
/// A code is one or more lines, separated by newlines or '+'. Each line is either a pnach patch line
/// (`patch=1,EE,2032A4E4,extended,00000063`), passed on as is, or pairs of 8-hex-digit words
/// (`2032A4E4 00000063`), the raw (decrypted CodeBreaker / Action Replay) format, which becomes
/// `patch=1,EE,<address>,extended,<value>` and is applied every frame. Anything after `//` is a
/// comment. Returns nil if any line is neither, so a mistyped code is never applied in part.
/// Standalone (Foundation only) so it can be tested without the engine.
NSString *_Nullable OEPS2PnachLinesForCheatCode(NSString *code);

NS_ASSUME_NONNULL_END

#ifdef __cplusplus
}
#endif
