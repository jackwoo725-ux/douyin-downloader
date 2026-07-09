// 冒烟测试：App 能正常构建并显示标题。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:douyin_helper/main.dart';

void main() {
  testWidgets('App 正常渲染标题与解析按钮', (WidgetTester tester) async {
    await tester.pumpWidget(const DouyinApp());
    expect(find.text('抖音下载助手'), findsWidgets);
    expect(find.text('解析'), findsOneWidget);
  });
}
