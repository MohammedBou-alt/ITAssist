// ITAssist 1.1.0-preview.1 Portable. Native Windows x64 launcher for the adjacent PS1.
// No installer, registry writes, downloads, or automatic administrator request.
#define UNICODE
#define _UNICODE
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <bcrypt.h>
#include <wchar.h>
#include <string.h>
#include "digest.h"

static const WCHAR title[] = L"ITAssist 1.1.0-preview.1 Portable";
static int fail(LPCWSTR message) {
    MessageBoxW(NULL, message, title, MB_OK | MB_ICONERROR);
    return 1;
}

static int matches(HANDLE file) {
    BCRYPT_ALG_HANDLE alg = NULL;
    BCRYPT_HASH_HANDLE hash = NULL;
    BYTE buf[16384], result[32];
    DWORD n;
    LARGE_INTEGER size;
    int ok = 0;
    if (!GetFileSizeEx(file, &size) || size.QuadPart > 1024*1024) return 0;
    if (BCryptOpenAlgorithmProvider(&alg, BCRYPT_SHA256_ALGORITHM, NULL, 0) < 0) goto done;
    if (BCryptCreateHash(alg, &hash, NULL, 0, NULL, 0, 0) < 0) goto done;
    for (;;) {
        if (!ReadFile(file, buf, sizeof(buf), &n, NULL)) goto done;
        if (!n) break;
        if (BCryptHashData(hash, buf, n, 0) < 0) goto done;
    }
    if (BCryptFinishHash(hash, result, sizeof(result), 0) == 0)
        ok = memcmp(expected, result, sizeof(result)) == 0;
done:
    if (hash) BCryptDestroyHash(hash);
    if (alg) BCryptCloseAlgorithmProvider(alg, 0);
    return ok;
}

// A zone stream is a clue only. It never changes the launch decision.
// Check its existence after a failure, without reading URLs or modifying metadata.
static int hasZoneStream(LPCWSTR script) {
    const WCHAR suffix[] = L":Zone.Identifier";
    WCHAR name[MAX_PATH];
    if (wcslen(script)+ARRAYSIZE(suffix)>ARRAYSIZE(name)) return 0;
    wcscpy(name, script);
    wcscat(name, suffix);
    HANDLE stream = CreateFileW(name, GENERIC_READ, FILE_SHARE_READ, NULL,
                                OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    if (stream == INVALID_HANDLE_VALUE) return 0;
    CloseHandle(stream);
    return 1;
}

static int exitNotice(DWORD code, int marked) {
    WCHAR msg[720] = L"PowerShell exited with code ";
    WCHAR number[11];
    int n = 10;
    number[n] = 0;
    do { number[--n] = (WCHAR)(L'0' + code % 10); code /= 10; } while (code);
    wcscat(msg, number+n);
    wcscat(msg, L".\n\n");
    if (marked) {
        wcscat(msg, L"Windows zone information is present on App\\ITAssist.ps1. "
                    L"PowerShell may require a signature for this downloaded file. "
                    L"ITAssist is unsigned.\n\n"
                    L"Read the Downloaded script section in README.txt to verify the file and check the error. "
                    L"ITAssist did not change the file or your settings.");
    } else {
        wcscat(msg, L"Open README.txt and follow Show the error to run the self-test in Windows PowerShell. "
                    L"If that passes, use the dashboard command there to see the startup error. "
                    L"Do not turn off security software.");
    }
    return fail(msg);
}

int WINAPI WinMain(HINSTANCE inst, HINSTANCE prev, LPSTR args, int show) {
    (void)inst; (void)prev; (void)show;
    int test = lstrcmpiA(args, "-SelfTest") == 0;
    if (*args && !test) return fail(L"Open ITAssist.exe directly or use ITAssist.exe -SelfTest.");
    WCHAR path[MAX_PATH], ps[MAX_PATH], command[2*MAX_PATH+160];
    const WCHAR app[] = L"App\\ITAssist.ps1";
    const WCHAR engine[] = L"\\WindowsPowerShell\\v1.0\\powershell.exe";
    DWORD n = GetModuleFileNameW(NULL, path, MAX_PATH);
    if (!n || n >= MAX_PATH) return fail(L"Extract ITAssist to a shorter path, such as C:\\DEV.");
    WCHAR *tail = wcsrchr(path, L'\\');
    if (!tail || tail-path > 166) return fail(L"Extract ITAssist to a shorter path, such as C:\\DEV.");
    wcscpy(tail+1, app);
    n = GetSystemDirectoryW(ps, MAX_PATH);
    if (!n || n + ARRAYSIZE(engine) > MAX_PATH) return fail(L"Cannot locate Windows PowerShell.");
    wcscat(ps, engine);
    HANDLE file = CreateFileW(path, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING,
                              FILE_ATTRIBUTE_NORMAL, NULL);
    if (file == INVALID_HANDLE_VALUE)
        return fail(L"Cannot read App\\ITAssist.ps1. Extract the entire ZIP and keep the App folder next to ITAssist.exe.");
    if (!matches(file)) {
        CloseHandle(file);
        return fail(L"App\\ITAssist.ps1 could not be verified. Extract a fresh copy of the original ZIP to a new folder.");
    }
    // Use a fixed -File argument, never evaluate input as a command. Preserve the
    // desktop shortcut's process-only RemoteSigned setting and Group Policy.
    wcscpy(command, L"\"");
    wcscat(command, ps);
    wcscat(command, L"\" -NoLogo -NoProfile -STA -ExecutionPolicy RemoteSigned -File \"");
    wcscat(command, path);
    wcscat(command, test ? L"\" -SelfTest" : L"\"");
    *tail = 0;
    STARTUPINFOW si = {0};
    PROCESS_INFORMATION pi = {0};
    si.cb = sizeof(si);
    if (!CreateProcessW(ps, command, NULL, NULL, FALSE, CREATE_NO_WINDOW, NULL, path, &si, &pi)) {
        CloseHandle(file);
        return fail(L"Could not start Windows PowerShell. See README.txt for requirements.");
    }
    CloseHandle(pi.hThread);
    DWORD status = 1;
    if (WaitForSingleObject(pi.hProcess, INFINITE) == WAIT_OBJECT_0)
        GetExitCodeProcess(pi.hProcess, &status);
    CloseHandle(pi.hProcess);
    CloseHandle(file);
    if (status != 0) {
        *tail = L'\\';
        return exitNotice(status, hasZoneStream(path));
    }
    if (test) MessageBoxW(NULL, L"Built-in diagnostic rules and CPU calculation tests passed.\nNo hardware was scanned.", title, MB_OK | MB_ICONINFORMATION);
    return 0;
}
