import 'package:shared_preferences/shared_preferences.dart';

const String _privacyConsentPrefsKey = 'privacy_consent';

/// 用户是否已同意用户协议和隐私政策
Future<bool> hasPrivacyConsent() async {
  final prefs = await SharedPreferences.getInstance();
  return prefs.getBool(_privacyConsentPrefsKey) ?? false;
}

Future<void> setPrivacyConsent(bool agreed) async {
  final prefs = await SharedPreferences.getInstance();
  if (agreed) {
    await prefs.setBool(_privacyConsentPrefsKey, true);
  } else {
    await prefs.remove(_privacyConsentPrefsKey);
  }
}
