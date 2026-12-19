// FISH auth redirect: a fork of Sinum by Project Nova (see ../LICENSE.Sinum)

#include "scanner.h"

#include <cstring>

namespace Scanner
{
	std::vector<Section> GetSections(uintptr_t Module)
	{
		std::vector<Section> Result;
		auto Dos = reinterpret_cast<PIMAGE_DOS_HEADER>(Module);
		if (!Module || Dos->e_magic != IMAGE_DOS_SIGNATURE)
			return Result;

		auto Nt = reinterpret_cast<PIMAGE_NT_HEADERS64>(Module + Dos->e_lfanew);
		auto Header = IMAGE_FIRST_SECTION(Nt);
		for (WORD i = 0; i < Nt->FileHeader.NumberOfSections; i++, Header++)
		{
			char Name[9] = {};
			memcpy(Name, Header->Name, 8);
			Section Entry;
			Entry.Start = Module + Header->VirtualAddress;
			Entry.Size = Header->Misc.VirtualSize;
			Entry.Executable = (Header->Characteristics & IMAGE_SCN_MEM_EXECUTE) != 0;
			Entry.Name = Name;
			if ((Header->Characteristics & IMAGE_SCN_CNT_UNINITIALIZED_DATA) && !(Header->Characteristics & IMAGE_SCN_CNT_INITIALIZED_DATA))
				continue;
			Result.push_back(Entry);
		}
		return Result;
	}

	std::vector<uintptr_t> FindWideStrings(uintptr_t Module, const wchar_t* String)
	{
		std::vector<uintptr_t> Result;
		const auto Bytes = (wcslen(String) + 1) * sizeof(wchar_t);
		for (const auto& Section : GetSections(Module))
		{
			if (Section.Executable || Section.Size < Bytes)
				continue;

			auto Data = reinterpret_cast<const uint8_t*>(Section.Start);
			for (size_t i = 0; i + Bytes <= Section.Size; i += 2)
			{
				if (memcmp(Data + i, String, Bytes) == 0)
					Result.push_back(Section.Start + i);
			}
		}
		return Result;
	}

	std::vector<uintptr_t> FindRipReferences(uintptr_t Module, uintptr_t Target)
	{
		std::vector<uintptr_t> Result;
		for (const auto& Section : GetSections(Module))
		{
			if (!Section.Executable || Section.Size < 7)
				continue;

			auto Data = reinterpret_cast<const uint8_t*>(Section.Start);
			for (size_t i = 0; i + 7 <= Section.Size; i++)
			{
				// REX.W (48/4C) + lea (8D) or mov (8B) + ModRM with mod=00, rm=101 (RIP-relative)
				if ((Data[i] != 0x48 && Data[i] != 0x4C) || (Data[i + 1] != 0x8D && Data[i + 1] != 0x8B) || (Data[i + 2] & 0xC7) != 0x05)
					continue;

				int32_t Displacement;
				memcpy(&Displacement, Data + i + 3, 4);
				if (Section.Start + i + 7 + Displacement == Target)
					Result.push_back(Section.Start + i);
			}
		}
		return Result;
	}

	std::vector<uintptr_t> FindPointerReferences(uintptr_t Module, uintptr_t Target)
	{
		std::vector<uintptr_t> Result;
		for (const auto& Section : GetSections(Module))
		{
			if (Section.Executable)
				continue;

			auto Start = (Section.Start + 7) & ~static_cast<uintptr_t>(7);
			for (auto Slot = Start; Slot + 8 <= Section.Start + Section.Size; Slot += 8)
			{
				if (*reinterpret_cast<const uintptr_t*>(Slot) == Target)
					Result.push_back(Slot);
			}
		}
		return Result;
	}

	uintptr_t FindPattern(uintptr_t Module, const char* Pattern)
	{
		std::vector<int> Bytes;
		for (auto Cursor = Pattern; *Cursor;)
		{
			if (*Cursor == ' ')
			{
				Cursor++;
			}
			else if (*Cursor == '?')
			{
				Bytes.push_back(-1);
				while (*Cursor == '?')
					Cursor++;
			}
			else
			{
				Bytes.push_back(static_cast<int>(strtoul(Cursor, const_cast<char**>(&Cursor), 16)));
			}
		}

		for (const auto& Section : GetSections(Module))
		{
			if (!Section.Executable || Section.Size < Bytes.size())
				continue;

			auto Data = reinterpret_cast<const uint8_t*>(Section.Start);
			for (size_t i = 0; i + Bytes.size() <= Section.Size; i++)
			{
				size_t k = 0;
				while (k < Bytes.size() && (Bytes[k] == -1 || Data[i + k] == Bytes[k]))
					k++;
				if (k == Bytes.size())
					return Section.Start + i;
			}
		}
		return 0;
	}

	uintptr_t FunctionStart(uintptr_t Address)
	{
		DWORD64 ImageBase = 0;
		auto Function = RtlLookupFunctionEntry(Address, &ImageBase, nullptr);
		if (!Function)
			return 0;

		// A function split in chunks has chained unwind info pointing at its primary entry
		for (int Depth = 0; Depth < 32; Depth++)
		{
			auto Info = reinterpret_cast<const uint8_t*>(ImageBase + Function->UnwindData);
			if (!((Info[0] >> 3) & UNW_FLAG_CHAININFO))
				break;

			const uint8_t CodeCount = Info[2];
			Function = reinterpret_cast<PRUNTIME_FUNCTION>(const_cast<uint8_t*>(Info) + 4 + 2 * ((CodeCount + 1) & ~1));
		}
		return ImageBase + Function->BeginAddress;
	}

	uintptr_t ScanBackwards(uintptr_t Address, const std::vector<std::vector<uint8_t>>& Prologues, int Limit)
	{
		for (const auto& Prologue : Prologues)
		{
			for (int i = 1; i < Limit; i++)
			{
				auto Candidate = reinterpret_cast<const uint8_t*>(Address - i);
				if (memcmp(Candidate, Prologue.data(), Prologue.size()) == 0)
					return Address - i;
			}
		}
		return 0;
	}

	bool WritePointer(uintptr_t Slot, void* Value)
	{
		DWORD Protection;
		if (!VirtualProtect(reinterpret_cast<LPVOID>(Slot), sizeof(void*), PAGE_READWRITE, &Protection))
			return false;

		*reinterpret_cast<void**>(Slot) = Value;
		DWORD Ignored;
		VirtualProtect(reinterpret_cast<LPVOID>(Slot), sizeof(void*), Protection, &Ignored);
		return true;
	}

	bool WriteByte(uintptr_t Address, uint8_t Value)
	{
		DWORD Protection;
		if (!VirtualProtect(reinterpret_cast<LPVOID>(Address), 1, PAGE_EXECUTE_READWRITE, &Protection))
			return false;

		*reinterpret_cast<uint8_t*>(Address) = Value;
		DWORD Ignored;
		VirtualProtect(reinterpret_cast<LPVOID>(Address), 1, Protection, &Ignored);
		FlushInstructionCache(GetCurrentProcess(), reinterpret_cast<LPCVOID>(Address), 1);
		return true;
	}
}
