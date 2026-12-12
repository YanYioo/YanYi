import 'package:shared_preferences/shared_preferences.dart';

class AssistTrust {
  static const modeKey = 'yanyi.assist.remember';
  static String _key(String pin) => 'yanyi.assist.trust.$pin';

  static Future<bool> persistent() async => (await SharedPreferences.getInstance()).getBool(modeKey) ?? true;
  static Future<bool> allows(String pin, bool screen) async {
    final prefs = await SharedPreferences.getInstance();
    final grant = prefs.getString(_key(pin));
    return (prefs.getBool(modeKey) ?? true) && (grant == 'screen' || (!screen && grant == 'blind'));
  }

  static Future<void> remember(String pin, bool screen) async {
    final prefs = await SharedPreferences.getInstance();
    if ((prefs.getBool(modeKey) ?? true) && (screen || prefs.getString(_key(pin)) != 'screen')) {
      await prefs.setString(_key(pin), screen ? 'screen' : 'blind');
    }
  }

  static Future<void> forget(String pin) async {
    await (await SharedPreferences.getInstance()).remove(_key(pin));
  }

  static Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    for (final key in prefs.getKeys().where((k) => k.startsWith('yanyi.assist.trust.'))) {
      await prefs.remove(key);
    }
  }

  static Future<void> setMode(bool enabled) async {
    await (await SharedPreferences.getInstance()).setBool(modeKey, enabled);
    if (!enabled) await clear();
  }
}
