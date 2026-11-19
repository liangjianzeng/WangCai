// AssetStore 单测（creation-workshop-plan §8：文件系统即真源的索引面）。
// 覆盖：扩展名过滤（含 sidecar .json 不独立成条）/ 三模态目录 / createdAt
// 倒序 / 收藏与最近打开标记落盘回读 / staleForCleanup 判据（90 天未开未
// 收藏）/ cleanupSuggestions / 目录不存在回空表。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:wangcai/services/asset_store.dart';

void main() {
  late Directory tmp;
  late AssetStore store;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('asset_store_test');
    AssetStore.docsDirOverride = () async => tmp;
    store = AssetStore();
  });

  tearDown(() async {
    AssetStore.docsDirOverride = null;
    await tmp.delete(recursive: true);
  });

  Future<File> put(String rel, {DateTime? mtime, String? sidecar}) async {
    final f = File('${tmp.path}/$rel');
    await f.parent.create(recursive: true);
    await f.writeAsBytes([1, 2, 3, 4, 5]);
    if (mtime != null) f.setLastModifiedSync(mtime);
    if (sidecar != null) await File('${f.path}.json').writeAsString(sidecar);
    return f;
  }

  test('目录不存在 → 空表（三模态皆然）', () async {
    expect(await store.scan(AssetMode.music), isEmpty);
    expect(await store.scanAll(), isEmpty);
  });

  test('扩展名过滤 + sidecar 不独立成条 + 倒序', () async {
    final now = DateTime(2026, 11, 16, 10);
    await put('musicgen/20261116/b.mp3', mtime: now);
    await put('musicgen/20261116/a.mp3',
        mtime: now.subtract(const Duration(hours: 1)),
        sidecar: jsonEncode({
          'mode': 'music',
          'prompt': '老歌',
          'params': {'seed': 9},
        }));
    await put('musicgen/20261116/notes.txt', mtime: now); // 非音频 → 不入
    await put('imagegen/20261116/x.png', mtime: now);
    await put('videogen/20261116/v.mp4', mtime: now);

    final music = await store.scan(AssetMode.music);
    expect(music.map((e) => e.name).toList(), ['b.mp3', 'a.mp3']); // 倒序
    final a = music.last;
    expect(a.replayable, isTrue);
    expect(a.prompt, '老歌');
    expect(a.params['seed'], 9);
    final all = await store.scanAll();
    expect(all.length, 4); // txt 不入、.json sidecar 不独立成条
  });

  test('收藏 / 最近打开：标记落 wc_assets_marks.json 并可回读', () async {
    final f = await put('imagegen/20261116/i.png');
    await store.toggleFavorite(f.path);
    var got = (await store.scan(AssetMode.image)).single;
    expect(got.favorite, isTrue);

    await store.touchOpened(f.path);
    got = (await store.scan(AssetMode.image)).single;
    expect(got.favorite, isTrue); // 收藏不被 touch 冲掉
    expect(got.lastOpened, isNotNull);

    await store.toggleFavorite(f.path); // 再点 = 取消
    got = (await store.scan(AssetMode.image)).single;
    expect(got.favorite, isFalse);
    final marks = jsonDecode(
        await File('${tmp.path}/wc_assets_marks.json').readAsString());
    expect(marks[p.canonicalize(f.path)]['fav'], false);
  });

  test('staleForCleanup：>90 天未开未收藏；收藏/新开豁免', () async {
    final now = DateTime(2026, 11, 16);
    final old = await put('musicgen/20260801/old.mp3',
        mtime: now.subtract(const Duration(days: 91)));
    final fav = await put('musicgen/20260801/fav.mp3',
        mtime: now.subtract(const Duration(days: 91)));
    await put('musicgen/20261110/new.mp3',
        mtime: now.subtract(const Duration(days: 6)));
    await store.toggleFavorite(fav.path);
    await store.touchOpened(old.path); // 91 天前生的但刚开过 → 豁免

    final stale = await store.cleanupSuggestions();
    // old 刚被 touch 豁免、fav 收藏豁免、new 才 6 天——全不该进清理建议。
    expect(stale, isEmpty);
    final all = {for (final e in await store.scanAll()) e.name: e};
    expect(all['old.mp3']!.staleForCleanup(now), isFalse); // 刚开过
    expect(all['fav.mp3']!.staleForCleanup(now), isFalse); // 收藏豁免
    expect(all['new.mp3']!.staleForCleanup(now), isFalse); // 6 天
    expect(stale, isEmpty);

    // 真 stale：91 天 + 从未开 + 未收藏。
    final trulyOld = await put('musicgen/20260801/dust.mp3',
        mtime: now.subtract(const Duration(days: 91)));
    final stale2 = await store.cleanupSuggestions();
    expect(stale2.map((e) => p.canonicalize(e.path)),
        contains(p.canonicalize(trulyOld.path)));
  });

  test('deleteAsset：主文件+sidecar+标记同灭；重复删幂等；扫描不再见', () async {
    final f = await put('musicgen/20261116/song.mp3',
        sidecar: jsonEncode({'prompt': '删我', 'kind': 'music'}));
    await store.toggleFavorite(f.path); // 留收藏标记，删后要一起灭

    final entry = (await store.scan(AssetMode.music)).single;
    expect(await store.deleteAsset(entry), isTrue);
    expect(File(f.path).existsSync(), isFalse, reason: '主文件必须落盘删除');
    expect(File('${f.path}.json').existsSync(), isFalse,
        reason: 'sidecar 不剩孤儿（清理建议/回放都会读它）');
    expect((await store.scan(AssetMode.music)), isEmpty);
    // 标记灭失验证：删后重建同名文件，收藏位不应复活。
    await put('musicgen/20261116/song.mp3');
    final again = (await store.scan(AssetMode.music)).single;
    expect(again.favorite, isFalse, reason: 'marks 里的收藏位要随资产一起清掉');
    // 幂等：文件已不在不抛、回 false。
    expect(await store.deleteAsset(again), isTrue); // 刚重建的还在 → true
    expect(await store.deleteAsset(again), isFalse,
        reason: '再删（已被清理的并发场景）幂等回 false，不炸 UI');
  });
}
