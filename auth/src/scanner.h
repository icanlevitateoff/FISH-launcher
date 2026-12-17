// FISH auth redirect: a fork of Sinum by Project Nova (see ../LICENSE.Sinum)
// Small PE scanner: replaces Memcury so failures are logged instead of shown
// as message boxes, and finds functions through the .pdata unwind table
// instead of guessing prologues.

#pragma once

#include <windows.h>

#include <cstdint>
#include <string>
#include <vector>

namespace Scanner
{
	struct Section
	{
		uintptr_t Start;
		size_t Size;
		bool Executable;
		std::string Name;
	};

	std::vector<Section> GetSections(uintptr_t Module);

	// Every occurrence of the UTF-16 string (with its terminator) in non-executable sections
	std::vector<uintptr_t> FindWideStrings(uintptr_t Module, const wchar_t* String);

	// Every RIP-relative lea/mov in executable sections whose operand is Target
	std::vector<uintptr_t> FindRipReferences(uintptr_t Module, uintptr_t Target);

	// Every 8-byte aligned pointer to Target in non-executable sections (vtable slots)
	std::vector<uintptr_t> FindPointerReferences(uintptr_t Module, uintptr_t Target);

	// "48 8B ? ?" style pattern in executable sections, 0 if not found
	uintptr_t FindPattern(uintptr_t Module, const char* Pattern);

	// Start of the function that contains Address, from .pdata (follows chained unwind info), 0 if unknown
	uintptr_t FunctionStart(uintptr_t Address);

	// Sinum's original approach: scan backwards from Address for one of the prologues
	uintptr_t ScanBackwards(uintptr_t Address, const std::vector<std::vector<uint8_t>>& Prologues, int Limit);

	bool WritePointer(uintptr_t Slot, void* Value);
	bool WriteByte(uintptr_t Address, uint8_t Value);
}
