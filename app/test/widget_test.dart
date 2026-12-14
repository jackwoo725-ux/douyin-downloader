import 'package:douyin_helper/douyin.dart';
import 'package:douyin_helper/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('打开解析设置时隐藏密钥，取消后返回主页', (tester) async {
    await tester.pumpWidget(
      const DouyinApp(config: AppConfig(tikhubApiKey: 'test-only')),
    );
    expect(find.text('抖音下载助手'), findsOneWidget);
    expect(find.text('解析'), findsOneWidget);
    expect(find.text('粘贴并解析'), findsOneWidget);
    expect(find.text('内置网页提取'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.settings));
    await tester.pumpAndSettle();
    expect(find.text('自建后端地址'), findsOneWidget);
    expect(find.text('TikHub API Base'), findsOneWidget);
    expect(find.text('Hybrid API Base'), findsOneWidget);
    final key = tester.widget<TextField>(
      find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == 'TikHub API Key',
      ),
    );
    expect(key.obscureText, isTrue);
    expect(key.controller?.text, 'test-only');
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('解析失败时提供网页提取和 API 设置入口', (tester) async {
    await tester.pumpWidget(const DouyinApp());
    await tester.enterText(find.byType(TextField), '{}');
    await tester.tap(find.text('解析'));
    await tester.pumpAndSettle();
    expect(find.text('打开内置网页提取该视频'), findsOneWidget);
    expect(find.text('配置解析 API'), findsOneWidget);
  });

  testWidgets('粘贴 JSON 后离线显示可保存的视频', (tester) async {
    await tester.pumpWidget(const DouyinApp());
    await tester.enterText(find.byType(TextField), '''
      {"aweme_detail":{"aweme_id":"1234567890123456789",
        "author":{"nickname":"示例作者"},"desc":"示例作品",
        "video":{"play_addr":{"url_list":["https://v.douyinvod.com/playwm/a"]}}}}
    ''');
    await tester.tap(find.text('解析'));
    await tester.pumpAndSettle();
    expect(find.text('@示例作者'), findsOneWidget);
    expect(find.text('复制文案'), findsOneWidget);
    expect(find.textContaining('无水印视频'), findsOneWidget);
    expect(find.text('直链'), findsOneWidget);
  });
}
