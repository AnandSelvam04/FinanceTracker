import 'package:flutter_test/flutter_test.dart';
import 'package:finance_tracker/utils/build_info.dart';

void main() {
  group('BuildInfo', () {
    test('a build with no commit shows just the version', () {
      // `flutter test` passes no --dart-define, so commit is the placeholder.
      // This is also the shape of a locally built, sideloaded APK.
      expect(BuildInfo.hasCommit, isFalse);
      expect(BuildInfo.commit, BuildInfo.unknownCommit);
      expect(BuildInfo.label, BuildInfo.version);
      // A bare "(local)" told the user nothing, so it is no longer appended.
      expect(BuildInfo.label, isNot(contains('(')));
    });

    test('version falls back only when nothing else is known', () async {
      // No define, and PackageInfo has no platform binding under the test
      // harness, so load() fails softly and the placeholder stands.
      await BuildInfo.load();
      expect(BuildInfo.version, 'dev');
    });

    test('load() does not throw when the platform cannot answer', () {
      // Launch must not depend on the version being readable.
      expect(BuildInfo.load(), completes);
    });

    test('splits a version into the name and the build number', () {
      expect(BuildInfo.nameOf('1.60.2+95'), '1.60.2');
      expect(BuildInfo.buildOf('1.60.2+95'), '95');
      expect(BuildInfo.nameOf('1.60.2'), '1.60.2');
      expect(BuildInfo.buildOf('1.60.2'), '');
    });

    test('names the version in words, and admits a development build', () {
      expect(BuildInfo.friendly('1.60.3+96'), 'Version 1.60.3');
      expect(BuildInfo.friendly('dev'), 'Development build');
      // Under the test harness nothing is known, so the getters agree.
      expect(BuildInfo.friendlyVersion, 'Development build');
    });

    test('build detail lists only what is known', () {
      expect(BuildInfo.detail('1.60.2+95', 'be292ae'), 'Build 95 · be292ae');
      expect(
          BuildInfo.detail('1.60.2+95', BuildInfo.unknownCommit), 'Build 95');
      expect(BuildInfo.detail('1.60.2', 'be292ae'), 'be292ae');
      expect(BuildInfo.detail('dev', BuildInfo.unknownCommit), isEmpty);
    });
  });
}
