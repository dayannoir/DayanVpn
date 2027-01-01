import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:dayan_vpn/ui/browser_signin.dart';

void main() {
  test('a portable WebView2 runtime is selected only when complete', () {
    final temp = Directory.systemTemp.createTempSync('portable-webview2');
    try {
      final executable = File(
        '${temp.path}${Platform.pathSeparator}DayanVPN.exe',
      );
      executable.writeAsStringSync('');
      expect(portableWebView2RuntimePath(executable.path), isNull);

      final runtime = Directory(
        '${temp.path}${Platform.pathSeparator}webview2',
      )..createSync();
      // A folder without the browser is not a usable fixed runtime.
      expect(portableWebView2RuntimePath(executable.path), isNull);
      File(
        '${runtime.path}${Platform.pathSeparator}msedgewebview2.exe',
      ).writeAsStringSync('');
      // An installed app may have a runtime folder without opting into the
      // portable fixed runtime.
      expect(portableWebView2RuntimePath(executable.path), isNull);
      File(
        '${temp.path}${Platform.pathSeparator}portable',
      ).writeAsStringSync('');
      expect(portableWebView2RuntimePath(executable.path), runtime.path);
    } finally {
      temp.deleteSync(recursive: true);
    }
  });

  test('a portable fixed runtime needs both additive AppContainer grants', () async {
    final temp = Directory.systemTemp.createTempSync('portable-webview2-acl');
    try {
      final executable = File(
        '${temp.path}${Platform.pathSeparator}DayanVPN.exe',
      )..writeAsStringSync('');
      final runtime = Directory(
        '${temp.path}${Platform.pathSeparator}webview2',
      )..createSync();
      File('${runtime.path}${Platform.pathSeparator}msedgewebview2.exe')
          .writeAsStringSync('');
      File('${temp.path}${Platform.pathSeparator}portable').writeAsStringSync('');
      final calls = <List<String>>[];
      final selected = await preparePortableWebView2Runtime(
        executable.path,
        runAcl: (executable, arguments) async {
          expect(executable, 'icacls.exe');
          calls.add(arguments);
          return 0;
        },
      );
      expect(selected, runtime.path);
      expect(calls, hasLength(2));
      expect(calls[0][2], contains('S-1-15-2-1'));
      expect(calls[1][2], contains('S-1-15-2-2'));
      for (final call in calls) {
        expect(call[0], runtime.path);
        expect(call[1], '/grant');
        expect(call[2], contains('(OI)(CI)(RX)'));
      }

      // A denied grant must return null so the caller selects the installed
      // runtime rather than trying to disable the WebView2 sandbox.
      final denied = await preparePortableWebView2Runtime(
        executable.path,
        runAcl: (executable, arguments) async => 5,
      );
      expect(denied, isNull);
    } finally {
      temp.deleteSync(recursive: true);
    }
  });

  group('FxaWebChannel', () {
    late List<String> replies;
    late List<(String, String)> sessions;
    late FxaWebChannel channel;

    // A message as the injected script posts it: WebView2 hands over a
    // map, Android's channel a JSON string.
    Map<String, Object?> message(String command, [Object? data]) => {
      'kind': 'webchannel',
      'detail': {
        'id': 'account_updates',
        'message': {'messageId': 'm1', 'command': command, 'data': data},
      },
    };

    final first = 'ab' * 32;
    final second = 'cd' * 32;

    setUp(() {
      replies = [];
      sessions = [];
      channel = FxaWebChannel(
        reply: replies.add,
        onSession: (email, token) => sessions.add((email, token)),
      );
    });

    test('answers that no one is signed in, and that linking is fine', () {
      channel.handle(message('fxaccounts:fxa_status'));
      channel.handle(jsonEncode(message('fxaccounts:can_link_account')));
      expect(replies, hasLength(2));
      expect(replies[0], contains('"signedInUser":null'));
      expect(replies[1], contains('{"ok":true}'));
      expect(sessions, isEmpty);
    });

    test('reports the session at once, before any code is entered', () {
      channel.handle(
        message('fxaccounts:login', {
          'email': 'new@example.com',
          'sessionToken': first,
          'verified': false,
          'verificationMethod': 'email-otp',
        }),
      );
      expect(sessions, [('new@example.com', first)]);
    });

    test('reports a session once, and a new one again', () {
      final login = message('fxaccounts:login', {
        'email': 'new@example.com',
        'sessionToken': first,
      });
      channel.handle(login);
      channel.handle(jsonEncode(login));
      expect(sessions, hasLength(1));
      channel.handle(
        message('fxaccounts:login', {
          'email': 'new@example.com',
          'sessionToken': second,
          'verified': true,
        }),
      );
      expect(sessions.map((s) => s.$2), [first, second]);
    });

    test('ignores what is no session', () {
      channel.handle(message('fxaccounts:login', {'sessionToken': 'short'}));
      channel.handle(message('fxaccounts:login', 'not a map'));
      channel.handle('not json');
      channel.handle({'kind': 'other'});
      expect(sessions, isEmpty);
    });
  });
}
