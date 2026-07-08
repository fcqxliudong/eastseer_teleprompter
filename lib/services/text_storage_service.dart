import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/text_item.dart';

class TextStorageService {
  static const String _storageKey = 'teleprompter_texts';

  Future<List<TextItem>> loadAllTexts() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final jsonString = prefs.getString(_storageKey);

      if (jsonString == null || jsonString.isEmpty) return [];

      final decoded = jsonDecode(jsonString);
      if (decoded is! List) {
        debugPrint('文本存储格式异常，已重置');
        await prefs.remove(_storageKey);
        return [];
      }

      final texts = <TextItem>[];
      for (final item in decoded) {
        try {
          if (item is Map<String, dynamic>) {
            texts.add(TextItem.fromJson(item));
          } else if (item is Map) {
            texts.add(TextItem.fromJson(Map<String, dynamic>.from(item)));
          }
        } catch (e) {
          debugPrint('跳过损坏的文本条目: $e');
        }
      }
      return texts;
    } catch (e) {
      debugPrint('加载文本列表失败: $e');
      return [];
    }
  }

  Future<void> saveAllTexts(List<TextItem> texts) async {
    final prefs = await SharedPreferences.getInstance();
    final jsonList = texts.map((t) => t.toJson()).toList();
    await prefs.setString(_storageKey, jsonEncode(jsonList));
  }

  Future<TextItem> saveText(TextItem text) async {
    final texts = await loadAllTexts();
    final existingIndex = texts.indexWhere((t) => t.id == text.id);

    if (existingIndex >= 0) {
      texts[existingIndex] = text.copyWith(updatedAt: DateTime.now());
    } else {
      texts.insert(0, text);
    }

    await saveAllTexts(texts);
    return text;
  }

  Future<void> deleteText(String id) async {
    final texts = await loadAllTexts();
    texts.removeWhere((t) => t.id == id);
    await saveAllTexts(texts);
  }

  Future<TextItem?> getText(String id) async {
    final texts = await loadAllTexts();
    for (final text in texts) {
      if (text.id == id) return text;
    }
    return null;
  }
}
