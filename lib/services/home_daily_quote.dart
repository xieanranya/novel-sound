import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// A Hitokoto sentence shared by the empty filter rows on the home screen.
class HomeDailyQuote {
  HomeDailyQuote({
    DateTime Function()? clock,
    http.Client Function()? createClient,
  }) : _clock = clock ?? DateTime.now,
       _createClient = createClient ?? http.Client.new;

  static final instance = HomeDailyQuote();
  static const _cacheKey = 'home.hitokoto.daily';
  static final _endpoint = Uri.https('v1.hitokoto.cn', '/', {
    'c': const ['a', 'b', 'c', 'd', 'h', 'i'],
    'encode': 'text',
    'max_length': '28',
  });

  final DateTime Function() _clock;
  final http.Client Function() _createClient;
  final _text = ValueNotifier('读书破万卷，下笔如有神。');
  SharedPreferences? _preferences;
  String? _cachedDay;
  String? _requestedDay;
  Future<void>? _request;

  ValueListenable<String> get text => _text;

  /// Publishes the cached quote before the home feed mounts its filter row.
  void preload(SharedPreferences preferences) {
    if (_preferences != null) return;
    _preferences = preferences;
    try {
      final raw = preferences.getString(_cacheKey);
      if (raw == null) return;
      final cached = jsonDecode(raw);
      if (cached case {
        'text': final String text,
        'day': final String day,
      } when text.trim().isNotEmpty) {
        _cachedDay = day;
        _text.value = text;
      }
    } catch (_) {
      // An unreadable cache still allows the online request.
    }
  }

  Future<void> refresh() {
    final now = _clock();
    final today = DateTime(now.year, now.month, now.day).toIso8601String();
    if (_requestedDay != today) {
      _requestedDay = today;
      _request = _readOrFetch(today);
    }
    return _request!;
  }

  Future<void> _readOrFetch(String today) async {
    try {
      if (_preferences == null) {
        preload(await SharedPreferences.getInstance());
      }
    } catch (_) {
      // An unavailable or unreadable cache still allows the online request.
    }

    if (_requestedDay != today || _cachedDay == today) return;
    final client = _createClient();
    try {
      final response = await client
          .get(_endpoint)
          .timeout(const Duration(seconds: 4));
      if (response.statusCode != 200 || _requestedDay != today) return;
      final sentence = utf8
          .decode(response.bodyBytes)
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      if (sentence.isEmpty) return;
      _cachedDay = today;
      _text.value = sentence;
      await _preferences?.setString(
        _cacheKey,
        jsonEncode({'day': today, 'text': sentence}),
      );
    } catch (_) {
      // Keep the last cached sentence or the built-in fallback.
    } finally {
      client.close();
    }
  }
}
