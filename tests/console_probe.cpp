#include "atlas/platform/handle.hpp"
#include "atlas/platform/process.hpp"
#include "atlas/platform/utf.hpp"

#include <Windows.h>
#include <array>
#include <atomic>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <thread>
#include <vector>

// Test-only ConPTY host. No windows are shown; the application gets real console handles.
int wmain(const int argc, wchar_t* argv[]) {
    if (argc >= 3 && std::wstring_view(argv[1]) == L"--relay") {
        SECURITY_ATTRIBUTES security{sizeof(security), nullptr, TRUE};
        atlas::win::UniqueHandle input(CreateFileW(L"CONIN$", GENERIC_READ | GENERIC_WRITE,
            FILE_SHARE_READ | FILE_SHARE_WRITE, &security, OPEN_EXISTING, 0, nullptr));
        atlas::win::UniqueHandle output(CreateFileW(L"CONOUT$", GENERIC_READ | GENERIC_WRITE,
            FILE_SHARE_READ | FILE_SHARE_WRITE, &security, OPEN_EXISTING, 0, nullptr));
        SetStdHandle(STD_INPUT_HANDLE, input.get());
        SetStdHandle(STD_OUTPUT_HANDLE, output.get());
        SetStdHandle(STD_ERROR_HANDLE, output.get());
        SetConsoleCtrlHandler([](DWORD) -> BOOL { return TRUE; }, TRUE);
        std::wstring line = atlas::win::quote_argument(argv[2]);
        for (int i = 3; i < argc; ++i) line += L" " + atlas::win::quote_argument(argv[i]);
        STARTUPINFOW startup{};
        startup.cb = sizeof(startup);
        startup.dwFlags = STARTF_USESTDHANDLES;
        startup.hStdInput = input.get();
        startup.hStdOutput = output.get();
        startup.hStdError = output.get();
        PROCESS_INFORMATION process{};
        if (!CreateProcessW(argv[2], line.data(), nullptr, nullptr, TRUE, 0, nullptr, nullptr, &startup, &process)) return 5;
        atlas::win::UniqueHandle child(process.hProcess), thread(process.hThread);
        WaitForSingleObject(child.get(), INFINITE);
        DWORD code{};
        GetExitCodeProcess(child.get(), &code);
        return static_cast<int>(code);
    }
    if (argc < 5) return 2; // output.vt width height executable [args...]
    const COORD size{static_cast<SHORT>(_wtoi(argv[2])), static_cast<SHORT>(_wtoi(argv[3]))};
    if (size.X < 20 || size.X > 300 || size.Y < 10 || size.Y > 300) return 2;
    HANDLE in_read{}, in_write{}, out_read{}, out_write{};
    if (!CreatePipe(&in_read, &in_write, nullptr, 0)) return 3;
    atlas::win::UniqueHandle input(in_read), writer(in_write);
    if (!CreatePipe(&out_read, &out_write, nullptr, 0)) return 3;
    atlas::win::UniqueHandle reader(out_read), output(out_write);
    HPCON console{};
    if (FAILED(CreatePseudoConsole(size, input.get(), output.get(), 0, &console))) return 3;
    struct Console {
        HPCON value;
        ~Console() { if (value) ClosePseudoConsole(value); }
    } session{console};
    std::string transcript;
    std::jthread reading([&] {
        std::array<char, 16384> buffer{};
        DWORD bytes{};
        while (ReadFile(reader.get(), buffer.data(), static_cast<DWORD>(buffer.size()), &bytes, nullptr) && bytes)
            transcript.append(buffer.data(), bytes);
    });
    STARTUPINFOEXW startup{};
    startup.StartupInfo.cb = sizeof(startup);
    SIZE_T bytes{};
    InitializeProcThreadAttributeList(nullptr, 1, 0, &bytes);
    std::vector<std::byte> storage(bytes);
    startup.lpAttributeList = reinterpret_cast<PPROC_THREAD_ATTRIBUTE_LIST>(storage.data());
    const bool initialized = InitializeProcThreadAttributeList(startup.lpAttributeList, 1, 0, &bytes) != 0;
    struct Attributes {
        PPROC_THREAD_ATTRIBUTE_LIST value;
        ~Attributes() { if (value) DeleteProcThreadAttributeList(value); }
    } attributes{initialized ? startup.lpAttributeList : nullptr};
    bool configured = initialized && UpdateProcThreadAttribute(startup.lpAttributeList, 0,
        PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE, console, sizeof(console), nullptr, nullptr);
    std::array<wchar_t, 32768> module{};
    GetModuleFileNameW(nullptr, module.data(), static_cast<DWORD>(module.size()));
    std::wstring command = atlas::win::quote_argument(module.data()) + L" --relay";
    for (int i = 4; i < argc; ++i) command += L" " + atlas::win::quote_argument(argv[i]);
    PROCESS_INFORMATION process{};
    const bool created = configured && CreateProcessW(module.data(), command.data(), nullptr, nullptr, FALSE,
        EXTENDED_STARTUPINFO_PRESENT, nullptr, nullptr, &startup.StartupInfo, &process);
    input.reset(); output.reset();
    atlas::win::UniqueHandle child(process.hProcess), thread(process.hThread);
    DWORD code = 3;
    std::atomic_bool resize_failed{};
    if (created) {
        wchar_t keys[1024]{};
        const auto count = GetEnvironmentVariableW(L"ATLAS_PROBE_KEYS", keys, 1024);
        wchar_t resize_specification[2048]{};
        const auto resize_count = GetEnvironmentVariableW(L"ATLAS_PROBE_RESIZES", resize_specification, 2048);
        std::vector<COORD> resizes;
        if (resize_count && resize_count < 2048) {
            std::wstring_view remaining(resize_specification, resize_count);
            while (!remaining.empty()) {
                const auto end = remaining.find(L';');
                const auto token = remaining.substr(0, end);
                const auto separator = token.find(L'x');
                if (separator == std::wstring_view::npos) return 2;
                const auto width = _wtoi(std::wstring(token.substr(0, separator)).c_str());
                const auto height = _wtoi(std::wstring(token.substr(separator + 1)).c_str());
                if (width < 20 || width > 300 || height < 10 || height > 300) return 2;
                resizes.push_back({static_cast<SHORT>(width), static_cast<SHORT>(height)});
                if (end == std::wstring_view::npos) break;
                remaining.remove_prefix(end + 1);
            }
        }
        wchar_t prefix_keys[1024]{};
        const auto prefix_count = GetEnvironmentVariableW(L"ATLAS_PROBE_PREFIX_KEYS", prefix_keys, 1024);
        std::jthread typing;
        if ((count && count < 1024) || !resizes.empty()) {
            typing = std::jthread([&, text = atlas::win::narrow(keys).value_or(""),
                prefix = prefix_count < 1024 ? atlas::win::narrow(prefix_keys).value_or("") : "",
                sizes = std::move(resizes)](const std::stop_token stop) {
                Sleep(300);
                DWORD written{};
                if (!prefix.empty()) WriteFile(writer.get(), prefix.data(), static_cast<DWORD>(prefix.size()), &written, nullptr);
                for (const auto dimensions : sizes) {
                    Sleep(300);
                    if (stop.stop_requested() || WaitForSingleObject(child.get(), 0) == WAIT_OBJECT_0) return;
                    if (FAILED(ResizePseudoConsole(session.value, dimensions))) resize_failed = true;
                }
                for (std::size_t i = 0; i < text.size();) {
                    if (stop.stop_requested()) return;
                    auto length = std::size_t{1};
                    if (text[i] == '\x1b' && i + 2 < text.size() && text[i + 1] == '[') {
                        auto end = i + 2;
                        while (end < text.size() && !(text[end] >= '@' && text[end] <= '~')) ++end;
                        if (end < text.size()) length = end - i + 1;
                    }
                    WriteFile(writer.get(), text.data() + i, static_cast<DWORD>(length), &written, nullptr);
                    i += length;
                    Sleep(30);
                }
            });
        }
        if (WaitForSingleObject(child.get(), 10000) != WAIT_OBJECT_0) {
            TerminateProcess(child.get(), 124);
            WaitForSingleObject(child.get(), 1000);
        }
        GetExitCodeProcess(child.get(), &code);
        if (resize_failed) code = 6;
    }
    ClosePseudoConsole(session.value);
    session.value = nullptr;
    reading.join();
    std::ofstream file(std::filesystem::path(argv[1]), std::ios::binary);
    file << transcript;
    if (!file) return 4;
    std::cout << "ConPTY " << size.X << 'x' << size.Y << ": " << transcript.size() << " bytes, exit " << code << '\n';
    return static_cast<int>(code);
}
