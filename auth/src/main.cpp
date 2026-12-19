// FISH auth redirect: a fork of Sinum by Project Nova (see ../LICENSE.Sinum)
//
// Redirects the game's (and the EOS SDK's) requests for Epic's online services to
// the launcher's backend, by replacing FCurlHttpRequest::ProcessRequest in its vtable.
// Changes from Sinum:
//  - the hooked function is found through .pdata and must be referenced from a vtable,
//    trying every reference to each of Sinum's strings, so a stat string referenced
//    from somewhere else (newer builds) doesn't break the hook
//  - failures are logged to %TEMP%\FishMP\auth.log instead of a Memcury message box
//  - our FStrings live on our own heap, so FMemory::Realloc isn't needed
//  - the backend url and the vtable slots can be overridden through the environment

#include <windows.h>

#include <cstdlib>
#include <string>
#include <vector>

#include "log.h"
#include "scanner.h"
#include "unreal.h"

namespace
{
	std::wstring BackendUrl = L"http://127.0.0.1:3551";

	const wchar_t* const RedirectedDomains[] = {
		L"game-social.epicgames.com",
		L"ol.epicgames.com",
		L"ol.epicgames.net",
		L"on.epicgames.com",
		L"ak.epicgames.com",
		L"epicgames.dev"
	};

	std::string Narrow(const std::wstring& Value)
	{
		std::string Result;
		for (auto Character : Value)
			Result.push_back(Character < 128 ? static_cast<char>(Character) : '?');
		return Result;
	}

	std::wstring Environment(const wchar_t* Name)
	{
		wchar_t Buffer[1024];
		auto Length = GetEnvironmentVariableW(Name, Buffer, 1024);
		return Length && Length < 1024 ? std::wstring(Buffer, Length) : std::wstring();
	}

	uintptr_t ModuleOffset(uintptr_t Module, uintptr_t Address)
	{
		return Address >= Module ? Address - Module : Address;
	}

	LONG RedirectCount = 0;

	FCurlHttpRequest* Redirect(FCurlHttpRequest* Request)
	{
		std::wstring Url;
		if (!Http::GetURL(Request, Url))
		{
			static LONG Warned = 0;
			if (InterlockedExchange(&Warned, 1) == 0)
				Log::Write("GetURL (vtable slot %d) didn't return a valid string: is the slot right for this build?", Http::GetURLIndex);
			return Request;
		}

		for (auto Domain : RedirectedDomains)
		{
			auto Index = Url.find(Domain);
			if (Index == std::wstring::npos)
				continue;

			auto NewUrl = BackendUrl + Url.substr(Index + wcslen(Domain));
			Http::SetURL(Request, NewUrl);

			auto Count = InterlockedIncrement(&RedirectCount);
			if (Count <= 300)
			{
				std::wstring Check;
				const bool Applied = Http::GetURL(Request, Check) && Check == NewUrl;
				Log::Write("%s %s -> %s", Applied ? "Redirected" : "FAILED to redirect (SetURL slot wrong?)", Narrow(Url).c_str(), Narrow(NewUrl).c_str());
			}
			else if (Count == 301)
			{
				Log::Write("Further redirects aren't logged");
			}
			return Request;
		}

		return Request;
	}

	using ProcessRequestFn = bool (*)(FCurlHttpRequest*);
	ProcessRequestFn GameProcessRequest = nullptr;
	ProcessRequestFn EosProcessRequest = nullptr;

	bool GameProcessRequestHook(FCurlHttpRequest* Request)
	{
		return GameProcessRequest(Redirect(Request));
	}

	bool EosProcessRequestHook(FCurlHttpRequest* Request)
	{
		return EosProcessRequest(Redirect(Request));
	}

	struct Candidate
	{
		const wchar_t* String;
		std::vector<std::vector<uint8_t>> Prologues; // Sinum's fallback when .pdata has no entry
		int Limit;
	};

	// Finds the virtual function that references one of the strings and patches every
	// vtable slot that points to it. Returns the original function, or null.
	ProcessRequestFn HookProcessRequest(const char* Name, uintptr_t Module, const std::vector<Candidate>& Candidates, void* Hook)
	{
		for (const auto& Candidate : Candidates)
		{
			auto Strings = Scanner::FindWideStrings(Module, Candidate.String);
			Log::Write("%s: '%s' found %zu time(s)", Name, Narrow(Candidate.String).c_str(), Strings.size());
			for (auto String : Strings)
			{
				auto References = Scanner::FindRipReferences(Module, String);
				Log::Write("%s:   string at +0x%llx has %zu code reference(s)", Name, (unsigned long long)ModuleOffset(Module, String), References.size());
				for (auto Reference : References)
				{
					std::vector<uintptr_t> Starts;
					if (auto Start = Scanner::FunctionStart(Reference))
						Starts.push_back(Start);
					if (auto Start = Scanner::ScanBackwards(Reference, Candidate.Prologues, Candidate.Limit))
						Starts.push_back(Start);

					for (auto Start : Starts)
					{
						auto Slots = Scanner::FindPointerReferences(Module, Start);
						Log::Write("%s:     reference at +0x%llx, function +0x%llx, %zu vtable slot(s)", Name,
							(unsigned long long)ModuleOffset(Module, Reference), (unsigned long long)ModuleOffset(Module, Start), Slots.size());
						if (Slots.empty())
							continue;

						for (auto Slot : Slots)
						{
							const bool Written = Scanner::WritePointer(Slot, Hook);
							Log::Write("%s:     %s slot +0x%llx", Name, Written ? "hooked" : "CANNOT write", (unsigned long long)ModuleOffset(Module, Slot));
						}
						return reinterpret_cast<ProcessRequestFn>(Start);
					}
				}
			}
		}

		Log::Write("%s: ProcessRequest NOT found, requests won't be redirected", Name);
		return nullptr;
	}

	void PatchReturn(uintptr_t Address, const char* Name)
	{
		if (Address && Scanner::WriteByte(Address, 0xC3))
			Log::Write("Patched %s at +0x%llx", Name, (unsigned long long)ModuleOffset((uintptr_t)GetModuleHandleW(nullptr), Address));
	}

	// Sinum's Core::Init: keep the game from exiting when it isn't connected to a server
	void PatchRequestExit(uintptr_t Module)
	{
		PatchReturn(Scanner::FindPattern(Module, "48 89 5C 24 ? 48 89 74 24 ? 57 48 83 EC 20 33 DB 0F B6 F9 80 3D ? ? ? ? ? 48 8B F2 72 27 48 85 D2 48 8D 05"), "RequestExit (24.40)");
		PatchReturn(Scanner::FindPattern(Module, "88 4C 24 08 53 48 83 EC 20 80 3D ? ? ? ? ? 8A D9 72 0A 4C 8D 4C 24"), "RequestExit (22.30, 23.50)");

		// S16 and above: RequestExitWithStatus jumps to the real implementation
		auto Strings = Scanner::FindWideStrings(Module, L"FPlatformMisc::RequestExitWithStatus(%i, %i)");
		if (Strings.empty())
			return;

		auto References = Scanner::FindRipReferences(Module, Strings[0]);
		if (References.empty())
			return;

		auto Cursor = reinterpret_cast<uint8_t*>(References[0]);
		uint8_t* Push = nullptr;
		for (int i = 1; i < 200 && !Push; i++)
		{
			if (Cursor[-i] == 0x57)
				Push = Cursor - i;
		}
		if (!Push)
			return;

		uint8_t* Jump = nullptr;
		for (int i = 1; i < 15 && !Jump; i++)
		{
			if (Push[-i] == 0xE9)
				Jump = Push - i;
		}
		if (!Jump)
			return;

		PatchReturn(reinterpret_cast<uintptr_t>(Jump + 6), "RequestExitWithStatus");

		auto Unsafe = Scanner::FindWideStrings(Module, L"UnsafeEnvironment_Title");
		if (Unsafe.empty())
			return;

		auto UnsafeReferences = Scanner::FindRipReferences(Module, Unsafe[0]);
		if (UnsafeReferences.empty())
			return;

		auto Code = reinterpret_cast<uint8_t*>(UnsafeReferences[0]);
		for (int i = 1; i < 200; i++)
		{
			if (Code[-i] == 0x0F && Code[-i + 1] == 0x84)
			{
				if (Scanner::WriteByte(reinterpret_cast<uintptr_t>(Code - i + 1), 0x85))
					Log::Write("Patched the unsafe environment check");
				break;
			}
		}
	}

	DWORD WINAPI Main(LPVOID)
	{
		const auto Module = reinterpret_cast<uintptr_t>(GetModuleHandleW(nullptr));
		wchar_t ExecutablePath[MAX_PATH] = {};
		GetModuleFileNameW(nullptr, ExecutablePath, MAX_PATH);
		Log::Write("FISH auth redirect started in %s", Narrow(ExecutablePath).c_str());

		auto Url = Environment(L"FISH_AUTH_URL");
		if (!Url.empty())
		{
			while (!Url.empty() && Url.back() == L'/')
				Url.pop_back();
			BackendUrl = Url;
		}
		auto GetUrlIndex = Environment(L"FISH_AUTH_GETURL_INDEX");
		if (!GetUrlIndex.empty())
			Http::GetURLIndex = _wtoi(GetUrlIndex.c_str());
		auto SetUrlIndex = Environment(L"FISH_AUTH_SETURL_INDEX");
		if (!SetUrlIndex.empty())
			Http::SetURLIndex = _wtoi(SetUrlIndex.c_str());
		Log::Write("Backend %s, GetURL slot %d, SetURL slot %d", Narrow(BackendUrl).c_str(), Http::GetURLIndex, Http::SetURLIndex);

		// Wait for the game to be unpacked
		for (int i = 0; Scanner::FindWideStrings(Module, L"Fortnite").empty(); i++)
		{
			if (i == 240)
				Log::Write("Still waiting for the game to be unpacked...");
			Sleep(250);
		}
		Sleep(2500);

		PatchRequestExit(Module);

		const std::vector<Candidate> GameCandidates = {
			{ L"STAT_FCurlHttpRequest_ProcessRequest", { { 0x4C, 0x8B, 0xDC }, { 0x40, 0x53, 0x55 }, { 0x48, 0x8B, 0xC4 } }, 200 },
			{ L"Could not set libcurl options for easy handle, processing HTTP request failed. Increase verbosity for additional information.", {}, 0 },
			{ L"ProcessRequest failed. URL '%s' is not a valid HTTP request. %p", {}, 0 }
		};
		GameProcessRequest = HookProcessRequest("Game", Module, GameCandidates, reinterpret_cast<void*>(GameProcessRequestHook));

		// The EOS SDK makes its own requests; it can load after us
		for (int i = 0; i < 120; i++)
		{
			if (auto Eos = reinterpret_cast<uintptr_t>(GetModuleHandleW(L"EOSSDK-Win64-Shipping.dll")))
			{
				const std::vector<Candidate> EosCandidates = {
					{ L"ProcessRequest failed. URL '%s' is not using a whitelisted domain. %p", { { 0x48, 0x89, 0x5C } }, 2048 }
				};
				EosProcessRequest = HookProcessRequest("EOS", Eos, EosCandidates, reinterpret_cast<void*>(EosProcessRequestHook));
				break;
			}
			Sleep(500);
		}

		Log::Write("Ready");
		return 0;
	}
}

namespace Http
{
	int GetURLIndex = 0;
	int SetURLIndex = 10;

	bool GetURL(FCurlHttpRequest* Request, std::wstring& Out)
	{
		auto VTable = *reinterpret_cast<void***>(Request);
		FString Result;
		auto Returned = reinterpret_cast<FString* (*)(FCurlHttpRequest*, FString*)>(VTable[GetURLIndex])(Request, &Result);
		if (!Returned || !Returned->IsValid())
			return false;

		Out = Returned->ToString();
		return Out.rfind(L"http", 0) == 0 || Out.rfind(L"ws", 0) == 0;
	}

	void SetURL(FCurlHttpRequest* Request, const std::wstring& URL)
	{
		auto VTable = *reinterpret_cast<void***>(Request);
		FString Value(URL);
		reinterpret_cast<void (*)(FCurlHttpRequest*, FString*)>(VTable[SetURLIndex])(Request, &Value);
	}
}

extern "C" BOOL WINAPI DllMain(HINSTANCE Instance, DWORD Reason, LPVOID)
{
	if (Reason == DLL_PROCESS_ATTACH)
	{
		DisableThreadLibraryCalls(Instance);
		if (auto Thread = CreateThread(nullptr, 0, Main, nullptr, 0, nullptr))
			CloseHandle(Thread);
	}
	return TRUE;
}
