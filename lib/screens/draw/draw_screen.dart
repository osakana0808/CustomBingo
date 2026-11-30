import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:uuid/uuid.dart';
import '../../app.dart';
import '../../constants.dart';
import '../../l10n/app_localizations.dart';
import '../../models/bingo_list.dart';
import '../../models/draw_session.dart';
import '../../models/lottery_skin.dart';
import '../../models/saved_draw_session.dart';
import '../../providers/draw_provider.dart';
import '../../providers/list_provider.dart';
import '../../providers/purchase_provider.dart';
import '../../providers/saved_session_provider.dart';
import '../../providers/skin_provider.dart';
import '../../widgets/save_name_dialog.dart';
import '../paywall_screen.dart';
import 'history_screen.dart';
import 'lottery_animation.dart';

class DrawScreen extends ConsumerStatefulWidget {
  const DrawScreen({super.key});

  @override
  ConsumerState<DrawScreen> createState() => _DrawScreenState();
}

class _DrawScreenState extends ConsumerState<DrawScreen> {
  BingoList? _selectedList;
  bool _drawing = false;
  bool _previewing = false;
  // シンプル演出で文字を切り替えている最中か／スキップ要求
  bool _spinning = false;
  bool _skipSpin = false;
  // アニメーション終了後にのみ更新し、結果を事前に見せない
  String? _displayedResult;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    // 抽選と履歴は無料。保存・再開と有料スキンだけが購入対象
    final entitled = ref.watch(entitlementProvider).valueOrNull == true;
    final listsAsync = ref.watch(bingoListsProvider);
    final session = ref.watch(drawProvider);

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.drawTitle),
        actions: [
          if (session != null)
            IconButton(
              icon: _withLock(
                const Icon(Icons.bookmark_add_outlined),
                !entitled,
              ),
              tooltip: l10n.drawSave,
              onPressed: () =>
                  entitled ? _saveSession(session, l10n) : _openPaywall(),
            ),
          if (session != null)
            IconButton(
              icon: const Icon(Icons.history),
              tooltip: l10n.drawHistory,
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const HistoryScreen()),
              ),
            ),
          if (session != null)
            IconButton(
              icon: const Icon(Icons.stop_circle_outlined),
              tooltip: l10n.drawStop,
              onPressed: () => _confirmStop(l10n),
            ),
        ],
      ),
      body: _buildBody(listsAsync, session, entitled, l10n),
    );
  }

  /// 未購入の機能には右下に小さな鍵を重ねる
  Widget _withLock(Widget child, bool locked) {
    if (!locked) return child;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        child,
        const Positioned(
          right: -4,
          bottom: -4,
          child: Icon(Icons.lock, size: 14, color: WaColors.gold),
        ),
      ],
    );
  }

  Future<void> _openPaywall() async {
    // 購入結果は entitlementProvider に反映されるので、戻り値は使わない
    await Navigator.push(
      context,
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => const PaywallScreen(),
      ),
    );
  }

  /// 鍵つきスキン: 見本の演出を1回再生してから購入画面へ進む
  Future<void> _previewSkin(LotterySkin skin) async {
    if (_previewing) return;
    _previewing = true;
    final words =
        _selectedList?.items.map((i) => i.word).toList() ?? const <String>[];
    final sample = words.isEmpty ? '7' : words[Random().nextInt(words.length)];
    await _showLotteryAnimation(sample, skin: skin);
    if (mounted) await _openPaywall();
    _previewing = false;
  }

  // 終了すると抽選履歴が失われ復帰できないため、終了前に確認する。
  // ただし保存後に変更がなければ復元できるので確認は省略する。
  Future<void> _confirmStop(AppLocalizations l10n) async {
    final session = ref.read(drawProvider);
    final savedSig = ref.read(lastSavedSessionSignatureProvider);
    final unsaved = session != null && drawSignature(session) != savedSig;
    if (unsaved) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(l10n.drawStopConfirmTitle),
          content: Text(l10n.drawStopConfirmMessage),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(l10n.drawStopCancel),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(l10n.drawStopConfirm),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
    }
    if (mounted) {
      ref.read(drawProvider.notifier).reset();
      setState(() => _displayedResult = null);
    }
  }

  // 現在の進行状況を名前付きで保存する（麻雀など長時間の進行を中断・再開できる）
  Future<void> _saveSession(DrawSession session, AppLocalizations l10n) async {
    final lists = ref.read(bingoListsProvider).valueOrNull ?? [];
    String listName = '';
    for (final l in lists) {
      if (l.id == session.listId) {
        listName = l.name;
        break;
      }
    }
    final existing = ref.read(savedSessionsProvider).valueOrNull ?? [];

    // 上限に達している場合は上書き保存（または削除を促す）
    if (existing.length >= kMaxSavedSlots) {
      final targetId = await showSaveOverwritePicker(
        context: context,
        title: l10n.saveLimitTitle,
        message: l10n.saveLimitMessage,
        cancelLabel: l10n.listCancel,
        entries: [
          for (final s in existing)
            OverwriteEntry(
              id: s.id,
              name: s.name,
              subtitle: l10n.drawResumeSubtitle(
                s.listName,
                s.drawnItems.length,
                s.remaining.length,
              ),
            ),
        ],
      );
      if (targetId == null || !mounted) return;
      final target = existing.firstWhere((s) => s.id == targetId);
      // 上書き先の名前をプリセットしつつ、変更も可能にする
      final newName = await showDialog<String>(
        context: context,
        builder: (ctx) => SaveNameDialog(
          initial: target.name,
          title: l10n.saveOverwriteTitle,
          hint: l10n.drawSaveDialogHint,
          okLabel: l10n.saveOverwrite,
          cancelLabel: l10n.drawSaveDialogCancel,
        ),
      );
      if (newName == null || newName.isEmpty) return;
      await _persistSession(session, target.id, newName, listName);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.saveOverwriteSuccess(newName))),
        );
      }
      return;
    }

    // 通常の新規保存
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => SaveNameDialog(
        initial: listName,
        title: l10n.drawSaveDialogTitle,
        hint: l10n.drawSaveDialogHint,
        okLabel: l10n.drawSaveDialogOk,
        cancelLabel: l10n.drawSaveDialogCancel,
      ),
    );
    if (name == null || name.isEmpty) return;
    const uuid = Uuid();
    await _persistSession(session, uuid.v4(), name, listName);
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.drawSaveSuccess(name))));
    }
  }

  Future<void> _persistSession(
    DrawSession session,
    String id,
    String name,
    String listName,
  ) async {
    final saved = SavedDrawSession(
      id: id,
      name: name,
      listId: session.listId,
      listName: listName,
      drawnItems: session.drawnItems,
      remaining: session.remaining,
      updatedAt: DateTime.now(),
    );
    await ref.read(savedSessionsProvider.notifier).save(saved);
    ref.read(lastSavedSessionSignatureProvider.notifier).state = drawSignature(
      session,
    );
  }

  void _resume(SavedDrawSession saved) {
    final session = saved.toDrawSession();
    setState(
      () => _displayedResult = saved.drawnItems.isEmpty
          ? null
          : saved.drawnItems.last,
    );
    ref.read(drawProvider.notifier).restore(session);
    // 復元直後は保存時点と同じなので、変更がなければ終了確認を省略する
    ref.read(lastSavedSessionSignatureProvider.notifier).state = drawSignature(
      session,
    );
  }

  Future<void> _showResumeSheet(AppLocalizations l10n) async {
    await showModalBottomSheet<void>(
      context: context,
      builder: (sheetCtx) => Consumer(
        builder: (context, ref, _) {
          final sessions = ref.watch(savedSessionsProvider).valueOrNull ?? [];
          return SafeArea(
            child: ListView(
              shrinkWrap: true,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                  child: Text(
                    l10n.drawResumeTitle,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                if (sessions.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(l10n.drawResumeEmpty),
                  ),
                for (final s in sessions)
                  ListTile(
                    title: Text(s.name),
                    subtitle: Text(
                      l10n.drawResumeSubtitle(
                        s.listName,
                        s.drawnItems.length,
                        s.remaining.length,
                      ),
                    ),
                    onTap: () {
                      Navigator.pop(sheetCtx);
                      _resume(s);
                    },
                    trailing: IconButton(
                      icon: const Icon(Icons.delete_outline),
                      tooltip: l10n.drawResumeDelete,
                      onPressed: () =>
                          ref.read(savedSessionsProvider.notifier).delete(s.id),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildBody(
    AsyncValue<List<BingoList>> listsAsync,
    DrawSession? session,
    bool entitled,
    AppLocalizations l10n,
  ) {
    return listsAsync.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => Center(child: Text(l10n.listError(e.toString()))),
      data: (lists) {
        _selectedList ??= lists.isNotEmpty ? lists.first : null;

        if (session == null) {
          return _buildSetup(lists, entitled, l10n);
        }
        return _buildDraw(
          _displayedResult,
          session.drawnItems.length,
          session.remaining.length,
          l10n,
        );
      },
    );
  }

  Widget _buildSetup(
    List<BingoList> lists,
    bool entitled,
    AppLocalizations l10n,
  ) {
    final currentSkin = ref.watch(effectiveSkinProvider);
    final savedCount =
        ref.watch(savedSessionsProvider).valueOrNull?.length ?? 0;

    // 小さい画面でも収まるよう、開始ボタン以外はスクロールできるようにする
    final settings = SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 24, 24, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l10n.drawListLabel,
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<BingoList>(
            initialValue: _selectedList,
            decoration: const InputDecoration(),
            items: lists
                .map((l) => DropdownMenuItem(value: l, child: Text(l.name)))
                .toList(),
            onChanged: (v) => setState(() => _selectedList = v),
          ),
          const SizedBox(height: 32),

          // ─── スキン選択 ──────────────────────────────────────
          Text(
            l10n.drawSkinLabel,
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
          ),
          const SizedBox(height: 12),
          Row(
            children: LotterySkin.values.map((skin) {
              final selected = currentSkin == skin;
              final locked = skin.isPremium && !entitled;
              return Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: GestureDetector(
                    onTap: () => locked
                        ? _previewSkin(skin)
                        : ref.read(skinProvider.notifier).setSkin(skin),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 200),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: selected
                            ? WaColors.gold.withValues(alpha: 0.15)
                            : WaColors.navyCard,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: selected
                              ? WaColors.gold
                              : WaColors.gold.withValues(alpha: 0.2),
                          width: selected ? 2 : 1,
                        ),
                      ),
                      child: Column(
                        children: [
                          _withLock(_skinThumbnail(skin), locked),
                          const SizedBox(height: 6),
                          Text(
                            _skinLabel(skin, l10n),
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: selected
                                  ? FontWeight.bold
                                  : FontWeight.normal,
                              color: selected
                                  ? WaColors.gold
                                  : WaColors.creamDim,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            }).toList(),
          ),

          if (!entitled) ...[
            const SizedBox(height: 8),
            Text(
              l10n.drawSkinPreviewHint,
              style: Theme.of(context).textTheme.bodySmall,
              textAlign: TextAlign.center,
            ),
          ],

          if (savedCount > 0) ...[
            const SizedBox(height: 24),
            OutlinedButton.icon(
              icon: Icon(entitled ? Icons.bookmark_outline : Icons.lock),
              label: Text(l10n.drawResumeButton(savedCount)),
              onPressed: () =>
                  entitled ? _showResumeSheet(l10n) : _openPaywall(),
            ),
          ],
        ],
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: settings),
        Padding(
          padding: const EdgeInsets.all(24),
          child: FilledButton.icon(
            icon: const Icon(Icons.play_arrow),
            label: Text(l10n.drawStart),
            onPressed: _selectedList != null ? _start : null,
          ),
        ),
      ],
    );
  }

  Widget _skinThumbnail(LotterySkin skin) {
    final asset = skin.assetPath;
    if (asset != null) {
      return SvgPicture.asset(asset, width: 64, height: 64);
    }
    return const SizedBox(
      width: 64,
      height: 64,
      child: Icon(Icons.style_outlined, size: 44, color: WaColors.cream),
    );
  }

  String _skinLabel(LotterySkin skin, AppLocalizations l10n) {
    switch (skin) {
      case LotterySkin.simple:
        return l10n.drawSkinSimple;
      case LotterySkin.wooden:
        return l10n.drawSkinWooden;
      case LotterySkin.casino:
        return l10n.drawSkinCasino;
    }
  }

  Widget _buildDraw(
    String? displayedResult,
    int drawn,
    int remaining,
    AppLocalizations l10n,
  ) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: Text(
            l10n.drawRemaining(remaining, drawn),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
        Expanded(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              if (_spinning) _skipSpin = true;
            },
            child: Center(
              child: displayedResult == null
                  ? Text(
                      l10n.drawHint,
                      style: Theme.of(context).textTheme.titleMedium,
                    )
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          l10n.drawResult,
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(
                                color: Theme.of(
                                  context,
                                ).colorScheme.onSurface.withValues(alpha: 0.6),
                              ),
                        ),
                        const SizedBox(height: 8),
                        _spinning
                            ? _resultText(displayedResult, dimmed: true)
                            : _resultText(
                                displayedResult,
                              ).animate().fadeIn(duration: 400.ms),
                        // 文字の位置がずれないよう、ヒントの場所は常に確保しておく
                        const SizedBox(height: 16),
                        Visibility(
                          visible: _spinning,
                          maintainSize: true,
                          maintainAnimation: true,
                          maintainState: true,
                          child: Text(
                            l10n.drawSkip,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ),
                      ],
                    ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.all(32),
          child: SizedBox(
            width: double.infinity,
            height: 64,
            child: FilledButton.icon(
              icon: _drawing
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.casino),
              label: Text(
                remaining == 0 ? l10n.drawAllDone : l10n.drawNext(remaining),
              ),
              onPressed: (remaining == 0 || _drawing) ? null : _draw,
            ),
          ),
        ),
      ],
    );
  }

  Widget _resultText(String text, {bool dimmed = false}) {
    final color = Theme.of(context).colorScheme.primary;
    return Text(
      text,
      key: dimmed ? null : ValueKey(text),
      style: Theme.of(context).textTheme.displayLarge?.copyWith(
        fontWeight: FontWeight.bold,
        color: dimmed ? color.withValues(alpha: 0.45) : color,
      ),
      textAlign: TextAlign.center,
    );
  }

  /// シンプル演出: 結果の位置で候補を切り替え、だんだん遅くして結果で止める
  Future<void> _spinInPlace(String result, List<String> candidates) async {
    final reel = buildReel(candidates, result);
    _skipSpin = false;
    for (var i = 0; i < reel.length - 1 && !_skipSpin; i++) {
      if (!mounted) return;
      setState(() {
        _spinning = true;
        _displayedResult = reel[i];
      });
      final t = i / (reel.length - 1);
      await Future<void>.delayed(
        Duration(milliseconds: (40 + 180 * t * t).round()),
      );
    }
    if (mounted) setState(() => _spinning = false);
  }

  void _start() {
    final list = _selectedList;
    if (list == null) return;
    setState(() => _displayedResult = null);
    ref
        .read(drawProvider.notifier)
        .start(list.id, list.items.map((i) => i.word).toList());
    // 新規開始は未保存。終了時に確認させるため署名をクリアする
    ref.read(lastSavedSessionSignatureProvider.notifier).state = null;
  }

  Future<void> _draw() async {
    setState(() => _drawing = true);
    ref.read(drawProvider.notifier).drawNext();
    final drawnItem = ref.read(drawProvider)?.lastDrawn;
    if (drawnItem != null && mounted) {
      final session = ref.read(drawProvider)!;
      final skin = ref.read(effectiveSkinProvider);
      if (skin == LotterySkin.simple) {
        await _spinInPlace(drawnItem, [
          ...session.drawnItems,
          ...session.remaining,
        ]);
      } else {
        await _showLotteryAnimation(drawnItem, skin: skin);
      }
      // アニメーション終了後にのみ結果を画面に反映
      if (mounted) setState(() => _displayedResult = drawnItem);
    }
    if (mounted) setState(() => _drawing = false);
  }

  Future<void> _showLotteryAnimation(
    String item, {
    required LotterySkin skin,
  }) async {
    final nav = Navigator.of(context);
    await showGeneralDialog(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.transparent,
      pageBuilder: (_, __, ___) =>
          LotteryAnimationWidget(item: item, onComplete: nav.pop, skin: skin),
    );
  }
}
