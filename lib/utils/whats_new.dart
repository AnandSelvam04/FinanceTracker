import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'build_info.dart';

/// One line of the "What's new" sheet.
class WhatsNewItem {
  final IconData icon;
  final String title;
  final String body;
  const WhatsNewItem(this.icon, this.title, this.body);
}

/// What changed in the release on this phone, shown once after an update.
///
/// The app is sideloaded and updated often; without this a new feature was
/// only found by stumbling on it. Update [version] and [items] together with
/// `version:` in pubspec.yaml when a release has something worth telling.
class WhatsNew {
  WhatsNew._();

  /// The release [items] describe, without the build number.
  static const version = '1.60.1';

  static const items = [
    WhatsNewItem(Icons.sms_outlined, 'Bank alerts read more accurately',
        'A card spend that mentions your available credit limit is no longer counted as income, SBI Card\'s "Thank you for using your card" alerts are picked up, and setting up a UPI autopay is no longer counted as a payment.'),
    WhatsNewItem(Icons.badge_outlined, 'Names instead of UPI IDs',
        'When an alert gives both, the payee\'s name is shown ("SWIGGY" rather than "swiggy.stores@axb"). Amount fields also accept a pasted ₹ or Rs.'),
    WhatsNewItem(Icons.backup_outlined, 'Backups keep more',
        'Budget rollover, ignored SMS merchants and merchants you file as investments now come back when you restore.'),
    WhatsNewItem(Icons.speed, 'Faster Gmail import',
        'Emails already imported or dismissed are skipped, and the rest are downloaded several at a time.'),
  ];

  static const _kSeen = 'whatsNewSeenVersion';

  /// Whether the running build is the one [items] describe. A build that
  /// does not know its version (tests, `flutter run` without a package)
  /// never is.
  static bool describesThisBuild([String? running]) {
    final v = running ?? BuildInfo.version;
    return v == version || v.startsWith('$version+');
  }

  /// Whether to show the sheet now: this build has news the user has not
  /// been shown.
  static Future<bool> shouldShow({String? running}) async {
    if (!describesThisBuild(running)) return false;
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_kSeen) != version;
  }

  /// Records that this release's news was shown (or, on a fresh install,
  /// that there is nothing "new" to someone who has only just arrived).
  static Future<void> markSeen() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kSeen, version);
  }
}
