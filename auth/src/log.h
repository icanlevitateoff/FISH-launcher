// FISH auth redirect: a fork of Sinum by Project Nova (see ../LICENSE.Sinum)
// Logs to %TEMP%\FishMP\auth.log and to the debugger (WINEDEBUG=+debugstr)

#pragma once

#include <windows.h>

#include <cstdarg>
#include <cstdio>

namespace Log
{
	inline CRITICAL_SECTION& Lock()
	{
		static CRITICAL_SECTION Section;
		static bool Initialized = [] { InitializeCriticalSection(&Section); return true; }();
		(void)Initialized;
		return Section;
	}

	inline FILE* File()
	{
		static FILE* Handle = [] {
			wchar_t Path[MAX_PATH];
			auto Length = GetTempPathW(MAX_PATH, Path);
			if (!Length || Length > MAX_PATH - 32)
				return static_cast<FILE*>(nullptr);

			wcscat(Path, L"FishMP");
			CreateDirectoryW(Path, nullptr);
			wcscat(Path, L"\\auth.log");
			return _wfopen(Path, L"a");
		}();
		return Handle;
	}

	inline void Write(const char* Format, ...)
	{
		char Message[2048];
		va_list Args;
		va_start(Args, Format);
		vsnprintf(Message, sizeof(Message), Format, Args);
		va_end(Args);

		SYSTEMTIME Time;
		GetLocalTime(&Time);
		char Line[2200];
		snprintf(Line, sizeof(Line), "%02d:%02d:%02d.%03d [%lu] %s\n", Time.wHour, Time.wMinute, Time.wSecond, Time.wMilliseconds, GetCurrentProcessId(), Message);

		EnterCriticalSection(&Lock());
		OutputDebugStringA(Line);
		if (auto Handle = File())
		{
			fputs(Line, Handle);
			fflush(Handle);
		}
		LeaveCriticalSection(&Lock());
	}
}
