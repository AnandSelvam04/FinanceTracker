import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../utils/app_colors.dart';
import '../utils/build_info.dart';
import '../utils/destinations.dart';
import '../utils/dimens.dart';
import '../utils/font_sizes.dart';
import '../utils/insets.dart';
import '../widgets/icon_badge.dart';
import '../widgets/whats_new_sheet.dart';
import 'tutorial_screen.dart';

/// Which version is installed, what changed in it, and where to learn the
/// app — the one place that answers "what am I running?" in words.
///
/// The version is read from the installed package ([BuildInfo]), which the
/// build fills in from `pubspec.yaml`, so it moves on by itself with every
/// release; nothing here names a version.
class AboutScreen extends StatelessWidget {
  const AboutScreen({super.key});

  void _copyVersion(BuildContext context) {
    unawaited(Clipboard.setData(ClipboardData(text: BuildInfo.label)));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Version copied')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final detail = BuildInfo.buildDetail;
    return Scaffold(
      appBar: AppBar(title: const Text('About')),
      body: ListView(
        padding: scrollPadding(context),
        children: [
          const SizedBox(height: Space.xl),
          Center(
            child: Container(
              width: 96,
              height: 96,
              decoration: BoxDecoration(
                gradient: brandGradient(context),
                shape: BoxShape.circle,
                boxShadow: [
                  BoxShadow(
                    color: scheme.primary.withValues(alpha: 0.3),
                    blurRadius: 20,
                    offset: const Offset(0, 8),
                  ),
                ],
              ),
              child: Icon(Icons.account_balance_wallet,
                  size: 46, color: onBrandGradient(context)),
            ),
          ),
          const SizedBox(height: Space.lg),
          Text(
            'Finance Tracker',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          const SizedBox(height: Space.sm),
          // The version as a pill, so it reads as the answer on this page
          // rather than one more line of small print. Tap to copy.
          Center(
            child: Semantics(
              button: true,
              hint: 'Copies the version',
              child: Material(
                color: scheme.secondaryContainer,
                shape: const StadiumBorder(),
                child: InkWell(
                  customBorder: const StadiumBorder(),
                  onTap: () => _copyVersion(context),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 48),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: Space.lg),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            BuildInfo.friendlyVersion,
                            style: TextStyle(
                              fontSize: FontSizes.bodyLarge,
                              fontWeight: FontWeight.w600,
                              color: scheme.onSecondaryContainer,
                            ),
                          ),
                          const SizedBox(width: Space.sm),
                          Icon(Icons.copy_rounded,
                              size: 16, color: scheme.onSecondaryContainer),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (detail.isNotEmpty) ...[
            const SizedBox(height: Space.sm),
            Text(
              detail,
              textAlign: TextAlign.center,
              style: TextStyle(
                  fontSize: FontSizes.body, color: mutedTextColor(context)),
            ),
          ],
          const SizedBox(height: Space.md),
          Text(
            'Spending, accounts, cards, budgets and investments in one '
            'place. Everything is kept on this phone, not on a server.',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: FontSizes.body,
              height: 1.4,
              color: mutedTextColor(context),
            ),
          ),
          const SizedBox(height: Space.xl),
          Card(
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                ListTile(
                  leading: IconBadge(
                      icon: Icons.new_releases_outlined,
                      color: Destinations.about.color),
                  title: const Text("What's new"),
                  subtitle: const Text('What changed in this version'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => showWhatsNewSheet(context),
                ),
                const Divider(height: 1, indent: 72),
                ListTile(
                  leading: IconBadge(
                      icon: Destinations.help.icon,
                      color: Destinations.help.color),
                  title: const Text('How to use'),
                  subtitle: const Text('A short guide to the app'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => const TutorialScreen())),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
