#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>
#include <appmodel.h>

#include <string>

#include "flutter_window.h"
#include "utils.h"

namespace {

// Microsoft Store 版 adb 服务使用的端口，与 lib/platform_tools.dart 的 storeAdbPort 一致
constexpr wchar_t kStoreAdbPort[] = L"15037";

// 是否以 MSIX 包形式运行（Microsoft Store 版）
bool IsPackaged() {
  UINT32 length = 0;
  return ::GetCurrentPackageFullName(&length, nullptr) !=
         APPMODEL_ERROR_NO_PACKAGE;
}

// Microsoft Store 版退出时关闭随 App 启动的 adb 后台服务，避免 App 退出后
// 仍有进程常驻并占用 USB 设备
void StopBundledAdbServer() {
  if (!IsPackaged()) {
    return;
  }
  wchar_t exe_path[MAX_PATH];
  DWORD length = ::GetModuleFileNameW(nullptr, exe_path, MAX_PATH);
  if (length == 0 || length >= MAX_PATH) {
    return;
  }
  std::wstring adb(exe_path, length);
  adb.erase(adb.find_last_of(L'\\') + 1);
  adb += L"adb.exe";
  if (::GetFileAttributesW(adb.c_str()) == INVALID_FILE_ATTRIBUTES) {
    return;
  }

  ::SetEnvironmentVariableW(L"ANDROID_ADB_SERVER_PORT", kStoreAdbPort);
  std::wstring command_line = L"\"" + adb + L"\" kill-server";
  STARTUPINFOW startup_info = {};
  startup_info.cb = sizeof(startup_info);
  PROCESS_INFORMATION process_info = {};
  if (::CreateProcessW(adb.c_str(), command_line.data(), nullptr, nullptr,
                       FALSE, CREATE_NO_WINDOW, nullptr, nullptr,
                       &startup_info, &process_info)) {
    ::WaitForSingleObject(process_info.hProcess, 5000);
    ::CloseHandle(process_info.hThread);
    ::CloseHandle(process_info.hProcess);
  }
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"Uotan WearBox", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  StopBundledAdbServer();

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
