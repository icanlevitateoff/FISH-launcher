// FISH auth redirect: a fork of Sinum by Project Nova (see ../LICENSE.Sinum)

#pragma once

#include <windows.h>

#include <cstdint>
#include <cwchar>
#include <string>

// Unreal's FString layout: TArray<TCHAR> { Data, Num, Max }, Num counts the terminator.
// Strings we build are allocated from our own heap and never freed: the game copies
// them in SetURL, so we never need the game's allocator (FMemory::Realloc).
struct FString
{
	wchar_t* Data = nullptr;
	int32_t Num = 0;
	int32_t Max = 0;

	FString() = default;

	explicit FString(const std::wstring& Value)
	{
		Num = Max = static_cast<int32_t>(Value.size() + 1);
		Data = static_cast<wchar_t*>(HeapAlloc(GetProcessHeap(), 0, Num * sizeof(wchar_t)));
		if (!Data)
		{
			Num = Max = 0;
			return;
		}
		memcpy(Data, Value.c_str(), Num * sizeof(wchar_t));
	}

	bool IsValid() const
	{
		return Data && Num > 0 && Num <= Max && Num < 65536 && Data[Num - 1] == 0;
	}

	std::wstring ToString() const
	{
		return IsValid() ? std::wstring(Data, Num - 1) : std::wstring();
	}
};

class FCurlHttpRequest; // or any IHttpRequest implementation (EOS SDK)

namespace Http
{
	// IHttpRequest vtable slots, as Sinum uses them (checked by Sinum up to 23.50)
	extern int GetURLIndex;
	extern int SetURLIndex;

	bool GetURL(FCurlHttpRequest* Request, std::wstring& Out);
	void SetURL(FCurlHttpRequest* Request, const std::wstring& URL);
}
