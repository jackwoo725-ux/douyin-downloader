import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'douyin.dart';

Future<File> _configFile() async {
  final dir = await getApplicationSupportDirectory();
  return File('${dir.path}/douyin_config.json');
}

Future<AppConfig> loadAppConfig() async {
  try {
    final file = await _configFile();
    if (await file.exists()) {
      return AppConfig.fromJson(jsonDecode(await file.readAsString()));
    }
  } catch (_) {
    // 配置损坏或目录不可用时，仍可使用内置网页与 JSON 解析。
  }
  return const AppConfig();
}

extension AppConfigStorage on AppConfig {
  Future<void> save() async {
    final data = jsonEncode(validated().toJson());
    final file = await _configFile();
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(data, flush: true);
    await tmp.rename(file.path);
  }
}
