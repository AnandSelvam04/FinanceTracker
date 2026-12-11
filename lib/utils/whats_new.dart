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
  static const version = '1.60.2';

  static const items = [
    WhatsNewItem(Icons.trending_up, 'A fairer month-end forecast',
        'Big one-off payments such as rent are counted once instead of being spread across the month, so the budget forecast no longer warns you\'re heading far over budget right after paying rent.'),
    WhatsNewItem(Icons.error_outline, 'See how far over a budget is',
        'A category over its budget now says by how much, not just a red bar.'),
    WhatsNewItem(Icons.bar_chart, 'Payment mix bar in Reports',
        'The coloured bar under "How you paid" now shows, and a tiny share reads "<1%" instead of "0%".'),
    WhatsNewItem(Icons.sms_outlined, 'HDFC UPI alerts filed as UPI',
        'HDFC\'s "Sent Rs… To… Ref" alerts are now saved with UPI as the payment mode instead of Other. Insights also read more naturally ("up 20% on this time last month").'),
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
