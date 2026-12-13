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
  static const version = '1.60.3';

  static const items = [
    WhatsNewItem(Icons.mail_outline, 'More bank emails found',
        'Gmail import now reads alert emails that put the payment and the "never share your OTP" warning in one paragraph, and ICICI and HDFC UPI alerts with their payee. Many HDFC, ICICI, SBI and Kotak emails were skipped before.'),
    WhatsNewItem(
        Icons.lock_open,
        'Connect Gmail works again after access runs out',
        'When Google ends the app\'s Gmail access, the import screen offers Connect Gmail instead of failing the same way on every try, and a dropped connection shows a message instead of loading forever.'),
    WhatsNewItem(Icons.content_copy, 'One payment, one row',
        'A card payment that arrives by both SMS and email now shows in one import list only, including Scapia card spends. When an email is waiting in Import from SMS instead, Import from Gmail says so.'),
    WhatsNewItem(Icons.info_outline, 'New About page',
        'More → About Finance Tracker shows the version and build number, What\'s new and How to use. Empty months and reports now say so clearly, and small buttons are easier to tap.'),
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
