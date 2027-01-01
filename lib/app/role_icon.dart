import 'package:flutter/material.dart';

/// 应用内角色图标：
/// - server：手机发送信号（蓝色圆角方形 + 手机 + 向外信号波）
/// - client：接收信号（蓝色圆角方形 + 显示器 + 向内信号波与接收箭头）
class RoleIcon extends StatelessWidget {
  const RoleIcon({super.key, required this.role, this.size = 24});

  final String role;
  final double size;

  @override
  Widget build(BuildContext context) {
    final asset = role == 'client' ? 'assets/icon_client.png' : 'assets/icon_server.png';
    return ClipRRect(
      borderRadius: BorderRadius.circular(size * 0.22),
      child: Image.asset(
        asset,
        width: size,
        height: size,
        fit: BoxFit.cover,
        filterQuality: FilterQuality.medium,
        errorBuilder: (_, _, _) => Icon(
          role == 'client'
              ? Icons.cast_connected_rounded
              : Icons.cast_rounded,
          size: size,
          color: Colors.white,
        ),
      ),
    );
  }
}
