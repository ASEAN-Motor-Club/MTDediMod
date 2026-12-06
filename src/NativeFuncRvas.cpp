#include "NativeFuncRvas.h"

#include <DynamicOutput/DynamicOutput.hpp>
#include <Helpers/String.hpp>
#include <Unreal/CoreUObject/UObject/Class.hpp>
#include <Unreal/Hooks/Hooks.hpp>
#include <Unreal/UObjectGlobals.hpp>

// Windows headers collide with UE's `check` macro in this tree.
#pragma push_macro("check")
#undef check
#include <windows.h>
#pragma pop_macro("check")

#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <string>
#include <vector>

using namespace RC;

namespace
{
	struct NativeFuncEntry
	{
		uint64_t rva = 0;
		std::string name;
		uint32_t flags = 0;
	};

	std::vector<NativeFuncEntry> g_entries;
	int g_dump_tick_delay = -1;
	uint64_t g_dump_callback_id = Unreal::Hook::ERROR_ID;

	// <MotorTown>/Saved/ServerLog (created if missing) — same walk-up the
	// hang-trace writer uses: exe -> Win64 -> Binaries -> MotorTown.
	auto ServerLogDir() -> std::string
	{
		char exe[MAX_PATH + 1] = {};
		if (GetModuleFileNameA(nullptr, exe, MAX_PATH) == 0)
		{
			return {};
		}
		std::string dir(exe);
		for (int up = 0; up < 3; ++up)
		{
			const size_t slash = dir.find_last_of("\\/");
			if (slash == std::string::npos)
			{
				return {};
			}
			dir.resize(slash);
		}
		std::string accum = dir;
		for (const char* comp : {"Saved", "ServerLog"})
		{
			accum += "\\";
			accum += comp;
			CreateDirectoryA(accum.c_str(), nullptr);
		}
		return accum;
	}

	auto FileExists(const std::string& path) -> bool
	{
		const DWORD attrs = GetFileAttributesA(path.c_str());
		return attrs != INVALID_FILE_ATTRIBUTES && (attrs & FILE_ATTRIBUTE_DIRECTORY) == 0;
	}

	auto JsonEscape(const std::string& in) -> std::string
	{
		std::string out;
		out.reserve(in.size() + 8);
		for (const char c : in)
		{
			switch (c)
			{
			case '"': out += "\\\""; break;
			case '\\': out += "\\\\"; break;
			case '\n': out += "\\n"; break;
			case '\r': out += "\\r"; break;
			case '\t': out += "\\t"; break;
			default:
				if (static_cast<unsigned char>(c) < 0x20)
				{
					char buf[8];
					std::snprintf(buf, sizeof(buf), "\\u%04x", static_cast<unsigned char>(c));
					out += buf;
				}
				else
				{
					out += c;
				}
			}
		}
		return out;
	}

	// Reads the UFunction's native entry field without depending on the exact
	// layout UE4SS exposes: GetFunc() returns a reference to the field, so the
	// field's address is &ref. MSVC stores a pointer-to-member-function there,
	// which is one 8-byte code pointer for these classes; read two words and take
	// the first that falls inside the game image so a 16-byte form also works.
	auto ReadEntryPoint(Unreal::UFunction* fn, uintptr_t image_base, uintptr_t image_end,
	                    uintptr_t& out_ptr) -> bool
	{
		uintptr_t words[2] = {0, 0};
		auto& ref = fn->GetFunc();
		std::memcpy(words, static_cast<const void*>(&ref), sizeof(words));
		for (const uintptr_t word : words)
		{
			if (word >= image_base && word < image_end)
			{
				out_ptr = word;
				return true;
			}
		}
		return false;
	}

	auto WriteDump(const std::string& dir) -> bool
	{
		const auto* base = reinterpret_cast<const uint8_t*>(GetModuleHandleW(nullptr));
		if (base == nullptr)
		{
			return false;
		}
		const auto* dos = reinterpret_cast<const IMAGE_DOS_HEADER*>(base);
		if (dos->e_magic != IMAGE_DOS_SIGNATURE)
		{
			return false;
		}
		const auto* nt = reinterpret_cast<const IMAGE_NT_HEADERS*>(base + dos->e_lfanew);
		if (nt->Signature != IMAGE_NT_SIGNATURE)
		{
			return false;
		}
		const uintptr_t image_base = reinterpret_cast<uintptr_t>(base);
		const uintptr_t image_end = image_base + nt->OptionalHeader.SizeOfImage;

		g_entries.clear();
		g_entries.reserve(40000);

		Unreal::UObjectGlobals::ForEachUObject([image_base, image_end](Unreal::UObject* object, int32_t, int32_t) {
			if (object == nullptr || !object->IsA<Unreal::UFunction>())
			{
				return LoopAction::Continue;
			}
			auto* fn = static_cast<Unreal::UFunction*>(object);
			uintptr_t entry = 0;
			if (!ReadEntryPoint(fn, image_base, image_end, entry))
			{
				// Script/blueprint thunks, native trampolines in other modules, nulls.
				return LoopAction::Continue;
			}
			NativeFuncEntry record;
			record.rva = static_cast<uint64_t>(entry - image_base);
			record.name = RC::to_string(fn->GetFullName());
			record.flags = fn->GetFunctionFlags();
			g_entries.push_back(std::move(record));
			return LoopAction::Continue;
		});

		std::sort(g_entries.begin(), g_entries.end(), [](const NativeFuncEntry& a, const NativeFuncEntry& b) {
			return a.rva < b.rva;
		});

		char exe_name[MAX_PATH + 1] = {};
		GetModuleFileNameA(nullptr, exe_name, MAX_PATH);
		const std::string out_path = dir + "\\native_func_rvas.json";
		std::ofstream out(out_path, std::ios::binary | std::ios::trunc);
		if (!out)
		{
			return false;
		}
		out << "{\n";
		out << "  \"exe\": \"" << JsonEscape(exe_name) << "\",\n";
		out << "  \"image_base\": \"0x" << std::hex << image_base << std::dec << "\",\n";
		out << "  \"image_size\": " << nt->OptionalHeader.SizeOfImage << ",\n";
		out << "  \"count\": " << g_entries.size() << ",\n";
		out << "  \"functions\": [\n";
		for (size_t i = 0; i < g_entries.size(); ++i)
		{
			const auto& e = g_entries[i];
			out << "    {\"rva\": \"0x" << std::hex << e.rva << std::dec << "\", \"flags\": " << e.flags
			    << ", \"name\": \"" << JsonEscape(e.name) << "\"}";
			out << (i + 1 == g_entries.size() ? "\n" : ",\n");
		}
		out << "  ]\n}\n";
		out.close();

		Output::send<LogLevel::Normal>(
			STR("[NativeFuncRvas] dumped {} in-image UFunction entry points to {}\n"),
			g_entries.size(), RC::to_wstring(out_path));
		return true;
	}

	void RunDump()
	{
		const std::string dir = ServerLogDir();
		if (dir.empty())
		{
			Output::send<LogLevel::Error>(STR("[NativeFuncRvas] could not resolve Saved/ServerLog\n"));
			return;
		}
		const std::string request = dir + "\\dump_native_funcs.request";
		if (!WriteDump(dir))
		{
			Output::send<LogLevel::Error>(STR("[NativeFuncRvas] dump failed\n"));
			return;
		}
		// Rename the request so a later restart does not dump again.
		const std::string done = dir + "\\dump_native_funcs.done";
		DeleteFileA(done.c_str());
		MoveFileA(request.c_str(), done.c_str());
	}
} // namespace

void MaybeScheduleNativeFuncDump()
{
	const std::string dir = ServerLogDir();
	if (dir.empty())
	{
		return;
	}
	if (!FileExists(dir + "\\dump_native_funcs.request"))
	{
		return;
	}

	// A handful of ticks is enough: UFunction objects are registered when the
	// modules load, so they already exist by the first frame. Keep this small —
	// a stalled server (5s+ frames) can take minutes to reach a large tick count.
	g_dump_tick_delay = 10;
	Output::send<LogLevel::Normal>(
		STR("[NativeFuncRvas] request file found — dumping native entry points in {} ticks\n"),
		g_dump_tick_delay);

	auto callback = [](Unreal::Hook::TCallbackIterationData<void>&, Unreal::UEngine*, float, bool) {
		if (g_dump_tick_delay < 0)
		{
			return;
		}
		if (--g_dump_tick_delay > 0)
		{
			return;
		}
		g_dump_tick_delay = -1;
		RunDump();
		if (g_dump_callback_id != Unreal::Hook::ERROR_ID)
		{
			Unreal::Hook::UnregisterCallback(g_dump_callback_id);
			g_dump_callback_id = Unreal::Hook::ERROR_ID;
		}
	};

	g_dump_callback_id = Unreal::Hook::RegisterEngineTickPreCallback(
		callback,
		Unreal::Hook::FCallbackOptions{
			.bOnce = false,
			.bReadonly = true,
			.OwnerModName = STR("MotorTownMods"),
			.HookName = STR("NativeFuncRvasDump")
		});

	if (g_dump_callback_id == Unreal::Hook::ERROR_ID)
	{
		Output::send<LogLevel::Error>(STR("[NativeFuncRvas] failed to register tick callback\n"));
	}
}
