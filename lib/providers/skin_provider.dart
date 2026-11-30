import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/lottery_skin.dart';
import 'purchase_provider.dart';

class SkinNotifier extends Notifier<LotterySkin> {
  static const _key = 'lottery_skin';

  @override
  LotterySkin build() => LotterySkin.simple;

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(_key);
    if (saved != null) {
      state = LotterySkin.values.firstWhere(
        (s) => s.name == saved,
        orElse: () => LotterySkin.simple,
      );
    }
  }

  Future<void> setSkin(LotterySkin skin) async {
    state = skin;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, skin.name);
  }
}

final skinProvider =
    NotifierProvider<SkinNotifier, LotterySkin>(SkinNotifier.new);

/// 実際に演出へ使うスキン。有料スキンが保存されていても、
/// 未購入（返金などで失効した場合を含む）ならシンプルを使う。
final effectiveSkinProvider = Provider<LotterySkin>((ref) {
  final selected = ref.watch(skinProvider);
  final entitled = ref.watch(entitlementProvider).valueOrNull == true;
  return usableSkin(selected, entitled: entitled);
});

LotterySkin usableSkin(LotterySkin selected, {required bool entitled}) =>
    selected.isPremium && !entitled ? LotterySkin.simple : selected;
