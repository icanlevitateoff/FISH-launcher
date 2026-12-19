# Auth redirect DLL

A fork of [Sinum](https://github.com/projectnovafn/Sinum) by Project Nova (Windows
part, commit 19fbed9), licensed under its MIT license with the Project Era clause:
see [LICENSE.Sinum](LICENSE.Sinum). The launcher injects it into Fortnite as
`sinum.dll` so requests to Epic's online services go to the launcher's backend
(`http://127.0.0.1:3551`).

It replaces `FCurlHttpRequest::ProcessRequest` in its vtable (and the EOS SDK's
equivalent), like Sinum. Differences:

- The hooked function is found through the `.pdata` unwind table and must be
  referenced from a vtable. Every reference to each of Sinum's strings is tried, so
  a string referenced from another function first doesn't break the hook.
- Failures go to `%TEMP%\FishMP\auth.log` (inside the Proton prefix on Linux)
  instead of a Memcury message box.
- Our strings are allocated on our own heap, so FMemory::Realloc isn't needed.
- Environment overrides: `FISH_AUTH_URL` (backend), `FISH_AUTH_GETURL_INDEX` and
  `FISH_AUTH_SETURL_INDEX` (IHttpRequest vtable slots, 0 and 10 by default).

Build with the mingw-w64 cross compiler (`pacman -S mingw-w64-gcc`): `make`, which
writes `../gui/assets/build/sinum.dll`. `linux/build.sh` and CI build it too.
