import 'dart:convert';

import 'package:flutter/cupertino.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 通过共享偏好缓存提供本地设置的读取和持久化。
class StorageUtil {
  /// 复用当前进程已初始化的偏好实例。
  static SharedPreferences? _preferences;

  static init() async {
    _preferences = await SharedPreferences.getInstance();
  }

  static Future<bool> set<T>(String key, T value) async {
    _preferences ??= await SharedPreferences.getInstance();

    String type = value.runtimeType.toString();
    switch (type) {
      case "String":
        return _preferences!.setString(key, value as String);
      case "int":
        return _preferences!.setInt(key, value as int);
      case "bool":
        return _preferences!.setBool(key, value as bool);
      case "double":
        return _preferences!.setDouble(key, value as double);
      case "List<String>":
        return _preferences!.setStringList(key, value as List<String>);
      case "_InternalLinkedHashMap<String, String>":
        return _preferences!.setString(key, json.encode(value));
      default:
        return false;
    }
  }

  static Future<Object?> get(String key) async {
    _preferences ??= await SharedPreferences.getInstance();

    Object? value = _preferences!.get(key);
    return value;
  }

  /// 立即读取已初始化的缓存，尚未加载时返回空值且不会触发存储访问。
  static Object? getCached(String key) => _preferences?.get(key);

  static Future<bool> remove(String key) async {
    _preferences ??= await SharedPreferences.getInstance();

    return _preferences!.remove(key);
  }
}
