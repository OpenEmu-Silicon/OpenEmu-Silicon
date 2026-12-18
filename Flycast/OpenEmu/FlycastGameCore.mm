// Copyright (c) 2025, OpenEmu Team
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

// Rename macOS Carbon's RGBColor to avoid clash with Flycast's RGBColor
#define RGBColor __macOS_RGBColor
#import <Cocoa/Cocoa.h>
#undef RGBColor

#import "FlycastGameCore.h"
#import <OpenEmuBase/OERingBuffer.h>
#import <OpenEmuBase/OEGameCore.h>
#import <OpenEmuBase/OEMemoryRegionDescriptor.h>
#import <os/log.h>

#include "emulator.h"
#include "types.h"
#include "cfg/option.h"
#include "stdclass.h"
#include "hw/maple/maple_cfg.h"
#include "hw/maple/maple_devs.h"
#include "hw/pvr/Renderer_if.h"
#include "input/gamepad.h"
#include "input/gamepad_device.h"
#include "audio/audiostream.h"
#include "ui/gui.h"
#include "rend/gles/gles.h"
#include "hw/mem/addrspace.h"
#include "hw/sh4/sh4_mem.h"
#include "oslib/oslib.h"
#include "wsi/osx.h"
#include "cheats.h"

#define RC_CLIENT_SUPPORTS_HASH 1
#include <rc_client.h>
#include <rc_consoles.h>
#import "OERetroAchievementsTransport.h"
#import "OERetroAchievementsBridge.h"
#include "OEChdHashCDReader.h"

#include <OpenGL/gl3.h>
#include <mach/mach_time.h>
#include <sys/stat.h>
#include <atomic>

#define SAMPLERATE 44100
#define SIZESOUNDBUFFER (44100 / 60 * 4)

#pragma mark - OpenEmu Audio Backend

// Custom AudioBackend that writes samples to OpenEmu's ring buffer
class OpenEmuAudioBackend : public AudioBackend
{
    mach_timebase_info_data_t _tb;
    uint64_t _nextPushTime = 0;
    uint64_t _frameAheadTicks = 0; // one NTSC frame of lookahead in mach ticks

public:
    OpenEmuAudioBackend() : AudioBackend("openemu", "OpenEmu") {}

    bool init() override {
        mach_timebase_info(&_tb);
        _nextPushTime = 0;
        // Allow SH4 to run up to two NTSC frames (~33.4ms) ahead of real time
        // before sleeping. Two frames gives SH4 enough runway to complete a full
        // PVR render cycle and signal the render thread before the 60ms timeout
        // fires, fixing video slowdown and maple-bus polling gaps (#202).
        _frameAheadTicks = (uint64_t)NSEC_PER_SEC / 60 * 2 * _tb.denom / _tb.numer;
        return true;
    }

    u32 push(const void *data, u32 frames, bool wait) override
    {
        if (!_current) return frames;

        if (wait) {
            // Wall-clock throttle: pace the SH4 thread to real time using
            // mach_absolute_time rather than ring-buffer drain rate. The
            // previous ring-buffer approach (#203) ran ~8.8% fast on 48 kHz
            // hosts because CoreAudio drained the buffer faster than the
            // 44100 Hz math assumed (#202).
            //
            // Advance the deadline first, then sleep only if SH4 is more than
            // one NTSC frame ahead of real time. This gives VBlank a full
            // ~16.7ms window to fire before we block the SH4 thread.
            uint64_t batchNanos = (uint64_t)frames * NSEC_PER_SEC / SAMPLERATE;
            uint64_t batchTicks = batchNanos * _tb.denom / _tb.numer;

            uint64_t now = mach_absolute_time();

            // Reset after pauses, save-state loads, or the very first push.
            // 60ms slack = three PAL frames; matches the wider 2-frame lookahead
            // window so a brief CPU hiccup doesn't trigger a spurious clock reset.
            uint64_t maxSlipTicks = (uint64_t)(60 * NSEC_PER_MSEC) * _tb.denom / _tb.numer;
            if (_nextPushTime == 0 || now > _nextPushTime + maxSlipTicks)
                _nextPushTime = now;

            _nextPushTime += batchTicks;

            // Only sleep when SH4 is more than one NTSC frame ahead.
            if (_nextPushTime > now + _frameAheadTicks) {
                uint64_t sleepTicks = _nextPushTime - (now + _frameAheadTicks);
                uint64_t sleepNanos = sleepTicks * _tb.numer / _tb.denom;
                usleep((useconds_t)(sleepNanos / 1000));
            }
        }

        OERingBuffer *buf = [_current audioBufferAtIndex:0];
        [buf write:(const uint8_t *)data maxLength:(NSUInteger)(frames * 4)];
        return frames;
    }

    void term() override { _nextPushTime = 0; }
};

static OpenEmuAudioBackend openEmuAudioBackend;

#pragma mark -

@interface FlycastGameCore () <OEDCSystemResponderClient>
{
    NSString *_romPath;
    int _videoWidth;
    int _videoHeight;
    BOOL _isInitialized;
    BOOL _emuInitialized;
    double _frameInterval;
    OERetroAchievementsBridge *_raBridge;
    NSMutableDictionary<NSString *, NSNumber *> *_cheatList;

    // Multi-disc games come as a .m3u; Flycast boots the first disc and -setDisc: swaps the others in.
    NSArray<NSString *> *_discPaths;
    std::atomic<NSUInteger> _requestedDisc; // set by -setDisc: (any thread), taken by -executeFrame
    NSUInteger _discToInsert;               // the lid is open; insert this disc when the countdown ends
    int _framesUntilInsert;
}
@end

__weak FlycastGameCore *_current;

// Mirrors Flycast's own RA reader (Achievements::clientReadMemory): rcheevos addresses the
// 16 MB Dreamcast system RAM from 0; it lives at SH4 0x0C000000. Read through the SH4 bus.
static uint32_t flycast_rc_read_memory(uint32_t address, uint8_t *buffer,
                                       uint32_t num_bytes, rc_client_t *client)
{
    if (address + num_bytes > RAM_SIZE)
        return 0;
    address += 0x0C000000;
    switch (num_bytes)
    {
        case 1: *buffer = ReadMem8_nommu(address); break;
        case 2: *(u16 *)buffer = ReadMem16_nommu(address); break;
        case 4: *(u32 *)buffer = ReadMem32_nommu(address); break;
        default: return 0;
    }
    return num_bytes;
}

@implementation FlycastGameCore

#pragma mark - Lifecycle

- (id)init
{
    if (self = [super init]) {
        _videoWidth = 640;
        _videoHeight = 480;
        _isInitialized = NO;
        _frameInterval = 59.94;
        _cheatList = [[NSMutableDictionary alloc] init];
    }
    _current = self;
    return self;
}

- (void)dealloc
{
    [_raBridge shutdown];
    _raBridge = nil;

    _current = nil;
}

- (BOOL)loadFileAtPath:(NSString *)path error:(NSError **)error
{
    // A .m3u lists the discs of a multi-disc game; Flycast cannot read it, so boot the first disc.
    _discPaths = [path.pathExtension.lowercaseString isEqualToString:@"m3u"] ? [self discsInPlaylistAtPath:path] : @[ path ];
    if (_discPaths.count == 0) {
        if (error != nil)
            *error = [NSError errorWithDomain:OEGameCoreErrorDomain code:OEGameCoreCouldNotLoadROMError userInfo:@{
                NSLocalizedDescriptionKey : @"Unable to load ROM.",
                NSLocalizedRecoverySuggestionErrorKey : @"The .m3u playlist does not list any discs.",
            }];
        return NO;
    }
    _romPath = [_discPaths.firstObject copy];

    // Start the RA bridge now (login + disc hashing run off the ROM path, independent of
    // emulation state). markROMReady is deferred to -executeFrame, once the game has loaded
    // and Dreamcast RAM is mapped.
    _raBridge = [[OERetroAchievementsBridge alloc] initWithGameCore:self
                                                       memoryReader:flycast_rc_read_memory
                                                          consoleID:(uint32_t)RC_CONSOLE_DREAMCAST];
    [_raBridge startWithROMPath:path]; // rcheevos hashes a playlist's first disc itself
    [_raBridge setHashCDReader:&OEChdHashCDReader]; // rcheevos cannot open a CHD on its own

    return YES;
}

// The discs a .m3u lists, one path per line (relative to the playlist), as absolute paths.
- (NSArray<NSString *> *)discsInPlaylistAtPath:(NSString *)path
{
    NSString *playlist = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    NSString *folder = path.stringByDeletingLastPathComponent;
    NSMutableArray<NSString *> *discs = [NSMutableArray array];
    for (NSString *line in [playlist componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        NSString *entry = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (entry.length == 0 || [entry hasPrefix:@"#"])
            continue;
        [discs addObject:entry.isAbsolutePath ? entry : [folder stringByAppendingPathComponent:entry]];
    }
    return discs;
}

- (void)setupEmulation
{
    NSString *supportPath = [self supportDirectoryPath];
    NSString *savesPath   = [self batterySavesDirectoryPath];
    NSString *biosPath    = [self biosDirectoryPath];

    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:[supportPath stringByAppendingPathComponent:@"data"]
  withIntermediateDirectories:YES attributes:nil error:nil];
    [fm createDirectoryAtPath:savesPath
  withIntermediateDirectories:YES attributes:nil error:nil];

    set_user_config_dir(supportPath.fileSystemRepresentation);
    set_user_data_dir(savesPath.fileSystemRepresentation);
    add_system_data_dir(supportPath.fileSystemRepresentation);
    add_system_data_dir(biosPath.fileSystemRepresentation);

    config::RendererType = RenderType::OpenGL;
    config::AudioBackend.set("openemu");
    // JIT was previously disabled due to a race under non-threaded rendering (#46cdc996).
    // Threaded rendering is always active in this build so that race does not apply.
    config::DynarecEnabled.override(true);

    if (!addrspace::reserve()) {
        NSLog(@"[Flycast] Failed to reserve Dreamcast address space");
    }
    os_InstallFaultHandler();

    emu.init();
    _emuInitialized = YES;
}

- (void)startEmulation
{
    [super startEmulation];
}

- (void)stopEmulationWithCompletionHandler:(void(^)(void))completionHandler
{
    // In threaded rendering mode, the OE game loop thread is blocked inside
    // rend_single_frame() waiting for the next frame from the SH4 thread.
    // emu.stop() calls rend_cancel_emu_wait() which unblocks it, freeing the
    // thread to execute the completion handler. Safe to call twice — emu.stop()
    // checks state != Running and returns immediately on the second call.
    if (_isInitialized)
        emu.stop();
    [super stopEmulationWithCompletionHandler:completionHandler];
}

- (void)stopEmulation
{
    [_raBridge shutdown];
    _raBridge = nil;

    if (_isInitialized) {
        emu.stop();
        emu.unloadGame();
        rend_term_renderer();
        theGLContext.term();
        _isInitialized = NO;
    }
    os_UninstallFaultHandler();
    if (_emuInitialized) {
        emu.term();
        _emuInitialized = NO;
    }
    [super stopEmulation];
}

- (void)resetEmulation
{
    if (_isInitialized) {
        emu.requestReset();
    }
    [_raBridge reset];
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

#pragma mark - Cheats

// Dreamcast codes are GameShark/Action Replay: whitespace/newline-separated 8-hex words, decoded
// by Flycast's own CheatManager (8/16/32-bit writes, conditionals, repeats, encrypted codes).
// Whitespace is only a separator between words, so just trim the ends and uppercase.
- (void)setCheat:(NSString *)code setType:(NSString *)type setEnabled:(BOOL)enabled
{
    NSString *key = [[code stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] uppercaseString];
    if (key.length == 0)
        return;

    if (enabled)
        _cheatList[key] = @YES;
    else
        [_cheatList removeObjectForKey:key];

    [self applyCheats];
}

- (void)applyCheats
{
    if (!_isInitialized)
        return;

    // Rebuild the whole list: drop the previous user cheats (built-in game fixes are kept), then
    // re-add every enabled one. CheatManager::apply() reasserts them on each VBlank event.
    cheatManager.clearUserCheats();

    for (NSString *code in _cheatList) {
        if (![_cheatList[code] boolValue])
            continue;
        try {
            cheatManager.addGameSharkCheat("OpenEmu", code.UTF8String, false);
        } catch (...) {
            NSLog(@"[Flycast] Ignoring invalid cheat code: %@", code);
        }
    }

    // addGameSharkCheat appends each cheat with enabled=false (standalone Flycast relies on the
    // user ticking a checkbox afterward). OpenEmu only ever adds cheats it wants active, so turn
    // them all on — otherwise CheatManager::apply() skips them and nothing is written. Built-in
    // game fixes are already enabled, so re-enabling them is a no-op.
    for (size_t i = 0; i < cheatManager.cheatCount(); i++)
        cheatManager.enableCheat(i, true);
}

- (NSArray<OEMemoryRegionDescriptor *> *)readableMemoryRegions
{
    if (!_isInitialized)
        return @[];

    // Dreamcast system RAM (SH4 area 3, cached at 0x0C000000). Cap at 16 MB: the GameShark code
    // address field is 24-bit, so nothing above 0xFFFFFF is expressible as a cheat anyway.
    uint32_t size = RAM_SIZE;
    if (size > 0x01000000)
        size = 0x01000000;

    u8 *ram = GetMemPtr(0x0C000000, size);
    if (ram == NULL)
        return @[];

    // Address 0 = RAM offset, matching the 24-bit offset a GameShark code pokes. SH4 runs
    // little-endian, so the raw bytes line up with the search's little-endian reads.
    NSData *data = [NSData dataWithBytes:ram length:size];
    OEMemoryRegionDescriptor *descriptor = [OEMemoryRegionDescriptor descriptorWithName:@"System RAM"
                                                                                address:0
                                                                           addressBytes:3
                                                                                   data:data];
    return @[descriptor];
}

#pragma mark - Frame Execution

- (void)executeFrame
{
    if (!_isInitialized) {
        try {
            gui_init();
            theGLContext.init();
            emu.loadGame(_romPath.fileSystemRepresentation);
            [self restoreSettings];
            rend_init_renderer();
            emu.start();
            gui_setState(GuiState::Closed);
            _isInitialized = YES;

            // Dreamcast RAM is mapped now; let rcheevos read it during -doFrame.
            [_raBridge markROMReady];

            // emu.loadGame ran cheatManager.reset() which cleared any user cheats; (re)apply the
            // ones OpenEmu has queued now that the game (and its gameId) is loaded.
            [self applyCheats];
        } catch (const std::exception &e) {
            NSLog(@"[Flycast] Error loading game: %s", e.what());
            return;
        } catch (...) {
            NSLog(@"[Flycast] Unknown error loading game");
            return;
        }
    }

    [self swapDiscIfRequested];

    emu.render();

    [_raBridge doFrame];
}

// loadGame and a disc change both reset Flycast's settings and reload them; put back the ones
// OpenEmu depends on, before emu.start() initialises audio.
- (void)restoreSettings
{
    config::DynarecEnabled.override(true);  // JIT race was non-threaded-rendering only; threaded is always active
    config::AudioBackend.set("openemu");    // reset() clears this to "auto"; restore before InitAudio()
    // loadGameSpecificSettings() runs load(true) which can flip UseReios=false from a per-game
    // config. Without HLE BIOS the VBL-driven GD-ROM server is inert and games freeze on a
    // black screen. Force HLE on for any user without a real Dreamcast BIOS installed.
    config::UseReios.override(true);
}

#pragma mark - Discs

- (NSUInteger)discCount
{
    return MAX(_discPaths.count, (NSUInteger)1);
}

- (void)setDisc:(NSUInteger)discNumber
{
    if (discNumber >= 1 && discNumber <= _discPaths.count)
        _requestedDisc = discNumber;
}

// Runs on the emulation thread between frames, with the emulator stopped while the drive changes,
// as Flycast's own menu does: open the lid, give the game about a second to see it open, then
// insert the new disc. A disc change resets Flycast's settings and its cheat list.
- (void)swapDiscIfRequested
{
    const NSUInteger requested = _requestedDisc.exchange(0);
    if (requested > 0) {
        try {
            emu.stop();
            emu.openGdrom();
        } catch (const std::exception &e) {
            NSLog(@"[Flycast] Could not open the disc lid: %s", e.what());
        }
        [self restoreSettings];
        emu.start();
        _discToInsert = requested;
        _framesUntilInsert = 60;
        return;
    }

    if (_discToInsert == 0 || --_framesUntilInsert > 0)
        return;

    NSString *disc = _discPaths[_discToInsert - 1];
    _discToInsert = 0;
    try {
        emu.stop();
        emu.insertGdrom(disc.fileSystemRepresentation);
    } catch (const std::exception &e) {
        NSLog(@"[Flycast] Could not insert %@: %s", disc.lastPathComponent, e.what());
    }
    [self restoreSettings];
    emu.start();
    [self applyCheats];
}

#pragma mark - Video

- (OEGameCoreRendering)gameCoreRendering
{
    return OEGameCoreRenderingOpenGL3Video;
}

- (BOOL)needsDoubleBufferedFBO
{
    return NO;
}

- (OEIntSize)bufferSize
{
    return OEIntSizeMake(_videoWidth, _videoHeight);
}

- (OEIntSize)aspectSize
{
    return OEIntSizeMake(4, 3);
}

- (NSTimeInterval)frameInterval
{
    return _frameInterval;
}

#pragma mark - Audio

- (NSUInteger)channelCount
{
    return 2;
}

- (double)audioSampleRate
{
    return SAMPLERATE;
}

#pragma mark - Save States

// Save state events, in Console.app or `log stream --predicate 'subsystem == "org.openemu.Flycast"'`.
static os_log_t FlycastStateLog(void)
{
    static os_log_t log;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ log = os_log_create("org.openemu.Flycast", "savestate"); });
    return log;
}

static NSError *FlycastStateError(NSInteger code, NSString *reason)
{
    return [NSError errorWithDomain:OEGameCoreErrorDomain code:code userInfo:@{NSLocalizedDescriptionKey: reason}];
}

static unsigned long long FlycastFileSize(NSString *path)
{
    return [[[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil] fileSize];
}

// Both run on the game thread between frames (OpenEmu sends them through -[OEGameCore performBlock:]),
// the thread -executeFrame and -swapDiscIfRequested run on. The SH4 runs on a thread of its own
// ("Flycast-emu"), so the emulator is stopped around a save or load, as Flycast's own menu does:
// loading under a running SH4 resets the JIT's block cache while it is executing those blocks
// (crashes in rdv_LinkBlock / bm_AddBlock), and saving under it snapshots memory mid-change.
// It is started again only if it was running (OpenEmu also saves the auto save while closing).

- (void)saveStateToFileAtPath:(NSString *)fileName completionHandler:(void (^)(BOOL, NSError *))block
{
    os_log_t log = FlycastStateLog();
    if (!_isInitialized) {
        os_log_error(log, "Save refused, the game has not started: %{public}@", fileName);
        block(NO, FlycastStateError(OEGameCoreCouldNotSaveStateError, @"The game has not started yet."));
        return;
    }

    const CFAbsoluteTime started = CFAbsoluteTimeGetCurrent();
    const bool wasRunning = emu.running();
    os_log_info(log, "Saving state to %{public}@ (emulator %{public}s)", fileName, wasRunning ? "running, stopping it" : "stopped");

    // Flycast writes its own file, then it is copied into OpenEmu's state. That file is removed
    // first so a failed save can never hand OpenEmu an older state under the new name.
    NSString *flycastFile = [NSString stringWithUTF8String:hostfs::getSavestatePath(0, true).c_str()];
    [[NSFileManager defaultManager] removeItemAtPath:flycastFile error:nil];

    bool saved = false;
    std::string failure;
    try {
        if (wasRunning) emu.stop();
        saved = dc_savestate(0, nullptr, 0, &failure);
    } catch (const std::exception &e) {
        failure = e.what();
    }
    if (wasRunning) {
        try { emu.start(); }
        catch (const std::exception &e) { os_log_error(log, "Could not restart the emulator after saving: %{public}s", e.what()); }
    }

    if (!saved) {
        os_log_error(log, "Save failed: %{public}s", failure.c_str());
        block(NO, FlycastStateError(OEGameCoreCouldNotSaveStateError,
                                    [NSString stringWithFormat:@"Could not save the state: %s", failure.c_str()]));
        return;
    }

    // Copied beside the target and then swapped in, so a failed copy keeps the state that was there.
    NSFileManager *files = [NSFileManager defaultManager];
    NSString *partial = [fileName stringByAppendingString:@".partial"];
    [files removeItemAtPath:partial error:nil];
    NSError *err = nil;
    BOOL ok = [files copyItemAtPath:flycastFile toPath:partial error:&err];
    if (ok) {
        if ([files fileExistsAtPath:fileName])
            ok = [files replaceItemAtURL:[NSURL fileURLWithPath:fileName] withItemAtURL:[NSURL fileURLWithPath:partial]
                          backupItemName:nil options:0 resultingItemURL:nil error:&err];
        else
            ok = [files moveItemAtPath:partial toPath:fileName error:&err];
    }
    if (!ok) {
        [files removeItemAtPath:partial error:nil];
        os_log_error(log, "Save failed copying %{public}@ to %{public}@: %{public}@", flycastFile, fileName, err.localizedDescription);
        block(NO, err);
        return;
    }
    os_log_info(log, "Saved state: %llu bytes in %.0f ms", FlycastFileSize(fileName), (CFAbsoluteTimeGetCurrent() - started) * 1000);
    block(YES, nil);
}

- (void)loadStateFromFileAtPath:(NSString *)fileName completionHandler:(void (^)(BOOL, NSError *))block
{
    os_log_t log = FlycastStateLog();
    if (!_isInitialized) {
        os_log_error(log, "Load refused, the game has not started: %{public}@", fileName);
        block(NO, FlycastStateError(OEGameCoreCouldNotLoadStateError, @"The game has not started yet."));
        return;
    }

    const CFAbsoluteTime started = CFAbsoluteTimeGetCurrent();
    const bool wasRunning = emu.running();
    os_log_info(log, "Loading state from %{public}@ (%llu bytes, emulator %{public}s)", fileName, FlycastFileSize(fileName),
                wasRunning ? "running, stopping it" : "stopped");

    NSString *flycastFile = [NSString stringWithUTF8String:hostfs::getSavestatePath(0, true).c_str()];
    NSError *err = nil;
    [[NSFileManager defaultManager] removeItemAtPath:flycastFile error:nil];
    if (![[NSFileManager defaultManager] copyItemAtPath:fileName toPath:flycastFile error:&err]) {
        os_log_error(log, "Load failed copying %{public}@ to %{public}@: %{public}@", fileName, flycastFile, err.localizedDescription);
        block(NO, err);
        return;
    }

    bool loaded = false;
    std::string failure;
    try {
        if (wasRunning) emu.stop();
        loaded = dc_loadstate(0, &failure);
    } catch (const std::exception &e) {
        failure = e.what();
    }
    if (wasRunning) {
        try { emu.start(); }
        catch (const std::exception &e) { os_log_error(log, "Could not restart the emulator after loading: %{public}s", e.what()); }
    }

    if (!loaded) {
        os_log_error(log, "Load failed: %{public}s", failure.c_str());
        block(NO, FlycastStateError(OEGameCoreCouldNotLoadStateError,
                                    [NSString stringWithFormat:@"Could not load the state: %s", failure.c_str()]));
        return;
    }
    os_log_info(log, "Loaded state in %.0f ms", (CFAbsoluteTimeGetCurrent() - started) * 1000);
    block(YES, nil);
}

#pragma mark - Input

- (oneway void)didMoveDCJoystickDirection:(OEDCButton)button withValue:(CGFloat)value forPlayer:(NSUInteger)player
{
    NSUInteger p = player - 1;
    if (p > 3) return;

    switch (button) {
        case OEDCAnalogUp:    joyy[p] = (s16)(value * -32768); break;
        case OEDCAnalogDown:  joyy[p] = (s16)(value *  32767); break;
        case OEDCAnalogLeft:  joyx[p] = (s16)(value * -32768); break;
        case OEDCAnalogRight: joyx[p] = (s16)(value *  32767); break;
        case OEDCAnalogL:     lt[p]   = (u16)(value * 65535);  break;
        case OEDCAnalogR:     rt[p]   = (u16)(value * 65535);  break;
        default: break;
    }
}

- (oneway void)didPushDCButton:(OEDCButton)button forPlayer:(NSUInteger)player
{
    NSUInteger p = player - 1;
    if (p > 3) return;

    switch (button) {
        case OEDCButtonUp:    kcode[p] &= ~DC_DPAD_UP;    break;
        case OEDCButtonDown:  kcode[p] &= ~DC_DPAD_DOWN;  break;
        case OEDCButtonLeft:  kcode[p] &= ~DC_DPAD_LEFT;  break;
        case OEDCButtonRight: kcode[p] &= ~DC_DPAD_RIGHT; break;
        case OEDCButtonA:     kcode[p] &= ~DC_BTN_A;      break;
        case OEDCButtonB:     kcode[p] &= ~DC_BTN_B;      break;
        case OEDCButtonX:     kcode[p] &= ~DC_BTN_X;      break;
        case OEDCButtonY:     kcode[p] &= ~DC_BTN_Y;      break;
        case OEDCButtonStart: kcode[p] &= ~DC_BTN_START;  break;
        default: break;
    }
}

- (oneway void)didReleaseDCButton:(OEDCButton)button forPlayer:(NSUInteger)player
{
    NSUInteger p = player - 1;
    if (p > 3) return;

    switch (button) {
        case OEDCButtonUp:    kcode[p] |= DC_DPAD_UP;    break;
        case OEDCButtonDown:  kcode[p] |= DC_DPAD_DOWN;  break;
        case OEDCButtonLeft:  kcode[p] |= DC_DPAD_LEFT;  break;
        case OEDCButtonRight: kcode[p] |= DC_DPAD_RIGHT; break;
        case OEDCButtonA:     kcode[p] |= DC_BTN_A;      break;
        case OEDCButtonB:     kcode[p] |= DC_BTN_B;      break;
        case OEDCButtonX:     kcode[p] |= DC_BTN_X;      break;
        case OEDCButtonY:     kcode[p] |= DC_BTN_Y;      break;
        case OEDCButtonStart: kcode[p] |= DC_BTN_START;  break;
        default: break;
    }
}

@end
