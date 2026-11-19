/// 画廊资产选择器（素材输入链条统一入口，方案 v2.1 §5）：i2v 首帧、BGM
/// 配乐、MV 片段首帧共用——画廊（文件系统真源）即资产总线。
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/workshop_provider.dart';
import '../services/asset_store.dart';

/// 弹画廊选择 bottom sheet；确认返回资产，关闭返回 null。
Future<AssetEntry?> showAssetPicker(
  BuildContext context,
  WidgetRef ref, {
  required AssetMode mode,
  required String title,
  String emptyHint = '画廊还没有可用素材',
  int limit = 60,
}) async {
  List<AssetEntry> assets;
  try {
    assets = (await ref.read(assetStoreProvider).scan(mode))
        .take(limit)
        .toList();
  } catch (_) {
    assets = const [];
  }
  if (!context.mounted) return null;
  AssetEntry? picked;
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => SizedBox(
      height: MediaQuery.sizeOf(ctx).height * 0.6,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
            child: Row(
              children: [
                Expanded(
                    child: Text(title,
                        style: Theme.of(ctx)
                            .textTheme
                            .titleSmall
                            ?.copyWith(fontWeight: FontWeight.w600))),
                IconButton(
                    onPressed: () => Navigator.pop(ctx),
                    icon: const Icon(Icons.close, size: 18)),
              ],
            ),
          ),
          Expanded(
            child: assets.isEmpty
                ? Center(
                    child: Text(emptyHint,
                        style: TextStyle(color: Theme.of(ctx).hintColor)))
                : GridView.builder(
                    padding: const EdgeInsets.all(8),
                    gridDelegate:
                        const SliverGridDelegateWithMaxCrossAxisExtent(
                            maxCrossAxisExtent: 150,
                            mainAxisSpacing: 6,
                            crossAxisSpacing: 6,
                            childAspectRatio: 0.9),
                    itemCount: assets.length,
                    itemBuilder: (_, i) {
                      final a = assets[i];
                      return InkWell(
                        borderRadius: BorderRadius.circular(8),
                        onTap: () {
                          picked = a;
                          Navigator.pop(ctx);
                        },
                        child: Column(
                          children: [
                            Expanded(
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(6),
                                child: mode == AssetMode.image
                                    ? Image.file(File(a.path),
                                        fit: BoxFit.cover,
                                        errorBuilder: (_, __, ___) =>
                                            const Center(
                                                child: Icon(
                                                    Icons.broken_image_outlined)))
                                    : Container(
                                        width: double.infinity,
                                        color: Colors.black12,
                                        child: Center(
                                            child: Icon(
                                                mode == AssetMode.music
                                                    ? Icons.music_note
                                                    : Icons.movie_outlined,
                                                size: 28))),
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.only(top: 3),
                              child: Text(
                                a.prompt.isNotEmpty ? a.prompt : a.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 11),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    ),
  );
  return picked;
}
