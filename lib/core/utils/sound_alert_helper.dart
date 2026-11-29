import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/services.dart';

typedef _Win32BeepNative = Int32 Function(Uint32 dwFreq, Uint32 dwDuration);
typedef _Win32BeepDart = int Function(int dwFreq, int dwDuration);

/// Plays an audible alert tone reliably on Windows even when system
/// notification sounds are muted, falling back to [SystemSound].
class SoundAlertHelper {
  const SoundAlertHelper._();

  static void playErrorBeep() {
    if (Platform.isWindows) {
      Isolate.run(() {
        try {
          final kernel32 = DynamicLibrary.open('kernel32.dll');
          final beep = kernel32.lookupFunction<_Win32BeepNative, _Win32BeepDart>('Beep');
          beep(880, 140);
          return true;
        } catch (_) {
          return false;
        }
      }).then((ok) {
        if (!ok) {
          SystemSound.play(SystemSoundType.alert);
        }
      }).catchError((_) {
        SystemSound.play(SystemSoundType.alert);
      });
      return;
    }
    SystemSound.play(SystemSoundType.alert);
  }
}

