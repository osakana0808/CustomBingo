import 'package:flutter_test/flutter_test.dart';
import 'package:custom_bingo/models/lottery_skin.dart';
import 'package:custom_bingo/providers/skin_provider.dart';
import 'package:custom_bingo/screens/draw/lottery_animation.dart';

void main() {
  group('usableSkin', () {
    test('未購入なら有料スキンはシンプルになる', () {
      for (final skin in LotterySkin.values) {
        expect(usableSkin(skin, entitled: false), LotterySkin.simple);
      }
    });

    test('購入済みなら選んだスキンを使う', () {
      for (final skin in LotterySkin.values) {
        expect(usableSkin(skin, entitled: true), skin);
      }
    });
  });

  group('buildReel', () {
    test('末尾が抽選結果で、同じ候補が連続しない', () {
      final reel = buildReel(['A', 'B', 'C'], 'B');
      expect(reel.length, 16);
      expect(reel.last, 'B');
      for (var i = 1; i < reel.length; i++) {
        expect(reel[i], isNot(reel[i - 1]));
      }
    });

    test('候補が結果だけなら結果のみ', () {
      expect(buildReel(['A'], 'A'), ['A']);
      expect(buildReel(const [], 'A'), ['A']);
    });
  });
}
