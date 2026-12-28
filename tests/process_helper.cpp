#include <iostream>
#include <array>
#include <filesystem>
#include <fstream>
#include <string>
#include <string_view>

#include <Windows.h>

int wmain(const int argc, wchar_t* argv[]) {
    wchar_t marker[32768]{};
    const auto marker_size = GetEnvironmentVariableW(L"ATLAS_TEST_BACKEND_MARKER", marker, 32768);
    std::array<wchar_t, 32768> module{};
    GetModuleFileNameW(nullptr, module.data(), static_cast<DWORD>(module.size()));
    const auto is_everything = _wcsicmp(std::filesystem::path(module.data()).filename().c_str(), L"Everything.exe") == 0;
    if (is_everything && marker_size > 0 && marker_size < 32768) {
        std::ofstream created(std::filesystem::path(marker), std::ios::binary);
        created << "started";
        return created ? 0 : 1;
    }
    for (int index = 1; index < argc; ++index) {
        if (std::wstring_view(argv[index]) != L"-get-result-count") continue;
        wchar_t require_backend[16]{};
        GetEnvironmentVariableW(L"ATLAS_TEST_REQUIRE_BACKEND", require_backend, 16);
        if (std::wstring_view(require_backend) == L"1" &&
            (marker_size == 0 || marker_size >= 32768 || !std::filesystem::exists(marker))) {
            std::cout << "Error 8: Everything IPC not found.\n";
            return 8;
        }
        wchar_t state[64]{};
        GetEnvironmentVariableW(L"ATLAS_TEST_INDEX", state, 64);
        bool named_instance = false;
        for (int option = 1; option < argc; ++option) {
            const std::wstring_view argument(argv[option]);
            if (argument == L"-instance=empty" || argument == L"/INSTANCE=empty" ||
                ((argument == L"-instance" || argument == L"/instance") &&
                 option + 1 < argc && std::wstring_view(argv[option + 1]) == L"empty")) named_instance = true;
        }
        if (std::wstring_view(state) == L"unavailable") {
            std::cout << "Error 8: Everything IPC not found.\n";
            return 8;
        }
        if (std::wstring_view(state) == L"malformed") {
            std::cout << "not a count\n";
            return 0;
        }
        std::cout << (named_instance || std::wstring_view(state) == L"empty" ? "0\r\n" : "12345\r\n");
        return 0;
    }
    if (argc == 3 && std::wstring_view(argv[1]) == L"--exit") {
        return std::stoi(argv[2]);
    }
    if (argc == 3 && std::wstring_view(argv[1]) == L"--sleep") {
        Sleep(static_cast<DWORD>(std::stoi(argv[2])));
        return 0;
    }
    for (int index = 1; index < argc; ++index) {
        if (!std::wstring_view(argv[index]).starts_with(L"<regex:^w.*l.*n|")) continue;
        std::cout << "\"wide-long-name.txt\",\"D:\\Far\",10,134329616920000000,32\n"
                     "\"Waluna\",\"D:\\Dev\",,134329616920000000,16\n"
                     "\"wln.txt\",\"D:\\Best\",20,134329616920000000,32\n";
        return 0;
    }
    for (int index = 1; index < argc; ++index) {
        if (std::wstring_view(argv[index]) == L"ipc-autostart-query") {
            if (marker_size == 0 || marker_size >= 32768 || !std::filesystem::exists(marker)) {
                std::cout << "Error 8: Everything IPC not found. Please make sure Everything is running.\n";
                return 8;
            }
            bool structured = false;
            for (int option = 1; option < argc; ++option) {
                if (std::wstring_view(argv[option]) == L"-csv") structured = true;
            }
            if (structured) std::cout << "\"started.txt\",\"D:\\\",7,134329616920000000,32\n";
            else std::cout << "D:\\started.txt\r\n";
            return 0;
        }
        if (std::wstring_view(argv[index]) == L"ipc-error-query") {
            std::cout << "Error 8: Everything IPC not found. Please make sure Everything is running.\n";
            return 8;
        }
        if (std::wstring_view(argv[index]) == L"invalid-option-query") {
            std::cerr << "Unknown switch: -invalid\n";
            return 6;
        }
        if (std::wstring_view(argv[index]) == L"empty-query") return 0;
        if (std::wstring_view(argv[index]) == L"large-plain-query") {
            for (int row = 0; row < 2000; ++row) std::cout << "D:\\Dev\\ação com espaço\\file" << row << ".txt\r\n";
            return 0;
        }
        if (std::wstring_view(argv[index]) == L"structured-query") {
            bool filetime = false;
            for (int option = 1; option + 1 < argc; ++option) {
                if (std::wstring_view(argv[option]) == L"-date-format" && std::wstring_view(argv[option + 1]) == L"2") filetime = true;
            }
            if (!filetime) { std::cerr << "Expected locale-independent dates\n"; return 6; }
            std::cout << "\"main.cpp\",\"D:\\Dev\\Atlas\\src\",18841,134329616920000000,32\n"
                         "\"assets\",\"D:\\Dev\\Atlas\",,134329320600000000,16\n"
                         "\"ação, com espaço.txt\",\"D:\\Dev\\ação com espaço\",99,,32\n";
            return 0;
        }
    }
    for (int index = 1; index < argc; ++index) {
        const auto required = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, argv[index], -1,
                                                   nullptr, 0, nullptr, nullptr);
        std::string utf8(static_cast<std::size_t>(required > 0 ? required : 0), '\0');
        if (required > 0) {
            WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, argv[index], -1,
                                utf8.data(), required, nullptr, nullptr);
            utf8.resize(static_cast<std::size_t>(required - 1));
        }
        std::cout << utf8 << '\n';
    }
    std::cerr << "helper-stderr\n";
    return 0;
}
