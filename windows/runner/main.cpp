#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>
#include <shellapi.h>

#include "role_config.h"

#include "flutter_window.h"
#include "utils.h"

#if ET_ROLE_SERVER
namespace {

bool IsRunningAsAdministrator() {
  SID_IDENTIFIER_AUTHORITY nt_authority = SECURITY_NT_AUTHORITY;
  PSID administrators_group = nullptr;
  if (!AllocateAndInitializeSid(&nt_authority, 2, SECURITY_BUILTIN_DOMAIN_RID,
                                DOMAIN_ALIAS_RID_ADMINS, 0, 0, 0, 0, 0, 0,
                                &administrators_group)) {
    return false;
  }
  BOOL is_member = FALSE;
  if (!CheckTokenMembership(nullptr, administrators_group, &is_member)) {
    is_member = FALSE;
  }
  FreeSid(administrators_group);
  return is_member != FALSE;
}

// 服务端每次运行自动获取管理员权限：未提权时通过 UAC 重新以管理员身份启动自己，
// 然后退出当前普通权限实例；若用户取消 UAC 则继续以普通权限运行（仍可局域网投屏）。
void EnsureAdministrator() {
  if (IsRunningAsAdministrator()) return;
  wchar_t exe_path[MAX_PATH];
  DWORD length = GetModuleFileNameW(nullptr, exe_path, MAX_PATH);
  if (length == 0 || length >= MAX_PATH) return;
  HINSTANCE result =
      ShellExecuteW(nullptr, L"runas", exe_path, nullptr, nullptr, SW_SHOWNORMAL);
  if (reinterpret_cast<INT_PTR>(result) > 32) {
    ExitProcess(ERROR_SUCCESS);
  }
}

}  // namespace
#endif

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
#if ET_ROLE_SERVER
  EnsureAdministrator();
#endif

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
  Win32Window::Size size(1040, 720);
  if (!window.Create(L"ETOS Mirror", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
