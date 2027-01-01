import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../app/license_page.dart';
import '../app/theme.dart';
import '../app/update_ui.dart';
import '../core/app_info.dart';
import '../core/update_service.dart';

/// 客户端设置页：关于、版本、检查更新（只更新客户端自己）、许可协议。
class ClientSettingsPage extends StatelessWidget {
  const ClientSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 18, 24, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const ByEtBadge(),
                  const SizedBox(width: 12),
                  const Text(
                    '设置',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
                  ),
                  const Spacer(),
                  EtOutlinedButton(
                    label: '返回',
                    icon: Symbols.arrow_back_rounded,
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              Expanded(
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 680),
                    child: ListView(
                      children: [
                        _Section(
                          title: '关于',
                          child: Row(
                            children: [
                              const Icon(
                                Symbols.cast_connected_rounded,
                                size: 34,
                                color: EtColors.primary,
                              ),
                              const SizedBox(width: 14),
                              const Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'ET Mirror 客户端',
                                      style: TextStyle(
                                        fontSize: 16,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    SizedBox(height: 4),
                                    Text(
                                      '局域网实时投屏 · 版本 ${AppInfo.version}',
                                      style: TextStyle(
                                        color: EtColors.muted,
                                        fontSize: 13,
                                      ),
                                    ),
                                    SizedBox(height: 4),
                                    Text(
                                      '${AppInfo.brand} 出品 · ${AppInfo.copyright}',
                                      style: TextStyle(
                                        color: EtColors.muted,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const ByEtBadge(),
                            ],
                          ),
                        ),
                        const SizedBox(height: 16),
                        _Section(
                          title: '版本与更新',
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              _KeyValue(
                                label: '当前版本',
                                value: 'v${AppInfo.version}（${AppInfo.roleName('client')}）',
                              ),
                              const SizedBox(height: 10),
                              const _KeyValue(
                                label: '更新来源',
                                value: 'ETOS 官方 GitHub 仓库',
                              ),
                              const SizedBox(height: 10),
                              const _KeyValue(
                                label: '更新对象',
                                value: '仅更新客户端（不会更新成服务端）',
                              ),
                              const SizedBox(height: 14),
                              Row(
                                children: [
                                  EtPrimaryButton(
                                    label: '检查更新',
                                    icon: Symbols.system_update_rounded,
                                    onPressed: () => UpdateUi.manualCheck(
                                      context,
                                      role: 'client',
                                    ),
                                  ),
                                  const SizedBox(width: 14),
                                  const Expanded(
                                    child: Text(
                                      '有新版本时可选择“暂不更新”保持当前版本，或“立即更新”跳转到本软件 GitHub 仓库下载客户端新版本。',
                                      style: TextStyle(
                                        color: EtColors.muted,
                                        fontSize: 13,
                                        height: 1.5,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 16),
                        _Section(
                          title: '许可协议与仓库',
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                '使用本软件即表示您已阅读并同意《ET Mirror 软件许可协议与免责声明》：软件按“现状”提供，官方不对使用或无法使用本软件造成的任何损失承担责任。',
                                style: TextStyle(
                                  color: EtColors.muted,
                                  fontSize: 13,
                                  height: 1.6,
                                ),
                              ),
                              const SizedBox(height: 14),
                              Wrap(
                                spacing: 12,
                                runSpacing: 12,
                                children: [
                                  EtOutlinedButton(
                                    label: '许可协议与免责声明',
                                    icon: Symbols.description_rounded,
                                    onPressed: () =>
                                        openLicensePage(context, 'client'),
                                  ),
                                  EtOutlinedButton(
                                    label: '打开 GitHub 仓库',
                                    icon: Symbols.open_in_new_rounded,
                                    onPressed: () =>
                                        UpdateService.openUrl(AppInfo.repoUrl),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return EtCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: EtColors.text,
            ),
          ),
          const SizedBox(height: 14),
          child,
        ],
      ),
    );
  }
}

class _KeyValue extends StatelessWidget {
  const _KeyValue({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(color: EtColors.muted, fontSize: 13),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: Text(
            value,
            textAlign: TextAlign.right,
            style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ],
    );
  }
}
