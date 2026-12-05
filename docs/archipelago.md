# Archipelago Setup Guide for Users

[Archipelago](https://archipelago.gg) is a multi-game, multi-world randomizer. It allows you to play a randomized version of your favorite game in the same multiplayer lobby as people playing different games. Your randomized items may appear in other games, and you might find other games' items in your game. Picking up one of these other games' items will send it back to the world from whence it came.

OpenEmu can connect to Archipelago multi-worlds and supports some games. It is off by default.

## What works

Only Game Boy, Game Boy Color, and Game Boy Advance games using Archipelago's **Bizhawk Client** are supported. This includes both games supported by the default Archipelago installation (such as Pokémon Red/Blue) and non-default games, typically referred to as "custom worlds" (such as Pokémon Crystal). Games on other platforms may be supported in the future.

## Setting it up

1. Run Archipelago from source on your Mac (see Archipelago's [macOS guide](https://github.com/ArchipelagoMW/Archipelago/blob/main/worlds/generic/docs/mac_en.md)).
2. In OpenEmu, open Preferences → Debug and turn on **Allow Archipelago connections**. (The Debug pane appears after you enter the Konami code in Preferences.) The setting takes effect from the next game you start.
3. Patch your ROM the usual way for that game, add the patched ROM to OpenEmu, and start it.
4. In the Archipelago Launcher, open **BizHawk Client** (if opening your patch doesn't do it automatically) and connect to your multi-world's server. The client finds OpenEmu by itself; there is no script to load.

You can play more than one game at once. Each game uses its own port (43055, then 43056, and so on), and each needs its own BizHawk Client.

Notes:

- OpenEmu refuses Archipelago connections while RetroAchievements hardcore mode is in force, because writing game memory from outside counts as cheating there.
- With this setting on, **Any program on your Mac can connect to OpenEmu and modify its memory.** There is no password or other check, the same as BizHawk's own connector. Once the setting is on, any app running on your Mac can read and change the memory of the game you are playing, **but nothing on another computer can.** We recommend turning **Allow Archipelago connections** off when you aren't using it.

# Archipelago Info for Developers

## How it works

Archipelago's clients send lists of requests: read these bytes, write those bytes, and "only carry on if these bytes still match". OpenEmu runs each whole list between two frames of the game, so the game never moves on halfway through. If a check fails, nothing after it in the list happens. That is what lets a client safely do things like "add 5 to the rupee count" without the game changing the count in between.

There are three layers, so OpenEmu is not tied to one Archipelago client:

1. **Cores** list their memory areas and read and write them (`liveMemoryAreaNames`, `readLiveMemoryArea:…`, `writeLiveMemoryArea:…` on `OEGameCore`). A core knows nothing about Archipelago.
2. **The list runner** (`LiveMemoryChain` in OpenEmuBase) runs reads, writes and checks in order and applies the "stop after a failed check" rule. It runs inside `-performLiveMemoryTransaction:`, which by default uses `-performBlock:` to run between frames.
3. **Adapters** speak one client's protocol. Today that is BizHawk Client (`BizHawkClientCodec` in OpenEmuBase, `BizHawkClientListener` in OpenEmuKit). Archipelago is working on a newer client, PolyEmu, that uses the same read, write and check model, so it will be another adapter on the same two layers.

The listener only accepts connections from this Mac (127.0.0.1), and it does not check who is connecting. Nothing reads OpenEmu's memory from another process, so the app keeps the Hardened Runtime and notarization.

## Notes for client authors

- **Memory areas match BizHawk's.** Game Boy and Game Boy Color (Gambatte) offer `ROM`, `WRAM`, `CartRAM`, `VRAM`, `OAM`, `HRAM` and `System Bus`. Game Boy Advance (mGBA) offers `ROM`, `EWRAM`, `IWRAM`, `Combined WRAM` (EWRAM, then IWRAM from 0x40000), `BIOS` (read only), `PALRAM`, `VRAM`, `OAM`, `SRAM` and `System Bus`. Names, sizes and layouts are the same as in BizHawk's Gambatte and mGBA cores.
- **System Bus writes can be dropped.** A write through the `System Bus` area only lands where the core can write plainly: work RAM, enabled cartridge RAM and high RAM on Game Boy, and RAM, ROM and SRAM-type saves on Game Boy Advance. Writes to other addresses, such as hardware registers or unmapped space, are dropped, and the WRITE still reports success. To be sure a write landed, write through a named area (`WRAM`, `HRAM`, `EWRAM`, `VRAM` and so on) or read it back.
- **GBA `SRAM` is always 128 KiB**, like BizHawk's, whatever save type the game uses. Bytes past the game's real save read as zero, and writes to them are ignored. Until a game first touches its save, mGBA does not know the save type, so the whole area reads as zero and writes are ignored.
- **Writes to video memory may not show at once.** A write through `VRAM`, `OAM` or `PALRAM` goes straight into memory, as in BizHawk. The picture can stay the same until the game itself next writes that memory. A write through the `System Bus` to the same GBA address updates the picture straight away.
- **Reads past the end of an area** return zeros, and writes past the end are ignored.

## Adding a core

1. Implement the live memory methods from `OEGameCore.h` in the core. Use the area names Archipelago clients expect for that system (for example `RAM`, `WRAM` and `PRG ROM` for NES). Reads past the end of an area return zeros; writes past the end are ignored.
2. If the core runs the emulated CPU on its own thread (Mupen64Plus, Dolphin, Flycast, PPSSPP), also override `-performLiveMemoryTransaction:` so the block runs on that thread at a frame boundary. Otherwise the default is correct.
3. Add the system's BizHawk id to `BizHawkClientCodec` if it differs from the platform name.
4. Build and install with `./Scripts/core.sh <Core>`, start a game with the preference on, and run `python3 Scripts/archipelago-smoke.py`. For a core with a headless test ROM, add its checks to `Scripts/headless/archipelago-checks.sh` too.

## Updating a core

Live memory belongs in the core's OpenEmu wrapper (the `OEGameCore` subclass), not in the emulator's own source, so a new upstream version does not replace it. Keep it that way for new cores: use what the emulator already exposes.

- **mGBA:** nothing in mGBA's own source changed. All of it is in `src/platform/openemu/mGBAGameCore.m`.
- **Gambatte:** the one exception, because its memory is private. About 80 lines were added to `libgambatte` to reach it, in the blocks marked `//> OpenEmu` in `gambatte.h`, `gambatte.cpp`, `cpu.h`, `memory.h` and `mem/cartridge.h`. Carry those blocks over when updating libgambatte, along with the blocks already there for save states and RetroAchievements.

After any core update, run `Scripts/archipelago-smoke.py` against a game on that core. If the emulator moved or renamed something, the wrapper stops compiling or a check fails.

## Checking it

`Scripts/headless/archipelago-checks.sh` needs no game and no window. It runs Gambatte and mGBA on test ROMs made for this repo and checks every memory area's name, the size of each one whose size does not depend on the game, that combined and named areas line up with each other and with the System Bus, and that writes land where they should. `Scripts/prove.sh` runs it when a change touches either core's OpenEmu code. Run it after changing either core.

`Scripts/archipelago-smoke.py` connects to a game you are playing, the way BizHawk Client does, and checks:

- the handshake, system, hash and memory sizes (including the fixed sizes BizHawk reports);
- reading the ROM header, both directly and through the System Bus;
- that RAM writes land through the RAM area and through the System Bus;
- that `Combined WRAM` is EWRAM then IWRAM (GBA), and that `HRAM` matches the System Bus at 0xFF80 (Game Boy);
- that a ROM write lands without changing the ROM's size;
- that a passing check lets its writes land, and a failed check blocks them;
- that a second client is refused.

Every change it makes to game memory is undone in the same list, so the game never sees it.

The adapter and list runner have unit tests in `OpenEmu-SDK/OpenEmuBaseTests` (`LiveMemoryChainTests`, `BizHawkClientCodecTests`).
