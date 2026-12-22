// SPDX-License-Identifier: GPL-3.0+
//
// OEHost: the OpenEmu side of ARMSX2's Host:: interface, plus the CPU thread that
// runs the virtual machine. Pure C++ so it can be compiled without Objective-C.
// Adapted from ARMSX2's pcsx2-libretro/Main.cpp, which is the template for a host
// that has no windowing, clipboard or file picker.

#pragma once

#include "pcsx2/VMManager.h"

#include <chrono>
#include <functional>
#include <memory>
#include <string>
#include <vector>

class INISettingsInterface;

namespace OEHost
{
	/// Where the engine keeps its files. All paths are absolute and need no trailing slash.
	struct Folders
	{
		std::string resources;   ///< Engine resources (fonts, GameIndex). Inside the plugin bundle.
		std::string support;     ///< Data root: inis, cache (including the persisted JIT cache), snapshots.
		std::string bios;        ///< Folder holding the user's BIOS dump.
		std::string memoryCards; ///< Folder for memory cards.
		std::string saveStates;  ///< Folder for save states.
		std::string biosFilename; ///< File name of the BIOS dump inside `bios`. Empty lets the engine choose.
	};

	/// Sets folders, loads or creates the settings file and applies the OpenEmu overrides
	/// (Metal renderer, Null audio backend until item 4, no SDL input).
	/// Call once, before StartCPUThread. Returns false and fills `error` on failure.
	bool Initialize(const Folders& folders, std::string* error);

	/// The view the engine attaches its Metal layer to, and the picture size. Call before
	/// StartCPUThread. The view is an NSView and must stay alive while the engine runs.
	void SetRenderSurface(void* view, u32 width, u32 height);

	/// Called on the CPU thread when the game sets a pad's vibration: pad index (from 0), large
	/// and small motor strength (0 to 1). Set before StartCPUThread.
	void SetVibrationCallback(std::function<void(u32 pad, float large, float small)> callback);

	/// Called on the CPU thread once per emulated frame (every vsync), while the machine runs.
	/// RetroAchievements checks its conditions here. Set before StartCPUThread.
	void SetFrameCallback(std::function<void()> callback);

	/// Called on the CPU thread right after the machine has really been reset, by RequestReset or
	/// any other reset. RetroAchievements resets its state here, so it never checks the old
	/// game's memory after its own reset. Set before StartCPUThread.
	void SetResetCallback(std::function<void()> callback);

	/// Resets the machine. Returns at once; the reset runs on the CPU thread. While the machine
	/// runs, the engine only finishes a reset on the CPU thread's next loop turn, so wait for the
	/// reset callback rather than assuming it is done.
	void RequestReset();

	/// Pauses or resumes the machine on the CPU thread. Use this instead of VMManager::SetState: a
	/// reset asked for while running is only pending until the CPU thread finishes it, and setting
	/// the state directly would cancel it. During a pending reset the new state is applied right
	/// after the reset.
	void SetPaused(bool paused);

	/// Runs exactly one frame while paused, on the CPU thread. Dropped during a pending reset,
	/// which a frame advance would otherwise cancel.
	void FrameAdvance();

	/// Turns RetroAchievements hardcore mode on or off for the engine. The engine keeps its built-in
	/// achievements off, so it asks here instead (PCSX2/patches/0002-openemu-host-hardcore.patch) and
	/// then applies its own hardcore restrictions: no EE underclocking (including auto-tune's
	/// governor), normal frame rates and speed, no cheats or cheat-like patches, no state loading
	/// or frame advance. Safe to call from any thread, before or after StartCPUThread.
	void SetHardcoreMode(bool enabled);

	/// A cheat to apply: a group name unique within the list, and its pnach `patch=` lines.
	struct Cheat
	{
		std::string name;
		std::string pnach;
	};

	/// Replaces the cheats that are on. The engine reads cheats from a pnach file named for the
	/// disc's serial, so they are written there and the engine reloads them on the CPU thread
	/// once a disc with a serial is running (again after every game change). An empty list turns
	/// cheats off. In hardcore mode the engine ignores them. Safe to call from any thread.
	void SetCheats(std::vector<Cheat> cheats);

	/// Copies the 32 MB of PS2 main RAM (EE RAM) for cheat search. The copy is made on the CPU
	/// thread between frames, so it is one consistent moment of the game. Waits up to `timeout`;
	/// returns null if no machine is running or the copy was not done in time.
	std::shared_ptr<std::vector<u8>> CopyMainRAM(std::chrono::milliseconds timeout);

	/// Copies PS2 memory for RetroAchievements, in its memory map: the 32 MB of main RAM,
	/// then the 16 KB scratchpad directly above it. Returns the number of bytes copied, which
	/// is less than `num_bytes` at the end of the map and 0 when no machine is running.
	/// Call on the CPU thread.
	u32 ReadAchievementsMemory(u32 address, u8* buffer, u32 num_bytes);

	/// The base settings layer, for the game core to change values and then call
	/// VMManager::ApplySettings() on the CPU thread. Valid after Initialize().
	INISettingsInterface& Settings();

	/// Starts the CPU thread, which initializes the engine and boots `params`.
	/// `on_boot` runs on the CPU thread once the boot succeeded or failed.
	void StartCPUThread(VMBootParameters params, std::function<void(bool ok, const std::string& error)> on_boot);

	/// Asks the CPU thread to stop the machine and exit, then waits for it, up to `timeout`.
	/// Returns false if the thread had not finished by then; it is left running (detached) so the
	/// game window can still close. Safe to call twice.
	bool StopCPUThread(std::chrono::milliseconds timeout);

	/// Runs `function` on the CPU thread and waits for it, up to `timeout`. Returns false if no CPU
	/// thread will run it or it had not finished in time. It may then still run later, so it must
	/// own everything it uses (capture by value or shared_ptr, never a reference to the caller's stack).
	bool RunOnCPUThreadAndWait(std::function<void()> function, std::chrono::milliseconds timeout);

	/// Whether the CPU thread is alive.
	bool IsCPUThreadRunning();
} // namespace OEHost

namespace Host
{
	/// Whether OpenEmu's RetroAchievements hardcore mode is on (see OEHost::SetHardcoreMode).
	/// Read by the engine (PCSX2/patches/0002-openemu-host-hardcore.patch); defined in OEHost.cpp.
	bool IsHostHardcoreModeActive();
} // namespace Host
