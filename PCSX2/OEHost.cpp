// SPDX-FileCopyrightText: 2002-2026 PCSX2 Dev Team
// SPDX-License-Identifier: GPL-3.0+
//
// OpenEmu host for ARMSX2. See OEHost.h.
//
// The Host:: functions are adapted from pcsx2-libretro/Main.cpp in ARMSX2 at the
// pinned commit. The CPU thread is the same state machine, minus the libretro
// rendering negotiation.

#include "OEHost.h"

#include "common/Console.h"
#include "common/Error.h"
#include "common/FileSystem.h"
#include "common/Path.h"
#include "common/ProgressCallback.h"
#include "common/SmallString.h"
#include "common/Threading.h"
#include "pcsx2/PrecompiledHeader.h"
#include "pcsx2/Achievements.h"
#include "pcsx2/GS.h"
#include "pcsx2/GameList.h"
#include "pcsx2/Host.h"
#include "pcsx2/ImGui/FullscreenUI.h"
#include "pcsx2/ImGui/ImGuiFullscreen.h"
#include "pcsx2/ImGui/ImGuiManager.h"
#include "pcsx2/INISettingsInterface.h"
#include "pcsx2/IopThread/OwnerAsserts.h"
#include "pcsx2/Input/InputManager.h"
#include "pcsx2/MTGS.h"
#include "pcsx2/MemoryTypes.h"
#include "pcsx2/Patch.h"
#include "pcsx2/PerformanceMetrics.h"
#include "pcsx2/SIO/Pad/Pad.h"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstring>
#include <deque>
#include <memory>
#include <mutex>
#include <optional>
#include <thread>

//////////////////////////////////////////////////////////////////////////
// State
//////////////////////////////////////////////////////////////////////////

static std::unique_ptr<INISettingsInterface> s_base_settings;
static std::unique_ptr<INISettingsInterface> s_secrets_settings;

static std::thread s_cpu_thread;
static std::atomic<std::thread::id> s_cpu_thread_id{};
static std::atomic<bool> s_cpu_thread_running{false};
static std::atomic<bool> s_shutdown_requested{false};

// Callbacks queued by Host::RunOnCPUThread, drained by the CPU thread loop and
// by Host::PumpMessagesOnCPUThread every vsync.
static std::mutex s_cpu_queue_lock;
static std::deque<std::function<void()>> s_cpu_queue;
static std::condition_variable s_cpu_queue_cv;
// Whether the CPU thread will still drain the queue. Read and written under s_cpu_queue_lock, so
// nothing is queued after the thread's last drain: a caller waiting for work nobody runs would
// wait forever (a save state on close, #872).
static bool s_cpu_queue_open = false;

// Signalled when the CPU thread has finished, so StopCPUThread can give up after a while.
static std::mutex s_cpu_exit_lock;
static std::condition_variable s_cpu_exit_cv;
static bool s_cpu_thread_exited = false;

static std::function<void()> s_reset_callback;

// Cheats from OpenEmu (OEHost::SetCheats). Guarded by s_cheats_lock; applied on the CPU thread.
static std::mutex s_cheats_lock;
static std::vector<OEHost::Cheat> s_cheats;
static std::string s_cheats_folder;

// A pause or resume that arrived while a reset was pending (VMState::Resetting), applied by
// CPUThreadMain once the reset is done. CPU thread only.
static std::optional<VMState> s_state_after_reset;

static void NotifyResetDone()
{
	if (s_reset_callback)
		s_reset_callback();
}

//////////////////////////////////////////////////////////////////////////
// Setup
//////////////////////////////////////////////////////////////////////////

bool OEHost::Initialize(const Folders& folders, std::string* error)
{
	auto fail = [error](const char* message) {
		if (error)
			*error = message;
		return false;
	};

	EmuFolders::AppRoot = folders.resources;
	EmuFolders::Resources = folders.resources;
	EmuFolders::DataRoot = folders.support;
	// Normally derived inside SetDataDirectory(), which this path bypasses because
	// OpenEmu dictates the root. Set it explicitly or the INI lands in the cwd.
	EmuFolders::Settings = Path::Combine(EmuFolders::DataRoot, "inis");
	FileSystem::EnsureDirectoryExists(EmuFolders::DataRoot.c_str(), false);
	FileSystem::EnsureDirectoryExists(EmuFolders::Settings.c_str(), false);
	s_cheats_folder = Path::Combine(EmuFolders::DataRoot, "cheats");
	{
		std::lock_guard<std::mutex> lock(s_cheats_lock);
		s_cheats.clear();
	}

	const char* hw_check_error = nullptr;
	if (!VMManager::PerformEarlyHardwareChecks(&hw_check_error))
	{
		if (error)
			*error = hw_check_error ? hw_check_error : "Early hardware check failed.";
		return false;
	}

	const std::string ini_path = Path::Combine(EmuFolders::Settings, "PCSX2.ini");
	const bool ini_exists = FileSystem::FileExists(ini_path.c_str());
	s_base_settings = std::make_unique<INISettingsInterface>(ini_path);
	Host::Internal::SetBaseSettingsLayer(s_base_settings.get());
	if (!ini_exists || !s_base_settings->Load() || !VMManager::Internal::CheckSettingsVersion())
		VMManager::SetDefaultSettings(*s_base_settings, true, true, true, true, true);

	const std::string secrets_path = Path::Combine(EmuFolders::Settings, "secrets.ini");
	s_secrets_settings = std::make_unique<INISettingsInterface>(secrets_path);
	Host::Internal::SetSecretsSettingsLayer(s_secrets_settings.get());
	if (FileSystem::FileExists(secrets_path.c_str()))
		s_secrets_settings->Load();

	{
		auto lock = Host::GetSettingsLock();
		SettingsInterface& si = *s_base_settings;

		// Folders that OpenEmu owns.
		si.SetStringValue("Folders", "Bios", folders.bios.c_str());
		si.SetStringValue("Folders", "MemoryCards", folders.memoryCards.c_str());
		si.SetStringValue("Folders", "Savestates", folders.saveStates.c_str());
		if (!folders.biosFilename.empty())
			si.SetStringValue("Filenames", "BIOS", folders.biosFilename.c_str());

		// Metal renderer; the picture is copied to OpenEmu's texture (patch 0001).
		// Stretch fills that texture, and OpenEmu applies the 4:3 shape itself.
		// "Automatic" on macOS is Metal. Naming Metal here makes the engine show a "Graphics API is not
		// set to Automatic" warning over the picture at every launch, so ask for Automatic instead.
		si.SetIntValue("EmuCore/GS", "Renderer", static_cast<int>(GSRendererType::Auto));
		si.SetStringValue("EmuCore/GS", "AspectRatio", "Stretch");
		// No SDL input and no audio device. The Null backend keeps the mixed sound in a
		// ring, and the game core pulls it out each frame (PCSX2GameCore executeFrame).
		si.SetBoolValue("InputSources", "SDL", false);
		si.SetStringValue("SPU2/Output", "Backend", "Null");

		// The engine plugs a controller into port 1 only and leaves port 2 empty, so
		// player 2's presses had nowhere to go (#873). OpenEmu sends input for every
		// player, so plug a DualShock 2 into port 2 as well.
		si.SetStringValue("Pad2", "Type", "DualShock2");

		// All recompilers on. The persisted VU JIT cache goes under the data root.
		si.SetBoolValue("EmuCore/CPU/Recompiler", "EnableEE", true);
		si.SetBoolValue("EmuCore/CPU/Recompiler", "EnableIOP", true);
		si.SetBoolValue("EmuCore/CPU/Recompiler", "EnableVU0", true);
		si.SetBoolValue("EmuCore/CPU/Recompiler", "EnableVU1", true);

		si.SetBoolValue("EmuCore", "EnablePatches", true);
		// Cheats come only from OpenEmu (OEHost::SetCheats), which turns them on while any are set.
		si.SetBoolValue("EmuCore", "EnableCheats", false);
		si.RemoveSection(Patch::CHEATS_CONFIG_SECTION);
		si.SetStringValue("Folders", "Cheats", s_cheats_folder.c_str());
		si.SetBoolValue("EmuCore", "EnablePerGameSettings", true);

		// RetroAchievements runs through OpenEmu's own client (PCSX2GameCore), so the
		// engine's built-in one must never start a second session.
		si.SetBoolValue("Achievements", "Enabled", false);
	}

	Error save_error;
	if (!s_base_settings->Save(&save_error))
		Console.ErrorFmt("Failed to save config: {}", save_error.GetDescription());

	VMManager::Internal::LoadStartupSettings();
	return true;
}

INISettingsInterface& OEHost::Settings()
{
	return *s_base_settings;
}

//////////////////////////////////////////////////////////////////////////
// CPU thread
//////////////////////////////////////////////////////////////////////////

static void DrainCPUThreadQueue()
{
	for (;;)
	{
		std::function<void()> fn;
		{
			std::lock_guard<std::mutex> lock(s_cpu_queue_lock);
			if (s_cpu_queue.empty())
				return;
			fn = std::move(s_cpu_queue.front());
			s_cpu_queue.pop_front();
		}
		fn();
	}
}

// The CPU thread's last step: stop taking work, run what is still queued (each callback checks
// HasValidVM and finds no machine), and say it has finished.
static void CloseCPUThread()
{
	{
		std::lock_guard<std::mutex> lock(s_cpu_queue_lock);
		s_cpu_queue_open = false;
	}
	DrainCPUThreadQueue();
	s_cpu_thread_running.store(false, std::memory_order_release);
	{
		std::lock_guard<std::mutex> lock(s_cpu_exit_lock);
		s_cpu_thread_exited = true;
	}
	s_cpu_exit_cv.notify_all();
}

static void CPUThreadMain(VMBootParameters initial_params, std::function<void(bool, const std::string&)> on_boot)
{
	Threading::SetNameOfCurrentThread("CPU Thread");
	s_cpu_thread_id.store(std::this_thread::get_id(), std::memory_order_release);
	s_cpu_thread_running.store(true, std::memory_order_release);

	if (!VMManager::Internal::CPUThreadInitialize())
	{
		Console.Error("CPU thread init failed.");
		VMManager::Internal::CPUThreadShutdown();
		if (on_boot)
			on_boot(false, "The engine could not start its CPU thread.");
		CloseCPUThread();
		return;
	}

	VMManager::ApplySettings();

	std::optional<VMBootParameters> pending_boot = std::move(initial_params);
	s_state_after_reset.reset();

	while (!s_shutdown_requested.load(std::memory_order_acquire))
	{
		DrainCPUThreadQueue();

		const VMState state = VMManager::GetState();
		switch (state)
		{
			case VMState::Initializing:
				continue;

			case VMState::Running:
				VMManager::Execute();
				continue;

			case VMState::Resetting:
				VMManager::Reset();
				NotifyResetDone();
				if (s_state_after_reset.has_value())
				{
					VMManager::SetState(s_state_after_reset.value());
					s_state_after_reset.reset();
				}
				continue;

			case VMState::Stopping:
				VMManager::Shutdown(false);
				continue;

			case VMState::Paused:
			case VMState::Shutdown:
			{
				if (pending_boot.has_value())
				{
					VMBootParameters bp = std::move(pending_boot.value());
					pending_boot.reset();
					Error boot_error;
					const VMBootResult result = VMManager::Initialize(bp, &boot_error);
					if (result != VMBootResult::StartupSuccess)
					{
						Console.ErrorFmt("VMManager::Initialize failed (result {}): {}", static_cast<int>(result),
							boot_error.GetDescription());
						if (on_boot)
							on_boot(false, boot_error.GetDescription());
						s_shutdown_requested.store(true, std::memory_order_release);
						break;
					}
					VMManager::SetState(VMState::Running);
					if (on_boot)
						on_boot(true, std::string());
					continue;
				}

				if (state == VMState::Shutdown)
				{
					// The game ended on its own. Nothing more to run.
					s_shutdown_requested.store(true, std::memory_order_release);
					break;
				}

				// Paused: wait for queued work (resume, save state) or a short timeout.
				std::unique_lock<std::mutex> lock(s_cpu_queue_lock);
				s_cpu_queue_cv.wait_for(lock, std::chrono::milliseconds(16), []() { return !s_cpu_queue.empty(); });
				continue;
			}

			default:
				continue;
		}
	}

	Console.WriteLn("(OEHost) CPU thread is shutting the machine down.");
	if (VMManager::HasValidVM())
		VMManager::Shutdown(false);
	VMManager::Internal::CPUThreadShutdown();
	Console.WriteLn("(OEHost) CPU thread finished.");
	CloseCPUThread();
}

void OEHost::StartCPUThread(VMBootParameters params, std::function<void(bool, const std::string&)> on_boot)
{
	if (s_cpu_thread.joinable())
		return;
	s_shutdown_requested.store(false, std::memory_order_release);
	{
		std::lock_guard<std::mutex> lock(s_cpu_queue_lock);
		// Work queued while no game ran belongs to an old session.
		s_cpu_queue.clear();
		s_cpu_queue_open = true;
	}
	{
		std::lock_guard<std::mutex> lock(s_cpu_exit_lock);
		s_cpu_thread_exited = false;
	}
	s_cpu_thread = std::thread(CPUThreadMain, std::move(params), std::move(on_boot));
}

bool OEHost::StopCPUThread(std::chrono::milliseconds timeout)
{
	s_shutdown_requested.store(true, std::memory_order_release);
	s_cpu_queue_cv.notify_all();
	if (!s_cpu_thread.joinable())
		return true;

	bool exited;
	{
		std::unique_lock<std::mutex> lock(s_cpu_exit_lock);
		exited = s_cpu_exit_cv.wait_for(lock, timeout, []() { return s_cpu_thread_exited; });
	}
	if (!exited)
	{
		// Stuck somewhere in the engine's shutdown. Waiting longer would leave the game window open
		// for good and OpenEmu needing a force quit (#872). Leave the thread behind: the helper
		// process that runs the game exits once OpenEmu has closed the window.
		Console.Error("(OEHost) The CPU thread did not stop within %lld ms; leaving it behind.",
			static_cast<long long>(timeout.count()));
		s_cpu_thread.detach();
		return false;
	}
	s_cpu_thread.join();
	return true;
}

bool OEHost::RunOnCPUThreadAndWait(std::function<void()> function, std::chrono::milliseconds timeout)
{
	struct Done
	{
		std::mutex lock;
		std::condition_variable cv;
		bool done = false;
	};
	// Shared, so a callback that finishes after the caller gave up still has somewhere to report.
	auto done = std::make_shared<Done>();
	{
		std::lock_guard<std::mutex> lock(s_cpu_queue_lock);
		if (!s_cpu_queue_open)
			return false;
		s_cpu_queue.emplace_back([function = std::move(function), done]() {
			function();
			std::lock_guard<std::mutex> lk(done->lock);
			done->done = true;
			done->cv.notify_all();
		});
	}
	s_cpu_queue_cv.notify_all();
	std::unique_lock<std::mutex> lk(done->lock);
	return done->cv.wait_for(lk, timeout, [&done]() { return done->done; });
}

bool OEHost::IsCPUThreadRunning()
{
	return s_cpu_thread_running.load(std::memory_order_acquire);
}

void OEHost::SetResetCallback(std::function<void()> callback)
{
	s_reset_callback = std::move(callback);
}

void OEHost::RequestReset()
{
	Host::RunOnCPUThread([]() {
		if (!VMManager::HasValidVM())
			return;
		// Already pending: CPUThreadMain will do it. Calling Reset again here would reset at once,
		// possibly in the middle of a frame, which the engine warns breaks some games.
		if (VMManager::GetState() == VMState::Resetting)
			return;
		VMManager::Reset();
		// While running, the engine only marks the machine Resetting here and CPUThreadMain
		// finishes the reset (and notifies) on its next turn. Paused, the reset is already done.
		if (VMManager::GetState() != VMState::Resetting)
			NotifyResetDone();
	}, false);
}

void OEHost::SetPaused(bool paused)
{
	Host::RunOnCPUThread([paused]() {
		if (!VMManager::HasValidVM())
			return;
		const VMState state = paused ? VMState::Paused : VMState::Running;
		// OpenEmu resumes right after every reset, usually before the CPU thread has finished it.
		// Setting the state now would replace Resetting and the reset would never happen.
		if (VMManager::GetState() == VMState::Resetting)
		{
			s_state_after_reset = state;
			return;
		}
		VMManager::SetState(state);
	}, false);
}

void OEHost::FrameAdvance()
{
	Host::RunOnCPUThread([]() {
		// FrameAdvance sets the state to Running, which would cancel a pending reset.
		if (VMManager::HasValidVM() && VMManager::GetState() != VMState::Resetting)
			VMManager::FrameAdvance(1);
	}, false);
}

// OpenEmu's RetroAchievements hardcore mode, read by the engine through Host::IsHostHardcoreModeActive
// (PCSX2/patches/0002-openemu-host-hardcore.patch), from the CPU thread and others.
static std::atomic<bool> s_hardcore_mode{false};

bool Host::IsHostHardcoreModeActive()
{
	return s_hardcore_mode.load(std::memory_order_acquire);
}

void OEHost::SetHardcoreMode(bool enabled)
{
	if (s_hardcore_mode.exchange(enabled, std::memory_order_acq_rel) == enabled)
		return;

	// The engine applies its hardcore restrictions when it loads settings and when it picks the
	// active patches. A running machine does both again only when told to; before boot, the CPU
	// thread does them as it starts the machine.
	Host::RunOnCPUThread([]() {
		if (!VMManager::HasValidVM())
			return;
		VMManager::ApplySettings();
		VMManager::ReloadPatches(false, true, false, false);
	}, false);
}

//////////////////////////////////////////////////////////////////////////
// Host:: callbacks
//////////////////////////////////////////////////////////////////////////

void Host::CommitBaseSettingChanges()
{
	if (!s_base_settings)
		return;
	Error err;
	if (!s_base_settings->Save(&err))
		Console.ErrorFmt("Failed to save settings: {}", err.GetDescription());
}

void Host::LoadSettings(SettingsInterface& si, std::unique_lock<std::mutex>& lock)
{
}

void Host::CheckForSettingsChanges(const Pcsx2Config& old_config)
{
}

bool Host::RequestResetSettings(bool folders, bool core, bool controllers, bool hotkeys, bool ui)
{
	return false;
}

void Host::SetDefaultUISettings(SettingsInterface& si)
{
	si.SetBoolValue("UI", "StartBigPictureMode", false);
}

bool Host::LocaleCircleConfirm()
{
	return false;
}

std::unique_ptr<ProgressCallback> Host::CreateHostProgressCallback()
{
	return ProgressCallback::CreateNullProgressCallback();
}

void Host::ReportInfoAsync(const std::string_view title, const std::string_view message)
{
	if (!title.empty() && !message.empty())
		INFO_LOG("{}: {}", title, message);
	else if (!message.empty())
		INFO_LOG("{}", message);
}

void Host::ReportErrorAsync(const std::string_view title, const std::string_view message)
{
	if (!title.empty() && !message.empty())
		ERROR_LOG("{}: {}", title, message);
	else if (!message.empty())
		ERROR_LOG("{}", message);
}

void Host::OpenURL(const std::string_view url)
{
}

bool Host::CopyTextToClipboard(const std::string_view text)
{
	return false;
}

std::string Host::GetTextFromClipboard()
{
	return std::string();
}

void Host::BeginTextInput()
{
}

void Host::EndTextInput()
{
}

static std::atomic<void*> s_render_view{nullptr};
static std::atomic<u32> s_render_width{640};
static std::atomic<u32> s_render_height{448};

void OEHost::SetRenderSurface(void* view, u32 width, u32 height)
{
	s_render_width = width;
	s_render_height = height;
	s_render_view = view;
}

static std::optional<WindowInfo> BuildWindowInfo()
{
	// The engine needs a view to attach its Metal layer to, even though the picture
	// goes to OpenEmu's texture instead (see the patch). Without a view it stays
	// surfaceless and skips every frame.
	WindowInfo wi;
	void* view = s_render_view.load();
	wi.type = view ? WindowInfo::Type::MacOS : WindowInfo::Type::Surfaceless;
	wi.window_handle = view;
	wi.surface_width = s_render_width;
	wi.surface_height = s_render_height;
	wi.surface_scale = 1.0f;
	return wi;
}

std::optional<WindowInfo> Host::GetTopLevelWindowInfo()
{
	return BuildWindowInfo();
}

void Host::OnInputDeviceConnected(const std::string_view identifier, const std::string_view device_name)
{
}

void Host::OnInputDeviceDisconnected(const InputBindingKey key, const std::string_view identifier)
{
}

void Host::SetMouseMode(bool relative_mode, bool hide_cursor)
{
}

void Host::SetMouseLock(bool state)
{
}

static std::function<void(u32, float, float)> s_vibration_callback;

void OEHost::SetVibrationCallback(std::function<void(u32 pad, float large, float small)> callback)
{
	s_vibration_callback = std::move(callback);
}

void Host::SetPadVibration(u32 pad_index, float large_or_single_motor_intensity, float small_motor_intensity)
{
	if (s_vibration_callback)
		s_vibration_callback(pad_index, large_or_single_motor_intensity, small_motor_intensity);
}

static std::function<void()> s_frame_callback;

void OEHost::SetFrameCallback(std::function<void()> callback)
{
	s_frame_callback = std::move(callback);
}

u32 OEHost::ReadAchievementsMemory(u32 address, u8* buffer, u32 num_bytes)
{
	// The same map as the engine's Achievements::ClientReadMemory. RetroAchievements' PS2 sets
	// see only the first 32 MB of RAM, even when the engine exposes the 128 MB devkit RAM.
	constexpr u32 scratch_start = Ps2MemSize::MainRam;
	constexpr u32 map_end = scratch_start + Ps2MemSize::Scratch;
	if (!eeMem || address >= map_end)
		return 0;

	const u32 count = std::min(num_bytes, map_end - address);
	if (address + count <= scratch_start)
	{
		std::memcpy(buffer, &eeMem->Main[address], count);
	}
	else if (address >= scratch_start)
	{
		std::memcpy(buffer, &eeMem->Scratch[address - scratch_start], count);
	}
	else
	{
		// Straddles the end of RAM and the start of the scratchpad.
		const u32 from_ram = scratch_start - address;
		std::memcpy(buffer, &eeMem->Main[address], from_ram);
		std::memcpy(buffer + from_ram, &eeMem->Scratch[0], count - from_ram);
	}
	return count;
}

// CPU thread. The engine finds cheats by the disc's serial ("<serial>_*.pnach" in the cheats
// folder) and turns on the groups named in [Cheats] Enable, so write OpenEmu's cheats as one
// file of named groups, list the names, and have the engine reload. The file name keeps clear of
// the "<serial>_<CRC>.pnach" names the engine itself would use.
static void ApplyCheats()
{
	if (!VMManager::HasValidVM())
		return;
	const std::string serial = VMManager::GetDiscSerial();
	if (serial.empty())
		return; // the BIOS menu, or a disc the engine could not identify

	std::vector<OEHost::Cheat> cheats;
	{
		std::lock_guard<std::mutex> lock(s_cheats_lock);
		cheats = s_cheats;
	}

	const std::string path = Path::Combine(s_cheats_folder, serial + "_OPENEMU.pnach");
	std::vector<std::string> names;
	if (cheats.empty())
	{
		if (FileSystem::FileExists(path.c_str()))
			FileSystem::DeleteFilePath(path.c_str());
	}
	else
	{
		std::string pnach;
		for (const OEHost::Cheat& cheat : cheats)
		{
			pnach += "[" + cheat.name + "]\n" + cheat.pnach + "\n";
			names.push_back(cheat.name);
		}
		FileSystem::EnsureDirectoryExists(s_cheats_folder.c_str(), false);
		if (!FileSystem::WriteStringToFile(path.c_str(), pnach))
		{
			Console.ErrorFmt("(OEHost) Could not write cheats to {}", path);
			names.clear();
		}
	}

	bool enable_changed;
	{
		auto lock = Host::GetSettingsLock();
		const bool enable = !names.empty();
		enable_changed = s_base_settings->GetBoolValue("EmuCore", "EnableCheats", false) != enable;
		s_base_settings->SetBoolValue("EmuCore", "EnableCheats", enable);
		s_base_settings->SetStringList(Patch::CHEATS_CONFIG_SECTION, Patch::PATCH_ENABLE_CONFIG_KEY, names);
	}
	if (enable_changed)
		VMManager::ApplySettings();
	VMManager::ReloadPatches(true, true, false, false);
}

void OEHost::SetCheats(std::vector<Cheat> cheats)
{
	{
		std::lock_guard<std::mutex> lock(s_cheats_lock);
		s_cheats = std::move(cheats);
	}
	// Dropped when no CPU thread runs; Host::OnGameChanged applies them once a disc is running.
	Host::RunOnCPUThread(ApplyCheats, false);
}

std::shared_ptr<std::vector<u8>> OEHost::CopyMainRAM(std::chrono::milliseconds timeout)
{
	auto ram = std::make_shared<std::vector<u8>>();
	const bool finished = RunOnCPUThreadAndWait([ram]() {
		if (VMManager::HasValidVM() && eeMem)
			ram->assign(eeMem->Main, eeMem->Main + Ps2MemSize::MainRam);
	}, timeout);
	if (!finished || ram->empty())
		return nullptr;
	return ram;
}

std::optional<WindowInfo> Host::AcquireRenderWindow(bool recreate_window)
{
	return BuildWindowInfo();
}

void Host::ReleaseRenderWindow()
{
}

void Host::BeginPresentFrame()
{
}

void Host::RequestResizeHostDisplay(s32 width, s32 height)
{
}

void Host::OnVMStarting()
{
}

void Host::OnVMStarted()
{
}

void Host::OnVMDestroyed()
{
}

void Host::OnVMPaused()
{
}

void Host::OnVMResumed()
{
}

void Host::OnGameChanged(const std::string& title, const std::string& elf_override, const std::string& disc_path,
	const std::string& disc_serial, u32 disc_crc, u32 current_crc)
{
	if (!title.empty())
		INFO_LOG("Game changed: {} (serial {}, CRC {:08X})", title, disc_serial, current_crc);
	// The engine has just loaded the new game's patches; give it OpenEmu's cheats for this serial.
	// Queued, because the engine is still in the middle of the game change.
	if (!disc_serial.empty())
		Host::RunOnCPUThread(ApplyCheats, false);
}

void Host::OnPerformanceMetricsUpdated()
{
}

void Host::OnSaveStateLoading(const std::string_view filename)
{
}

void Host::OnSaveStateLoaded(const std::string_view filename, bool was_successful)
{
}

void Host::OnSaveStateSaved(const std::string_view filename)
{
}

void Host::PumpMessagesOnCPUThread()
{
	if (s_shutdown_requested.load(std::memory_order_acquire) && VMManager::HasValidVM())
		VMManager::SetState(VMState::Stopping);

	// The engine calls this once per vsync while the machine runs, which is exactly the
	// once-per-frame point RetroAchievements needs.
	if (s_frame_callback)
		s_frame_callback();

	DrainCPUThreadQueue();
}

void Host::RunOnCPUThread(std::function<void()> function, bool block)
{
	BLOCKING_HOST_CALL_ASSERT(block);
	if (block)
	{
		if (s_cpu_thread_id.load(std::memory_order_acquire) == std::this_thread::get_id())
		{
			function();
			return;
		}

		std::mutex done_lock;
		std::condition_variable done_cv;
		bool done = false;
		auto wrapped = [&function, &done_lock, &done_cv, &done]() {
			function();
			std::lock_guard<std::mutex> lk(done_lock);
			done = true;
			done_cv.notify_all();
		};
		{
			std::lock_guard<std::mutex> lock(s_cpu_queue_lock);
			// No CPU thread will run it, so waiting would never end.
			if (!s_cpu_queue_open)
				return;
			s_cpu_queue.emplace_back(std::move(wrapped));
		}
		s_cpu_queue_cv.notify_all();
		std::unique_lock<std::mutex> lk(done_lock);
		done_cv.wait(lk, [&done]() { return done; });
		return;
	}

	{
		std::lock_guard<std::mutex> lock(s_cpu_queue_lock);
		if (!s_cpu_queue_open)
			return;
		s_cpu_queue.emplace_back(std::move(function));
	}
	s_cpu_queue_cv.notify_all();
}

// The MTGS ring has a single producer, so a caller that is not the CPU thread has
// to arrive through it. The CPU thread drains this queue every vsync.
void Host::RunOnGSThread(std::function<void()> function)
{
	RunOnCPUThread([fn = std::move(function)]() {
		if (MTGS::IsOpen())
			MTGS::RunOnGSThread(std::move(fn));
	});
}

void Host::RefreshGameListAsync(bool invalidate_cache)
{
}

void Host::CancelGameListRefresh()
{
}

bool Host::IsFullscreen()
{
	return true;
}

void Host::SetFullscreen(bool enabled)
{
}

void Host::RequestExitApplication(bool allow_confirm)
{
	s_shutdown_requested.store(true, std::memory_order_release);
	if (VMManager::HasValidVM())
		VMManager::SetState(VMState::Stopping);
}

void Host::RequestExitBigPicture()
{
}

void Host::RequestVMShutdown(bool allow_confirm, bool allow_save_state, bool default_save_state)
{
	VMManager::SetState(VMState::Stopping);
}

void Host::OnAchievementsLoginSuccess(const char* username, u32 points, u32 sc_points, u32 unread_messages)
{
}

void Host::OnAchievementsLoginRequested(Achievements::LoginRequestReason reason)
{
}

void Host::OnAchievementsHardcoreModeChanged(bool enabled)
{
}

bool Host::HasNativeAchievementNotifications()
{
	return false;
}

void Host::OnAchievementNotification(const char*, float, const char*, const char*, const char*)
{
}

void Host::OnAchievementsRefreshed()
{
}

void Host::OnCoverDownloaderOpenRequested()
{
}

void Host::OnCreateMemoryCardOpenRequested()
{
}

bool Host::InBatchMode()
{
	return true;
}

bool Host::InNoGUIMode()
{
	return true;
}

bool Host::ShouldPreferHostFileSelector()
{
	return false;
}

void Host::OpenHostFileSelectorAsync(std::string_view title, bool select_directory, FileSelectorCallback callback,
	FileSelectorFilters filters, std::string_view initial_directory)
{
	callback(std::string());
}

int Host::LocaleSensitiveCompare(std::string_view lhs, std::string_view rhs)
{
	const int res = std::strncmp(lhs.data(), rhs.data(), std::min(lhs.size(), rhs.size()));
	if (res != 0)
		return res;
	return lhs.size() > rhs.size() ? 1 : (lhs.size() < rhs.size() ? -1 : 0);
}

s32 Host::Internal::GetTranslatedStringImpl(
	const std::string_view context, const std::string_view msg, char* tbuf, size_t tbuf_space)
{
	if (msg.size() > tbuf_space)
		return -1;
	if (msg.empty())
		return 0;

	std::memcpy(tbuf, msg.data(), msg.size());
	return static_cast<s32>(msg.size());
}

std::string Host::TranslatePluralToString(const char* context, const char* msg, const char* disambiguation, int count)
{
	TinyString count_str = TinyString::from_format("{}", count);

	std::string ret(msg);
	for (;;)
	{
		std::string::size_type pos = ret.find("%n");
		if (pos == std::string::npos)
			break;
		ret.replace(pos, 2, count_str.view());
	}
	return ret;
}

std::optional<u32> InputManager::ConvertHostKeyboardStringToCode(const std::string_view str)
{
	return std::nullopt;
}

std::optional<std::string> InputManager::ConvertHostKeyboardCodeToString(u32 code)
{
	return std::nullopt;
}

const char* InputManager::ConvertHostKeyboardCodeToIcon(u32 code)
{
	return nullptr;
}

BEGIN_HOTKEY_LIST(g_host_hotkeys)
END_HOTKEY_LIST()
