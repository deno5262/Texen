import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Language: 'bn' (Bangla) or 'en' (English).
final ValueNotifier<String> langNotifier = ValueNotifier<String>('bn');

Future<void> loadLang() async {
  try {
    final p = await SharedPreferences.getInstance();
    langNotifier.value = p.getString('lang') ?? 'bn';
  } catch (_) {}
}

Future<void> setLang(String l) async {
  langNotifier.value = l;
  try {
    (await SharedPreferences.getInstance()).setString('lang', l);
  } catch (_) {}
}

/// Put above MaterialApp; screens that call t(context, ...) rebuild when the language changes.
class LangScope extends InheritedNotifier<ValueNotifier<String>> {
  const LangScope({super.key, required ValueNotifier<String> notifier, required super.child})
      : super(notifier: notifier);
}

String t(BuildContext c, String key) {
  final scope = c.dependOnInheritedWidgetOfExactType<LangScope>();
  final lang = scope?.notifier?.value ?? langNotifier.value;
  return _s[lang]?[key] ?? _s['en']![key] ?? key;
}

const Map<String, Map<String, String>> _s = {
  'bn': {
    'login': 'লগইন',
    'signup': 'সাইন আপ',
    'email': 'ইমেইল',
    'password': 'পাসওয়ার্ড',
    'yourName': 'আপনার নাম',
    'createAccount': 'অ্যাকাউন্ট খুলুন',
    'noAccount': 'অ্যাকাউন্ট নেই? সাইন আপ করুন',
    'haveAccount': 'অ্যাকাউন্ট আছে? লগইন করুন',
    'chats': 'চ্যাট',
    'activeNow': 'এখন সক্রিয়',
    'noChats': 'কোনো চ্যাট নেই। ✏️ চেপে শুরু করুন।',
    'newChat': 'নতুন চ্যাট',
    'newGroup': 'নতুন গ্রুপ',
    'searchPeople': 'নাম দিয়ে মানুষ খুঁজুন',
    'typeTwo': 'কমপক্ষে ২টি অক্ষর লিখুন',
    'noOne': 'কাউকে পাওয়া যায়নি',
    'groupName': 'গ্রুপের নাম',
    'pickMembers': 'সদস্য বাছাই করুন',
    'create': 'তৈরি করুন',
    'message': 'মেসেজ লিখুন',
    'typingDots': 'টাইপ করছে…',
    'typingWithAnother': 'অন্য কারও সাথে টাইপ করছে…',
    'typingWith': '{n}-এর সাথে টাইপ করছে…',
    'isTyping': '{n} টাইপ করছে…',
    'online': 'সক্রিয়',
    'offline': 'অফলাইন',
    'members': 'সদস্য',
    'sent': 'পাঠানো হয়েছে',
    'seen': 'দেখেছে',
    'photo': '📷 ছবি',
    'voice': '🎤 ভয়েস মেসেজ',
    'reply': 'রিপ্লাই',
    'copy': 'কপি',
    'edit': 'এডিট',
    'unsend': 'আনসেন্ড',
    'removed': 'মেসেজটি সরানো হয়েছে',
    'edited': 'সম্পাদিত',
    'replyingTo': 'রিপ্লাই দিচ্ছেন',
    'editing': 'মেসেজ এডিট করছেন',
    'sayHi': 'হাই বলুন 👋',
    'today': 'আজ',
    'yesterday': 'গতকাল',
    'you': 'আপনি',
    'settings': 'সেটিংস',
    'showTypingName': 'কার সাথে টাইপ করছি দেখান',
    'showTypingNameDesc': 'অন থাকলে অন্যরা দেখবে "রিয়াদের সাথে টাইপ করছে"। অফ থাকলে শুধু "অন্য কারও সাথে টাইপ করছে"।',
    'typingSound': 'টাইপিং সাউন্ড',
    'vibration': 'ভাইব্রেশন',
    'language': 'ভাষা',
    'logout': 'লগ আউট',
    'leaveGroup': 'গ্রুপ ছেড়ে যান',
    'save': 'সেভ',
    'cancel': 'বাতিল',
    'editName': 'নাম পরিবর্তন',
    'changePhoto': 'ছবি পরিবর্তন',
    'recording': 'রেকর্ড হচ্ছে…',
    'micDenied': 'মাইক্রোফোনের অনুমতি দিন',
    'failed': 'ব্যর্থ হয়েছে, আবার চেষ্টা করুন',
    'copied': 'কপি হয়েছে',
    'people': 'মানুষ',
  },
  'en': {
    'login': 'Login',
    'signup': 'Sign up',
    'email': 'Email',
    'password': 'Password',
    'yourName': 'Your name',
    'createAccount': 'Create account',
    'noAccount': 'No account? Sign up',
    'haveAccount': 'Have an account? Log in',
    'chats': 'Chats',
    'activeNow': 'Active now',
    'noChats': 'No chats yet. Tap ✏️ to start one.',
    'newChat': 'New chat',
    'newGroup': 'New group',
    'searchPeople': 'Search people by name',
    'typeTwo': 'Type at least 2 letters',
    'noOne': 'No one found',
    'groupName': 'Group name',
    'pickMembers': 'Pick members',
    'create': 'Create',
    'message': 'Message',
    'typingDots': 'Typing…',
    'typingWithAnother': 'Typing with another…',
    'typingWith': 'Typing with {n}…',
    'isTyping': '{n} is typing…',
    'online': 'Active now',
    'offline': 'Offline',
    'members': 'members',
    'sent': 'Sent',
    'seen': 'Seen',
    'photo': '📷 Photo',
    'voice': '🎤 Voice message',
    'reply': 'Reply',
    'copy': 'Copy',
    'edit': 'Edit',
    'unsend': 'Unsend',
    'removed': 'Message removed',
    'edited': 'edited',
    'replyingTo': 'Replying to',
    'editing': 'Editing message',
    'sayHi': 'Say hi 👋',
    'today': 'Today',
    'yesterday': 'Yesterday',
    'you': 'You',
    'settings': 'Settings',
    'showTypingName': "Show who I'm typing with",
    'showTypingNameDesc': 'On: others see "Typing with Riad". Off: they only see "Typing with another".',
    'typingSound': 'Typing sound',
    'vibration': 'Vibration',
    'language': 'Language',
    'logout': 'Log out',
    'leaveGroup': 'Leave group',
    'save': 'Save',
    'cancel': 'Cancel',
    'editName': 'Edit name',
    'changePhoto': 'Change photo',
    'recording': 'Recording…',
    'micDenied': 'Please allow microphone access',
    'failed': 'Failed, please try again',
    'copied': 'Copied',
    'people': 'People',
  },
};
