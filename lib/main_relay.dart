import 'package:flutter/material.dart';

import 'relay/relay_ui.dart';

/// ET Relay 中继端入口（把电脑/手机作为自部署中继服务器）。
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const RelayApp());
}
