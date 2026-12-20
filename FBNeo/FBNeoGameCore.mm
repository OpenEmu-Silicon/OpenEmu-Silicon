// Copyright (c) 2026, OpenEmu Team
// Author: Leonardo Kasperavičius
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions are met:
//     * Redistributions of source code must retain the above copyright
//       notice, this list of conditions and the following disclaimer.
//     * Redistributions in binary form must reproduce the above copyright
//       notice, this list of conditions and the following disclaimer in the
//       documentation and/or other materials provided with the distribution.
//     * Neither the name of the OpenEmu Team nor the
//       names of its contributors may be used to endorse or promote products
//       derived from this software without specific prior written permission.
//
// THIS SOFTWARE IS PROVIDED BY OpenEmu Team ''AS IS'' AND ANY
// EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
// WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
// DISCLAIMED. IN NO EVENT SHALL OpenEmu Team BE LIABLE FOR ANY
// DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
// (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
// LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND
// ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
// (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
// SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

#import "FBNeoGameCore.h"

#import <OpenEmuBase/OEAudioBuffer.h>
#import <OpenEmuBase/OEMemoryRegionDescriptor.h>
#import <OpenGL/gl.h>
#import <os/log.h>

#include "fbheadless.h"

#define RC_CLIENT_SUPPORTS_HASH 1
#include <rc_client.h>
#include <rc_consoles.h>
#import "OERetroAchievementsTransport.h"
#import "OERetroAchievementsBridge.h"

static os_log_t OE_CORE_LOG;

// FBNeo's support folders are exported globals in fbneo_headless.dylib
// (char[MAX_PATH], MAX_PATH = 260). Their defaults are relative paths such as
// "config/games/", which resolve against the helper's working directory and
// point nowhere, so EEPROM and per-game config saves were silently dropped.
#define FBNEO_MAX_PATH 260
extern char szAppEEPROMPath[FBNEO_MAX_PATH];
extern char szAppSamplesPath[FBNEO_MAX_PATH];
extern char szAppHiscorePath[FBNEO_MAX_PATH];
extern char szAppBlendPath[FBNEO_MAX_PATH];
extern char szAppHDDPath[FBNEO_MAX_PATH];

// FBNeo's driver list, also exported by the dylib (declared in src/burn/burn.h).
// Used only to ask which disk images a set needs, before the set is loaded.
extern "C" {
extern unsigned int nBurnDrvCount;
extern unsigned int nBurnDrvActive;
char *BurnDrvGetTextA(unsigned int i);
int BurnDrvGetHDDName(char **pszName, unsigned int i, int nAka);
}
#define FBNEO_DRV_NAME   0
#define FBNEO_DRV_PARENT 7

static void fbneo_set_support_path(char *dest, NSString *path)
{
    // FBNeo appends file names directly, so the path must end with a slash.
    const char *fs = [path stringByAppendingString:@"/"].fileSystemRepresentation;
    if (strlen(fs) >= FBNEO_MAX_PATH) {
        os_log_error(OE_CORE_LOG, "FBNeo support path too long, keeping default: %{public}s", fs);
        return;
    }
    strlcpy(dest, fs, FBNEO_MAX_PATH);
}

// FBNeo arcade achievement sets are authored against the flat main-RAM buffer
// (CpsRamFF for CPS, "68K RAM" for Neo Geo, etc.) that FBHeadlessReadAchievementMemory
// exposes — not the CPU hardware address space. The bridge gates this for
// ROM-readiness and shutdown.
static uint32_t fbneo_rc_read_memory(uint32_t address, uint8_t *buffer, uint32_t num_bytes, rc_client_t *client)
{
    return FBHeadlessReadAchievementMemory(address, buffer, num_bytes);
}

@implementation FBNeoGameCore
{
    uint32_t *_videoBuffer; // OpenEmu-provided frame buffer (the "hint")
    int _width;
    int _height;
    int _aspectX;
    int _aspectY;
    double _frameInterval;
    OERetroAchievementsBridge *_raBridge;
    NSMutableDictionary<NSString *, NSNumber *> *_cheatList; // code -> enabled
    int _cheatsBigEndian;                                    // main CPU multibyte order
}

+ (void)initialize
{
    OE_CORE_LOG = os_log_create("org.openemu.FBNeo", "");
}

- (instancetype)init
{
    if (self = [super init]) {
        _width = 384;
        _height = 224;
        _aspectX = 4;
        _aspectY = 3;
        _frameInterval = 60.0;
    }
    return self;
}

#pragma mark - Lifecycle

// Mirrors the MAME core's setBasePath: everything lives under
// ~/Library/Application Support/OpenEmu/FBNeo/<subfolder>.
- (void)setupSupportPaths
{
    NSString *base = self.supportDirectoryPath;
    if (base.length == 0)
        return;

    // EEPROM (.nv), per-game config (.ini), hiscore saves (.hi) and HDD diffs
    // all go to szAppEEPROMPath. FBNeo never creates it and fails silently
    // when it is missing, so create it here.
    NSString *nvram = [base stringByAppendingPathComponent:@"nvram"];
    NSError *dirError = nil;
    if (![NSFileManager.defaultManager createDirectoryAtPath:nvram withIntermediateDirectories:YES attributes:nil error:&dirError])
        os_log_error(OE_CORE_LOG, "could not create %{public}@: %{public}@", nvram, dirError.localizedDescription);

    fbneo_set_support_path(szAppEEPROMPath, nvram);
    fbneo_set_support_path(szAppSamplesPath, [base stringByAppendingPathComponent:@"samples"]);
    fbneo_set_support_path(szAppHiscorePath, [base stringByAppendingPathComponent:@"hiscore"]);
    fbneo_set_support_path(szAppBlendPath, [base stringByAppendingPathComponent:@"blend"]);
    fbneo_set_support_path(szAppHDDPath, [base stringByAppendingPathComponent:@"hdd"]);
}

// A few arcade sets (Killer Instinct, Killer Instinct 2) need a hard disk image
// (.chd) besides the ROM zip. FBNeo only looks for it in
// <support folder>/hdd/<set>/<disk>.chd (then the parent set's folder), never
// next to the zip. So before the set loads, find each disk the set needs next to
// the zip (<disk>.chd, or <disk>/<disk>.chd style folders named after the set or
// its parent) and link it into that folder. The user's files are never moved,
// copied or changed; only a link inside the core's own support folder is made.
// Returns the names of the disks the set needs but that could not be found.
- (NSArray<NSString *> *)linkDiskImagesForSet:(NSString *)shortName romDirectory:(NSString *)romDir
{
    NSMutableArray<NSString *> *missing = [NSMutableArray array];
    NSString *base = self.supportDirectoryPath;

    unsigned int index = 0;
    for (; index < nBurnDrvCount; index++) {
        nBurnDrvActive = index;
        const char *name = BurnDrvGetTextA(FBNEO_DRV_NAME);
        if (name != NULL && strcmp(name, shortName.UTF8String) == 0)
            break;
    }
    if (index >= nBurnDrvCount)
        return missing; // unknown set; the normal load reports that

    const char *parentC = BurnDrvGetTextA(FBNEO_DRV_PARENT);
    NSString *parent = (parentC != NULL && parentC[0] != 0) ? @(parentC) : nil;

    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *hddRoot = [base stringByAppendingPathComponent:@"hdd"];

    for (unsigned int d = 0; ; d++) {
        char *diskC = NULL;
        if (BurnDrvGetHDDName(&diskC, d, 0) != 0 || diskC == NULL)
            break;
        NSString *disk = @(diskC);

        NSMutableArray<NSString *> *setFolders = [NSMutableArray arrayWithObject:shortName];
        if (parent != nil)
            [setFolders addObject:parent];

        BOOL ready = NO;
        NSString *source = nil;
        for (NSString *ext in @[@".chd", @".img"]) {
            NSString *file = [disk stringByAppendingString:ext];
            // Already in the support folder (a real file the user placed there, or our link).
            for (NSString *folder in setFolders) {
                NSString *existing = [[hddRoot stringByAppendingPathComponent:folder] stringByAppendingPathComponent:file];
                if ([fm fileExistsAtPath:existing]) // follows links, so a dangling link is not "ready"
                    ready = YES;
            }
            if (ready) break;
            NSMutableArray<NSString *> *candidates = [NSMutableArray arrayWithObject:[romDir stringByAppendingPathComponent:file]];
            for (NSString *folder in setFolders)
                [candidates addObject:[[romDir stringByAppendingPathComponent:folder] stringByAppendingPathComponent:file]];
            for (NSString *candidate in candidates) {
                if ([fm fileExistsAtPath:candidate]) { source = candidate; break; }
            }
            if (source != nil) {
                NSString *destDir = [hddRoot stringByAppendingPathComponent:shortName];
                NSString *dest = [destDir stringByAppendingPathComponent:file];
                NSError *linkError = nil;
                [fm createDirectoryAtPath:destDir withIntermediateDirectories:YES attributes:nil error:nil];
                // Only ever replace one of our own links (a dangling or stale one), never a real file.
                if ([fm destinationOfSymbolicLinkAtPath:dest error:nil] != nil)
                    [fm removeItemAtPath:dest error:nil];
                if ([fm createSymbolicLinkAtPath:dest withDestinationPath:source error:&linkError]) {
                    os_log_info(OE_CORE_LOG, "linked disk image %{public}@ for %{public}@", source, shortName);
                    ready = YES;
                } else {
                    os_log_error(OE_CORE_LOG, "could not link %{public}@: %{public}@", source, linkError.localizedDescription);
                }
                break;
            }
        }
        if (!ready)
            [missing addObject:[disk stringByAppendingString:@".chd"]];
    }
    return missing;
}

- (BOOL)loadFileAtPath:(NSString *)path error:(NSError **)error
{
    FBHeadlessInit();

    NSString *romDir = [path stringByDeletingLastPathComponent];
    FBHeadlessSetRomPath(romDir.fileSystemRepresentation);
    [self setupSupportPaths];

    // FBNeo identifies a set by its short name (the zip filename without extension).
    NSString *shortName = [[path lastPathComponent] stringByDeletingPathExtension];
    os_log_info(OE_CORE_LOG, "loading FBNeo driver %{public}@ from %{public}@", shortName, romDir);

    NSArray<NSString *> *missingDisks = [self linkDiskImagesForSet:shortName romDirectory:romDir];

    if (FBHeadlessLoadDriver(shortName.UTF8String) != 0) {
        os_log_error(OE_CORE_LOG, "failed to load FBNeo driver %{public}@", shortName);
        if (error && missingDisks.count > 0) {
            *error = [NSError errorWithDomain:OEGameCoreErrorDomain code:OEGameCoreCouldNotLoadROMError userInfo:@{
                NSLocalizedDescriptionKey: @"Unable to load ROM.",
                NSLocalizedRecoverySuggestionErrorKey: [NSString stringWithFormat:@"\"%@\" also needs a disk image, and %@ was not found. Put %@ in the same folder as %@.zip. (The ROM files may also be incomplete.)", shortName, [missingDisks componentsJoinedByString:@", "], [missingDisks componentsJoinedByString:@", "], shortName],
            }];
        } else if (error) {
            *error = [NSError errorWithDomain:OEGameCoreErrorDomain code:OEGameCoreCouldNotLoadROMError userInfo:@{
                NSLocalizedDescriptionKey: @"Unable to load ROM.",
                NSLocalizedRecoverySuggestionErrorKey: [NSString stringWithFormat:@"\"%@\" is not a recognized FinalBurn Neo set, or required ROM files are missing. The ROMs must be from an FBNeo-compatible set.", shortName],
            }];
        }
        // Undo FBHeadlessInit so global state doesn't leak and a retry starts clean.
        FBHeadlessExit();
        return NO;
    }

    _width = FBHeadlessGetVideoWidth();
    _height = FBHeadlessGetVideoHeight();

    int fps = FBHeadlessGetFrameRate(); // frames * 100
    _frameInterval = fps > 0 ? fps / 100.0 : 60.0;

    _aspectX = FBHeadlessGetAspectX();
    _aspectY = FBHeadlessGetAspectY();
    if (_aspectX <= 0 || _aspectY <= 0) {
        _aspectX = _width;
        _aspectY = _height;
    }

    // Cache the main-CPU multibyte order for cheat writes (from the first RAM region).
    _cheatsBigEndian = 0;
    if (FBHeadlessGetMemoryRegionCount() > 0) {
        unsigned int rs = 0, rl = 0;
        int be = 0;
        FBHeadlessGetMemoryRegion(0, &rs, &rl, &be);
        _cheatsBigEndian = be;
    }

    // RAM is valid once the driver is initialized; arcade hashing uses the file name.
    _raBridge = [[OERetroAchievementsBridge alloc] initWithGameCore:self
                                                       memoryReader:fbneo_rc_read_memory
                                                          consoleID:RC_CONSOLE_ARCADE];
    [_raBridge startWithROMPath:path];
    [_raBridge markROMReady];

    return YES;
}

- (void)resetEmulation
{
    [_raBridge reset];
    FBHeadlessReset();
}

- (void)stopEmulation
{
    [_raBridge shutdown];
    _raBridge = nil;
    FBHeadlessExit();
    [super stopEmulation];
}

- (void)dealloc
{
    [_raBridge shutdown];
    _raBridge = nil;
}

- (void)executeFrame
{
    FBHeadlessRunFrame(1);

    [self applyCheats];

    const unsigned char *src = FBHeadlessGetVideoBuffer();
    if (src != NULL && _videoBuffer != NULL) {
        // Safe: OpenEmu allocates _videoBuffer via bufferSize/getVideoBufferWithHint in
        // setupEmulation, which runs only after loadFileAtPath has set _width/_height to the
        // driver's real size, so the destination is always sized for this copy.
        memcpy(_videoBuffer, src, (size_t)_width * (size_t)_height * 4);
    }

    int frames = FBHeadlessGetAudioFrames();
    const short *abuf = FBHeadlessGetAudioBuffer();
    if (frames > 0 && abuf != NULL) {
        id<OEAudioBuffer> buf = [self audioBufferAtIndex:0];
        [buf write:abuf maxLength:(NSUInteger)frames * 2 * sizeof(int16_t)];
    }

    [_raBridge doFrame];
}

- (NSTimeInterval)frameInterval
{
    return _frameInterval;
}

#pragma mark - Video

- (const void *)getVideoBufferWithHint:(void *)hint
{
    _videoBuffer = (uint32_t *)hint;
    return _videoBuffer;
}

- (OEIntSize)bufferSize
{
    return OEIntSizeMake(_width, _height);
}

- (OEIntRect)screenRect
{
    return OEIntRectMake(0, 0, _width, _height);
}

- (OEIntSize)aspectSize
{
    return OEIntSizeMake(_aspectX, _aspectY);
}

- (GLenum)pixelFormat
{
    return GL_BGRA;
}

- (GLenum)pixelType
{
    return GL_UNSIGNED_INT_8_8_8_8_REV;
}

#pragma mark - Audio

- (double)audioSampleRate
{
    return FBHeadlessGetAudioSampleRate();
}

- (NSUInteger)channelCount
{
    return 2;
}

#pragma mark - Save States

- (void)saveStateToFileAtPath:(NSString *)fileName completionHandler:(void (^)(BOOL, NSError *))block
{
    BOOL success = FBHeadlessSaveState(fileName.fileSystemRepresentation) == 0;
    if (success) {
        block(YES, nil);
    } else {
        block(NO, [NSError errorWithDomain:OEGameCoreErrorDomain code:OEGameCoreCouldNotSaveStateError userInfo:@{
            NSLocalizedDescriptionKey: @"Save state failed.",
            NSLocalizedRecoverySuggestionErrorKey: @"FinalBurn Neo could not write a save state for this game.",
        }]);
    }
}

- (void)loadStateFromFileAtPath:(NSString *)fileName completionHandler:(void (^)(BOOL, NSError *))block
{
    BOOL success = FBHeadlessLoadState(fileName.fileSystemRepresentation) == 0;
    if (success) {
        block(YES, nil);
    } else {
        block(NO, [NSError errorWithDomain:OEGameCoreErrorDomain code:OEGameCoreCouldNotLoadStateError userInfo:@{
            NSLocalizedDescriptionKey: @"Load state failed.",
            NSLocalizedRecoverySuggestionErrorKey: @"This save state could not be loaded, possibly because it was made with a different game or core version.",
        }]);
    }
}

#pragma mark - Input

// OEArcadeButton values (Up..Service, Configure) align with FBHeadlessButton; the
// fork maps them to the active driver's inputs. Service drives the test switch
// (settings menu) and Configure the separate service-credit input.
static_assert((int)OEArcadeButtonService == (int)FBHeadlessButtonService &&
              (int)OEArcadeUIConfigure == (int)FBHeadlessButtonConfigure,
              "OEArcadeButton and FBHeadlessButton must stay aligned");
- (void)setState:(BOOL)pressed ofButton:(OEArcadeButton)button forPlayer:(NSUInteger)player
{
    if (player == 0 || player > 4) {
        return;
    }
    if (button > OEArcadeUIConfigure) {
        return;
    }
    FBHeadlessSetInput((int)(player - 1), (int)button, pressed ? 1 : 0);
}

- (oneway void)didPushArcadeButton:(OEArcadeButton)button forPlayer:(NSUInteger)player
{
    [self setState:YES ofButton:button forPlayer:player];
}

- (oneway void)didReleaseArcadeButton:(OEArcadeButton)button forPlayer:(NSUInteger)player
{
    [self setState:NO ofButton:button forPlayer:player];
}

#pragma mark - DIP switches

// DIP switches travel as display-mode groups marked OEGameCoreDisplayModeDIPSwitchKey,
// which OpenEmu shows under "DIP Switches" in the game menu. Option names repeat
// across groups ("On", "Off"), so each mode name is a unique "<prefix><group>:<option>"
// id and the visible text goes in the title. FBNeo keeps the settings in the game's
// .ini, so OpenEmu must not store them as per-core preferences.
static NSString *const kDIPModePrefix = @"FBNeo DIP ";

- (NSArray<NSDictionary<NSString *, id> *> *)displayModes
{
    int groupCount = FBHeadlessGetDipGroupCount();
    if (groupCount <= 0) {
        return nil;
    }

    NSMutableArray *groups = [NSMutableArray arrayWithCapacity:groupCount];
    for (int g = 0; g < groupCount; g++) {
        const char *groupName = FBHeadlessGetDipGroupName(g);
        int optionCount = FBHeadlessGetDipOptionCount(g);
        int selected = FBHeadlessGetDipSelectedOption(g);
        NSString *prefKey = [NSString stringWithFormat:@"%@%d", kDIPModePrefix, g];

        NSMutableArray *options = [NSMutableArray arrayWithCapacity:optionCount];
        for (int o = 0; o < optionCount; o++) {
            const char *optionName = FBHeadlessGetDipOptionName(g, o);
            [options addObject:@{
                OEGameCoreDisplayModeNameKey: [NSString stringWithFormat:@"%@%d:%d", kDIPModePrefix, g, o],
                OEGameCoreDisplayModeTitleKey: @(optionName ?: ""),
                OEGameCoreDisplayModePrefKeyNameKey: prefKey,
                OEGameCoreDisplayModeStateKey: @(o == selected),
                OEGameCoreDisplayModeManualOnlyKey: @YES,
                OEGameCoreDisplayModeDisallowPrefSaveKey: @YES,
            }];
        }
        [groups addObject:@{
            OEGameCoreDisplayModeGroupNameKey: @(groupName ?: ""),
            OEGameCoreDisplayModeGroupItemsKey: options,
            OEGameCoreDisplayModeDIPSwitchKey: @YES,
        }];
    }
    return groups;
}

- (void)changeDisplayWithMode:(NSString *)displayMode
{
    if (![displayMode hasPrefix:kDIPModePrefix]) {
        return;
    }
    NSArray<NSString *> *parts = [[displayMode substringFromIndex:kDIPModePrefix.length] componentsSeparatedByString:@":"];
    if (parts.count != 2) {
        return;
    }
    if (FBHeadlessSetDipOption(parts[0].intValue, parts[1].intValue) != 0) {
        os_log_error(OE_CORE_LOG, "could not apply DIP switch %{public}@", displayMode);
    }
}

#pragma mark - Cheats

// Cheats operate on the same flat RAM map as achievements/search, so a value found
// in the search window can be written back by address. Codes are ADDRESS:VALUE hex
// (multi-part joined with '+'); the game overwrites RAM, so enabled codes are
// re-applied every frame.
- (void)setCheat:(NSString *)code setType:(NSString *)type setEnabled:(BOOL)enabled
{
    if (_cheatList == nil) {
        _cheatList = [NSMutableDictionary dictionary];
    }
    code = [code stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    code = [code stringByReplacingOccurrencesOfString:@" " withString:@""];
    code = [code stringByReplacingOccurrencesOfString:@"=" withString:@":"];
    if (enabled) {
        _cheatList[code] = @YES;
    } else {
        [_cheatList removeObjectForKey:code];
    }
}

- (void)applyCheats
{
    if (_cheatList.count == 0) {
        return;
    }
    int littleEndian = _cheatsBigEndian ? 0 : 1;
    for (NSString *key in _cheatList) {
        if (![_cheatList[key] boolValue]) {
            continue;
        }
        for (NSString *single in [key componentsSeparatedByString:@"+"]) {
            NSRange colon = [single rangeOfString:@":"];
            if (colon.location == NSNotFound) {
                continue;
            }
            unsigned int addr = 0, value = 0;
            if (![[NSScanner scannerWithString:[single substringToIndex:colon.location]] scanHexInt:&addr]) {
                continue;
            }
            NSString *valueStr = [single substringFromIndex:colon.location + 1];
            if (![[NSScanner scannerWithString:valueStr] scanHexInt:&value]) {
                continue;
            }
            int size = (int)((valueStr.length + 1) / 2);
            if (size < 1) size = 1;
            if (size > 4) size = 4;
            FBHeadlessWriteAchievementMemory(addr, value, size, littleEndian);
        }
    }
}

- (NSArray<OEMemoryRegionDescriptor *> *)readableMemoryRegions
{
    int count = FBHeadlessGetMemoryRegionCount();
    if (count <= 0) {
        return @[];
    }
    NSMutableArray<OEMemoryRegionDescriptor *> *result = [NSMutableArray arrayWithCapacity:count];
    for (int i = 0; i < count; i++) {
        unsigned int start = 0, length = 0;
        int bigEndian = 0;
        if (!FBHeadlessGetMemoryRegion(i, &start, &length, &bigEndian) || length == 0) {
            continue;
        }
        void *bytes = malloc(length);
        if (bytes == NULL) {
            continue;
        }
        FBHeadlessReadAchievementMemory(start, (unsigned char *)bytes, length);
        NSData *data = [NSData dataWithBytesNoCopy:bytes length:length freeWhenDone:YES];

        unsigned int maxAddress = start + length - 1;
        uint8_t addrBytes = (maxAddress > 0xFFFF) ? 4 : (maxAddress > 0xFF) ? 3 : 2;
        uint8_t minDataBytes = bigEndian ? 2 : 1;
        [result addObject:[OEMemoryRegionDescriptor descriptorWithName:@"RAM"
                                                               address:start
                                                          addressBytes:addrBytes
                                                          minDataBytes:minDataBytes
                                                                  data:data]];
    }
    return result;
}

#pragma mark - RetroAchievements

- (void)retroAchievementsIdle
{
    [_raBridge idle];
}

- (BOOL)canPauseRetroAchievementsHardcoreWithFramesRemaining:(uint32_t *)framesRemaining
{
    return _raBridge ? [_raBridge canPauseWithFramesRemaining:framesRemaining] : YES;
}

- (NSData *)retroAchievementsSerializedProgress
{
    return [_raBridge serializeProgress];
}

- (void)retroAchievementsDeserializeProgress:(NSData *)data
{
    [_raBridge deserializeProgress:data];
}

@end
