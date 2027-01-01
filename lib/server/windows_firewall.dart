import 'dart:async';
import 'dart:io';

/// Windows 防火墙入站规则助手。
///
/// 手机客户端能通过 UDP 发现服务端却无法建立 TCP 45679 连接，最常见原因就是
/// Windows 防火墙丢弃了入站 TCP（尤其是便携版 / 首次运行没点“允许访问”）。
/// 安装版在安装时由 Inno Setup 以管理员权限写入规则；便携版与首次运行的开发版
/// 在这里检测规则，缺失时自动尝试添加，必要时弹一次 UAC 请求管理员放行。
class WindowsFirewall {
  WindowsFirewall._();

  static const int tcpPort = 45679;
  static const int udpPort = 45678;

  // 规则名刻意只用 ASCII 且不含空格，避免 netsh / PowerShell / Inno 引号转义问题。
  static const String tcpRule = 'ETOS-Mirror-Server-TCP-45679';
  static const String udpRule = 'ETOS-Mirror-Server-UDP-45678';

  static bool get isSupported => Platform.isWindows;

  static Future<bool> _ruleExists(String name) async {
    try {
      final r = await Process.run(
        'netsh',
        <String>['advfirewall', 'firewall', 'show', 'rule', 'name=$name'],
        runInShell: false,
      );
      return r.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> tcpRulePresent() async {
    if (!isSupported) return true;
    return _ruleExists(tcpRule);
  }

  static Future<bool> rulesPresent() async {
    if (!isSupported) return true;
    return await _ruleExists(tcpRule) && await _ruleExists(udpRule);
  }

  static Future<bool> _addRule(String name, String protocol, int port) async {
    try {
      final r = await Process.run(
        'netsh',
        <String>[
          'advfirewall',
          'firewall',
          'add',
          'rule',
          'name=$name',
          'dir=in',
          'action=allow',
          'protocol=$protocol',
          'localport=$port',
          'profile=any',
          'enable=yes',
        ],
        runInShell: false,
      );
      return r.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  /// 直接尝试添加（当前进程有管理员权限时生效，无权限时静默失败返回 false）。
  static Future<bool> tryAddRules() async {
    if (!isSupported) return true;
    if (await rulesPresent()) return true;
    await _addRule(tcpRule, 'TCP', tcpPort);
    await _addRule(udpRule, 'UDP', udpPort);
    return rulesPresent();
  }

  /// 通过 UAC 提权添加两条入站规则，并等待规则生效。
  static Future<bool> requestElevatedFix() async {
    if (!isSupported) return true;
    if (await rulesPresent()) return true;
    const tcpArgs =
        'advfirewall firewall add rule name=$tcpRule dir=in action=allow '
        'protocol=TCP localport=$tcpPort profile=any enable=yes';
    // 只弹一次 UAC：入站 TCP 是客户端“连接超时”的关键；UDP 发现通常已放行，
    // 提权后再顺手尝试静默补齐 UDP 规则。
    final script = "try { "
        "Start-Process -FilePath 'netsh.exe' -Verb RunAs -WindowStyle Hidden "
        "-ArgumentList '$tcpArgs' -ErrorAction Stop "
        "} catch { exit 1 }";
    try {
      await Process.run(
        'powershell',
        <String>['-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command', script],
        runInShell: false,
      );
    } catch (_) {
      return false;
    }
    for (var i = 0; i < 16; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 400));
      if (await _ruleExists(tcpRule)) {
        unawaited(tryAddRules());
        return true;
      }
    }
    return false;
  }
}
