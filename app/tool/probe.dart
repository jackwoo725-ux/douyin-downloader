// 手动验证 Dart 解析逻辑（不依赖 Flutter）：
//   dart run tool/probe.dart '<抖音链接或分享文案>'
import 'dart:io';

import 'package:douyin_helper/douyin.dart';

String head(String? s, int n) =>
    s == null ? 'null' : (s.length > n ? s.substring(0, n) : s);

Future<void> main(List<String> args) async {
  final input = args.isNotEmpty
      ? args[0]
      : 'https://www.douyin.com/video/7324602766213598501';
  try {
    final r = await DouyinApi.parse(input);
    stdout.writeln('strategy : ${r.strategy}');
    stdout.writeln('type     : ${r.type}');
    stdout.writeln('author   : ${r.author}');
    stdout.writeln('desc     : ${head(r.desc, 40)}');
    stdout.writeln('cover    : ${head(r.cover, 70)}');
    stdout.writeln('video    : ${head(r.videoUrl, 90)}');
    stdout.writeln('images   : ${r.images.length}');
    stdout.writeln('hasWM    : ${r.videoUrl?.contains("playwm")}');
  } catch (e) {
    stderr.writeln('ERR: $e');
  }
}
