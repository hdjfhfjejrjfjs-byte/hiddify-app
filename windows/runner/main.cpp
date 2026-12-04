#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "flutter_window.h"
#include "utils.h"
#include "app_links/app_links_plugin_c_api.h"

namespace {

void ActivateExistingWindow(HWND hwnd) {
  if (!hwnd) {
    return;
  }
  WINDOWPLACEMENT place = {sizeof(WINDOWPLACEMENT)};
  ::GetWindowPlacement(hwnd, &place);

  switch (place.showCmd) {
    case SW_SHOWMAXIMIZED:
      ::ShowWindow(hwnd, SW_SHOWMAXIMIZED);
      break;
    case SW_SHOWMINIMIZED:
      ::ShowWindow(hwnd, SW_RESTORE);
      break;
    default:
      ::ShowWindow(hwnd, SW_NORMAL);
      break;
  }

  ::SetWindowPos(hwnd, HWND_TOP, 0, 0, 0, 0,
                 SWP_SHOWWINDOW | SWP_NOSIZE | SWP_NOMOVE);
  ::SetForegroundWindow(hwnd);
}

}  // namespace

bool SendAppLinkToInstance(const std::wstring& title) {
  // Find our exact window
  HWND hwnd = ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", title.c_str());

  if (hwnd) {
    // Dispatch new link to current window
    SendAppLink(hwnd);
    ActivateExistingWindow(hwnd);
    return true;
  }

  return false;
}

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t* command_line, _In_ int show_command) {
  // A launch at login (the Run key, the Startup folder shortcut or the MSIX startup task) can
  // find a copy that another of those entries already started. Showing that copy's window, as a
  // second launch by hand does, would undo a silent start, so this one just leaves.
  if (wcsstr(command_line, L"--autostart") != nullptr &&
      ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", L"Hiddify") != nullptr) {
    return EXIT_SUCCESS;
  }

  if (SendAppLinkToInstance(L"Hiddify")) {
    return EXIT_SUCCESS;
  }

  HANDLE hMutexInstance = ::CreateMutexW(nullptr, TRUE, L"HiddifyMutex");
  DWORD mutexErr = ::GetLastError();

  if (mutexErr == ERROR_ALREADY_EXISTS) {
    HWND hwnd = ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", L"Hiddify");
    if (hwnd) {
      SendAppLink(hwnd);
      ActivateExistingWindow(hwnd);
    }
    if (hMutexInstance) {
      ::CloseHandle(hMutexInstance);
    }
    return EXIT_SUCCESS;
  }

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  // Explicit paths instead of DartProject(L"data"): the ICU table ships as
  // data\icudtl.bin (not .dat), because antivirus sandboxes feed every *.dat in
  // an archive to rundll32 and trip "DLL with spoofed extension" rules.
  flutter::DartProject project(L"data\\flutter_assets", L"data\\icudtl.bin",
                               L"data\\app.so");

  std::vector<std::string> command_line_arguments = GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(780, 560);
  if (!window.Create(L"Hiddify", origin, size)) {
    ::CoUninitialize();
    if (hMutexInstance) {
      ::ReleaseMutex(hMutexInstance);
      ::CloseHandle(hMutexInstance);
    }
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  if (hMutexInstance) {
    ::ReleaseMutex(hMutexInstance);
    ::CloseHandle(hMutexInstance);
  }
  return EXIT_SUCCESS;
}

