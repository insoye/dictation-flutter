import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dictation_flutter/main.dart';

void main() {
  testWidgets('초기 화면에 제목과 안내 문구, 버튼이 보인다', (tester) async {
    await tester.pumpWidget(const DictationApp());
    await tester.pump();

    expect(find.text('🎙️ 받아쓰기'), findsOneWidget);
    expect(find.text('마이크 버튼을 누르고 말하면 여기에 표시됩니다.'), findsOneWidget);
    expect(find.text('🎤'), findsOneWidget);
    expect(find.text('🗑️'), findsOneWidget);
    expect(find.text('📋'), findsOneWidget);
  });

  testWidgets('자동 스크롤 스위치는 기본으로 켜져 있다', (tester) async {
    await tester.pumpWidget(const DictationApp());
    await tester.pump();

    final switchWidget = tester.widget<Switch>(find.byType(Switch));
    expect(switchWidget.value, isTrue);
  });

  testWidgets('언어 선택은 한국어로 시작한다', (tester) async {
    await tester.pumpWidget(const DictationApp());
    await tester.pump();

    final dropdown = tester.widget<DropdownButton<String>>(
      find.byType(DropdownButton<String>),
    );
    expect(dropdown.value, 'ko_KR');
  });
}
