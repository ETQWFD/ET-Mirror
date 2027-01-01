import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../core/app_info.dart';
import '../core/update_service.dart';
import 'theme.dart';

/// 检查更新交互：自动检查（静默）+ 手动检查（有结果提示）。
///
/// 服务端与客户端各传自己的 [role]，只会查询并更新本角色的版本；
/// “暂不更新”会记住该版本，之后自动检查不再打扰；“立即更新”打开本仓库中
/// 该角色 + 当前平台对应的下载地址。
class UpdateUi {
  UpdateUi._();

  /// 启动后的自动检查：无更新、网络失败或用户已暂不更新时不打扰。
  static Future<void> autoCheck(BuildContext context, {required String role}) async {
    final result = await UpdateService.check(
      role: role,
      currentVersion: AppInfo.version,
    );
    if (!context.mounted) return;
    if (result.hasUpdate && !result.skipped && result.info != null) {
      await _showUpdateDialog(context, result);
    }
  }

  /// 手动点击“检查更新”。
  static Future<void> manualCheck(BuildContext context, {required String role}) async {
    final result = await UpdateService.check(
      role: role,
      currentVersion: AppInfo.version,
    );
    if (!context.mounted) return;
    if (result.error != null) {
      await _showMessage(context, '检查更新失败', result.error!);
      return;
    }
    if (!result.hasUpdate) {
      await _showMessage(
        context,
        '已是最新版本',
        '当前为 ET Mirror ${AppInfo.roleName(role)} v${result.currentVersion}，已是最新版本。',
      );
      return;
    }
    await _showUpdateDialog(context, result);
  }

  static Future<void> _showMessage(
      BuildContext context, String title, String message) {
    return showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Text(message, style: const TextStyle(height: 1.6)),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  static Future<void> _showUpdateDialog(
      BuildContext context, UpdateCheckResult result) async {
    final info = result.info!;
    final roleName = AppInfo.roleName(result.role);
    final otherName = result.role == 'server' ? '客户端' : '服务端';
    final notes = info.notes.trim();

    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: Row(
            children: [
              const Icon(Symbols.system_update_rounded,
                  color: EtColors.primary, size: 26),
              const SizedBox(width: 10),
              Expanded(child: Text('发现新版本 v${info.version}')),
            ],
          ),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _InfoRow(label: '当前版本', value: 'v${result.currentVersion}'),
                  const SizedBox(height: 8),
                  _InfoRow(label: '最新版本', value: 'v${info.version}'),
                  const SizedBox(height: 8),
                  _InfoRow(
                    label: '更新对象',
                    value: 'ET Mirror $roleName（${UpdateService.platformLabel}）',
                  ),
                  if (notes.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: EtColors.bg,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: EtColors.border),
                      ),
                      child: Text(
                        notes,
                        maxLines: 6,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13, height: 1.6),
                      ),
                    ),
                  ],
                  const SizedBox(height: 14),
                  Text(
                    '点击“立即更新”将打开 ETOS 官方 GitHub 仓库中「$roleName」专属的下载地址，'
                    '只会更新$roleName，不会下载成$otherName。点击“暂不更新”则保持当前版本。',
                    style: const TextStyle(
                        fontSize: 12, color: EtColors.muted, height: 1.6),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () async {
                await UpdateService.markSkipped(result.role, info.version);
                if (dialogContext.mounted) Navigator.pop(dialogContext);
              },
              child: const Text('暂不更新'),
            ),
            FilledButton(
              onPressed: () async {
                final ok = await UpdateService.openUpdate(info);
                if (dialogContext.mounted) Navigator.pop(dialogContext);
                if (!ok && context.mounted) {
                  await _showMessage(
                    context,
                    '无法自动打开浏览器',
                    '请手动访问以下地址进行更新：\n${info.updateUrl}',
                  );
                }
              },
              child: const Text('立即更新'),
            ),
          ],
        );
      },
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 72,
          child: Text(
            label,
            style: const TextStyle(color: EtColors.muted, fontSize: 13),
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
          ),
        ),
      ],
    );
  }
}
