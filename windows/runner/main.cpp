#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>
#include <appmodel.h>

#include <string>

#include "flutter_window.h"
#include "utils.h"

namespace {

// adb server port used by the Microsoft Store build; must match storeAdbPort
// in lib/platform_tools.dart.
constexpr wchar_t kStoreAdbPort[] = L"15037";

// Whether the app runs as an MSIX package (Microsoft Store build).
bool IsPackaged() {
  UINT32 length = 0;
  return ::GetCurrentPackageFullName(&length, nullptr) !=
         APPMODEL_ERROR_NO_PACKAGE;
}

// Microsoft Store build: stop the bundled adb server on exit so no process
// keeps running and holding the USB device after the app quits.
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
