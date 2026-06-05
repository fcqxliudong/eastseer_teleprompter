import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/text_item.dart';

class TextStorageService {
  static const String _storageKey = 'teleprompter_texts';

  Future<List<TextItem>> loadAllTexts() async {
    final prefs = await SharedPreferences.getInstance();
    final jsonString = prefs.getString(_storageKey);
    
    if (jsonString == null) return [];
    
    final List<dynamic> jsonList = jsonDecode(jsonString);
    return jsonList.map((json) => TextItem.fromJson(json)).toList();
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
    try {
      return texts.firstWhere((t) => t.id == id);
    } catch (e) {
      return null;
    }
  }
}
