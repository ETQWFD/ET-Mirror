import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../core/app_info.dart';
import 'theme.dart';

/// 许可协议正文（同时同步到仓库根目录 LICENSE 文件）。
const String kLicenseText = '''
【ET Mirror 软件许可协议与免责声明】

版本：1.2.0
生效日期：2027 年 1 月 1 日
版权所有 © 2027 ETOS。保留所有权利。

一、许可范围
1. 本软件（包括 ET Mirror 服务端、ET Mirror 客户端及其安装包、源代码、文档，以下统称“本软件”）由 ETOS（以下称“官方”）提供。
2. 在遵守本协议的前提下，您可以免费在个人或内部环境中安装、使用、复制本软件。
3. 未经官方书面许可，不得将本软件用于商业转售，不得删除或篡改本软件中的版权声明与 ETOS 品牌标识。

二、使用须知
1. 本软件用于在局域网内共享与观看屏幕画面。您应确保仅对您拥有合法权利的屏幕内容进行投屏，并已取得被拍摄或观看相关人员的同意。
2. 您应自行妥善保管配对码、二维码与网络环境；因网络配置不当、公共网络被他人接入、设备被他人操作等造成的任何后果，由用户自行承担。

三、免责声明
1. 本软件按“现状”（AS IS）提供，不附带任何明示或默示的担保，包括但不限于适销性、特定用途适用性、不侵权以及无错误、不中断的担保。
2. 在任何情况下，官方及开发者均不对任何直接、间接、附带、特殊、惩罚性或后果性损害承担任何责任，包括但不限于数据丢失、画面或信息泄露、隐私受损、设备损坏、利润损失、业务中断或商誉损失，无论该等损害因何引起、基于何种责任理论，也无论官方是否已被告知此类损害的可能性。
3. 因使用或无法使用本软件，或因投屏、录屏、传播的内容产生的任何版权、隐私、名誉、商业秘密或其他法律纠纷与损失，均由用户自行承担，官方不承担任何责任。
4. 在法律允许的最大范围内，官方就本软件对您承担的全部责任（如有）不超过您为本软件实际支付的费用；本软件免费提供，即该金额为人民币 0 元。
5. 本软件提供的“检查更新”功能仅用于提示新版本并跳转至官方 GitHub 仓库，更新与否由用户自行决定；因用户更新、不更新或从第三方渠道获取安装包所产生的一切后果，官方不承担责任。
6. 官方不对本软件在特定网络、路由器、防火墙或设备环境下的连通性、兼容性、实时性作出保证；因网络配置、系统权限、防火墙拦截、设备性能等原因导致无法连接、画面延迟、中断、启动失败或无法启动的，官方不承担责任。

四、第三方组件
本软件使用 Flutter 等第三方开源组件，各组件的许可与版权归其各自作者所有，详见对应组件的许可声明；本协议不影响该等第三方许可。

五、其他
1. 本协议适用中华人民共和国法律。若本协议任何条款被认定为无效或不可执行，不影响其余条款的效力。
2. 官方对本协议及本软件享有最终解释权。

如您不同意本协议的任何内容，请立即停止使用并卸载本软件。
''';

/// 许可协议与免责声明页面（服务端与客户端共用）。
class LicensePage extends StatelessWidget {
  const LicensePage({super.key, required this.role});

  final String role;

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
                  Expanded(
                    child: Text(
                      '许可协议与免责声明 · ${AppInfo.roleName(role)}',
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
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
                    constraints: const BoxConstraints(maxWidth: 820),
                    child: EtCard(
                      padding: const EdgeInsets.all(0),
                      child: Scrollbar(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.fromLTRB(26, 24, 26, 24),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const SelectableText(
                                kLicenseText,
                                style: TextStyle(
                                  fontSize: 14,
                                  height: 1.75,
                                  color: EtColors.text,
                                ),
                              ),
                              const SizedBox(height: 20),
                              const Divider(),
                              const SizedBox(height: 12),
                              const Text(
                                AppInfo.copyright,
                                style: TextStyle(
                                  color: EtColors.muted,
                                  fontSize: 13,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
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

/// 打开许可协议页面。
Future<void> openLicensePage(BuildContext context, String role) {
  return Navigator.of(context).push(
    MaterialPageRoute<void>(builder: (_) => LicensePage(role: role)),
  );
}
