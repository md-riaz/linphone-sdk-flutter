# linphone_sdk_flutter_android

Android implementation of
[`linphone_sdk_flutter`](https://pub.dev/packages/linphone_sdk_flutter), an
unofficial Flutter plugin for SIP audio calling with Liblinphone. Add
`linphone_sdk_flutter` to your app, not this package; Flutter selects this
adapter automatically.

**Status:** release candidate. An arm64 APK has been built, but it has never
been run on a device. Registration, calls and audio on Android are unverified.

## Requirements

- Android API 24 or newer
- Java 17 for the Gradle build
- An ABI supported by both Flutter and the SDK (arm64-v8a, armeabi-v7a, x86_64)

## Setup

### Permissions

The plugin manifest declares `INTERNET`, `ACCESS_NETWORK_STATE`, `RECORD_AUDIO`
and `MODIFY_AUDIO_SETTINGS`. Call `requestMicrophonePermission()` from a
foreground Activity before dialing or answering.

The Liblinphone AAR also declares `CAMERA` and `FOREGROUND_SERVICE_CAMERA`. The
managed audio API uses neither. An audio-only app can remove them in its own
manifest, as the example does:

```xml
<manifest xmlns:android="http://schemas.android.com/apk/res/android"
    xmlns:tools="http://schemas.android.com/tools">
    <uses-permission android:name="android.permission.CAMERA"
        tools:node="remove" />
    <uses-permission android:name="android.permission.FOREGROUND_SERVICE_CAMERA"
        tools:node="remove" />
</manifest>
```

### Gradle repositories

Gradle resolves the SDK from Belledonne's Maven repository, which the plugin
declares itself. If your project centralizes repositories
(`PREFER_SETTINGS` or `FAIL_ON_PROJECT_REPOS`), add it to your settings:

```kotlin
maven {
    url = uri("https://download.linphone.org/releases/android/maven_repository")
    content { includeGroup("org.linphone") }
}
```

`FAIL_ON_PROJECT_REPOS` also rejects the repositories declared by included
Flutter plugins. Use a mode that permits them, or adapt the plugin build script
locally.

## Features and behavior

The adapter implements and reports the managed capabilities except
`ringerDevice`, among them `multipleAccounts` and, on Android only,
`foregroundService`. It allows eight concurrent calls and one local conference.

- The SDK configuration is held in memory, and push is disabled. Events and
  errors on the Flutter channels do not include credentials. Log entries are off
  unless the app turns them on.
- The registrar is also used as the outbound proxy, unless the account has its
  own.
- Calls in one conference need different remote SIP addresses.
- A conference stays when one remote call is left. Earlier releases turned that
  call back into a normal call.
- After `unregister()`, a `None` state means the local account is gone, not that
  the server confirmed it. A new account is refused while the previous one is
  still unregistering, for up to eight seconds.
- A recording path must be a new file in an existing writable directory, with
  `.wav` appearing only at the end of the full path. This applies to call and
  conference recording.
- TLS protects signalling, not media. Media is plain RTP unless
  `setMediaEncryption` chooses otherwise.

5.5.49-rc.5 and earlier do not have these:

- `setRecordingDirectory` arms every call that is dialed or answered without a
  path of its own, also by the Answer button of the notification. Nothing is
  recorded until `startRecording` with `SipCall.recordFilePath`. A directory
  that became unusable leaves the call unarmed. The path is in canonical form,
  so it can differ in spelling from the directory that was passed.
- `takeEndedCalls` returns the last 100 ended calls, each once. They are kept
  in memory until taken or `shutdown()`; with the foreground service they wait
  for the next Flutter engine.
- `register` and `addAccount` take a display name and a registration expiry.
- `setIncomingCallTimeout` sets how long a call rings unanswered. The SDK waits
  45 seconds by default and then answers 486 Busy Here.
- `setCallMicrophoneMuted` mutes one call that is not in the conference; hold
  and resume keep it. The other side hears you only when neither this nor
  `setMicrophoneMuted` mutes. A call that joins the conference loses its own
  mute.

5.5.49-rc.6 and earlier do not have these. Their settings last until
`shutdown()`, and the foreground service keeps them with the Core. **None of
them has been run on a device.**

- **Statistics and conference.** Call statistics carry audio levels, the current
  quality and the encryption in use. A call in the conference has no
  `sentLevelDb`. The conference snapshot names who is speaking, judged from
  audio levels read every 200 ms.
- **Results.** `SipResult.message` is the server's reason phrase. Treat it as
  untrusted display data.
- **Logs.** `setLogLevel` delivers SDK messages on `logs`. Listen to `logs` before
  turning them on: entries are lost while only `events` is listened to.
  `Authorization` and `Proxy-Authorization` values, `a=crypto` lines and `inline:`
  keys are removed, but at `info` and `debug` the text still holds
  numbers and addresses. Nothing is written to disk; ask the user before sharing.
- **Media encryption** is `srtp` (SDES, use TLS) or `dtlsSrtp`.
- **TURN.** The SDK uses the TURN server as the STUN server too, so
  `stunServer` cannot be given with it. TURN over TLS checks the server against
  the same root certificates as SIP.
- **Routing.** An `outboundProxy` URI without `;transport=` takes the account's
  transport. A TLS account refuses a proxy that is not reached over TLS, and
  `sips:` needs a TLS account.
- **Headers.** `getCallHeader` reads the latest INVITE, answer or later request
  that the other side sent on the call (an ACK does not count).
- **Audio processing.** This SDK has no noise suppression filter, so enabling
  `noiseSuppression` fails with `UNSUPPORTED`; Android's own suppressor is not
  affected. `setSpeakerGain` reaches the current call and calls that start
  media afterwards; what it does on a device has not been measured.
- **One call.** `setCallSpeakerMuted` stops playing a call that is not in the
  conference; a recording of it then lacks the other side. `setAudioDevices`
  with a `callId` changes that call and not the defaults.
- **DTMF** is RFC 4733 unless `setDtmfMode` chooses SIP INFO.
- **TLS.** `setTlsPolicy` replaces the SDK's root certificates or, with
  `verifyServer: false`, stops checking them, which lets anyone in the network
  read the login. It applies to new connections; set it before `register`.

Audio fault events are for Windows only.

There is no video, push or system call (Telecom) integration. Calls reach a
closed app only with the foreground service below.

## Foreground service

With `startForegroundService()`, the SIP Core, accounts and calls outlive the
Flutter engine: the activity can be closed and the app swiped away. The next
Flutter engine that uses the plugin takes the session over; `getAccounts`,
`getCalls` and the events show its state. A call that ended meanwhile sends no
event; `takeEndedCalls` returns it. `setMicrophoneMuted` and do-not-disturb are
not reported: an app that shows them keeps them itself, as the example does.
`stopForegroundService()` or `shutdown()` stops the service; without a Flutter
engine the Core then closes, and ended calls that were not taken are lost.
Nothing is stored, and Android does not restart the service after it killed the
process.

**This has not been run on a device.** It compiles, the example APK builds, and
the service's decisions are tested on the JVM.

### Manifest

The plugin adds no service and no permission for this. Add them to your app:

```xml
<manifest xmlns:android="http://schemas.android.com/apk/res/android">
    <uses-permission android:name="android.permission.FOREGROUND_SERVICE" />
    <!-- For the type that is used while there is no call (Android 14). -->
    <uses-permission android:name="android.permission.FOREGROUND_SERVICE_SPECIAL_USE" />
    <!-- For the types that are added during a call. -->
    <uses-permission android:name="android.permission.FOREGROUND_SERVICE_PHONE_CALL" />
    <uses-permission android:name="android.permission.FOREGROUND_SERVICE_MICROPHONE" />
    <uses-permission android:name="android.permission.MANAGE_OWN_CALLS" />
    <!-- To show notifications (Android 13). -->
    <uses-permission android:name="android.permission.POST_NOTIFICATIONS" />
    <!-- Optional: open incoming calls full screen. -->
    <uses-permission android:name="android.permission.USE_FULL_SCREEN_INTENT" />
    <application>
        <service
            android:name="dev.riaz.linphone_sdk_flutter_android.LinphoneCallService"
            android:exported="false"
            android:foregroundServiceType="specialUse|phoneCall|microphone">
            <intent-filter>
                <action android:name="dev.riaz.linphone_sdk_flutter.CALL_SERVICE" />
            </intent-filter>
            <property
                android:name="android.app.PROPERTY_SPECIAL_USE_FGS_SUBTYPE"
                android:value="Keeps the SIP registration so that calls can arrive" />
        </service>
    </application>
</manifest>
```

Declare exactly one such service; otherwise starting fails with
`SERVICE_NOT_DECLARED`. `FOREGROUND_SERVICE_NOT_ALLOWED` means that a permission
or an idle type is missing, or that Android refused the start, for example from
the background. Without a call the service uses the declared types other than
`phoneCall` and `microphone`, so Android 14 needs at least one more. Google Play
reviews `specialUse` and the full-screen permission.

Ask for the permissions while the app is visible:
`requestMicrophonePermission()`, `requestNotificationPermission()` and, if you
want full screen on Android 14 and newer, `canUseFullScreenIntent()` with
`openFullScreenIntentSettings()`. To show a full-screen incoming call over the
lock screen, also set `android:showWhenLocked="true"` and
`android:turnScreenOn="true"` on your launch activity. The activity then stays
visible over the lock screen, so decide what it shows there.

### Notifications

A quiet notification shows that the service runs; during a call it shows the
caller and Hang up. An incoming call gets a high-importance notification with
Answer and Decline, unless the app is in the foreground or do-not-disturb
rejects the call. Answer opens the app and answers there; without the microphone
permission the call keeps ringing in the app. With a recording directory set,
the answered call is armed. The channels have no
sound because the SDK rings. The incoming-call notification vibrates until the
call is answered or ends, unless the user's settings prevent it.

### Customisation

Declare any of these resources in your app with the same name to replace it:

- `drawable/linphone_sdk_flutter_notification`, the status bar icon
- `string/linphone_sdk_flutter_` followed by `service_channel`,
  `incoming_channel`, `service_title`, `service_text`, `incoming_title`,
  `active_title`, `unknown_caller`, `answer`, `decline` or `hang_up`

For more, declare your own subclass of `LinphoneCallService` in place of it and
override `createServiceNotification`, `createIncomingCallNotification` or
`createActiveCallNotification`. They receive a `CallDescription` with the
caller, the account and the intents of the buttons. The incoming method may
return null to show nothing; it is also asked while the app is in the foreground
(`appInForeground`), where the default returns null.

```java
public class CallService extends LinphoneCallService {
    @Override
    protected Notification createActiveCallNotification(CallDescription call) {
        return new Notification.Builder(this, SERVICE_CHANNEL) // API 26
                .setSmallIcon(R.drawable.my_icon)
                .setContentTitle(call.remoteDisplayName)
                .addAction(new Notification.Action.Builder(null, "End", call.endIntent).build())
                .build();
    }
}
```

### Doze and battery

The plugin takes no wake lock of its own, asks for no battery exemption and uses
no push. A foreground service is not a guarantee: in Doze, or with a
manufacturer's battery restrictions, registration refreshes can be late, the
registration can expire and calls can be missed. Test on your devices. Reliable
delivery to a sleeping phone needs push, which this plugin does not provide.

### Restore after boot

The plugin has no boot receiver. An app that stores its own login can start a
headless Flutter engine and use the same Dart API. The engine must be destroyed
afterwards: the session is used by one Flutter engine at a time, and the service
keeps it for the next one. This recipe has not been run either.

```xml
<uses-permission android:name="android.permission.RECEIVE_BOOT_COMPLETED" />
<application>
    <receiver android:name=".BootReceiver" android:exported="false">
        <intent-filter>
            <action android:name="android.intent.action.BOOT_COMPLETED" />
        </intent-filter>
    </receiver>
</application>
```

```java
public final class BootReceiver extends BroadcastReceiver {
    @Override public void onReceive(Context context, Intent intent) {
        if (!Intent.ACTION_BOOT_COMPLETED.equals(intent.getAction())) return;
        Context app = context.getApplicationContext();
        FlutterLoader loader = FlutterInjector.instance().flutterLoader();
        loader.startInitialization(app);
        loader.ensureInitializationComplete(app, null);
        PendingResult pending = goAsync();
        FlutterEngine engine = new FlutterEngine(app);
        new MethodChannel(engine.getDartExecutor().getBinaryMessenger(), "app/boot")
                .setMethodCallHandler((call, result) -> {
                    result.success(null);
                    new Handler(Looper.getMainLooper()).post(() -> {
                        engine.destroy();
                        pending.finish();
                    });
                });
        engine.getDartExecutor().executeDartEntrypoint(
                new DartExecutor.DartEntrypoint(loader.findAppBundlePath(), "restoreSip"));
    }
}
```

In `lib/main.dart`, where `loadLogin` is your own secure storage:

```dart
@pragma('vm:entry-point')
Future<void> restoreSip() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    final login = await loadLogin();
    if (login == null) return;
    const sip = LinphoneSdk();
    await sip.startForegroundService();
    await sip.register(
      identity: login.identity,
      registrar: login.registrar,
      username: login.username,
      password: login.password,
    );
  } finally {
    await const MethodChannel('app/boot').invokeMethod<void>('done');
  }
}
```

A broadcast must finish within about ten seconds, so keep the entry point short.

## Native SDK

The Gradle module pins `org.linphone:linphone-sdk-android:5.5.49` from the
[official Maven repository](https://download.linphone.org/releases/android/maven_repository/org/linphone/linphone-sdk-android/5.5.49/).
The AAR is not included in this package. Its expected SHA-256 is
`8e4af381eabe8e330f52dbad795aa0190b328878ecf4861088bd66ff6ecd8ff1`. Do not
override the version; the adapter refuses to start with a different SDK.

## Expert access to the Java SDK

`package:linphone_sdk_flutter/android_typed.dart` exposes the vendor's Java API
as Dart objects, with its own Core on its own thread. Use either the managed
client or this API in a process, not both.

- The [SDK catalog](android/src/main/assets/linphone_sdk_flutter_android/public-sdk-catalog.json)
  lists the supported signatures and callbacks, and the reason for each
  exclusion. Only those exact signatures can be called.
- Object handles are valid only in the session that created them. Release the
  ones you no longer need.
- APIs that take Java UI objects, such as a video `Surface`, are not available.
- Direct Dart FFI cannot create a Core on Android, because the C API needs an
  Android `Context`. `prepareNativeSdk` returns `ANDROID_FFI_CORE_UNSUPPORTED`.

See [expert SDK access](https://github.com/md-riaz/linphone-sdk-flutter/blob/main/docs/NATIVE-API.md)
for examples.

Maintainers can regenerate the catalog from the official AAR (needs the JDK's
`javap`) and check it on the JVM without starting the SDK:

```sh
python3 tool/generate_android_public_sdk.py /path/to/linphone-sdk-android-5.5.49.aar
tool/verify_android_public_sdk.sh /path/to/linphone-sdk-android-5.5.49.aar \
  "$ANDROID_HOME/platforms/android-36/android.jar"
```

## Verify on a device

Run the example with two disposable accounts on a test SIP server. Check
permission denial and grant, registration, calls in both directions, two-way
audio, mute, hang-up, unregister and a second session. Report the Android
version, ABI and transport. The
[runtime test protocol](https://github.com/md-riaz/linphone-sdk-flutter/blob/main/docs/RUNTIME-VERIFICATION.md)
has the full list.

## License

The adapter is [AGPL-3.0-only](LICENSE). Liblinphone has separate terms: the
[source tag](https://github.com/BelledonneCommunications/linphone-sdk/tree/5.5.49)
contains the AGPLv3 text, while the
[Maven POM](https://download.linphone.org/releases/android/maven_repository/org/linphone/linphone-sdk-android/5.5.49/linphone-sdk-android-5.5.49.pom)
labels the artifact GPLv3. Check the terms that apply before distributing a
binary. Closed-source apps must resolve licensing for both the wrapper and
Liblinphone. See [third-party notices](THIRD_PARTY_NOTICES.md).
