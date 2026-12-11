import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Chat lock (PIN) and hidden chats. Everything stays on this phone.
///
/// mode: 'every' = ask each time a locked chat is opened,
///       'leave' = ask once, lock again as soon as the app is left,
///       'min'   = ask once, lock again after the app was away for [minutes].
class LockService extends ChangeNotifier with WidgetsBindingObserver {
  LockService._();
  static final instance = LockService._();

  static const _kHidden = 'lock_hidden';
  static const _kLocked = 'lock_locked';
  static const _kHash = 'lock_hash';
  static const _kSalt = 'lock_salt';
  static const _kLen = 'lock_len';
  static const _kMode = 'lock_mode';
  static const _kMin = 'lock_min';
  static const _kNotif = 'lock_notif_text';

  SharedPreferences? _sp;
  Set<String> _hidden = {};
  Set<String> _locked = {};
  String? _hash;
  String _salt = '';
  int pinLen = 4;
  String mode = 'leave';
  int minutes = 5;
  bool notifText = false;
  bool _open = false;
  int lockEpoch = 0;
  DateTime? _leftAt;
  bool _observing = false;

  Future<void> init() async {
    _sp = await SharedPreferences.getInstance();
    await _sp!.reload();
    _readAll();
    if (!_observing) {
      _observing = true;
      WidgetsBinding.instance.addObserver(this);
    }
  }

  void _readAll() {
    final sp = _sp!;
    _hidden = (sp.getStringList(_kHidden) ?? []).toSet();
    _locked = (sp.getStringList(_kLocked) ?? []).toSet();
    _hash = sp.getString(_kHash);
    _salt = sp.getString(_kSalt) ?? '';
    pinLen = sp.getInt(_kLen) ?? 4;
    mode = sp.getString(_kMode) ?? 'leave';
    minutes = sp.getInt(_kMin) ?? 5;
    notifText = sp.getBool(_kNotif) ?? false;
  }

  bool get hasPin => _hash != null;
  bool get sessionOpen => _open && mode != 'every';
  Set<String> get hiddenIds => _hidden;
  bool isHidden(String id) => _hidden.contains(id);
  bool isLocked(String id) => _locked.contains(id);
  bool isProtected(String id) => hasPin && (_hidden.contains(id) || _locked.contains(id));
  int get lockedCount => _locked.length;

  String _digest(String pin, String salt) => sha256.convert(utf8.encode('$salt:$pin')).toString();

  bool verify(String pin) => _hash != null && _digest(pin, _salt) == _hash;

  /// Call after a correct PIN.
  void unlock() {
    _open = true;
    notifyListeners();
  }

  void lockNow() {
    _open = false;
    lockEpoch++;
    notifyListeners();
  }

  Future<void> setPin(String pin) async {
    final r = Random.secure();
    _salt = base64Url.encode(List<int>.generate(12, (_) => r.nextInt(256)));
    _hash = _digest(pin, _salt);
    pinLen = pin.length;
    await _sp?.setString(_kSalt, _salt);
    await _sp?.setString(_kHash, _hash!);
    await _sp?.setInt(_kLen, pinLen);
    _open = true;
    notifyListeners();
  }

  /// Removing the PIN also unhides and unlocks every chat.
  Future<void> removePin() async {
    _hash = null;
    _hidden = {};
    _locked = {};
    _open = false;
    await _sp?.remove(_kHash);
    await _sp?.remove(_kSalt);
    await _sp?.remove(_kHidden);
    await _sp?.remove(_kLocked);
    notifyListeners();
  }

  Future<void> setHidden(String id, bool on) async {
    on ? _hidden.add(id) : _hidden.remove(id);
    await _sp?.setStringList(_kHidden, _hidden.toList());
    notifyListeners();
  }

  Future<void> setLocked(String id, bool on) async {
    on ? _locked.add(id) : _locked.remove(id);
    await _sp?.setStringList(_kLocked, _locked.toList());
    notifyListeners();
  }

  Future<void> setMode(String m, {int? min}) async {
    mode = m;
    if (min != null) minutes = min;
    await _sp?.setString(_kMode, mode);
    await _sp?.setInt(_kMin, minutes);
    notifyListeners();
  }

  Future<void> setNotifText(bool v) async {
    notifText = v;
    await _sp?.setBool(_kNotif, v);
  }

  /// Used by the push handler (a separate isolate): conversations that must not show text in notifications.
  static Future<bool> notificationShouldBeHidden(String convId) async {
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.reload();
      if (sp.getString(_kHash) == null) return false;
      if (sp.getBool(_kNotif) ?? false) return false;
      final ids = <String>{...(sp.getStringList(_kHidden) ?? []), ...(sp.getStringList(_kLocked) ?? [])};
      return ids.contains(convId);
    } catch (_) {
      return false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _leftAt = DateTime.now();
      if (mode != 'min') lockNow();
    } else if (state == AppLifecycleState.resumed) {
      if (mode == 'min' && _leftAt != null && DateTime.now().difference(_leftAt!).inMinutes >= minutes) {
        lockNow();
      }
    }
  }
}
