import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../core/relay_config.dart';
import 'theme.dart';

/// 打开“连接中继器”配置弹窗（服务端与客户端共用）。
///
/// 返回 null 表示取消；返回 [RelayConfig.empty] 表示清除配置仅使用局域网；
/// 返回已校验的配置表示点击了“确认”。
Future<RelayConfig?> showRelaySettingsDialog(
  BuildContext context, {
  required RelayConfig initial,
  required String role,
  String? deviceId,
}) {
  return showDialog<RelayConfig>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _RelaySettingsDialog(
      initial: initial,
      role: role,
      deviceId: deviceId,
    ),
  );
}

class _RelaySettingsDialog extends StatefulWidget {
  const _RelaySettingsDialog({
    required this.initial,
    required this.role,
    this.deviceId,
  });

  final RelayConfig initial;
  final String role;
  final String? deviceId;

  @override
  State<_RelaySettingsDialog> createState() => _RelaySettingsDialogState();
}

class _RelaySettingsDialogState extends State<_RelaySettingsDialog> {
  late final TextEditingController _idServer;
  late final TextEditingController _relayServer;
  late final TextEditingController _apiServer;
  late final TextEditingController _key;
  late bool _udp;
  late bool _ipv6;
  late bool _p2p;
  String? _error;

  @override
  void initState() {
    super.initState();
    final c = widget.initial;
    _idServer = TextEditingController(text: c.idServer);
    _relayServer = TextEditingController(text: c.relayServer);
    _apiServer = TextEditingController(text: c.apiServer);
    _key = TextEditingController(text: c.key);
    _udp = c.udpHolePunching;
    _ipv6 = c.ipv6P2p;
    _p2p = c.webrtcP2p;
  }

  @override
  void dispose() {
    _idServer.dispose();
    _relayServer.dispose();
    _apiServer.dispose();
    _key.dispose();
    super.dispose();
  }

  bool get _hasContent {
    if (widget.initial.isConfigured) return true;
    return _idServer.text.trim().isNotEmpty ||
        _relayServer.text.trim().isNotEmpty ||
        _apiServer.text.trim().isNotEmpty ||
        _key.text.trim().isNotEmpty;
  }

  void _touch() {
    if (mounted) setState(() {});
  }

  void _save() {
    final id = _idServer.text.trim();
    final relay = _relayServer.text.trim();
    final api = _apiServer.text.trim();
    final key = _key.text.trim();

    if (id.isEmpty && relay.isEmpty && api.isEmpty && key.isEmpty) {
      Navigator.of(context).pop(RelayConfig.empty);
      return;
    }
    if (id.isEmpty && relay.isEmpty) {
      setState(() => _error = '请填写 ID 服务器或中继服务器地址');
      return;
    }
    if (key.isEmpty) {
      setState(() => _error = '请填写 Key（与服务端中继服务器保持一致）');
      return;
    }
    if (key.length < 8) {
      setState(() => _error = 'Key 至少 8 位，请使用与服务端一致的随机密钥');
      return;
    }
    if (!RegExp(r'^[\x21-\x7E]+$').hasMatch(key)) {
      setState(() => _error = 'Key 只能包含英文字母、数字和常用符号，不能有空格或中文');
      return;
    }
    if (id.isNotEmpty) {
      final probe = Uri.tryParse(id.contains('://') ? id : 'http://$id');
      if (probe == null || probe.host.isEmpty) {
        setState(() => _error = 'ID 服务器地址格式不正确');
        return;
      }
    }
    final cfg = RelayConfig(
      idServer: id,
      relayServer: relay,
      apiServer: api,
      key: key,
      udpHolePunching: _udp,
      ipv6P2p: _ipv6,
      webrtcP2p: _p2p,
    );
    if (cfg.relayWsUri().host.isEmpty) {
      setState(() => _error = '中继服务器地址格式不正确');
      return;
    }
    if (api.isNotEmpty && cfg.apiBaseUri().host.isEmpty) {
      setState(() => _error = 'API 服务器地址格式不正确');
      return;
    }
    if (cfg.iceHost.isEmpty) {
      setState(() => _error = '无法从中继服务器地址解析出主机名，请检查是否填写完整');
      return;
    }
    Navigator.of(context).pop(cfg);
  }

  void _clear() {
    Navigator.of(context).pop(RelayConfig.empty);
  }

  @override
  Widget build(BuildContext context) {
    final isServer = widget.role == 'server';
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 24),
      titlePadding: const EdgeInsets.fromLTRB(22, 20, 22, 0),
      contentPadding: const EdgeInsets.fromLTRB(22, 14, 22, 8),
      actionsPadding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
      title: Row(
        children: [
          const Icon(Symbols.hub_rounded, size: 22, color: EtColors.primary),
          const SizedBox(width: 10),
          const Expanded(
            child: Text(
              '连接中继器',
              style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700),
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: EtColors.surface,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: EtColors.border),
            ),
            child: Text(
              isServer ? '服务端' : '客户端',
              style: const TextStyle(fontSize: 12, color: EtColors.muted),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                isServer
                    ? '默认不配置中继，仅支持局域网观看。填写自部署的中继服务器与 Key 并保存后，本机将自动注册到中继服务器，远程客户端即可配对观看实时画面。'
                    : '默认不配置中继，仅支持局域网连接。填写与服务端相同的 ID 服务器、中继服务器、API 服务器与 Key 并保存后，下方列表会出现该中继下的远程服务端。',
                style: const TextStyle(
                  color: EtColors.muted,
                  fontSize: 12.5,
                  height: 1.55,
                ),
              ),
              if (isServer && widget.deviceId != null) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: EtColors.primarySoft,
                    borderRadius: BorderRadius.circular(EtDims.radius),
                  ),
                  child: Row(
                    children: [
                      const Icon(Symbols.tag_rounded,
                          size: 17, color: EtColors.primary),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '本机远程 ID：${widget.deviceId}',
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 16),
              _RelayField(
                label: 'ID 服务器',
                hint: 'relay.example.com 或 http://1.2.3.4:45680',
                controller: _idServer,
                onChanged: _touch,
              ),
              const SizedBox(height: 12),
              _RelayField(
                label: '中继服务器',
                hint: 'relay.example.com:45680 或 wss://relay.example.com/ws',
                controller: _relayServer,
                onChanged: _touch,
              ),
              const SizedBox(height: 12),
              _RelayField(
                label: 'API 服务器',
                hint: 'https://relay.example.com（留空按 ID 服务器推导）',
                controller: _apiServer,
                onChanged: _touch,
              ),
              const SizedBox(height: 12),
              _RelayField(
                label: 'Key',
                hint: '与服务端中继服务器相同的预共享密钥（至少 8 位）',
                controller: _key,
                onChanged: _touch,
              ),
              const SizedBox(height: 16),
              _RelaySwitch(
                title: '启用 UDP 打洞',
                subtitle: '通过 STUN 探测公网映射，NAT 严格时自动回退 TURN 转发',
                value: _udp,
                onChanged: (v) => setState(() {
                  _udp = v;
                  _error = null;
                }),
              ),
              const SizedBox(height: 8),
              _RelaySwitch(
                title: '启用 IPv6 P2P 连接',
                subtitle: '允许 IPv6 直连候选；关闭后只使用 IPv4 与中继',
                value: _ipv6,
                onChanged: (v) => setState(() {
                  _ipv6 = v;
                  _error = null;
                }),
              ),
              const SizedBox(height: 8),
              _RelaySwitch(
                title: '启用 WebRTC P2P 连接',
                subtitle: '开启时 P2P 优先、中继兜底；关闭后强制走 TURN 中继转发',
                value: _p2p,
                onChanged: (v) => setState(() {
                  _p2p = v;
                  _error = null;
                }),
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: EtColors.danger.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(EtDims.radius),
                    border: Border.all(color: EtColors.danger.withValues(alpha: 0.5)),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(Symbols.error_rounded,
                          size: 17, color: EtColors.danger),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _error!,
                          style: const TextStyle(
                            color: EtColors.danger,
                            fontSize: 12.5,
                            height: 1.4,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              if (_hasContent) ...[
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: _clear,
                    icon: const Icon(Symbols.lan_rounded, size: 17),
                    label: const Text('清除中继配置（仅使用局域网）'),
                    style: TextButton.styleFrom(
                      foregroundColor: EtColors.muted,
                      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                      textStyle: const TextStyle(fontSize: 12.5),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _save,
          style: FilledButton.styleFrom(
            backgroundColor: EtColors.primary,
            foregroundColor: Colors.white,
          ),
          child: const Text('确认'),
        ),
      ],
    );
  }
}

class _RelayField extends StatelessWidget {
  const _RelayField({
    required this.label,
    required this.hint,
    required this.controller,
    required this.onChanged,
  });

  final String label;
  final String hint;
  final TextEditingController controller;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(
            fontSize: 12,
            color: EtColors.muted,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 5),
        TextField(
          controller: controller,
          onChanged: (_) => onChanged(),
          maxLines: 1,
          autocorrect: false,
          enableSuggestions: false,
          keyboardType: TextInputType.url,
          style: const TextStyle(fontSize: 14.5),
          decoration: InputDecoration(
            hintText: hint,
            isDense: true,
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 12, vertical: 13),
          ),
        ),
      ],
    );
  }
}

class _RelaySwitch extends StatelessWidget {
  const _RelaySwitch({
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: () => onChanged(!value),
      borderRadius: BorderRadius.circular(EtDims.radius),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: const TextStyle(
                      color: EtColors.muted,
                      fontSize: 11.5,
                      height: 1.35,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Switch(
              value: value,
              activeTrackColor: EtColors.primary,
              onChanged: onChanged,
            ),
          ],
        ),
      ),
    );
  }
}

/// 设置页“连接中继器”面板：状态、服务器摘要、开关摘要与配置入口。
class RelayConfigPanel extends StatelessWidget {
  const RelayConfigPanel({
    super.key,
    required this.role,
    required this.config,
    required this.statusText,
    required this.statusColor,
    required this.onConfigure,
    this.detailText,
  });

  final String role;
  final RelayConfig config;
  final String statusText;
  final Color statusColor;
  final VoidCallback onConfigure;
  final String? detailText;

  @override
  Widget build(BuildContext context) {
    final configured = config.isConfigured;
    final host = config.idServer.trim().isNotEmpty
        ? config.idServer.trim()
        : config.relayServer.trim();
    final mode = !configured
        ? '未配置'
        : (config.webrtcP2p
            ? 'P2P 优先（UDP 打洞${config.ipv6P2p ? ' · IPv6 开启' : ' · IPv6 关闭'}）'
            : '强制 TURN 中继转发');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(color: statusColor, shape: BoxShape.circle),
              ),
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Text(
                statusText,
                style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, height: 1.4),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (configured) ...[
          Text(
            '中继服务器：$host',
            style: const TextStyle(
              color: EtColors.muted,
              fontSize: 12.5,
              height: 1.5,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            '模式：$mode',
            style: const TextStyle(
              color: EtColors.muted,
              fontSize: 12.5,
              height: 1.5,
            ),
          ),
          if (detailText != null && detailText!.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              detailText!,
              style: const TextStyle(
                color: EtColors.muted,
                fontSize: 12.5,
                height: 1.5,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ] else
          Text(
            role == 'server'
                ? '默认仅支持局域网观看。配置自部署中继器后，本机会自动上线到中继服务器，远程客户端可凭 4 位配对码观看本机直播。'
                : '默认仅支持局域网连接。配置与服务端相同的中继器后，远程服务端会自动出现在“附近设备”列表中。',
            style: const TextStyle(
              color: EtColors.muted,
              fontSize: 12.5,
              height: 1.55,
            ),
          ),
        const SizedBox(height: 14),
        EtPrimaryButton(
          label: '连接中继器',
          icon: Symbols.hub_rounded,
          onPressed: onConfigure,
        ),
        const SizedBox(height: 10),
        const Text(
          '弹窗内可填写 ID 服务器、中继服务器、API 服务器、Key，并设置 UDP 打洞 / IPv6 P2P / WebRTC P2P 开关；点击“确认”后立即生效。',
          style: TextStyle(
            color: EtColors.muted,
            fontSize: 12,
            height: 1.5,
          ),
        ),
      ],
    );
  }
}
